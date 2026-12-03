import SwiftUI

struct RemindersView: View {
    @ObservedObject private var reminders = DocumentReminderService.shared
    @ObservedObject private var history = HistoryStore.shared
    @State private var showEditor = false
    @State private var form: ReminderForm?
    @State private var errorText: String?
    @State private var saving = false

    private var items: [SavedDocumentReminder] {
        reminders.saved.sorted { $0.fireAt < $1.fireAt }
    }

    var body: some View {
        NavigationStack {
            Group {
                if items.isEmpty {
                    ContentUnavailableView {
                        Label("No reminders", systemImage: "bell")
                    } description: {
                        Text("Add a reminder for a saved document. At that time the app notifies you and opens the signed or stamped copy.")
                    } actions: {
                        Button("Add reminder") { startNewReminder() }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        ForEach(items) { item in
                            Button {
                                edit(item)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.fireAt.formatted(date: .abbreviated, time: .shortened))
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundColor(.primary)
                                        Text(item.title)
                                            .font(.subheadline)
                                            .foregroundColor(.primary)
                                        Text(item.action)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "pencil")
                                        .foregroundColor(.blue)
                                }
                                .padding(.vertical, 4)
                            }
                        }
                        .onDelete { offsets in
                            offsets.map { items[$0].id }.forEach { reminders.cancel(id: $0) }
                        }
                    }
                }
            }
            .navigationTitle("Reminders")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        startNewReminder()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add reminder")
                }
            }
            .alert("Reminder", isPresented: Binding(
                get: { errorText != nil && !showEditor },
                set: { if !$0 { errorText = nil } }
            )) {
                Button("OK", role: .cancel) { errorText = nil }
            } message: {
                Text(errorText ?? "")
            }
            .sheet(isPresented: $showEditor) {
                NavigationStack {
                    if let form {
                        ReminderFormView(form: form, saving: saving, errorText: errorText, onSave: { updated in
                            Task { await save(updated) }
                        }, onBack: {
                            if form.existingID == nil {
                                self.form = nil
                            } else {
                                showEditor = false
                            }
                        })
                    } else {
                        documentPicker
                    }
                }
                .presentationDetents([.medium, .large])
            }
        }
    }

    private var documentPicker: some View {
        List {
            if let errorText, form == nil {
                Text(errorText)
                    .font(.footnote)
                    .foregroundColor(.red)
            }
            if history.documents.isEmpty {
                Text("Save a scan, translation, or conversion first. Then you can set a reminder for it here.")
                    .foregroundColor(.secondary)
            } else {
                ForEach(history.documents) { document in
                    Button(document.fileName) {
                        choose(document)
                    }
                }
            }
        }
        .navigationTitle("Choose a document")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") { showEditor = false }
            }
        }
    }

    private func startNewReminder() {
        form = nil
        errorText = nil
        showEditor = true
    }

    private func choose(_ document: TranslatedDocument) {
        let pages = history.images(for: document)
        guard !pages.isEmpty else {
            errorText = "This document has no saved pages."
            return
        }
        errorText = nil
        form = ReminderForm(
            existingID: nil,
            title: document.fileName,
            documentText: document.briefingText,
            pages: pages,
            date: Self.defaultDate(),
            action: .signStamp,
            email: "",
            note: "Time to sign, stamp, and date this document.",
            sourceDocumentID: document.id.uuidString
        )
    }

    private func edit(_ item: SavedDocumentReminder) {
        let pages = reminders.pages(for: item.id)
        guard !pages.isEmpty else {
            errorText = "The pages for this reminder are no longer on this iPhone."
            return
        }
        errorText = nil
        form = ReminderForm(
            existingID: item.id,
            title: item.title,
            documentText: item.documentText,
            pages: pages,
            date: item.fireAt > Date().addingTimeInterval(60) ? item.fireAt : Self.defaultDate(),
            action: Self.action(for: item),
            email: item.email,
            note: item.note,
            sourceDocumentID: item.sourceDocumentID
        )
        showEditor = true
    }

    private func save(_ updated: ReminderForm) async {
        if updated.action.signs, SignStampService.shared.loadSavedSignatures().isEmpty {
            AppAnalytics.log("reminder_save_failed", ["source": "reminders", "reason": "missing_signature"])
            errorText = "Save a signature in Sign & Stamp first. A signature is not invented."
            return
        }
        saving = true
        defer { saving = false }
        do {
            try await reminders.schedule(
                title: updated.title,
                note: updated.note,
                fireAt: updated.date,
                pages: updated.pages,
                documentText: updated.documentText,
                sign: updated.action.signs,
                stamp: updated.action.stamps,
                includeDate: updated.action.dates,
                route: updated.action.route,
                email: updated.email,
                sourceDocumentID: UUID(uuidString: updated.sourceDocumentID),
                replacing: updated.existingID
            )
            showEditor = false
            form = nil
            errorText = nil
        } catch {
            AppAnalytics.log("reminder_save_failed", ["source": "reminders"])
            errorText = error.localizedDescription
        }
    }

    private static func defaultDate() -> Date {
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        var parts = Calendar.current.dateComponents([.year, .month, .day], from: tomorrow)
        parts.hour = 9
        parts.minute = 0
        return Calendar.current.date(from: parts) ?? tomorrow
    }

    private static func action(for item: SavedDocumentReminder) -> ReminderFormAction {
        switch item.route {
        case "whatsapp": return .whatsApp
        case "email": return .email
        default:
            if item.sign && item.stamp && item.includeDate { return .signStamp }
            if item.sign { return .sign }
            if item.stamp { return .stamp }
            return .notify
        }
    }
}

private struct ReminderForm {
    var existingID: String?
    var title: String
    var documentText: String
    var pages: [UIImage]
    var date: Date
    var action: ReminderFormAction
    var email: String
    var note: String
    var sourceDocumentID: String = ""
}

private enum ReminderFormAction: String, CaseIterable, Identifiable {
    case notify
    case sign
    case stamp
    case signStamp
    case whatsApp
    case email

    var id: String { rawValue }

    var title: String {
        switch self {
        case .notify: return "Only remind me"
        case .sign: return "Sign it"
        case .stamp: return "Stamp it"
        case .signStamp: return "Sign, stamp, and date it"
        case .whatsApp: return "Sign, stamp, date, then WhatsApp"
        case .email: return "Sign, stamp, date, then email"
        }
    }

    var signs: Bool {
        switch self {
        case .sign, .signStamp, .whatsApp, .email: return true
        case .notify, .stamp: return false
        }
    }

    var stamps: Bool { self == .stamp || self == .signStamp || self == .whatsApp || self == .email }
    var dates: Bool { self == .signStamp || self == .whatsApp || self == .email }
    var route: String? {
        switch self {
        case .whatsApp: return "whatsapp"
        case .email: return "email"
        default: return nil
        }
    }
}

private struct ReminderFormView: View {
    @State var form: ReminderForm
    var saving: Bool
    var errorText: String?
    var onSave: (ReminderForm) -> Void
    var onBack: () -> Void

    var body: some View {
        Form {
            Text(form.title)
                .font(.headline)
            DatePicker("Alert me", selection: $form.date, in: Date()..., displayedComponents: [.date, .hourAndMinute])
            Picker("Then do this", selection: $form.action) {
                ForEach(ReminderFormAction.allCases) { action in
                    Text(action.title).tag(action)
                }
            }
            if form.action == .email {
                TextField("Email address", text: $form.email)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            TextField("Note", text: $form.note, axis: .vertical)
            if let errorText {
                Text(errorText)
                    .font(.footnote)
                    .foregroundColor(.red)
            }
        }
        .navigationTitle(form.existingID == nil ? "Add reminder" : "Edit reminder")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(form.existingID == nil ? "Back" : "Close", action: onBack)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(saving ? "Saving…" : "Save", action: { onSave(form) })
                    .disabled(saving)
            }
        }
    }
}
