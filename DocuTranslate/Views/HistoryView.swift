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
    @State private var shareFormatRequest: ShareFormatRequest?
    @State private var caution: PendingDocumentCaution?
    @State private var readingDocument = false
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var folderToRename: DocumentFolder?
    @State private var renameFolderName = ""
    @State private var folderToDelete: DocumentFolder?
    @State private var documentPendingMove: TranslatedDocument?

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

    private var looseLibraryDocuments: [TranslatedDocument] {
        libraryDocuments.filter { $0.folderID == nil }
    }

    private var visibleFolders: [DocumentFolder] {
        guard !searchText.isEmpty else { return appState.folders }
        return appState.folders.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    private var typeChoices: Set<HistoryFilter> { [.pdf, .word, .scanned] }

    private var activeFilterCount: Int { selectedDates.count + selectedKinds.count }

    private var filterSummary: String {
        let names = HistoryDateFilter.choices.filter { selectedDates.contains($0) }.map(\.rawValue)
            + HistoryFilter.choices.filter { selectedKinds.contains($0) }.map(\.rawValue)
        return names.joined(separator: ", ")
    }

    private var rootDocuments: [TranslatedDocument] {
        scopedDocuments(folderID: nil, includeFiled: !searchText.isEmpty, respectLibrary: true)
    }

    private func folderDocuments(_ folderID: UUID) -> [TranslatedDocument] {
        scopedDocuments(folderID: folderID, includeFiled: true, respectLibrary: false)
    }

    private func scopedDocuments(folderID: UUID?, includeFiled: Bool, respectLibrary: Bool) -> [TranslatedDocument] {
        var docs = appState.recentDocuments
        if respectLibrary {
            docs = docs.filter { document in
                library == .secured ? document.requiresFaceID == true : document.requiresFaceID != true
            }
        }
        if let folderID {
            docs = docs.filter { $0.folderID == folderID }
        } else if !includeFiled {
            docs = docs.filter { $0.folderID == nil }
        }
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

    private func folderCount(_ folderID: UUID) -> Int {
        appState.recentDocuments.filter { $0.folderID == folderID }.count
    }

    private func folderName(for document: TranslatedDocument) -> String? {
        guard let folderID = document.folderID else { return nil }
        return appState.folders.first { $0.id == folderID }?.name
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

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                libraryPicker
                folderBar
                if libraryDocuments.isEmpty && appState.folders.isEmpty {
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
                    if searchText.isEmpty, !looseLibraryDocuments.isEmpty {
                        Button("Clear All", action: AppAnalytics.action("history_clear_all", ["library": library.rawValue]) {
                            appState.deleteDocuments(ids: looseLibraryDocuments.map(\.id))
                        })
                        .foregroundColor(.red)
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search documents...")
            .navigationDestination(for: UUID.self) { folderID in
                folderDetail(folderID)
            }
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
                if let request = shareFormatRequest {
                    ShareFormatMenu(locksPDF: request.password != nil) { kind in
                        let chosen = request
                        shareFormatRequest = nil
                        Task { await exportShare(chosen, kind: kind) }
                    } onClose: {
                        shareFormatRequest = nil
                    }
                } else if isPreparingShare {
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
        .alert("New Folder", isPresented: $showNewFolder) {
            TextField("Folder name", text: $newFolderName)
            Button("Create") { createFolder() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Name the folder, such as My Folder. Then move the related documents into it.")
        }
        .alert("Rename Folder", isPresented: renamePresented) {
            TextField("Folder name", text: $renameFolderName)
            Button("Save") { saveRename() }
            Button("Cancel", role: .cancel) { folderToRename = nil }
        } message: {
            Text("This only changes the folder name.")
        }
        .alert("Delete Folder?", isPresented: deletePresented) {
            Button("Delete Folder", role: .destructive) { confirmDeleteFolder() }
            Button("Cancel", role: .cancel) { folderToDelete = nil }
        } message: {
            Text("Documents in this folder stay in History and return to the main list.")
        }
        .sheet(item: $documentPendingMove) { document in
            HistoryFolderMoveSheet(documentID: document.id, currentFolderID: document.folderID)
        }
    }

    private var renamePresented: Binding<Bool> {
        Binding(
            get: { folderToRename != nil },
            set: { if !$0 { folderToRename = nil } }
        )
    }

    private var deletePresented: Binding<Bool> {
        Binding(
            get: { folderToDelete != nil },
            set: { if !$0 { folderToDelete = nil } }
        )
    }

    private func createFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard appState.createFolder(name: name) != nil else { return }
        AppAnalytics.tap("history_folder_create")
        newFolderName = ""
    }

    private func saveRename() {
        guard let folder = folderToRename else { return }
        appState.renameFolder(id: folder.id, to: renameFolderName)
        AppAnalytics.tap("history_folder_rename")
        folderToRename = nil
    }

    private func confirmDeleteFolder() {
        guard let folder = folderToDelete else { return }
        appState.deleteFolder(id: folder.id)
        AppAnalytics.tap("history_folder_delete")
        folderToDelete = nil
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
        shareFormatRequest = ShareFormatRequest(document: document, images: images, password: nil)
    }

    private func finishProtectedShare(_ share: PendingProtectedShare) async {
        pendingShare = nil
        shareFormatRequest = ShareFormatRequest(
            document: share.document,
            images: share.images,
            password: share.code
        )
    }

    private func exportShare(_ request: ShareFormatRequest, kind: ShareFileKind) async {
        isPreparingShare = true
        defer { isPreparingShare = false }
        do {
            shareItems = try await ExportService.shared.makeShareFiles(
                document: request.document,
                images: request.images,
                kind: kind,
                password: kind == .pdf ? request.password : nil
            )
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

    private var folderBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Folders")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    newFolderName = ""
                    showNewFolder = true
                    AppAnalytics.tap("history_folder_new")
                } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                        .font(.subheadline.weight(.semibold))
                }
            }
            if visibleFolders.isEmpty {
                Text(appState.folders.isEmpty
                     ? "Create a folder for related documents. My Folder can hold every file you move into it."
                     : "No folders match this search.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(visibleFolders) { folder in
                            NavigationLink(value: folder.id) {
                                folderCard(folder)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button {
                                    renameFolderName = folder.name
                                    folderToRename = folder
                                } label: {
                                    Label("Rename", systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    folderToDelete = folder
                                } label: {
                                    Label("Delete Folder", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private func folderCard(_ folder: DocumentFolder) -> some View {
        let count = folderCount(folder.id)
        return VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "folder.fill")
                .font(.title3)
                .foregroundColor(.blue)
            Text(folder.name)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.primary)
                .lineLimit(1)
            Text(count == 1 ? "1 document" : "\(count) documents")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .frame(width: 132, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(14)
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
        documentList(rootDocuments, emptyTitle: rootEmptyTitle)
    }

    private var rootEmptyTitle: String {
        if !searchText.isEmpty || activeFilterCount > 0 {
            return searchText.isEmpty ? "No documents match these filters" : "No results"
        }
        if looseLibraryDocuments.isEmpty && !appState.folders.isEmpty {
            return "Documents you have not put in a folder appear here."
        }
        return "No documents yet"
    }

    private func documentList(_ documents: [TranslatedDocument], emptyTitle: String) -> some View {
        VStack(spacing: 0) {
            if documents.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: documents.isEmpty && searchText.isEmpty && activeFilterCount == 0 ? "folder" : "magnifyingglass")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text(emptyTitle)
                        .font(.headline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                    Spacer()
                }
            } else {
                List {
                    ForEach(HistoryDayGroup.groups(from: documents)) { group in
                        Section {
                            ForEach(group.documents) { doc in
                                documentRow(doc)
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

    private func documentRow(_ document: TranslatedDocument) -> some View {
        HistoryRow(
            document: document,
            folderName: folderName(for: document),
            onView: {
                AppAnalytics.tap("history_open", ["file": document.fileName])
                appState.openDocument(document)
            },
            onShare: {
                AppAnalytics.tap("history_share", ["file": document.fileName])
                Task { await shareDocument(document) }
            }
        )
        .contextMenu {
            Button {
                documentPendingMove = document
            } label: {
                Label("Move to Folder", systemImage: "folder")
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                documentPendingMove = document
            } label: {
                Label("Folder", systemImage: "folder")
            }
            .tint(.blue)
        }
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        .listRowBackground(Color.clear)
    }

    private func folderDetail(_ folderID: UUID) -> some View {
        let folder = appState.folders.first { $0.id == folderID }
        let documents = folderDocuments(folderID)
        return VStack(spacing: 0) {
            if folder == nil {
                VStack(spacing: 12) {
                    Spacer()
                    Text("This folder was deleted")
                        .font(.headline)
                    Spacer()
                }
            } else {
                documentList(documents, emptyTitle: documents.isEmpty && searchText.isEmpty && activeFilterCount == 0
                             ? "No documents in this folder yet. Move related files here from History."
                             : (searchText.isEmpty ? "No documents match these filters" : "No results"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(.systemGroupedBackground))
        .navigationTitle(folder?.name ?? "Folder")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarRole(.editor)
        .onAppear { AppAnalytics.tap("history_folder_open") }
        .background(FolderDismissOnDelete(folderID: folderID))
        .background(OuterNavigationBarHidden())
        .toolbar {
            if let folder {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            renameFolderName = folder.name
                            folderToRename = folder
                        } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            folderToDelete = folder
                        } label: {
                            Label("Delete Folder", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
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

/// History sits in the More tab's navigation bar. Opening a folder adds a second bar, so two back buttons appear. This hides the outer one while the folder is open.
private struct OuterNavigationBarHidden: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        private weak var outer: UINavigationController?

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            let bars = navigationControllers
            guard bars.count > 1 else { return }
            let outer = bars[bars.count - 1]
            self.outer = outer
            outer.setNavigationBarHidden(true, animated: false)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            outer?.setNavigationBarHidden(false, animated: false)
            outer = nil
        }

        private var navigationControllers: [UINavigationController] {
            var found: [UINavigationController] = []
            var current: UIViewController? = self
            while let controller = current {
                if let navigation = controller.navigationController, !found.contains(where: { $0 === navigation }) {
                    found.append(navigation)
                    current = navigation
                } else {
                    current = controller.parent
                }
            }
            return found
        }
    }
}

private struct FolderDismissOnDelete: View {
    let folderID: UUID
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Color.clear
            .onChange(of: appState.folders.map(\.id)) { _, ids in
                if !ids.contains(folderID) { dismiss() }
            }
    }
}

struct HistoryFolderMoveSheet: View {
    let documentID: UUID
    let currentFolderID: UUID?
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        move(to: nil)
                    } label: {
                        HStack {
                            Label("No folder", systemImage: "tray")
                                .foregroundColor(.primary)
                            Spacer()
                            if currentFolderID == nil {
                                Image(systemName: "checkmark")
                                    .foregroundColor(.blue)
                            }
                        }
                    }
                } footer: {
                    Text("A document outside a folder stays on the main History list.")
                }

                Section("Your folders") {
                    if appState.folders.isEmpty {
                        Text("You have no folders yet. Create one below.")
                            .foregroundColor(.secondary)
                    }
                    ForEach(appState.folders) { folder in
                        Button {
                            move(to: folder.id)
                        } label: {
                            HStack {
                                Label(folder.name, systemImage: "folder.fill")
                                    .foregroundColor(.primary)
                                Spacer()
                                Text(appState.recentDocuments.filter { $0.folderID == folder.id }.count == 1
                                     ? "1 document"
                                     : "\(appState.recentDocuments.filter { $0.folderID == folder.id }.count) documents")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                if currentFolderID == folder.id {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(.blue)
                                }
                            }
                        }
                    }
                }

                Section("New folder") {
                    TextField("Folder name", text: $newName)
                    Button("Create and move here") {
                        let folder = appState.createFolder(name: newName)
                        guard let folder else { return }
                        AppAnalytics.tap("history_folder_create")
                        move(to: folder.id)
                    }
                    .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("Move to Folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func move(to folderID: UUID?) {
        appState.moveDocument(id: documentID, to: folderID)
        AppAnalytics.tap(folderID == nil ? "history_folder_remove" : "history_folder_move")
        dismiss()
    }
}

// MARK: - History Row

struct HistoryRow: View {
    let document: TranslatedDocument
    var folderName: String? = nil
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
                        Spacer(minLength: 8)
                        historyBadge(
                            document.documentType.rawValue,
                            foreground: Color(hex: document.documentType.color),
                            background: Color(hex: document.documentType.color).opacity(0.1)
                        )
                        if document.wasSigned == true {
                            historyBadge("Signed", foreground: .white, background: .blue)
                        }
                        if document.wasEdited == true {
                            historyBadge("Edited", foreground: .white, background: Color(hex: "#FF375F"))
                        }
                    }

                    HStack(spacing: 6) {
                        Text(document.formattedDate)
                        if let folderName {
                            Text("·")
                            Text(folderName)
                                .lineLimit(1)
                        }
                    }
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

    private func historyBadge(_ title: String, foreground: Color, background: Color) -> some View {
        Text(title)
            .font(.caption2.weight(.medium))
            .foregroundColor(foreground)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(background)
            .cornerRadius(6)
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
    @ObservedObject private var branding = BrandingStore.shared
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
    @State private var shareFormatRequest: ShareFormatRequest?
    @State private var caution: PendingDocumentCaution?
    @State private var readingDocument = false
    @State private var unlocking = false
    @State private var didRequestUnlock = false
    @State private var showFolderMove = false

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
                if showsProcessedBadge {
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
                            AppAnalytics.tap("history_folder_move")
                            showFolderMove = true
                        } label: {
                            Image(systemName: "folder")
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
            .sheet(isPresented: $showFolderMove, onDismiss: {
                liveDocument = appState.storedDocument(for: liveDocument)
            }) {
                HistoryFolderMoveSheet(documentID: liveDocument.id, currentFolderID: liveDocument.folderID)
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
                if let request = shareFormatRequest {
                    ShareFormatMenu(locksPDF: request.password != nil) { kind in
                        let chosen = request
                        shareFormatRequest = nil
                        Task { await exportShare(chosen, kind: kind) }
                    } onClose: {
                        shareFormatRequest = nil
                    }
                } else if isPreparingShare {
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
        shareFormatRequest = ShareFormatRequest(document: document, images: images, password: nil)
    }

    private func finishProtectedShare(_ share: PendingProtectedShare) async {
        pendingShare = nil
        shareFormatRequest = ShareFormatRequest(
            document: share.document,
            images: share.images,
            password: share.code
        )
    }

    private func exportShare(_ request: ShareFormatRequest, kind: ShareFileKind) async {
        isPreparingShare = true
        defer { isPreparingShare = false }
        do {
            shareItems = try await ExportService.shared.makeShareFiles(
                document: request.document,
                images: request.images,
                kind: kind,
                password: kind == .pdf ? request.password : nil
            )
            showShareSheet = true
        } catch {
            shareError = error.localizedDescription
        }
    }

    private var showsProcessedBadge: Bool {
        _ = branding.watermarkRevision
        return liveDocument.showsBrandingTag
    }

    private var pagePreview: some View {
        VStack(spacing: 0) {
            DocumentPageScroller(
                pages: pages,
                page: $pageIndex,
                showsPaywallWatermark: false
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if showsProcessedBadge {
                    DiagonalGlassWatermark {
                        AppAnalytics.tap("watermark_paywall", ["source": "history"])
                        showPaywall = true
                    }
                }
            }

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
    var revision: Int = 0
    var showsPaywallWatermark = false
    var onPaywall: (() -> Void)? = nil

    func makeUIView(context: Context) -> DocumentPagingView {
        let view = DocumentPagingView()
        view.onPageChange = { newPage in
            guard context.coordinator.page.wrappedValue != newPage else { return }
            context.coordinator.page.wrappedValue = newPage
        }
        view.onPaywall = onPaywall
        view.setPages(pages, showsWatermark: showsPaywallWatermark, revision: revision)
        return view
    }

    func updateUIView(_ view: DocumentPagingView, context: Context) {
        view.onPaywall = onPaywall
        view.setPages(pages, showsWatermark: showsPaywallWatermark, revision: revision)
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

    private var contentRevision = 0

    func setPages(_ images: [UIImage], showsWatermark: Bool, revision: Int = 0) {
        let sameImages = images.count == pageImages.count && zip(images, pageImages).allSatisfy { left, right in
            if let a = left.cgImage, let b = right.cgImage { return a === b }
            return left.size == right.size
        }
        let revisionChanged = revision != contentRevision
        guard revisionChanged || !sameImages || showsWatermark != self.showsWatermark else { return }
        contentRevision = revision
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
