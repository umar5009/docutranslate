import SwiftUI
import VisionKit
import PhotosUI

struct ScanView: View {
    @EnvironmentObject var appState: AppState
    @StateObject private var vm = ScanViewModel()
    @State private var showFullPreview = false
    @State private var importIntent: ImportIntent?
    @State private var summaryBriefing: DocumentBriefing?
    @State private var summaryText = ""
    @State private var summaryPages: [UIImage] = []
    @State private var caution: PendingDocumentCaution?
    @State private var readingDocument = false
    @State private var showAICredits = false
    @State private var waitingForImportedPage = false
    @State private var fileImportStarted = false
    @State private var showEditMenu = false
    @State private var showFilterSheet = false
    @State private var showAdjustSheet = false

    var body: some View {
        NavigationStack {
            Group {
                if vm.awaitingImportChoice {
                    importHold
                } else if vm.session.pages.isEmpty {
                    emptyState
                } else {
                    scanEditor
                }
            }
            .navigationTitle("Scan Document")
            .navigationBarTitleDisplayMode(vm.session.pages.isEmpty || vm.awaitingImportChoice ? .large : .inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if !vm.session.pages.isEmpty, !vm.awaitingImportChoice {
                        Button {
                            AppAnalytics.tap("scan_summary")
                            Task { await summarizeScan() }
                        } label: {
                            Image(systemName: "text.quote")
                        }
                    }
                    if !vm.session.pages.isEmpty {
                        Button("Clear", action: AppAnalytics.action("scan_clear") { vm.clearSession() })
                            .foregroundColor(.red)
                    }
                    if !vm.awaitingImportChoice {
                        Button {
                            AppAnalytics.tap("scan_add_page")
                            vm.showActionSheet = true
                        } label: {
                            Image(systemName: "plus.circle.fill")
                                .font(.title3)
                        }
                    }
                }
            }
            .confirmationDialog("Add Page", isPresented: $vm.showActionSheet) {
                Button("Scan with Camera", action: AppAnalytics.action("scan_camera") { vm.showScanner = true })
                Button("Choose from Photos", action: AppAnalytics.action("scan_photos") { vm.showPhotoPicker = true })
                Button("Choose File", action: AppAnalytics.action("scan_file") { vm.showFilePicker = true })
                Button("Cancel", role: .cancel, action: AppAnalytics.action("scan_add_cancel") {})
            }
            .fullScreenCover(isPresented: $vm.showScanner) {
                ScanCaptureView(
                    onFinish: { images in
                        vm.showScanner = false
                        Task {
                            guard !images.isEmpty else { return }
                            let start = vm.session.pages.count
                            vm.beginImport()
                            for image in images {
                                await vm.addPage(image: image, alreadyFramed: true)
                            }
                            await vm.revealEditorThenCrop(at: start)
                        }
                    },
                    onImportNext: { images, kind in
                        vm.showScanner = false
                        Task {
                            vm.beginImport()
                            for image in images {
                                await vm.addPage(image: image, alreadyFramed: true)
                            }
                            waitingForImportedPage = true
                            try? await Task.sleep(nanoseconds: 450_000_000)
                            switch kind {
                            case .photos: vm.showPhotoPicker = true
                            case .file: vm.showFilePicker = true
                            }
                        }
                    },
                    onCancel: { vm.showScanner = false }
                )
            }
            .photosPicker(isPresented: $vm.showPhotoPicker, selection: $vm.photoPickerItems, maxSelectionCount: 10)
            .onChange(of: vm.showPhotoPicker) { _, shown in
                guard !shown, waitingForImportedPage else { return }
                waitingForImportedPage = false
                guard vm.photoPickerItems.isEmpty, !vm.session.pages.isEmpty else { return }
                Task { await vm.revealEditorThenCrop(at: vm.currentPageIndex ?? 0) }
            }
            .sheet(isPresented: $vm.showFilePicker, onDismiss: {
                guard waitingForImportedPage else { return }
                waitingForImportedPage = false
                guard !fileImportStarted else {
                    fileImportStarted = false
                    return
                }
                guard !vm.session.pages.isEmpty else { return }
                Task { await vm.revealEditorThenCrop(at: vm.currentPageIndex ?? 0) }
            }) {
                DocumentPickerView(vm: nil, onURL: { url in
                    fileImportStarted = true
                    Task { await vm.addFromFile(url: url) }
                })
            }
            .fullScreenCover(isPresented: $vm.showCropEditor, onDismiss: {
                Task { await vm.cropEditorDismissed() }
            }) {
                if let idx = vm.editingPageIndex {
                    CropEditorView(vm: vm, pageIndex: idx)
                }
            }
            .sheet(isPresented: $vm.showSignStampEditor) {
                if let idx = vm.currentPageIndex {
                    SignStampEditorView(
                        pages: vm.session.pages.map(\.displayImage),
                        pageIndex: idx
                    ) { signed in
                        vm.applyRenderedPages(signed, signed: true)
                    }
                }
            }
            .fullScreenCover(isPresented: $vm.showDocumentEditor) {
                if let idx = vm.currentPageIndex {
                    DocumentEditorView(
                        pages: vm.session.pages.map(\.displayImage),
                        pageIndex: idx,
                        fileName: "Scanned_Document",
                        initialMode: vm.documentEditorMode
                    ) { edited in
                        vm.applyRenderedPages(edited, edited: true)
                    }
                }
            }
            .sheet(isPresented: $vm.showTranslateSheet) {
                ScanTranslateView(vm: vm)
            }
            .fullScreenCover(isPresented: $showFullPreview) {
                ScanFullPreview(
                    pages: vm.session.pages.map(\.displayImage),
                    pageIndex: vm.currentPageIndex ?? 0
                )
            }
            .onChange(of: vm.photoPickerItems) { items in
                guard !items.isEmpty else { return }
                Task { await vm.loadPhotos(from: items) }
            }
            .sheet(isPresented: $vm.showImportIntent, onDismiss: applyImportIntent) {
                ImportIntentSheet(
                    pageCount: vm.session.pages.count,
                    fileName: "Scanned document",
                    onSelect: { importIntent = $0 }
                )
            }
            .sheet(isPresented: $showAICredits) {
                AICreditPaymentSheet(source: "summary")
            }
            .sheet(item: $summaryBriefing, onDismiss: { vm.revealEditor() }) { briefing in
                DocumentSummarySheet(
                    briefing: briefing,
                    documentText: summaryText,
                    pages: summaryPages,
                    onSign: {
                        summaryBriefing = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                            vm.revealEditor()
                            confirmScanSign()
                        }
                    },
                    onStamp: {
                        summaryBriefing = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                            vm.revealEditor()
                            vm.showSignStampEditor = true
                        }
                    },
                    onPagesUpdated: { images in
                        summaryPages = images
                        vm.applyRenderedPages(images, signed: true)
                    },
                    documentID: vm.session.id
                ) {
                    summaryBriefing = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                        vm.documentEditorMode = .edit
                        vm.showDocumentEditor = true
                    }
                }
            }
            .documentCaution(pending: $caution, isReading: readingDocument)
        }
    }

    private func applyImportIntent() {
        let choice = importIntent
        importIntent = nil
        switch choice {
        case .edit:
            vm.revealEditor()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                vm.documentEditorMode = .edit
                vm.showDocumentEditor = true
            }
        case .summarize:
            Task { await summarizeScan() }
        case nil:
            vm.revealEditor()
        }
    }

    private func summarizeScan() async {
        guard AICreditStore.shared.hasCredit else {
            AppAnalytics.log("ai_credit_blocked", ["source": "summary"])
            try? await Task.sleep(nanoseconds: 450_000_000)
            showAICredits = true
            return
        }
        readingDocument = true
        let text = await vm.extractAllText()
        let briefing = await DocumentBriefingService.shared.prepare(
            fileName: "Scanned document",
            text: text,
            images: vm.session.pages.map(\.displayImage),
            confidential: false
        )
        readingDocument = false
        summaryText = text
        summaryPages = vm.session.pages.map(\.displayImage)
        summaryBriefing = briefing
    }

    private func confirmScanSign() {
        Task {
            readingDocument = true
            let text = await vm.extractAllText()
            readingDocument = false
            DocumentActionGuard.confirm(
                purpose: .sign,
                fileName: "Scanned document",
                text: text,
                images: vm.session.pages.map(\.displayImage),
                confidential: false,
                setReading: { readingDocument = $0 },
                setCaution: { caution = $0 }
            ) {
                vm.showSignStampEditor = true
            }
        }
    }

    private var importHold: some View {
        VStack(spacing: 14) {
            Spacer()
            ProgressView()
            Text(vm.session.pages.isEmpty
                 ? "Preparing your document…"
                 : (vm.session.pages.count == 1 ? "1 page ready" : "\(vm.session.pages.count) pages ready"))
                .font(.headline)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: 28) {
            Spacer()

            ZStack {
                RoundedRectangle(cornerRadius: 24)
                    .fill(Color.purple.opacity(0.08))
                    .frame(width: 120, height: 120)
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 52, weight: .light))
                    .foregroundColor(.purple)
            }

            VStack(spacing: 8) {
                Text("Scan Any Document")
                    .font(.title2.bold())
                Text("Scan, import photos, or choose a file.\nThen edit it, or read a short summary.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(spacing: 12) {
                ScanOptionButton(
                    icon: "camera.fill",
                    title: "Scan with Camera",
                    subtitle: "Auto-detect & crop",
                    color: .purple
                ) {
                    AppAnalytics.tap("scan_camera")
                    vm.showScanner = true
                }

                ScanOptionButton(
                    icon: "photo.on.rectangle",
                    title: "Import from Photos",
                    subtitle: "Select multiple pages",
                    color: .blue
                ) {
                    AppAnalytics.tap("scan_photos")
                    vm.showPhotoPicker = true
                }

                ScanOptionButton(
                    icon: "doc.badge.arrow.up",
                    title: "Import File",
                    subtitle: "PDF, image files",
                    color: .green
                ) {
                    AppAnalytics.tap("scan_file")
                    vm.showFilePicker = true
                }
            }
            .padding(.horizontal)
            .frame(maxWidth: 560)

            Spacer()
        }
        .padding()
    }

    // MARK: - Scan Editor (pages loaded)

    private var scanEditor: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                DocumentPageScroller(
                    pages: vm.session.pages.map(\.displayImage),
                    page: pageBinding,
                    revision: vm.session.pages.reduce(0) { $0 + $1.renderRevision }
                )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.92))

                if let idx = vm.currentPageIndex, idx < vm.session.pages.count {
                    let page = vm.session.pages[idx]
                    if page.wasEnhanced && page.processedImage != nil {
                        Label("Enhanced", systemImage: "sparkles")
                            .font(.caption2.weight(.bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.green.opacity(0.85))
                            .clipShape(Capsule())
                            .padding(12)
                            .allowsHitTesting(false)
                    }
                }
            }

            if showFilterSheet {
                filterScrollPanel
            } else if showAdjustSheet {
                adjustPanel
                    .frame(maxHeight: 320)
            } else {
                Text(vm.session.pages.count > 1
                     ? "Scroll the page · Swipe for the next page"
                     : "Scroll the page · Pinch to zoom")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.secondary)
                    .padding(.vertical, 6)

                pageThumbnailStrip

                Button {
                    AppAnalytics.tap("scan_edit_menu")
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { showEditMenu = true }
                } label: {
                    Label("Edit", systemImage: "chevron.up")
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.blue)
                        .cornerRadius(14)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }
        }
        .background(Color(.systemGroupedBackground))
        .overlay {
            if showEditMenu {
                ScanEditMenu(
                    onSelect: performEditAction,
                    onClose: { withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { showEditMenu = false } }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: showEditMenu)
    }

    private func performEditAction(_ action: ScanEditAction) {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { showEditMenu = false }
        switch action {
        case .filters:
            AppAnalytics.tap("scan_editor_tab", ["tab": "Filters"])
            showFilterSheet = true
        case .adjust:
            AppAnalytics.tap("scan_editor_tab", ["tab": "Adjust"])
            showAdjustSheet = true
        case .crop:
            AppAnalytics.tap("scan_crop")
            if let idx = vm.currentPageIndex {
                vm.editingPageIndex = idx
                vm.showCropEditor = true
            }
        case .rotate:
            AppAnalytics.tap("scan_editor_tab", ["tab": "Rotate"])
            if let idx = vm.currentPageIndex { vm.rotatePage(at: idx) }
        case .edit:
            AppAnalytics.tap("scan_edit_document")
            vm.documentEditorMode = .edit
            vm.showDocumentEditor = true
        case .highlight:
            AppAnalytics.tap("scan_highlight_document")
            vm.documentEditorMode = .markup
            vm.showDocumentEditor = true
        case .sign:
            AppAnalytics.tap("scan_sign_stamp")
            confirmScanSign()
        case .translate:
            AppAnalytics.tap("scan_translate")
            vm.showTranslateSheet = true
        case .save:
            AppAnalytics.tap("scan_save_history")
            Task {
                if let prepared = await vm.exportToHistory() {
                    appState.addDocument(
                        prepared.0,
                        images: prepared.1,
                        confirmProtection: true,
                        revealAfter: true
                    )
                }
            }
        case .original:
            AppAnalytics.tap("scan_toggle_preview")
            vm.toggleBeforeAfter()
        case .delete:
            AppAnalytics.tap("scan_editor_tab", ["tab": "Delete"])
            if let idx = vm.currentPageIndex { vm.deletePage(at: idx) }
        }
    }

    private var pageBinding: Binding<Int> {
        Binding(
            get: { min(vm.currentPageIndex ?? 0, max(vm.session.pages.count - 1, 0)) },
            set: { vm.currentPageIndex = $0 }
        )
    }

    private var pageThumbnailStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(vm.session.pages.indices, id: \.self) { idx in
                    let page = vm.session.pages[idx]
                    Button {
                        AppAnalytics.tap("scan_select_page", ["page": idx + 1])
                        vm.currentPageIndex = idx
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(uiImage: page.displayImage)
                                .resizable()
                                .scaledToFill()
                                .id("\(page.id.uuidString)-\(page.renderRevision)")
                                .frame(width: 52, height: 72)
                                .clipped()
                                .cornerRadius(6)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .strokeBorder(
                                            vm.currentPageIndex == idx ? Color.blue : Color.white.opacity(0.3),
                                            lineWidth: vm.currentPageIndex == idx ? 2.5 : 1
                                        )
                                )

                            Text("\(idx + 1)")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(.white)
                                .padding(3)
                                .background(Color.black.opacity(0.55))
                                .clipShape(Circle())
                                .padding(3)
                        }
                    }
                }

                Button {
                    AppAnalytics.tap("scan_add_page")
                    vm.showActionSheet = true
                } label: {
                    Image(systemName: "plus")
                        .font(.title3)
                        .foregroundColor(.secondary)
                        .frame(width: 52, height: 72)
                        .background(Color(.systemGray5))
                        .cornerRadius(6)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(Color(.systemBackground))
    }

    private var filterScrollPanel: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Filters")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("Swipe for \(ScanFilter.allCases.count) styles →")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Button("Done") { showFilterSheet = false }
                    .font(.subheadline.weight(.semibold))
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(spacing: 10) {
                        ForEach(ScanFilter.clarityFirst) { filter in
                            FilterChip(
                                filter: filter,
                                isSelected: vm.session.filter == filter
                            ) {
                                AppAnalytics.tap("scan_filter", ["filter": filter.rawValue])
                                vm.applyFilter(filter)
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    proxy.scrollTo(filter.id, anchor: .center)
                                }
                            }
                            .id(filter.id)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 4)
                }
                .frame(height: 88)
            }
            .onAppear {
                // Scroll to current filter when panel opens
            }
        }
        .background(Color(.systemBackground))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var adjustPanel: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Adjust")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("Done") { showAdjustSheet = false }
                    .font(.subheadline.weight(.semibold))
                Button("Crop") {
                    AppAnalytics.tap("scan_crop")
                    if let idx = vm.currentPageIndex {
                        vm.editingPageIndex = idx
                        vm.showCropEditor = true
                    }
                }
                .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)

            ScrollView {
            VStack(spacing: 8) {
                Toggle(isOn: $vm.session.autoEnhance) {
                    Label("Auto Deblur & Sharpen", systemImage: "sparkles")
                        .font(.subheadline)
                }
                .tint(.green)
                .onChange(of: vm.session.autoEnhance) { _ in vm.reapplyFilter() }

                if vm.session.autoEnhance {
                    SliderRow(label: "Sharpness", value: $vm.session.sharpness, range: 0.2...1.0) {
                        vm.reapplyFilter()
                    }
                }

                SliderRow(label: "Brightness", value: $vm.session.brightness, range: -1...1) {
                    vm.reapplyFilter()
                }
                SliderRow(label: "Contrast", value: $vm.session.contrast, range: -0.5...0.5) {
                    vm.reapplyFilter()
                }

                Button {
                    AppAnalytics.tap("scan_enhance_now")
                    vm.enhanceCurrentPage()
                } label: {
                    Label("Enhance Now", systemImage: "wand.and.stars")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.green.opacity(0.12))
                        .foregroundColor(.green)
                        .cornerRadius(8)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
            }
        }
        .background(Color(.systemBackground))
    }
}

private enum ScanEditAction: String, CaseIterable, Identifiable {
    case filters, adjust, crop, rotate, edit, highlight, sign, translate, save, original, delete

    var id: String { rawValue }

    var title: String {
        switch self {
        case .filters: return "Filters"
        case .adjust: return "Adjust"
        case .crop: return "Crop"
        case .rotate: return "Rotate"
        case .edit: return "Edit text"
        case .highlight: return "Highlight"
        case .sign: return "Sign & Stamp"
        case .translate: return "Translate"
        case .save: return "Save"
        case .original: return "Original"
        case .delete: return "Delete page"
        }
    }

    var icon: String {
        switch self {
        case .filters: return "camera.filters"
        case .adjust: return "slider.horizontal.3"
        case .crop: return "crop"
        case .rotate: return "rotate.right"
        case .edit: return "pencil.and.outline"
        case .highlight: return "highlighter"
        case .sign: return "signature"
        case .translate: return "globe"
        case .save: return "square.and.arrow.down"
        case .original: return "eye"
        case .delete: return "trash"
        }
    }

    var tint: Color {
        switch self {
        case .filters: return .blue
        case .adjust: return .orange
        case .crop: return .green
        case .rotate: return .indigo
        case .edit: return .blue
        case .highlight: return Color(red: 0.72, green: 0.42, blue: 0.05)
        case .sign: return .purple
        case .translate: return .cyan
        case .save: return .blue
        case .original: return .secondary
        case .delete: return .red
        }
    }
}

private struct ScanEditMenu: View {
    var onSelect: (ScanEditAction) -> Void
    var onClose: () -> Void

    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
    private var actions: [ScanEditAction] { ScanEditAction.allCases.filter { $0 != .delete } }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.28)
                .ignoresSafeArea()
                .onTapGesture(perform: onClose)

            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Edit document")
                            .font(.title3.weight(.semibold))
                        Text("Choose an action. The page stays in view.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(.secondary)
                            .frame(width: 32, height: 32)
                            .background(Color(.systemGray5), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }

                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(actions) { action in
                        Button {
                            onSelect(action)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: action.icon)
                                    .font(.body.weight(.semibold))
                                    .foregroundColor(action.tint)
                                    .frame(width: 34, height: 34)
                                    .background(action.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                Text(action.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button {
                    onSelect(.delete)
                } label: {
                    Label("Delete page", systemImage: "trash")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.red)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(16)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }
}

// MARK: - Filter Chip

struct FilterChip: View {
    let filter: ScanFilter
    let isSelected: Bool
    let action: () -> Void

    private var accent: Color { Color(hex: filter.accentHex) }

    var body: some View {
        VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(isSelected ? accent.opacity(0.25) : Color(.systemGray5))
                        .frame(width: 36, height: 28)
                    Image(systemName: filter.icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(isSelected ? accent : .primary)
                }

                Text(filter.rawValue)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(isSelected ? accent : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Text(filter.subtitle)
                    .font(.system(size: 8))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .frame(width: 76, height: 72)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(isSelected ? accent.opacity(0.1) : Color(.systemGray6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(isSelected ? accent : Color.clear, lineWidth: 2)
            )
        .contentShape(Rectangle())
        .highPriorityGesture(TapGesture().onEnded { action() })
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(filter.rawValue)
        .animation(.spring(response: 0.25, dampingFraction: 0.75), value: isSelected)
    }
}

// MARK: - Slider Row

struct SliderRow: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let onChange: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(width: 75, alignment: .leading)
            Slider(value: $value, in: range, step: 0.05)
                .tint(.blue)
                .onChange(of: value) { _ in onChange() }
            Text(String(format: "%.0f%%", value * 100))
                .font(.caption.monospacedDigit())
                .foregroundColor(.secondary)
                .frame(width: 38, alignment: .trailing)
        }
    }
}

// MARK: - Scan Option Button

struct ScanOptionButton: View {
    let icon: String
    let title: String
    let subtitle: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(color.opacity(0.12))
                        .frame(width: 50, height: 50)
                    Image(systemName: icon)
                        .font(.system(size: 22))
                        .foregroundColor(color)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            .padding(14)
            .background(Color(.systemBackground))
            .cornerRadius(14)
            .shadow(color: .black.opacity(0.05), radius: 5, x: 0, y: 2)
        }
        .buttonStyle(.plain)
    }
}

private struct ScanFullPreview: View {
    let pages: [UIImage]
    @State private var pageIndex: Int
    @Environment(\.dismiss) private var dismiss

    init(pages: [UIImage], pageIndex: Int) {
        self.pages = pages
        _pageIndex = State(initialValue: min(max(pageIndex, 0), max(pages.count - 1, 0)))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                DocumentPageScroller(pages: pages, page: $pageIndex)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)

                Text(pages.count > 1 ? "Page \(pageIndex + 1) of \(pages.count)  ·  Scroll to read · Swipe sideways" : "Scroll to read · Pinch and drag")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                    .padding(.vertical, 10)
            }
            .background(Color(.systemBackground).ignoresSafeArea())
            .navigationTitle("Preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: AppAnalytics.action("scan_preview_done") { dismiss() })
                }
            }
        }
    }
}
