import SwiftUI
import PhotosUI
import VisionKit

@MainActor
class ScanViewModel: ObservableObject {
    @Published var session = ScanSession()
    @Published var currentPageIndex: Int? = nil

    @Published var showScanner = false
    @Published var showPhotoPicker = false
    @Published var showFilePicker = false
    @Published var showCropEditor = false
    @Published var showTranslateSheet = false
    @Published var showSignStampEditor = false
    @Published var showDocumentEditor = false
    @Published var documentEditorMode: DocumentEditorMode = .edit
    @Published var showActionSheet = false
    @Published var showImportIntent = false
    @Published var awaitingImportChoice = false

    @Published var editingPageIndex: Int?
    @Published var photoPickerItems: [PhotosPickerItem] = []
    @Published var editorTab: ScanEditorTab = .filters

    private let scanner = ScannerService.shared
    private let proc = DocumentProcessor.shared
    private var cachedExtract: String?
    private var acknowledgedPageCount = 0
    private var hasEnteredEditor = false
    private var offerAssistantAfterCrop = false

    // MARK: - Add pages

    func addPage(image: UIImage, alreadyFramed: Bool = false) async {
        var page = ScannedPage(originalImage: image)
        var base = image

        if !alreadyFramed, session.perspectiveCorrected, let corners = await scanner.detectDocumentBounds(in: image) {
            base = scanner.applyPerspectiveCorrection(to: image, corners: corners)
        }

        page.baseImage = base
        page.processedImage = processImage(base)
        page.wasEnhanced = session.autoEnhance
        session.pages.append(page)
        currentPageIndex = session.pages.count - 1
        invalidateExtract()
        AppAnalytics.log("document_scanned", ["page_count": session.pages.count])
        persistToHistory(signed: false)
    }

    /// Keeps the scan editor hidden until the edit-or-summary choice is answered.
    func beginImport() {
        guard !hasEnteredEditor else { return }
        awaitingImportChoice = true
    }

    func revealEditor() {
        hasEnteredEditor = true
        awaitingImportChoice = false
    }

    func openCropEditor(at index: Int? = nil) {
        let page = index ?? currentPageIndex
        guard let page, session.pages.indices.contains(page) else { return }
        currentPageIndex = page
        editingPageIndex = page
        showCropEditor = true
    }

    /// Crops first. The assistant choice is shown after the crop closes, and only then the editor.
    func revealEditorThenCrop(at index: Int) async {
        editorTab = .filters
        if !hasEnteredEditor {
            awaitingImportChoice = true
            offerAssistantAfterCrop = true
        }
        guard session.pages.indices.contains(index) else {
            offerAssistantAfterCrop = false
            if !session.pages.isEmpty { revealEditor() }
            return
        }
        try? await Task.sleep(nanoseconds: 450_000_000)
        openCropEditor(at: index)
    }

    func cropEditorDismissed() async {
        guard offerAssistantAfterCrop else { return }
        offerAssistantAfterCrop = false
        await presentImportIntent()
    }

    func presentImportIntent() async {
        let count = session.pages.count
        guard count > acknowledgedPageCount else {
            if session.pages.isEmpty {
                awaitingImportChoice = false
            } else if !hasEnteredEditor {
                revealEditor()
            }
            return
        }
        if !hasEnteredEditor {
            awaitingImportChoice = true
        }
        try? await Task.sleep(nanoseconds: 450_000_000)
        guard session.pages.count >= count else {
            if !hasEnteredEditor { awaitingImportChoice = false }
            return
        }
        acknowledgedPageCount = session.pages.count
        showImportIntent = true
    }

    func addFromFile(url: URL) async {
        beginImport()
        let start = session.pages.count
        if url.pathExtension.lowercased() == "pdf",
           let pdf = CGPDFDocument(url as CFURL) {
            for i in 1...max(1, pdf.numberOfPages) {
                if let p = pdf.page(at: i) { await addPage(image: renderPDF(p), alreadyFramed: true) }
            }
        } else if let img = UIImage(contentsOfFile: url.path) {
            await addPage(image: img)
        }
        await revealEditorThenCrop(at: start)
    }

    func loadPhotos(from items: [PhotosPickerItem]) async {
        beginImport()
        let start = session.pages.count
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self),
               let img = UIImage(data: data) {
                await addPage(image: img)
            }
        }
        photoPickerItems = []
        await revealEditorThenCrop(at: start)
    }

    // MARK: - Page ops

    func deletePage(at idx: Int) {
        guard idx < session.pages.count else { return }
        session.pages.remove(at: idx)
        currentPageIndex = session.pages.isEmpty ? nil : max(0, min(idx, session.pages.count - 1))
        invalidateExtract()
        acknowledgedPageCount = session.pages.count
    }

    func rotatePage(at idx: Int) {
        guard idx < session.pages.count else { return }
        let base = session.pages[idx].baseImage ?? session.pages[idx].originalImage
        let rotated = scanner.rotate(image: base, degrees: 90)
        session.pages[idx].baseImage = rotated
        session.pages[idx].processedImage = processImage(rotated)
        invalidateExtract()
    }

    func cropPage(at idx: Int, corners: [CGPoint]) {
        guard idx < session.pages.count, corners.count == 4 else { return }
        let base = session.pages[idx].baseImage ?? session.pages[idx].originalImage
        let corrected = scanner.applyPerspectiveCorrection(to: base, corners: corners)
        guard corrected.size.width > 20, corrected.size.height > 20 else { return }
        session.pages[idx].baseImage = corrected
        session.pages[idx].processedImage = processImage(corrected)
        session.pages[idx].renderRevision += 1
        invalidateExtract()
    }

    func enhanceCurrentPage() {
        guard let idx = currentPageIndex, idx < session.pages.count else { return }
        let base = session.pages[idx].baseImage ?? session.pages[idx].originalImage
        session.pages[idx].processedImage = processImage(base, forceEnhance: true)
        session.pages[idx].wasEnhanced = true
        invalidateExtract()
    }

    func toggleBeforeAfter() {
        guard let idx = currentPageIndex, idx < session.pages.count else { return }
        var next = session
        if next.pages[idx].processedImage != nil {
            next.pages[idx].processedImage = nil
        } else if let base = next.pages[idx].baseImage {
            next.pages[idx].processedImage = processImage(base)
        }
        next.pages[idx].renderRevision += 1
        session = next
        invalidateExtract()
    }

    // MARK: - Sign & Stamp

    func applySignAndStamp(to indices: [Int], signature: PlacedOverlay?, stamp: PlacedOverlay?) {
        let service = SignStampService.shared
        for idx in indices where idx < session.pages.count {
            let base = session.pages[idx].displayImage
            session.pages[idx].processedImage = service.composite(
                base: base,
                signature: signature,
                stamp: stamp
            )
        }
        invalidateExtract()
    }

    // MARK: - Filters

    func applyRenderedPages(_ images: [UIImage], edited: Bool = false, signed: Bool = false) {
        var next = session
        for i in images.indices where i < next.pages.count {
            next.pages[i].processedImage = images[i]
            next.pages[i].baseImage = images[i]
            next.pages[i].renderRevision += 1
        }
        session = next
        invalidateExtract()
        persistToHistory(signed: signed, images: images, edited: edited)
    }

    func applyFilter(_ filter: ScanFilter) {
        session.filter = filter
        reapplyFilter()
    }

    func reapplyFilter() {
        var next = session
        for i in 0..<next.pages.count {
            let base = next.pages[i].baseImage ?? next.pages[i].originalImage
            next.pages[i].processedImage = processImage(base)
            next.pages[i].renderRevision += 1
        }
        session = next
        invalidateExtract()
    }

    private func invalidateExtract() {
        cachedExtract = nil
    }

    private func processImage(_ image: UIImage, forceEnhance: Bool = false) -> UIImage {
        let filtered = scanner.applyFilter(
            session.filter,
            to: image,
            brightness: session.brightness,
            contrast: session.contrast
        )
        // Original stays the untouched page. Other filters are applied first,
        // then a light sharpen, so the chosen look is not washed out.
        let shouldSharpen = forceEnhance || (session.autoEnhance && session.filter != .none)
        guard shouldSharpen else { return filtered }
        let strength = forceEnhance ? session.sharpness : min(session.sharpness, 0.35)
        return scanner.enhanceDocument(filtered, strength: strength)
    }

    // MARK: - OCR

    func extractPageTexts() async -> [String] {
        var pages: [String] = []
        pages.reserveCapacity(session.pages.count)
        for page in session.pages {
            let text = (try? await proc.extractText(from: page.displayImage)) ?? ""
            pages.append(text)
        }
        return pages
    }

    func extractAllText() async -> String {
        if let cachedExtract { return cachedExtract }
        let text = DocumentPageBreak.join(await extractPageTexts())
        cachedExtract = text
        return text
    }

    // MARK: - Export

    func exportToHistory() async -> (TranslatedDocument, [UIImage])? {
        let images = session.pages.map(\.displayImage)
        guard !images.isEmpty else { return nil }
        let doc = TranslatedDocument(
            id: session.id,
            fileName: "Scanned_Document",
            originalLanguage: Language.all.first(where: { $0.id == "en" })!,
            targetLanguage: Language.all.first(where: { $0.id == "en" })!,
            documentType: .scanned,
            translatedText: await extractAllText(),
            originalText: "",
            pageCount: session.pages.count
        )
        ReviewPromptService.shared.considerPrompt(after: "scan_export")
        return (doc, images)
    }

    func persistToHistory(signed: Bool, images: [UIImage]? = nil, edited: Bool = false) {
        let pages = images ?? session.pages.map(\.displayImage)
        guard !pages.isEmpty else { return }
        let english = Language.all.first { $0.id == "en" } ?? Language.all[0]
        var doc = TranslatedDocument(
            id: session.id,
            fileName: signed ? "Signed_Document" : "Scanned_Document",
            originalLanguage: english,
            targetLanguage: english,
            documentType: .scanned,
            translatedText: "",
            originalText: "",
            pageCount: pages.count
        )
        if edited { doc.wasEdited = true }
        HistoryStore.shared.add(doc, images: pages, signed: signed)
    }

    func clearSession() {
        session = ScanSession()
        currentPageIndex = nil
        cachedExtract = nil
        acknowledgedPageCount = 0
        hasEnteredEditor = false
        offerAssistantAfterCrop = false
        awaitingImportChoice = false
        showImportIntent = false
    }

    // MARK: - PDF render helper

    private func renderPDF(_ page: CGPDFPage) -> UIImage {
        let r = page.getBoxRect(.mediaBox)
        let scale: CGFloat = 2.0
        let size = CGSize(width: r.width * scale, height: r.height * scale)
        UIGraphicsBeginImageContextWithOptions(size, false, 1.0)
        let ctx = UIGraphicsGetCurrentContext()!
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: 0, y: r.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.drawPDFPage(page)
        let img = UIGraphicsGetImageFromCurrentImageContext() ?? UIImage()
        UIGraphicsEndImageContext()
        return img
    }
}
