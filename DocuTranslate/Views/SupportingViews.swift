import SwiftUI
import VisionKit
import UniformTypeIdentifiers

// MARK: - Translation Progress Overlay

struct TranslationProgressView: View {
    @ObservedObject var vm: TranslateViewModel

    var body: some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea()
            VStack(spacing: 24) {
                ZStack {
                    Circle().fill(Color.blue.opacity(0.12)).frame(width: 80, height: 80)
                    Image(systemName: stepIcon)
                        .font(.system(size: 32, weight: .light))
                        .foregroundColor(.blue)
                }
                VStack(spacing: 6) {
                    Text(vm.currentStep.rawValue).font(.headline)
                    Text(vm.statusDetail.isEmpty ? "Please wait…" : vm.statusDetail)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                VStack(spacing: 6) {
                    ProgressView(value: vm.translationProgress)
                        .progressViewStyle(.linear).tint(.blue).frame(width: 220)
                    Text("\(Int(vm.translationProgress * 100))%")
                        .font(.caption.monospacedDigit()).foregroundColor(.secondary)
                }
                HStack(spacing: 6) {
                    ForEach(TranslationStep.allCases, id: \.self) { step in
                        Circle()
                            .fill(step == vm.currentStep ? Color.blue :
                                  step.progress <= vm.translationProgress ? Color.blue.opacity(0.4) : Color.secondary.opacity(0.2))
                            .frame(width: step == vm.currentStep ? 10 : 6,
                                   height: step == vm.currentStep ? 10 : 6)
                            .animation(.spring(), value: vm.currentStep)
                    }
                }
            }
            .padding(32)
            .background(RoundedRectangle(cornerRadius: 24).fill(.ultraThinMaterial))
            .shadow(color: .black.opacity(0.2), radius: 20, x: 0, y: 10)
        }
    }

    private var stepIcon: String {
        switch vm.currentStep {
        case .uploading:   return "arrow.up.doc"
        case .extracting:  return "text.viewfinder"
        case .detecting:   return "globe"
        case .translating: return "wand.and.stars"
        case .formatting:  return "textformat"
        case .rendering:   return "doc.richtext"
        case .complete:    return "checkmark.circle"
        }
    }
}

// MARK: - Export View

struct ExportView: View {
    let document: TranslatedDocument
    var images: [UIImage] = []
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var liveDocument: TranslatedDocument
    @State private var isExporting = false

    init(document: TranslatedDocument, images: [UIImage] = [], initialFormat _: ExportFormat = .pdf) {
        self.document = document
        self.images = images
        _liveDocument = State(initialValue: document)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                documentCard
                RemoveBrandingBanner(document: $liveDocument) { updated in
                    appState.addDocument(updated, images: images, signed: updated.wasSigned == true)
                }
                .padding(.horizontal)
                saveLocationHint
                Spacer()
                exportButton
            }
            .navigationTitle("Save Document")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel", action: AppAnalytics.action("export_cancel") { dismiss() })
                }
            }
            .overlay {
                if isExporting {
                    ExportingOverlay()
                }
            }
        }
    }

    private var saveLocationHint: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .foregroundColor(.blue)
            Text("Saved documents appear in History. Use Share from History to send a PDF or save a copy to Files.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 20)
    }

    private var documentCard: some View {
        HStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(hex: document.documentType.color).opacity(0.12))
                    .frame(width: 56, height: 70)
                Image(systemName: document.documentType.icon)
                    .font(.system(size: 26))
                    .foregroundColor(Color(hex: document.documentType.color))
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(document.fileName).font(.headline).lineLimit(1)
                HStack(spacing: 4) {
                    Text(document.originalLanguage.flag)
                    Image(systemName: "arrow.right").font(.caption2).foregroundColor(.secondary)
                    Text(document.targetLanguage.flag)
                    Text(document.targetLanguage.name).font(.subheadline).foregroundColor(.secondary)
                }
                Text("\(document.pageCount) page(s) · \(document.fileSize)").font(.caption).foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding()
        .background(Color(.systemBackground))
        .cornerRadius(16)
        .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 2)
        .padding(.horizontal)
    }

    private var exportButton: some View {
        Button {
            AppAnalytics.tap("export_save_history")
            Task { await doExport() }
        } label: {
            Group {
                if isExporting {
                    ProgressView().tint(.white)
                } else {
                    Label("Save to History", systemImage: "clock.arrow.circlepath")
                    .font(.headline)
                }
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(Color.blue)
            .cornerRadius(14)
        }
        .disabled(isExporting)
        .padding()
    }

    private func doExport() async {
        isExporting = true
        await appState.exportAndReveal(
            liveDocument,
            images: images,
            preferExistingImages: liveDocument.wasSigned == true
        )
        isExporting = false
        dismiss()
    }
}

// MARK: - Export Format Card

struct ExportFormatCard: View {
    let format: ExportFormat
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: format.icon)
                    .font(.system(size: 24))
                    .foregroundColor(isSelected ? .white : .blue)
                Text(format.rawValue)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(isSelected ? .white : .primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(isSelected ? Color.blue : Color(.systemGray6))
            .cornerRadius(12)
        }
        .buttonStyle(.plain)
        .scaleEffect(isSelected ? 1.03 : 1.0)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isSelected)
    }
}

// MARK: - Saved export alert

struct SavedExportAlert: View {
    let result: ExportService.SavedExport
    let onOK: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    AppAnalytics.tap("export_saved_ok")
                    onOK()
                }

            VStack(spacing: 18) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 56))
                    .foregroundColor(.green)
                    .accessibilityHidden(true)

                Text(result.userMessage)
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)

                Text(result.detailMessage)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)

                Button(action: {
                    AppAnalytics.tap("export_saved_ok")
                    onOK()
                }) {
                    Text("OK")
                        .font(.headline)
                        .foregroundColor(.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color(.systemGray5))
                        .cornerRadius(12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(24)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color(.secondarySystemBackground))
            )
            .shadow(color: .black.opacity(0.28), radius: 24, y: 10)
            .padding(.horizontal, 36)
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .onTapGesture { } // keep taps on the card from hitting the dimmer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel("\(result.userMessage). \(result.detailMessage)")
    }
}

struct ShareFormatRequest: Identifiable {
    let id = UUID()
    let document: TranslatedDocument
    let images: [UIImage]
    let password: String?
}

struct ShareFormatMenu: View {
    var locksPDF: Bool
    var onSelect: (ShareFileKind) -> Void
    var onClose: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.28)
                .ignoresSafeArea()
                .onTapGesture(perform: onClose)

            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Share document")
                            .font(.title3.weight(.semibold))
                        Text(locksPDF
                             ? "PDF is locked with your code. Image files are not locked."
                             : "Choose how to send this document.")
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

                ForEach(ShareFileKind.allCases) { kind in
                    Button {
                        onSelect(kind)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: kind.icon)
                                .font(.body.weight(.semibold))
                                .foregroundColor(.blue)
                                .frame(width: 36, height: 36)
                                .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kind.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.primary)
                                Text(kind.detail)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.popoverPresentationController?.sourceRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct ExportingOverlay: View {
    var message: String = "Saving…"

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(spacing: 16) {
                ProgressView().tint(.white).scaleEffect(1.2)
                Text(message)
                    .font(.headline)
                    .foregroundColor(.white)
            }
            .padding(28)
            .background(RoundedRectangle(cornerRadius: 20).fill(.ultraThinMaterial))
        }
    }
}

// MARK: - Scan → Translate Sheet

struct ScanTranslateView: View {
    @ObservedObject var vm: ScanViewModel
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var appState: AppState
    @StateObject private var tvm = TranslateViewModel()
    @State private var extracting = false
    @State private var showSignStampPrompt = false
    @State private var showSignStampEditor = false
    @State private var showDocumentEditor = false
    @State private var editorMode: DocumentEditorMode = .edit
    @State private var isExporting = false
    @State private var caution: PendingDocumentCaution?
    @State private var readingDocument = false
    @State private var summaryBriefing: DocumentBriefing?
    @State private var showAICredits = false
    @State private var summaryText = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    langSelector

                    if let result = tvm.translationResult {
                        TranslatedDocumentPreview(
                            document: result,
                            scannedImages: ExportService.shared.imagesForSigning(
                                result,
                                existing: vm.session.pages.map(\.displayImage)
                            ),
                            onSignStamp: {
                                AppAnalytics.tap("scan_translate_sign")
                                confirmScanTranslationSign()
                            },
                            onEditDocument: {
                                AppAnalytics.tap("scan_translate_edit")
                                editorMode = .edit
                                showDocumentEditor = true
                            },
                            onHighlight: {
                                AppAnalytics.tap("scan_translate_highlight")
                                editorMode = .markup
                                showDocumentEditor = true
                            }
                        )
                        Button {
                            AppAnalytics.tap("scan_translate_ask_assistant")
                            Task { await openTranslationAssistant(result) }
                        } label: {
                            Label("Ask the assistant", systemImage: "sparkles")
                                .font(.headline)
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(Color.purple)
                                .cornerRadius(14)
                        }
                        ExportFormatRow(isEnabled: !isExporting) {
                            AppAnalytics.tap("scan_translate_save_history")
                            Task { await exportTranslated(result) }
                        }
                    } else if extracting || tvm.isTranslating {
                        translatingPlaceholder
                    }
                }
                .padding()
            }
            .navigationTitle("Translate Scan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("Cancel", action: AppAnalytics.action("scan_translate_cancel") { dismiss() }) }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    AppAnalytics.tap("scan_translate_start")
                    Task {
                        extracting = true
                        tvm.inputText = await vm.extractAllText()
                        await tvm.translate()
                        if var doc = tvm.translationResult {
                            doc.documentType = .scanned
                            doc.pageCount = vm.session.pages.count
                            doc.fileName = "Scanned_Document"
                            tvm.translationResult = doc
                            tvm.translatedDocument = doc
                            let translatedPages = ExportService.shared.imagesForSigning(
                                doc,
                                existing: vm.session.pages.map(\.displayImage)
                            )
                            appState.addDocument(doc, images: translatedPages)
                            showSignStampPrompt = true
                        }
                        extracting = false
                    }
                } label: {
                    Group {
                        if extracting || tvm.isTranslating {
                            ProgressView().tint(.white)
                        } else {
                            Label(
                                tvm.translationResult == nil ? "Extract & Translate" : "Re-translate",
                                systemImage: "wand.and.stars"
                            )
                            .font(.headline)
                        }
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(Color.blue)
                    .cornerRadius(14)
                }
                .disabled(extracting || tvm.isTranslating)
                .padding()
                .background(.ultraThinMaterial)
            }
            .overlay {
                if tvm.isTranslating {
                    TranslationProgressView(vm: tvm)
                } else if isExporting {
                    ExportingOverlay()
                }
            }
            .alert("Error", isPresented: $tvm.showError) {
                Button("OK", role: .cancel, action: AppAnalytics.action("scan_translate_error_ok") {})
            } message: {
                Text(tvm.errorMessage)
            }
            .alert("Sign & Stamp", isPresented: $showSignStampPrompt) {
                Button("Sign / Stamp", action: AppAnalytics.action("scan_translate_prompt_sign") { confirmScanTranslationSign() })
                Button("Not Now", role: .cancel, action: AppAnalytics.action("scan_translate_prompt_later") {})
            } message: {
                Text("Do you want to add a signature, stamp, or date to this translated document?")
            }
            .sheet(isPresented: $showSignStampEditor) {
                if let doc = tvm.translatedDocument {
                    SignStampEditorView(
                        pages: ExportService.shared.imagesForSigning(
                            doc,
                            existing: vm.session.pages.map(\.displayImage)
                        ),
                        pageIndex: 0
                    ) { signed in
                        vm.applyRenderedPages(signed, signed: true)
                        var updated = tvm.translatedDocument ?? doc
                        updated.wasSigned = true
                        updated.brandingRemoved = updated.brandingRemoved == true || BrandingStore.hasRemovedTag(for: doc.id)
                        tvm.translatedDocument = updated
                        tvm.translationResult = updated
                        appState.addDocument(updated, images: signed, signed: true, confirmProtection: true)
                    }
                }
            }
            .fullScreenCover(isPresented: $showDocumentEditor) {
                if let doc = tvm.translatedDocument ?? tvm.translationResult {
                    DocumentEditorView(
                        pages: ExportService.shared.imagesForSigning(
                            doc,
                            existing: vm.session.pages.map(\.displayImage)
                        ),
                        pageIndex: 0,
                        fileName: doc.fileName,
                        initialMode: editorMode
                    ) { edited in
                        vm.applyRenderedPages(edited, edited: true)
                        var updated = tvm.translatedDocument ?? doc
                        updated.wasEdited = true
                        updated.pageCount = max(updated.pageCount, edited.count)
                        tvm.translatedDocument = updated
                        tvm.translationResult = updated
                        appState.addDocument(updated, images: edited, signed: updated.wasSigned == true, confirmProtection: true)
                    }
                }
            }
            .background(AppleTranslationHook())
            .documentCaution(pending: $caution, isReading: readingDocument)
            .sheet(isPresented: $showAICredits) {
                AICreditPaymentSheet(source: "summary")
            }
            .sheet(item: $summaryBriefing) { briefing in
                DocumentSummarySheet(
                    briefing: briefing,
                    documentText: summaryText,
                    pages: vm.session.pages.map(\.displayImage),
                    onSign: {
                        summaryBriefing = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                            confirmScanTranslationSign()
                        }
                    },
                    onStamp: {
                        summaryBriefing = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                            showSignStampEditor = true
                        }
                    },
                    onPagesUpdated: { vm.applyRenderedPages($0, signed: true) },
                    documentID: vm.session.id,
                    onEdit: {
                        summaryBriefing = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                            editorMode = .edit
                            showDocumentEditor = true
                        }
                    }
                )
            }
        }
    }

    private func openTranslationAssistant(_ result: TranslatedDocument) async {
        guard AICreditStore.shared.hasCredit else {
            AppAnalytics.log("ai_credit_blocked", ["source": "summary"])
            try? await Task.sleep(nanoseconds: 450_000_000)
            showAICredits = true
            return
        }
        readingDocument = true
        let text = result.briefingText.isEmpty ? await vm.extractAllText() : result.briefingText
        let briefing = await DocumentBriefingService.shared.prepare(
            fileName: result.fileName,
            text: text,
            images: vm.session.pages.map(\.displayImage),
            confidential: result.isConfidential
        )
        readingDocument = false
        summaryText = text
        summaryBriefing = briefing
    }

    private func confirmScanTranslationSign() {
        let doc = tvm.translatedDocument ?? tvm.translationResult
        DocumentActionGuard.confirm(
            purpose: .sign,
            fileName: doc?.fileName ?? "Scanned document",
            text: doc?.briefingText ?? "",
            images: vm.session.pages.map(\.displayImage),
            confidential: doc?.isConfidential == true,
            setReading: { readingDocument = $0 },
            setCaution: { caution = $0 }
        ) {
            showSignStampEditor = true
        }
    }

    private func exportTranslated(_ document: TranslatedDocument) async {
        isExporting = true
        await appState.exportAndReveal(
            tvm.translatedDocument ?? document,
            images: vm.session.pages.map(\.displayImage)
        )
        isExporting = false
        dismiss()
    }

    private var translatingPlaceholder: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Extracting text from \(vm.session.pages.count) page(s)…")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(40)
        .background(Color(.systemGray6))
        .cornerRadius(12)
    }

    private var langSelector: some View {
        HStack(spacing: 16) {
            LanguagePickerButton(label: "From", language: tvm.sourceLanguage, isAuto: tvm.autoDetect) {
                AppAnalytics.tap("scan_translate_source")
                tvm.showSourcePicker = true
            }
            .sheet(isPresented: $tvm.showSourcePicker) {
                LanguagePickerSheet(title: "Source Language", selection: $tvm.sourceLanguage,
                                    showAutoDetect: true, autoDetect: $tvm.autoDetect)
            }
            Image(systemName: "arrow.right").foregroundColor(.secondary)
            LanguagePickerButton(label: "To", language: tvm.targetLanguage, isAuto: false) {
                AppAnalytics.tap("scan_translate_target")
                tvm.showTargetPicker = true
            }
            .sheet(isPresented: $tvm.showTargetPicker) {
                LanguagePickerSheet(title: "Target Language", selection: $tvm.targetLanguage,
                                    showAutoDetect: false, autoDetect: .constant(false))
            }
        }
        .padding()
        .background(Color(.systemGray6))
        .cornerRadius(12)
    }
}

// MARK: - Document Picker (UIKit bridge)

struct DocumentPickerView: UIViewControllerRepresentable {
    var vm: TranslateViewModel?
    var onURL: ((URL) -> Void)?

    private var types: [UTType] {
        [.pdf, .text, .plainText, .image, .jpeg, .png, .heic,
         UTType(filenameExtension: "docx") ?? .data,
         UTType(filenameExtension: "doc")  ?? .data,
         UTType(filenameExtension: "xlsx") ?? .data,
         UTType(filenameExtension: "csv")  ?? .data,
         UTType(filenameExtension: "pptx") ?? .data,
         UTType(filenameExtension: "txt")  ?? .data,
         UTType(filenameExtension: "rtf")  ?? .data,
         UTType(filenameExtension: "md")   ?? .data,
         UTType(filenameExtension: "svg")  ?? .data,
         UTType(filenameExtension: "xml")  ?? .data,
        ]
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(vm: vm, onURL: onURL) }

    class Coordinator: NSObject, UIDocumentPickerDelegate {
        let vm: TranslateViewModel?; let onURL: ((URL) -> Void)?
        init(vm: TranslateViewModel?, onURL: ((URL) -> Void)?) { self.vm = vm; self.onURL = onURL }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            vm?.fileSelected(url: url)
            onURL?(url)
        }
    }
}

// MARK: - VisionKit Document Scanner

struct DocumentScannerWrapper: UIViewControllerRepresentable {
    @ObservedObject var vm: ScanViewModel
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let vc = VNDocumentCameraViewController()
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: VNDocumentCameraViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(vm: vm, dismiss: dismiss) }

    class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let vm: ScanViewModel; let dismiss: DismissAction
        init(vm: ScanViewModel, dismiss: DismissAction) { self.vm = vm; self.dismiss = dismiss }

        func documentCameraViewController(_ c: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            Task { @MainActor in
                vm.beginImport()
                for i in 0..<scan.pageCount { await vm.addPage(image: scan.imageOfPage(at: i)) }
                vm.editorTab = .filters
                dismiss()
                await vm.presentImportIntent()
            }
        }
        func documentCameraViewControllerDidCancel(_ c: VNDocumentCameraViewController) { dismiss() }
        func documentCameraViewController(_ c: VNDocumentCameraViewController, didFailWithError e: Error) { dismiss() }
    }
}

// MARK: - Reading lens

extension View {
    /// Hold and drag to read the page through a circular magnifying glass.
    /// `immediate` follows the finger as soon as it touches, for an explicit lens mode.
    func documentMagnifier(image: UIImage, enabled: Bool = true, immediate: Bool = false) -> some View {
        modifier(DocumentMagnifierModifier(image: image, enabled: enabled, immediate: immediate))
    }
}

private struct DocumentMagnifierModifier: ViewModifier {
    let image: UIImage
    var enabled: Bool
    var immediate: Bool
    @State private var focus: CGPoint?

    @ViewBuilder
    func body(content: Content) -> some View {
        let surface = content.overlay {
            GeometryReader { geo in
                if enabled, let focus {
                    ZStack {
                        Circle()
                            .fill(Color.white)
                            .overlay(Circle().stroke(Color.black.opacity(0.55), lineWidth: 1.5))
                            .frame(width: 16, height: 16)
                            .position(focus)
                        MagnifierGlass(image: image, displayedSize: geo.size, focus: focus)
                    }
                    .allowsHitTesting(false)
                }
            }
        }
        if !enabled {
            surface
        } else if immediate {
            surface.gesture(immediateDrag)
        } else {
            surface.simultaneousGesture(holdDrag)
        }
    }

    private var immediateDrag: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { focus = $0.location }
            .onEnded { _ in focus = nil }
    }

    private var holdDrag: some Gesture {
        LongPressGesture(minimumDuration: 0.28)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
            .onChanged { value in
                if case .second(true, let drag?) = value {
                    focus = drag.location
                }
            }
            .onEnded { _ in
                focus = nil
            }
    }
}

private struct MagnifierGlass: View {
    let image: UIImage
    let displayedSize: CGSize
    let focus: CGPoint
    var diameter: CGFloat = 188
    var zoom: CGFloat = 2.8

    var body: some View {
        let width = max(displayedSize.width, 1)
        let height = max(displayedSize.height, 1)
        let clamped = CGPoint(
            x: min(max(focus.x, 0), width),
            y: min(max(focus.y, 0), height)
        )
        ZStack(alignment: .topLeading) {
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: width * zoom, height: height * zoom)
                .offset(
                    x: diameter / 2 - clamped.x * zoom,
                    y: diameter / 2 - clamped.y * zoom
                )
        }
        .frame(width: diameter, height: diameter, alignment: .topLeading)
        .clipShape(Circle())
        .overlay {
            Circle()
                .strokeBorder(Color.white, lineWidth: 6)
        }
        .overlay {
            Circle()
                .strokeBorder(Color.black.opacity(0.35), lineWidth: 1)
        }
        .overlay {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.34), Color.white.opacity(0.02)],
                        startPoint: .topLeading,
                        endPoint: .center
                    )
                )
                .padding(6)
        }
        .shadow(color: .black.opacity(0.35), radius: 12, y: 5)
        .position(lensCenter(for: clamped, in: displayedSize))
    }

    private func lensCenter(for focus: CGPoint, in size: CGSize) -> CGPoint {
        let radius = diameter / 2
        let gap: CGFloat = 36
        var y = focus.y - radius - gap
        if y < radius + 6 {
            y = min(size.height - radius - 6, focus.y + radius + gap)
        }
        let x = min(max(focus.x, radius + 8), max(radius + 8, size.width - radius - 8))
        y = min(max(y, radius + 6), max(radius + 6, size.height - radius - 6))
        return CGPoint(x: x, y: y)
    }
}
