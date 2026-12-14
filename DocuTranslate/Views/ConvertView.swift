import SwiftUI
import PhotosUI

struct ConvertView: View {
    @EnvironmentObject var appState: AppState
    @StateObject private var vm = ConvertViewModel()
    @State private var showSignStampPrompt = false
    @State private var showSignStampEditor = false
    @State private var showDocumentEditor = false
    @State private var editorMode: DocumentEditorMode = .edit
    @State private var isExporting = false
    @State private var showPaywall = false
    @State private var importIntent: ImportIntent?
    @State private var summaryBriefing: DocumentBriefing?
    @State private var summaryText = ""
    @State private var caution: PendingDocumentCaution?
    @State private var readingDocument = false
    @State private var showAICredits = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    header
                    if vm.hasSource {
                        sourceCard
                        formatPicker
                        convertButton
                    } else {
                        uploadZone
                    }

                    if let doc = vm.processedDocument {
                        processedCard(doc)
                    }
                }
                .padding()
                .frame(maxWidth: 920)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Convert")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                if vm.hasSource {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("Clear", action: AppAnalytics.action("convert_clear") { vm.reset() })
                    }
                }
            }
            .sheet(isPresented: $vm.showFilePicker) {
                DocumentPickerView { url in
                    Task { await vm.loadFile(url: url) }
                }
            }
            .sheet(isPresented: $showSignStampEditor) {
                if let doc = vm.processedDocument {
                    SignStampEditorView(
                        pages: ExportService.shared.imagesForSigning(doc, existing: vm.pages, preferExisting: true),
                        pageIndex: 0
                    ) { signed in
                        vm.pages = signed
                        var updated = vm.processedDocument ?? doc
                        updated.wasSigned = true
                        updated.brandingRemoved = updated.brandingRemoved == true || BrandingStore.hasRemovedTag(for: doc.id)
                        vm.processedDocument = updated
                        appState.addDocument(updated, images: signed, signed: true, confirmProtection: true)
                    }
                }
            }
            .fullScreenCover(isPresented: $showDocumentEditor) {
                if !editorPages.isEmpty {
                DocumentEditorView(
                    pages: editorPages,
                    pageIndex: 0,
                    fileName: vm.processedDocument?.fileName ?? vm.selectedFileName ?? "Document",
                    initialMode: editorMode
                ) { edited in
                    vm.pages = edited
                    vm.pageCount = max(vm.pageCount, edited.count)
                    if var updated = vm.processedDocument {
                        updated.wasEdited = true
                        updated.pageCount = max(updated.pageCount, edited.count)
                        vm.processedDocument = updated
                        appState.addDocument(updated, images: edited, signed: updated.wasSigned == true, confirmProtection: true)
                    }
                }
                }
            }
            .alert("Sign & Stamp?", isPresented: $showSignStampPrompt) {
                Button("Sign / Stamp", action: AppAnalytics.action("convert_prompt_sign") { confirmConvertSign() })
                Button("Save", action: AppAnalytics.action("convert_prompt_save") {
                    Task { await exportConverted() }
                })
                Button("Cancel", role: .cancel, action: AppAnalytics.action("convert_prompt_cancel") {})
            } message: {
                Text("Add a signature, stamp, or date before saving, or save the converted document as-is.")
            }
            .alert("Error", isPresented: $vm.showError) {
                Button("OK", role: .cancel, action: AppAnalytics.action("convert_error_ok") {})
            } message: {
                Text(vm.errorMessage)
            }
            .onChange(of: vm.photoItems) { _, items in
                guard !items.isEmpty else { return }
                Task { await vm.loadPhotos() }
            }
            .sheet(isPresented: $showPaywall) {
                if let doc = vm.processedDocument {
                    RemoveTagPaymentSheet(documentID: doc.id) {
                        var updated = doc
                        updated.brandingRemoved = true
                        vm.processedDocument = updated
                        appState.addDocument(updated, images: vm.pages, signed: updated.wasSigned == true)
                    }
                }
            }
            .overlay {
                if vm.isProcessing {
                    processingOverlay
                } else if isExporting {
                    ExportingOverlay()
                }
            }
            .sheet(isPresented: $vm.showImportIntent, onDismiss: applyImportIntent) {
                ImportIntentSheet(
                    pageCount: max(vm.pages.count, vm.pageCount),
                    fileName: vm.selectedFileName ?? "Document",
                    onSelect: { importIntent = $0 }
                )
            }
            .sheet(isPresented: $showAICredits) {
                AICreditPaymentSheet(source: "summary")
            }
            .sheet(item: $summaryBriefing) { briefing in
                DocumentSummarySheet(
                    briefing: briefing,
                    documentText: summaryText,
                    pages: vm.pages,
                    onSign: {
                        summaryBriefing = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                            confirmConvertSign()
                        }
                    },
                    onStamp: {
                        summaryBriefing = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                            showSignStampEditor = true
                        }
                    },
                    onPagesUpdated: { vm.pages = $0 },
                    documentID: vm.processedDocument?.id
                ) {
                    summaryBriefing = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                        openImportedEditor()
                    }
                }
            }
            .documentCaution(pending: $caution, isReading: readingDocument)
        }
    }

    private var editorPages: [UIImage] {
        if let doc = vm.processedDocument {
            return ExportService.shared.imagesForSigning(doc, existing: vm.pages, preferExisting: true)
        }
        return vm.pages
    }

    private func applyImportIntent() {
        guard let choice = importIntent else { return }
        importIntent = nil
        switch choice {
        case .edit:
            openImportedEditor()
        case .summarize:
            Task { await summarizeImport() }
        }
    }

    private func openImportedEditor() {
        if vm.pages.isEmpty, !vm.extractedText.isEmpty {
            vm.pages = ExportService.shared.renderTextPages(vm.makeDocument())
            vm.pageCount = max(vm.pageCount, vm.pages.count)
        }
        guard !editorPages.isEmpty else { return }
        editorMode = .edit
        showDocumentEditor = true
    }

    private func summarizeImport() async {
        guard AICreditStore.shared.hasCredit else {
            AppAnalytics.log("ai_credit_blocked", ["source": "summary"])
            try? await Task.sleep(nanoseconds: 450_000_000)
            showAICredits = true
            return
        }
        readingDocument = true
        let briefing = await DocumentBriefingService.shared.prepare(
            fileName: vm.selectedFileName ?? "Document",
            text: vm.extractedText,
            images: vm.pages,
            confidential: false
        )
        readingDocument = false
        summaryText = vm.extractedText
        summaryBriefing = briefing
    }

    private func confirmConvertSign() {
        let doc = vm.processedDocument
        DocumentActionGuard.confirm(
            purpose: .sign,
            fileName: doc?.fileName ?? vm.selectedFileName ?? "Document",
            text: doc?.briefingText ?? vm.extractedText,
            images: vm.pages,
            confidential: doc?.isConfidential == true,
            setReading: { readingDocument = $0 },
            setCaution: { caution = $0 }
        ) {
            showSignStampEditor = true
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Change any file into PDF, Word, Excel, or images. Then sign it, or export it.")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var uploadZone: some View {
        VStack(spacing: 16) {
            Button {
                AppAnalytics.tap("convert_choose_document")
                vm.showFilePicker = true
            } label: {
                VStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(Color.blue.opacity(0.12))
                            .frame(width: 72, height: 72)
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 30, weight: .medium))
                            .foregroundColor(.blue)
                    }
                    Text("Choose a document")
                        .font(.headline)
                    Text("PDF, Word, Excel, PowerPoint, or images")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
                .background(Color(.systemGray6))
                .cornerRadius(20)
            }
            .buttonStyle(.plain)

            PhotosPicker(selection: $vm.photoItems, maxSelectionCount: 20, matching: .images) {
                Label("Import photos", systemImage: "photo.on.rectangle")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.blue.opacity(0.1))
                    .foregroundColor(.blue)
                    .cornerRadius(14)
            }
            .simultaneousGesture(TapGesture().onEnded {
                AppAnalytics.tap("convert_import_photos")
            })
        }
    }

    private var sourceCard: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(hex: vm.documentType.color).opacity(0.12))
                    .frame(width: 52, height: 64)
                if let thumb = vm.pages.first {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 52, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    Image(systemName: vm.documentType.icon)
                        .font(.system(size: 22))
                        .foregroundColor(Color(hex: vm.documentType.color))
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(vm.selectedFileName ?? "Document")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text("\(vm.pageCount) page(s) · \(vm.documentType.rawValue) · \(vm.fileSize)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding()
        .background(Color(.systemBackground))
        .cornerRadius(16)
        .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
    }

    private var formatPicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Convert to")
                .font(.headline)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(ExportFormat.allCases) { format in
                    Button {
                        AppAnalytics.tap("convert_format", ["format": format.rawValue])
                        vm.outputFormat = format
                    } label: {
                        VStack(spacing: 8) {
                            Image(systemName: format.icon)
                                .font(.system(size: 22))
                                .foregroundColor(vm.outputFormat == format ? .white : .blue)
                            Text(format.rawValue)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(vm.outputFormat == format ? .white : .primary)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .minimumScaleFactor(0.75)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(vm.outputFormat == format ? Color.blue : Color(.systemGray6))
                        .cornerRadius(14)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var convertButton: some View {
        Button {
            AppAnalytics.tap("convert_start", ["format": vm.outputFormat.rawValue])
            Task {
                let previousID = vm.processedDocument?.id
                await vm.convert()
                guard let doc = vm.processedDocument, doc.id != previousID else { return }
                appState.addDocument(doc, images: vm.pages)
                try? await Task.sleep(nanoseconds: 450_000_000)
                vm.showImportIntent = true
            }
        } label: {
            Label("Convert to \(vm.outputFormat.rawValue)", systemImage: "arrow.triangle.2.circlepath")
                .font(.headline)
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(Color.blue)
                .cornerRadius(14)
        }
        .disabled(vm.isProcessing)
    }

    private func processedCard(_ doc: TranslatedDocument) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(.green)
                Text("Ready to save")
                    .font(.headline)
                Spacer()
                Text(vm.outputFormat.rawValue)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.blue)
            }

            if let preview = vm.pages.first {
                Image(uiImage: preview)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 220)
                    .aspectRatio(preview.size, contentMode: .fit)
                    .documentMagnifier(image: preview)
                    .overlay {
                        GeometryReader { geo in
                            if doc.showsBrandingTag {
                                PaywallWatermarkBadge(canvasSize: geo.size) {
                                    AppAnalytics.tap("watermark_paywall", ["source": "convert"])
                                    showPaywall = true
                                }
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }

            Text("\(doc.pageCount) page(s) converted to \(vm.outputFormat.rawValue). Ask the assistant, sign it, or export it.")
                .font(.subheadline)
                .foregroundColor(.secondary)

            RemoveBrandingBanner(document: Binding(
                get: { vm.processedDocument ?? doc },
                set: { vm.processedDocument = $0 }
            )) { updated in
                appState.addDocument(updated, images: vm.pages, signed: updated.wasSigned == true)
            }

            Button {
                AppAnalytics.tap("convert_ask_assistant")
                Task { await summarizeImport() }
            } label: {
                Label("Ask the assistant", systemImage: "sparkles")
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.purple)
                    .cornerRadius(14)
            }

            DocumentEditorLaunchRow(
                onEdit: {
                    AppAnalytics.tap("convert_edit_document")
                    editorMode = .edit
                    showDocumentEditor = true
                },
                onHighlight: {
                    AppAnalytics.tap("convert_highlight_document")
                    editorMode = .markup
                    showDocumentEditor = true
                }
            )

            Button {
                AppAnalytics.tap("convert_sign_stamp")
                confirmConvertSign()
            } label: {
                Label("Sign / Stamp", systemImage: "signature")
                    .font(.headline)
                    .foregroundColor(.blue)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.blue.opacity(0.12))
                    .cornerRadius(14)
            }

            ExportFormatRow(isEnabled: !isExporting) {
                AppAnalytics.tap("convert_save_history")
                Task { await exportConverted() }
            }
        }
        .padding()
        .background(Color(.systemBackground))
        .cornerRadius(16)
        .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
    }

    private func exportConverted() async {
        guard let doc = vm.processedDocument else { return }
        isExporting = true
        await appState.exportAndReveal(
            doc,
            images: vm.pages,
            preferExistingImages: true
        )
        isExporting = false
    }

    private var processingOverlay: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(spacing: 16) {
                ProgressView().tint(.white).scaleEffect(1.2)
                Text("Converting…")
                    .font(.headline)
                    .foregroundColor(.white)
            }
            .padding(28)
            .background(RoundedRectangle(cornerRadius: 20).fill(.ultraThinMaterial))
        }
    }
}
