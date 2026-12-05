import SwiftUI
import UIKit

struct HistoryView: View {
    @EnvironmentObject var appState: AppState
    @State private var searchText = ""
    @State private var library: HistoryLibrary = .normal
    @State private var selectedDates: Set<HistoryDateFilter> = []
    @State private var selectedKinds: Set<HistoryFilter> = []
    @State private var showFilters = false
    @State private var shareItems: [Any] = []
    @State private var showShareSheet = false
    @State private var isPreparingShare = false
    @State private var shareError: String?
    @State private var pendingShare: PendingProtectedShare?
    @State private var caution: PendingDocumentCaution?
    @State private var readingDocument = false

    enum HistoryLibrary: String, CaseIterable {
        case normal = "Normal Docs"
        case secured = "Secured Docs"
    }

    enum HistoryFilter: String, CaseIterable {
        case all = "All"
        case pdf = "PDF"
        case word = "Word"
        case scanned = "Scanned"
        case signed = "Signed"
        case favorites = "Favorites"

        static var choices: [HistoryFilter] { allCases.filter { $0 != .all } }
    }

    enum HistoryDateFilter: String, CaseIterable {
        case all = "All"
        case today = "Today"
        case yesterday = "Yesterday"
        case thisWeek = "This week"
        case lastWeek = "Last week"
        case thisMonth = "This month"
        case lastMonth = "Last month"

        func includes(_ date: Date, calendar: Calendar = .current, now: Date = Date()) -> Bool {
            switch self {
            case .all:
                return true
            case .today:
                return calendar.isDateInToday(date)
            case .yesterday:
                return calendar.isDateInYesterday(date)
            case .thisWeek:
                guard let interval = calendar.dateInterval(of: .weekOfYear, for: now) else { return false }
                return interval.contains(date)
            case .lastWeek:
                guard let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now),
                      let previous = calendar.date(byAdding: .day, value: -1, to: thisWeek.start),
                      let interval = calendar.dateInterval(of: .weekOfYear, for: previous) else { return false }
                return interval.contains(date)
            case .thisMonth:
                return calendar.isDate(date, equalTo: now, toGranularity: .month)
            case .lastMonth:
                guard let thisMonth = calendar.dateInterval(of: .month, for: now),
                      let previous = calendar.date(byAdding: .day, value: -1, to: thisMonth.start) else { return false }
                return calendar.isDate(date, equalTo: previous, toGranularity: .month)
            }
        }

        static var choices: [HistoryDateFilter] { allCases.filter { $0 != .all } }
    }

    private var libraryDocuments: [TranslatedDocument] {
        appState.recentDocuments.filter { document in
            library == .secured ? document.requiresFaceID == true : document.requiresFaceID != true
        }
    }

    private var typeChoices: Set<HistoryFilter> { [.pdf, .word, .scanned] }

    private var activeFilterCount: Int { selectedDates.count + selectedKinds.count }

    private var filterSummary: String {
        let names = HistoryDateFilter.choices.filter { selectedDates.contains($0) }.map(\.rawValue)
            + HistoryFilter.choices.filter { selectedKinds.contains($0) }.map(\.rawValue)
        return names.joined(separator: ", ")
    }

    private var filteredDocuments: [TranslatedDocument] {
        var docs = libraryDocuments
        if !selectedDates.isEmpty {
            docs = docs.filter { document in
                selectedDates.contains(where: { $0.includes(document.createdAt) })
            }
        }
        let types = selectedKinds.intersection(typeChoices)
        if !types.isEmpty {
            docs = docs.filter { document in
                types.contains(where: { matches($0, document) })
            }
        }
        if selectedKinds.contains(.signed) {
            docs = docs.filter { $0.wasSigned == true }
        }
        if selectedKinds.contains(.favorites) {
            docs = docs.filter { $0.isFavorite }
        }

        if !searchText.isEmpty {
            docs = docs.filter {
                $0.fileName.localizedCaseInsensitiveContains(searchText) ||
                $0.targetLanguage.name.localizedCaseInsensitiveContains(searchText) ||
                $0.originalLanguage.name.localizedCaseInsensitiveContains(searchText)
            }
        }
        return docs
    }

    private func matches(_ filter: HistoryFilter, _ document: TranslatedDocument) -> Bool {
        switch filter {
        case .all: return true
        case .pdf: return document.documentType == .pdf
        case .word: return document.documentType == .word
        case .scanned: return document.documentType == .scanned
        case .signed: return document.wasSigned == true
        case .favorites: return document.isFavorite
        }
    }

    private var groupedDocuments: [HistoryDayGroup] {
        HistoryDayGroup.groups(from: filteredDocuments)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                libraryPicker
                if libraryDocuments.isEmpty {
                    emptyState
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    documentList
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !libraryDocuments.isEmpty {
                        Button("Clear All", action: AppAnalytics.action("history_clear_all", ["library": library.rawValue]) {
                            appState.deleteDocuments(ids: libraryDocuments.map(\.id))
                        })
                        .foregroundColor(.red)
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search documents...")
            .sheet(isPresented: $showFilters) {
                filterSheet
            }
            .sheet(isPresented: $showShareSheet) {
                ActivityShareSheet(items: shareItems)
            }
            .sheet(item: $pendingShare) { share in
                ShareKeyCodeSheet(code: share.code, fileName: share.document.fileName) {
                    Task { await finishProtectedShare(share) }
                }
            }
            .overlay {
                if isPreparingShare {
                    ExportingOverlay(message: "Preparing…")
                }
            }
            .documentCaution(pending: $caution, isReading: readingDocument)
            .alert("Couldn’t Share", isPresented: .init(
                get: { shareError != nil },
                set: { if !$0 { shareError = nil } }
            )) {
                Button("OK", role: .cancel, action: AppAnalytics.action("history_share_error_ok") { shareError = nil })
            } message: {
                Text(shareError ?? "")
            }
        }
    }

    private func shareDocument(_ document: TranslatedDocument) async {
        isPreparingShare = true
        do {
            var images = appState.images(for: document)
            var source = document
            if document.requiresFaceID == true, images.isEmpty {
                let opened = try await HistoryStore.shared.unlockConfidential(document)
                images = opened.pages
                source.originalText = opened.originalText
                source.translatedText = opened.translatedText
            }
            isPreparingShare = false
            let snapshot = source
            let pages = images
            DocumentActionGuard.confirm(
                purpose: .send,
                fileName: snapshot.fileName,
                text: snapshot.briefingText,
                images: pages,
                confidential: snapshot.isConfidential,
                setReading: { readingDocument = $0 },
                setCaution: { caution = $0 }
            ) {
                if snapshot.requiresFaceID == true {
                    pendingShare = PendingProtectedShare(
                        document: snapshot,
                        images: pages,
                        code: ShareKeyCode.make()
                    )
                } else {
                    Task { await shareUnlocked(snapshot, images: pages) }
                }
            }
        } catch {
            isPreparingShare = false
            shareError = error.localizedDescription
        }
    }

    private func shareUnlocked(_ document: TranslatedDocument, images: [UIImage]) async {
        isPreparingShare = true
        defer { isPreparingShare = false }
        do {
            let url = try await ExportService.shared.makeShareFile(
                document: document,
                images: images
            )
            shareItems = [url]
            showShareSheet = true
        } catch {
            shareError = error.localizedDescription
        }
    }

    private func finishProtectedShare(_ share: PendingProtectedShare) async {
        pendingShare = nil
        isPreparingShare = true
        defer { isPreparingShare = false }
        do {
            let url = try await ExportService.shared.makeShareFile(
                document: share.document,
                images: share.images,
                password: share.code
            )
            shareItems = [url]
            showShareSheet = true
        } catch {
            shareError = error.localizedDescription
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: library == .secured ? "lock.fill" : "clock.arrow.circlepath")
                .font(.system(size: 48, weight: .light))
                .foregroundColor(.secondary)
            Text(library == .secured ? "No secured documents" : "No documents yet")
                .font(.title3.bold())
                .multilineTextAlignment(.center)
            Text(library == .secured
                 ? "Documents you lock with Face ID appear here."
                 : "Generated, translated, and signed documents will appear here.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 32)
    }

    private var libraryPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Picker("Documents", selection: $library) {
                    ForEach(HistoryLibrary.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: library) { _, value in
                    AppAnalytics.tap("history_library", ["library": value.rawValue])
                }

                Button {
                    AppAnalytics.tap("history_filters_open")
                    showFilters = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                        Text(activeFilterCount > 0 ? "Filters \(activeFilterCount)" : "Filters")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(activeFilterCount > 0 ? .white : .primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(activeFilterCount > 0 ? Color.blue : Color(.systemGray5))
                    .cornerRadius(10)
                }
                .buttonStyle(.plain)
            }

            if !filterSummary.isEmpty {
                Text(filterSummary)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal)
        .padding(.top, 10)
    }

    private var filterSheet: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(HistoryDateFilter.choices, id: \.self) { filter in
                        filterRow(filter.rawValue, isOn: selectedDates.contains(filter)) {
                            toggleDate(filter)
                        }
                    }
                } header: {
                    Text("When")
                } footer: {
                    Text("Choose any of these. A document is included when it falls on one of the selected days.")
                }

                Section {
                    ForEach(HistoryFilter.choices, id: \.self) { filter in
                        filterRow(filter.rawValue, isOn: selectedKinds.contains(filter)) {
                            toggleKind(filter)
                        }
                    }
                } header: {
                    Text("Document")
                } footer: {
                    Text("PDF, Word, and Scanned match any type you turn on. Signed and Favorites must also match.")
                }
            }
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear") {
                        AppAnalytics.tap("history_filters_clear")
                        selectedDates = []
                        selectedKinds = []
                    }
                    .disabled(activeFilterCount == 0)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showFilters = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func filterRow(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .foregroundColor(.primary)
                Spacer()
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundColor(.blue)
                }
            }
        }
    }

    private func toggleDate(_ filter: HistoryDateFilter) {
        if selectedDates.contains(filter) {
            selectedDates.remove(filter)
        } else {
            selectedDates.insert(filter)
        }
        AppAnalytics.tap("history_date_filter", [
            "filter": filter.rawValue,
            "on": selectedDates.contains(filter) ? "true" : "false"
        ])
    }

    private func toggleKind(_ filter: HistoryFilter) {
        if selectedKinds.contains(filter) {
            selectedKinds.remove(filter)
        } else {
            selectedKinds.insert(filter)
        }
        AppAnalytics.tap("history_filter", [
            "filter": filter.rawValue,
            "on": selectedKinds.contains(filter) ? "true" : "false"
        ])
    }

    private var documentList: some View {
        VStack(spacing: 0) {
            if filteredDocuments.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "magnifyingglass")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text(searchText.isEmpty && activeFilterCount > 0 ? "No documents match these filters" : "No results")
                        .font(.headline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
            } else {
                List {
                    ForEach(groupedDocuments) { group in
                        Section {
                            ForEach(group.documents) { doc in
                                HistoryRow(
                                    document: doc,
                                    onView: {
                                        AppAnalytics.tap("history_open", ["file": doc.fileName])
                                        appState.openDocument(doc)
                                    },
                                    onShare: {
                                        AppAnalytics.tap("history_share", ["file": doc.fileName])
                                        Task { await shareDocument(doc) }
                                    }
                                )
                                .listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                                .listRowBackground(Color.clear)
                            }
                            .onDelete { indexSet in
                                AppAnalytics.tap("history_delete")
                                let ids = indexSet.map { group.documents[$0].id }
                                appState.deleteDocuments(ids: ids)
                            }
                        } header: {
                            HStack(alignment: .firstTextBaseline) {
                                Text(group.title)
                                    .font(.title3.weight(.bold))
                                    .foregroundColor(.primary)
                                    .textCase(nil)
                                Spacer()
                                Text(group.subtitle)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .textCase(nil)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
    }
}

// MARK: - Date Groups

struct HistoryDayGroup: Identifiable {
    let id: Date
    let title: String
    let documents: [TranslatedDocument]

    var subtitle: String {
        let count = documents.count
        return count == 1 ? "1 document" : "\(count) documents"
    }

    static func groups(from documents: [TranslatedDocument]) -> [HistoryDayGroup] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: documents) { calendar.startOfDay(for: $0.createdAt) }
        return grouped.keys.sorted(by: >).map { day in
            HistoryDayGroup(
                id: day,
                title: title(for: day, calendar: calendar),
                documents: (grouped[day] ?? []).sorted { $0.createdAt > $1.createdAt }
            )
        }
    }

    private static func title(for day: Date, calendar: Calendar) -> String {
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        let formatter = DateFormatter()
        formatter.locale = .current
        if calendar.isDate(day, equalTo: Date(), toGranularity: .year) {
            formatter.setLocalizedDateFormatFromTemplate("EEEE, MMM d")
        } else {
            formatter.setLocalizedDateFormatFromTemplate("EEEE, MMM d, yyyy")
        }
        return formatter.string(from: day)
    }
}

// MARK: - History Row

struct HistoryRow: View {
    let document: TranslatedDocument
    let onView: () -> Void
    let onShare: () -> Void

    var body: some View {
        Button(action: onView) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color(hex: document.documentType.color).opacity(0.12))
                        .frame(width: 52, height: 64)
                    if document.requiresFaceID == true {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 22))
                            .foregroundColor(Color(hex: document.documentType.color))
                    } else if let thumb = document.thumbnail {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 52, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    } else {
                        Image(systemName: document.documentType.icon)
                            .font(.system(size: 22))
                            .foregroundColor(Color(hex: document.documentType.color))
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text(document.fileName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(document.originalLanguage.flag)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 9))
                            .foregroundColor(.secondary)
                        Text(document.targetLanguage.flag)
                        Text(document.targetLanguage.name)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(document.documentType.rawValue)
                            .font(.caption2.weight(.medium))
                            .foregroundColor(Color(hex: document.documentType.color))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color(hex: document.documentType.color).opacity(0.1))
                            .cornerRadius(6)
                        if document.wasSigned == true {
                            Text("Signed")
                                .font(.caption2.weight(.medium))
                                .foregroundColor(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.blue)
                                .cornerRadius(6)
                        }
                        if document.wasEdited == true {
                            Text("Edited")
                                .font(.caption2.weight(.medium))
                                .foregroundColor(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color(hex: "#FF375F"))
                                .cornerRadius(6)
                        }
                    }

                    Text(document.formattedDate)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                Button(action: onShare) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 16))
                        .foregroundColor(.blue)
                        .padding(8)
                        .background(Color.blue.opacity(0.1))
                        .clipShape(Circle())
                }
                .buttonStyle(.borderless)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
            }
            .padding(12)
            .background(Color(.systemBackground))
            .cornerRadius(14)
            .shadow(color: .black.opacity(0.05), radius: 5, x: 0, y: 1)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Document Viewer

struct HistoryDocumentViewer: View {
    let document: TranslatedDocument
    let images: [UIImage]
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var liveDocument: TranslatedDocument
    @State private var liveImages: [UIImage]
    @State private var pageIndex = 0
    @State private var showShareSheet = false
    @State private var shareItems: [Any] = []
    @State private var isPreparingShare = false
    @State private var shareError: String?
    @State private var showText = false
    @State private var showDocumentEditor = false
    @State private var editorMode: DocumentEditorMode = .edit
    @State private var showSignStampEditor = false
    @State private var unsignedSnapshot: [UIImage] = []
    @State private var showRemoveStampConfirm = false
    @State private var showPaywall = false
    @State private var pendingShare: PendingProtectedShare?
    @State private var caution: PendingDocumentCaution?
    @State private var readingDocument = false
    @State private var unlocking = false
    @State private var didRequestUnlock = false

    init(document: TranslatedDocument, images: [UIImage]) {
        self.document = document
        self.images = images
        _liveDocument = State(initialValue: document)
        _liveImages = State(initialValue: images)
    }

    private var isFaceIDLocked: Bool {
        liveDocument.requiresFaceID == true && liveImages.isEmpty
    }

    private var pages: [UIImage] {
        if isFaceIDLocked { return [] }
        return liveImages.isEmpty
            ? ExportService.shared.imagesForSigning(liveDocument, existing: [])
            : liveImages
    }

    private var hasText: Bool {
        !document.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !document.originalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if liveDocument.showsBrandingTag {
                    RemoveBrandingBanner(document: $liveDocument, compact: true) { updated in
                        appState.addDocument(updated, images: liveImages, signed: updated.wasSigned == true)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                }
                if isFaceIDLocked {
                    faceIDLock
                } else if showText, hasText {
                    textPreview
                } else if pages.isEmpty {
                    emptyPreview
                } else {
                    pagePreview
                }
                if !pages.isEmpty {
                    documentActions
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(liveDocument.fileName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Done", action: AppAnalytics.action("history_viewer_done") {
                        appState.documentToPreview = nil
                        dismiss()
                    })
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 12) {
                        if hasText, !pages.isEmpty {
                            Button {
                                AppAnalytics.tap(showText ? "history_show_pages" : "history_show_text")
                                showText.toggle()
                            } label: {
                                Image(systemName: showText ? "photo" : "text.alignleft")
                            }
                        }
                        Button {
                            AppAnalytics.tap("history_viewer_share")
                            Task { await shareCurrentDocument() }
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .disabled(isPreparingShare)
                    }
                }
            }
            .sheet(isPresented: $showShareSheet) {
                ActivityShareSheet(items: shareItems)
            }
            .sheet(item: $pendingShare) { share in
                ShareKeyCodeSheet(code: share.code, fileName: share.document.fileName) {
                    Task { await finishProtectedShare(share) }
                }
            }
            .sheet(isPresented: $showPaywall) {
                RemoveTagPaymentSheet(documentID: liveDocument.id) {
                    liveDocument.brandingRemoved = true
                    appState.addDocument(liveDocument, images: liveImages, signed: liveDocument.wasSigned == true)
                }
            }
            .fullScreenCover(isPresented: $showDocumentEditor) {
                DocumentEditorView(
                    pages: liveImages.isEmpty
                        ? ExportService.shared.imagesForSigning(liveDocument, existing: [])
                        : liveImages,
                    pageIndex: pageIndex,
                    fileName: liveDocument.fileName,
                    initialMode: editorMode
                ) { edited in
                    applyEditedPages(edited)
                }
            }
            .sheet(isPresented: $showSignStampEditor) {
                SignStampEditorView(
                    pages: liveImages.isEmpty
                        ? ExportService.shared.imagesForSigning(liveDocument, existing: [])
                        : liveImages,
                    pageIndex: pageIndex
                ) { signed in
                    applySignedPages(signed)
                }
            }
            .confirmationDialog(
                "Remove signature and stamp?",
                isPresented: $showRemoveStampConfirm,
                titleVisibility: .visible
            ) {
                Button("Remove Sign / Stamp", role: .destructive) {
                    AppAnalytics.tap("history_remove_sign_stamp")
                    removeSignStamp()
                }
                Button("Cancel", role: .cancel, action: AppAnalytics.action("history_remove_cancel") {})
            } message: {
                Text("This restores the document to how it looked before the last signature or stamp.")
            }
            .overlay {
                if isPreparingShare {
                    ExportingOverlay(message: "Preparing…")
                }
            }
            .documentCaution(pending: $caution, isReading: readingDocument)
            .alert("Couldn’t Share", isPresented: .init(
                get: { shareError != nil },
                set: { if !$0 { shareError = nil } }
            )) {
                Button("OK", role: .cancel, action: AppAnalytics.action("history_share_error_ok") { shareError = nil })
            } message: {
                Text(shareError ?? "")
            }
            .onAppear {
                let stored = appState.storedDocument(for: liveDocument)
                liveDocument = stored
                if stored.requiresFaceID == true {
                    if liveImages.isEmpty, !didRequestUnlock {
                        didRequestUnlock = true
                        Task { await unlockFaceID() }
                    }
                } else {
                    let storedImages = appState.images(for: stored)
                    if !storedImages.isEmpty {
                        liveImages = storedImages
                    }
                }
                if unsignedSnapshot.isEmpty {
                    unsignedSnapshot = HistoryStore.shared.unsignedImages(for: stored)
                }
            }
        }
    }

    private func applyEditedPages(_ edited: [UIImage]) {
        liveImages = edited
        liveDocument.wasEdited = true
        liveDocument.pageCount = max(liveDocument.pageCount, edited.count)
        if let thumb = edited.first {
            liveDocument.thumbnailData = thumb.jpegData(compressionQuality: 0.7)
        }
        if liveDocument.wasSigned != true {
            unsignedSnapshot = edited
        }
        appState.addDocument(
            liveDocument,
            images: edited,
            signed: liveDocument.wasSigned == true,
            unsignedImages: liveDocument.wasSigned == true ? nil : edited,
            confirmProtection: true
        )
    }

    private func applySignedPages(_ signed: [UIImage]) {
        let unsigned = unsignedSnapshot.isEmpty ? liveImages : unsignedSnapshot
        if unsignedSnapshot.isEmpty {
            unsignedSnapshot = liveImages
        }
        liveImages = signed
        liveDocument.wasSigned = true
        liveDocument.pageCount = max(liveDocument.pageCount, signed.count)
        appState.addDocument(
            liveDocument,
            images: signed,
            signed: true,
            unsignedImages: unsigned,
            confirmProtection: true
        )
    }

    private var canRemoveSignStamp: Bool {
        liveDocument.wasSigned == true
            && (!unsignedSnapshot.isEmpty || !HistoryStore.shared.unsignedImages(for: liveDocument).isEmpty)
    }

    private func removeSignStamp() {
        var restored = unsignedSnapshot
        if restored.isEmpty {
            restored = HistoryStore.shared.unsignedImages(for: liveDocument)
        }
        guard !restored.isEmpty else { return }
        liveImages = restored
        liveDocument.wasSigned = false
        appState.addDocument(
            liveDocument,
            images: restored,
            signed: false,
            replaceSignedPages: true
        )
    }

    private var documentActions: some View {
        VStack(spacing: 8) {
            DocumentEditorLaunchRow(
                onEdit: {
                    AppAnalytics.tap("history_edit_document")
                    editorMode = .edit
                    showDocumentEditor = true
                },
                onHighlight: {
                    AppAnalytics.tap("history_highlight_document")
                    editorMode = .markup
                    showDocumentEditor = true
                }
            )
            HStack(spacing: 12) {
                Button {
                    AppAnalytics.tap("history_sign_stamp")
                    confirmHistorySign()
                } label: {
                    Label("Sign / Stamp", systemImage: "signature")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.blue)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.blue.opacity(0.12))
                        .cornerRadius(12)
                }
                if canRemoveSignStamp {
                    Button {
                        AppAnalytics.tap("history_remove_open")
                        showRemoveStampConfirm = true
                    } label: {
                        Label("Remove Stamp", systemImage: "xmark.circle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.red)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.red.opacity(0.1))
                            .cornerRadius(12)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var faceIDLock: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "faceid")
                .font(.system(size: 48, weight: .light))
                .foregroundColor(.blue)
            Text("This document is locked")
                .font(.headline)
            Text("Face ID is required to open it.")
                .font(.subheadline)
                .foregroundColor(.secondary)
            Button {
                Task { await unlockFaceID() }
            } label: {
                Label(unlocking ? "Waiting for Face ID…" : "Unlock with Face ID", systemImage: "lock.open")
                    .font(.headline)
                    .foregroundColor(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(Color.blue)
                    .cornerRadius(12)
            }
            .disabled(unlocking)
            Spacer()
        }
    }

    private func unlockFaceID() async {
        unlocking = true
        defer { unlocking = false }
        do {
            let opened = try await HistoryStore.shared.unlockConfidential(liveDocument)
            liveImages = opened.pages
            liveDocument.originalText = opened.originalText
            liveDocument.translatedText = opened.translatedText
        } catch {
            shareError = error.localizedDescription
        }
    }

    private func confirmHistorySign() {
        DocumentActionGuard.confirm(
            purpose: .sign,
            fileName: liveDocument.fileName,
            text: liveDocument.briefingText,
            images: liveImages,
            confidential: liveDocument.isConfidential,
            setReading: { readingDocument = $0 },
            setCaution: { caution = $0 }
        ) {
            if unsignedSnapshot.isEmpty {
                let storedUnsigned = HistoryStore.shared.unsignedImages(for: liveDocument)
                unsignedSnapshot = storedUnsigned.isEmpty ? liveImages : storedUnsigned
            }
            showSignStampEditor = true
        }
    }

    private func shareCurrentDocument() async {
        isPreparingShare = true
        do {
            var images = liveImages
            if liveDocument.requiresFaceID == true, images.isEmpty {
                let opened = try await HistoryStore.shared.unlockConfidential(liveDocument)
                images = opened.pages
                liveImages = opened.pages
                liveDocument.originalText = opened.originalText
                liveDocument.translatedText = opened.translatedText
            }
            isPreparingShare = false
            let snapshot = liveDocument
            let pages = images
            DocumentActionGuard.confirm(
                purpose: .send,
                fileName: snapshot.fileName,
                text: snapshot.briefingText,
                images: pages,
                confidential: snapshot.isConfidential,
                setReading: { readingDocument = $0 },
                setCaution: { caution = $0 }
            ) {
                if snapshot.requiresFaceID == true {
                    pendingShare = PendingProtectedShare(
                        document: snapshot,
                        images: pages,
                        code: ShareKeyCode.make()
                    )
                } else {
                    Task { await shareUnlocked(snapshot, images: pages) }
                }
            }
        } catch {
            isPreparingShare = false
            shareError = error.localizedDescription
        }
    }

    private func shareUnlocked(_ document: TranslatedDocument, images: [UIImage]) async {
        isPreparingShare = true
        defer { isPreparingShare = false }
        do {
            let url = try await ExportService.shared.makeShareFile(
                document: document,
                images: images
            )
            shareItems = [url]
            showShareSheet = true
        } catch {
            shareError = error.localizedDescription
        }
    }

    private func finishProtectedShare(_ share: PendingProtectedShare) async {
        pendingShare = nil
        isPreparingShare = true
        defer { isPreparingShare = false }
        do {
            let url = try await ExportService.shared.makeShareFile(
                document: share.document,
                images: share.images,
                password: share.code
            )
            shareItems = [url]
            showShareSheet = true
        } catch {
            shareError = error.localizedDescription
        }
    }

    private var pagePreview: some View {
        VStack(spacing: 0) {
            DocumentPageScroller(
                pages: pages,
                page: $pageIndex,
                showsPaywallWatermark: liveDocument.showsBrandingTag,
                onPaywall: {
                    AppAnalytics.tap("watermark_paywall", ["source": "history"])
                    showPaywall = true
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack {
                Text(liveDocument.formattedDate)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Text(pages.count > 1 ? "Page \(pageIndex + 1) of \(pages.count)" : "Hold to magnify · Pinch to zoom")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }

    private var textPreview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !document.translatedText.isEmpty {
                    Text("Translated")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                    Text(DocumentPageBreak.displayText(document.translatedText))
                        .font(.body)
                        .textSelection(.enabled)
                }
                if !document.originalText.isEmpty {
                    Text("Original")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                    Text(DocumentPageBreak.displayText(document.originalText))
                        .font(.body)
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
    }

    private var emptyPreview: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc")
                .font(.system(size: 44, weight: .light))
                .foregroundColor(.secondary)
            Text("No preview available")
                .font(.headline)
            Text("Export this document to save a file.")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ZoomablePageImage: View {
    let image: UIImage
    var showsPaywallWatermark = false
    var onPaywall: (() -> Void)? = nil

    var body: some View {
        PageZoomScroll(image: image, showsPaywallWatermark: showsPaywallWatermark, onPaywall: onPaywall)
            .background(Color(.systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
    }
}

struct DocumentPageScroller: UIViewRepresentable {
    let pages: [UIImage]
    @Binding var page: Int
    var showsPaywallWatermark = false
    var onPaywall: (() -> Void)? = nil

    func makeUIView(context: Context) -> DocumentPagingView {
        let view = DocumentPagingView()
        view.onPageChange = { newPage in
            guard context.coordinator.page.wrappedValue != newPage else { return }
            context.coordinator.page.wrappedValue = newPage
        }
        view.onPaywall = onPaywall
        view.setPages(pages, showsWatermark: showsPaywallWatermark)
        return view
    }

    func updateUIView(_ view: DocumentPagingView, context: Context) {
        view.onPaywall = onPaywall
        view.setPages(pages, showsWatermark: showsPaywallWatermark)
        if !view.isTracking && !view.isDecelerating {
            view.go(to: page)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(page: $page) }

    final class Coordinator {
        var page: Binding<Int>
        init(page: Binding<Int>) { self.page = page }
    }
}

private struct PageZoomScroll: UIViewRepresentable {
    let image: UIImage
    var showsPaywallWatermark: Bool
    var onPaywall: (() -> Void)?

    func makeUIView(context: Context) -> PageZoomScrollView {
        let view = PageZoomScrollView()
        view.onPaywall = onPaywall
        view.setPage(image, showsWatermark: showsPaywallWatermark)
        return view
    }

    func updateUIView(_ view: PageZoomScrollView, context: Context) {
        view.onPaywall = onPaywall
        view.setPage(image, showsWatermark: showsPaywallWatermark)
    }
}

private final class PageZoomScrollView: UIScrollView, UIScrollViewDelegate {
    var onPaywall: (() -> Void)?
    private let imageView = UIImageView()
    private var watermarkHost: UIHostingController<AnyView>?
    private var pageImage: UIImage?
    private var showsWatermark = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 6
        bouncesZoom = true
        bounces = true
        alwaysBounceHorizontal = false
        alwaysBounceVertical = false
        showsHorizontalScrollIndicator = true
        showsVerticalScrollIndicator = true
        indicatorStyle = .black
        contentInsetAdjustmentBehavior = .never
        backgroundColor = .clear
        clipsToBounds = true
        imageView.isUserInteractionEnabled = true
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(zoomAtTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) { nil }

    func setPage(_ image: UIImage, showsWatermark: Bool) {
        let imageChanged = !samePage(image)
        let watermarkChanged = self.showsWatermark != showsWatermark
        pageImage = image
        self.showsWatermark = showsWatermark
        if imageChanged {
            imageView.image = image
            setZoomScale(1, animated: false)
            setNeedsLayout()
        }
        if imageChanged || watermarkChanged || (showsWatermark && watermarkHost == nil) {
            updateWatermark()
        }
    }

    private func samePage(_ image: UIImage) -> Bool {
        if let current = imageView.image?.cgImage, let next = image.cgImage {
            return current === next
        }
        return imageView.image?.size == image.size && imageView.image != nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard zoomScale <= 1.01 else {
            pinSmallContent()
            return
        }
        let fit = fitted(imageView.image?.size ?? .zero, in: bounds.size)
        guard fit.width > 1, fit.height > 1 else { return }
        if abs(imageView.bounds.width - fit.width) > 0.5 || abs(imageView.bounds.height - fit.height) > 0.5 {
            imageView.frame = CGRect(origin: .zero, size: fit)
            contentSize = fit
            watermarkHost?.view.frame = CGRect(origin: .zero, size: fit)
            if showsWatermark, watermarkHost == nil { updateWatermark() }
        }
        pinSmallContent()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        pinSmallContent()
    }

    func claimsHorizontalPan(velocityX: CGFloat) -> Bool {
        if zoomScale > 1.01 { return true }
        let room = contentSize.width - bounds.width
        guard room > 2 else { return false }
        if velocityX > 0 { return contentOffset.x > 1 }
        if velocityX < 0 { return contentOffset.x < room - 1 }
        return false
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer == panGestureRecognizer, zoomScale <= 1.01 {
            let velocity = panGestureRecognizer.velocity(in: self)
            if abs(velocity.x) > abs(velocity.y), !claimsHorizontalPan(velocityX: velocity.x) {
                return false
            }
            if abs(velocity.y) >= abs(velocity.x), contentSize.height <= bounds.height + 2 {
                return false
            }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    @objc private func zoomAtTap(_ gesture: UITapGestureRecognizer) {
        if zoomScale > 1.01 {
            setZoomScale(1, animated: true)
            return
        }
        let point = gesture.location(in: imageView)
        let factor: CGFloat = 2.5
        let size = CGSize(width: bounds.width / factor, height: bounds.height / factor)
        zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }

    private func pinSmallContent() {
        var frame = imageView.frame
        let spareWidth = bounds.width - frame.width
        let spareHeight = bounds.height - frame.height
        let origin = CGPoint(x: spareWidth > 0 ? spareWidth / 2 : 0, y: spareHeight > 0 ? spareHeight / 2 : 0)
        guard abs(frame.origin.x - origin.x) > 0.5 || abs(frame.origin.y - origin.y) > 0.5 else { return }
        frame.origin = origin
        imageView.frame = frame
    }

    private func updateWatermark() {
        watermarkHost?.view.removeFromSuperview()
        watermarkHost = nil
        guard showsWatermark, imageView.bounds.width > 1 else { return }
        let size = imageView.bounds.size
        let host = UIHostingController(rootView: AnyView(
            PaywallWatermarkBadge(canvasSize: size, onClose: { [weak self] in
                self?.onPaywall?()
            })
        ))
        host.view.backgroundColor = .clear
        host.view.frame = CGRect(origin: .zero, size: size)
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.addSubview(host.view)
        watermarkHost = host
    }

    private func fitted(_ imageSize: CGSize, in bounds: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0 else { return .zero }
        let width = bounds.width
        let height = imageSize.height * (width / imageSize.width)
        return CGSize(width: width, height: max(height, 1))
    }
}

final class DocumentPagingView: UIScrollView, UIScrollViewDelegate {
    var onPageChange: (Int) -> Void = { _ in }
    var onPaywall: (() -> Void)?
    private var pageViews: [PageZoomScrollView] = []
    private var pageImages: [UIImage] = []
    private var laidOutSize: CGSize = .zero
    private var showsWatermark = false
    private var requestedPage = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        isPagingEnabled = true
        bounces = true
        alwaysBounceHorizontal = true
        alwaysBounceVertical = false
        showsHorizontalScrollIndicator = true
        showsVerticalScrollIndicator = false
        indicatorStyle = .black
        contentInsetAdjustmentBehavior = .never
        backgroundColor = .white
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    func setPages(_ images: [UIImage], showsWatermark: Bool) {
        let sameImages = images.count == pageImages.count && zip(images, pageImages).allSatisfy { left, right in
            if let a = left.cgImage, let b = right.cgImage { return a === b }
            return left.size == right.size
        }
        guard !sameImages || showsWatermark != self.showsWatermark else { return }
        pageImages = images
        self.showsWatermark = showsWatermark
        pageViews.forEach { $0.removeFromSuperview() }
        pageViews = images.map { image in
            let page = PageZoomScrollView()
            page.onPaywall = { [weak self] in self?.onPaywall?() }
            page.setPage(image, showsWatermark: showsWatermark)
            addSubview(page)
            return page
        }
        laidOutSize = .zero
        setNeedsLayout()
    }

    func go(to index: Int) {
        requestedPage = index
        guard bounds.width > 1, !pageViews.isEmpty else { return }
        let clamped = min(max(index, 0), pageViews.count - 1)
        let x = bounds.width * CGFloat(clamped)
        guard abs(contentOffset.x - x) > 1 else { return }
        setContentOffset(CGPoint(x: x, y: 0), animated: false)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size.width > 1, size.height > 1, !pageViews.isEmpty else { return }
        guard size != laidOutSize else { return }
        laidOutSize = size
        contentSize = CGSize(width: size.width * CGFloat(pageViews.count), height: size.height)
        for (index, page) in pageViews.enumerated() {
            page.frame = CGRect(x: size.width * CGFloat(index), y: 0, width: size.width, height: size.height)
        }
        let clamped = min(max(requestedPage, 0), pageViews.count - 1)
        contentOffset = CGPoint(x: size.width * CGFloat(clamped), y: 0)
        flashScrollIndicators()
        pageViews.forEach { $0.flashScrollIndicators() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { reportPage() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { reportPage() }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer == panGestureRecognizer else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        let velocity = panGestureRecognizer.velocity(in: self)
        if abs(velocity.y) > abs(velocity.x) { return false }
        let index = currentIndex
        if pageViews.indices.contains(index), pageViews[index].claimsHorizontalPan(velocityX: velocity.x) {
            return false
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    private var currentIndex: Int {
        guard bounds.width > 1 else { return 0 }
        return min(max(Int(round(contentOffset.x / bounds.width)), 0), max(pageViews.count - 1, 0))
    }

    private func reportPage() {
        onPageChange(currentIndex)
    }
}
