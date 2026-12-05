import MessageUI
import SwiftUI

private struct AssistantMessage: Identifiable {
    let id = UUID()
    var role: Role
    var text: String

    enum Role { case assistant, user }
}

private enum AssistantRoute: String, Identifiable {
    case whatsApp
    case email

    var id: String { rawValue }

    var title: String {
        switch self {
        case .whatsApp: return "WhatsApp"
        case .email: return "Email"
        }
    }
}

private struct SendConsent: Identifiable {
    let id = UUID()
    var route: AssistantRoute
    var sign: Bool
    var stamp: Bool
    var date: Bool
    var email: String = ""
}

private struct PreparedSend: Identifiable {
    let id = UUID()
    var pages: [UIImage]
    var route: AssistantRoute
    var email: String
    var marked: Bool
    var documentID: UUID
    var fileURL: URL?
}

private enum PendingWork {
    case mark(sign: Bool, stamp: Bool, date: Bool)
    case send(route: AssistantRoute, sign: Bool, stamp: Bool, date: Bool)
    case convert(ExportFormat)
}

struct DocumentSummarySheet: View {
    let briefing: DocumentBriefing
    var documentText: String = ""
    var pages: [UIImage] = []
    var onSign: () -> Void = {}
    var onStamp: () -> Void = {}
    var onPagesUpdated: ([UIImage]) -> Void = { _ in }
    var documentID: UUID? = nil
    var onEdit: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var messages: [AssistantMessage] = []
    @State private var draft = ""
    @State private var asking = false
    @State private var consent: SendConsent?
    @State private var preview: PreparedSend?
    @State private var shareItems: [Any] = []
    @State private var showShare = false
    @State private var mailFile: URL?
    @State private var mailRecipients: [String] = []
    @State private var preparing = false
    @State private var noticeTitle = "Can't send yet"
    @State private var notice: String?
    @State private var didRequestIntro = false
    @State private var workingPages: [UIImage] = []
    @State private var showSignEditor = false
    @State private var pending: PendingWork?
    @State private var editorDidApply = false
    @State private var pendingReminder: ReminderDraft?
    @State private var showReminderList = false
    @State private var showCredits = false
    @State private var secureBeforeSend: PreparedSend?
    @State private var ownedDocumentID = UUID()
    @ObservedObject private var credits = AICreditStore.shared

    private var brandingID: UUID { documentID ?? ownedDocumentID }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        explanation
                        if briefing.needsCaution {
                            cautionBlock
                        }
                        nextStep
                        conversation
                        editSection
                    }
                    .padding(20)
                }
                .onChange(of: messages.count) { _, _ in
                    if let last = messages.last?.id {
                        withAnimation { proxy.scrollTo(last, anchor: .bottom) }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { composer }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Document assistant")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                if workingPages.isEmpty { workingPages = pages }
                if messages.isEmpty {
                    messages = [AssistantMessage(role: .assistant, text: greeting)]
                }
                guard !didRequestIntro else { return }
                didRequestIntro = true
                guard credits.balance > 0 else { return }
                Task { await loadFirebaseIntro() }
            }
            .sheet(isPresented: $showCredits) {
                AICreditPaymentSheet(source: "assistant")
            }
            .onChange(of: credits.purchaseRequest) { _, _ in
                showCredits = true
            }
            .sheet(isPresented: $showReminderList) {
                ReminderListScreen(suggestions: briefing.reminders) { draft in
                    await commitReminder(draft)
                }
            }
            .sheet(isPresented: $showSignEditor, onDismiss: resumeAfterEditor) {
                SignStampEditorView(pages: workingPages.isEmpty ? pages : workingPages) { signed in
                    editorDidApply = true
                    workingPages = signed
                    onPagesUpdated(signed)
                }
            }
            .sheet(item: $consent) { item in
                SendConsentSheet(consent: item, hasSignature: savedSignature != nil) { choice, updated in
                    consent = nil
                    handleConsent(updated, choice: choice)
                }
            }
            .sheet(item: $secureBeforeSend) { package in
                ConfidentialSaveSheet(fileName: briefing.title) { choice in
                    secureBeforeSend = nil
                    guard choice != .cancel else {
                        AppAnalytics.log("assistant_secure_choice", ["choice": "cancel"])
                        return
                    }
                    Task { await deliver(package, protection: choice) }
                }
            }
            .fullScreenCover(item: $preview) { item in
                SendPreview(
                    item: item,
                    preparing: preparing,
                    fileName: briefing.title,
                    asksToSecure: shouldAskToSecure(item)
                ) {
                    preview = nil
                } onSend: { protection in
                    Task { await deliver(item, protection: protection) }
                }
            }
            .sheet(isPresented: $showShare) {
                ActivityShareSheet(items: shareItems)
            }
            .sheet(isPresented: Binding(
                get: { mailFile != nil },
                set: { if !$0 { mailFile = nil } }
            )) {
                if let mailFile {
                    MailComposeSheet(
                        recipients: mailRecipients,
                        subject: briefing.title,
                        body: "The document is attached. Please review it before you rely on it.",
                        attachment: mailFile
                    )
                }
            }
            .alert(noticeTitle, isPresented: Binding(
                get: { notice != nil },
                set: { if !$0 { notice = nil } }
            )) {
                Button("Add signature") {
                    notice = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                        editorDidApply = false
                        showSignEditor = true
                    }
                }
                Button("Not now", role: .cancel) {
                    notice = nil
                    pending = nil
                }
            } message: {
                Text(notice ?? "")
            }
            .overlay {
                if preparing && preview == nil {
                    ExportingOverlay(message: "Preparing the document…")
                }
            }
        }
        .presentationDetents([.large])
    }

    private var greeting: String {
        var text = "I've read this document. \(briefing.summary)"
        if !briefing.reminders.isEmpty {
            text += " I also pulled out the dates you need to act on."
        }
        text += "\n\nAsk me anything about it. When you are ready, tell me the next step: sign it, stamp it, or send it on WhatsApp or email. I will ask before anything is sent, and you can read the pages first or skip the preview."
        return text
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(briefing.sensitivity.title)
                .font(.caption.weight(.bold))
                .foregroundColor(briefing.needsCaution ? .orange : .purple)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background((briefing.needsCaution ? Color.orange : Color.purple).opacity(0.12), in: Capsule())
            Text(briefing.title)
                .font(.title3.weight(.semibold))
            Text("What this document says")
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
            Text(briefing.summary)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
            if !briefing.details.isEmpty {
                Text("Important details")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                ForEach(briefing.details) { detail in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(detail.label)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .frame(width: 128, alignment: .leading)
                        Text(detail.value)
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !briefing.reminders.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Dates to act on", systemImage: "bell")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.orange)
                    ForEach(briefing.reminders) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(item.when)
                                .font(.subheadline.weight(.semibold))
                            Text(item.message)
                                .font(.subheadline)
                                .fixedSize(horizontal: false, vertical: true)
                            Button {
                                showReminderList = true
                            } label: {
                                Label("Reminders", systemImage: "bell.badge")
                                    .font(.caption.weight(.semibold))
                            }
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }
            if briefing.details.isEmpty, !briefing.highlights.isEmpty {
                Text("More detail")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                ForEach(briefing.highlights, id: \.self) { point in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 6))
                            .padding(.top, 6)
                            .foregroundColor(.purple)
                        Text(point)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let note = briefing.pageNote {
                Text(note)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Text("Explained on this device. This is a reading aid, not legal advice.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var cautionBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Read this before you sign or send", systemImage: "exclamationmark.shield")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.orange)
            ForEach(briefing.actions, id: \.self) { step in
                Text(step).font(.subheadline)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    private var nextStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What do you want to do next?")
                .font(.headline)
            Text("I can sign it, stamp it, convert it, remind you on a date, or prepare a dated copy and hand it to WhatsApp or email. You agree before it is sent.")
                .font(.subheadline)
                .foregroundColor(.secondary)
            actionButton("signature", "Sign it", "Uses a signature you save") {
                Task { await perform(.mark(sign: true, stamp: false, date: false)) }
            }
            actionButton("seal", "Stamp it", "Adds an Approved stamp") {
                Task { await perform(.mark(sign: false, stamp: true, date: false)) }
            }
            actionButton("checkmark.seal", "Sign, stamp, date, then send", "Uses your saved signature") {
                Task { await perform(.send(route: .whatsApp, sign: true, stamp: true, date: true)) }
            }
            actionButton("doc.fill", "Convert to PDF", "Makes a PDF of these pages") {
                Task { await perform(.convert(.pdf)) }
            }
            actionButton("phone", "Send on WhatsApp", "You choose the chat") {
                Task { await perform(.send(route: .whatsApp, sign: false, stamp: false, date: false)) }
            }
            actionButton("envelope", "Send by email", "You choose who receives it") {
                Task { await perform(.send(route: .email, sign: false, stamp: false, date: false)) }
            }
            actionButton("bell", "Reminders", "The dates you set, in one list") {
                showReminderList = true
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var conversation: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Ask about this document", systemImage: "sparkles")
                .font(.headline)
            if messages.count < 2 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        suggestion("What does this document say?")
                        suggestion("Sign and stamp it")
                        suggestion("Convert this to PDF")
                        suggestion("Convert this to Word")
                    }
                }
            }
            ForEach(messages) { message in
                HStack {
                    if message.role == .user { Spacer(minLength: 36) }
                    Text(message.text)
                        .font(.subheadline)
                        .padding(12)
                        .background(message.role == .user ? Color.purple.opacity(0.16) : Color(.systemGray6))
                        .cornerRadius(14)
                    if message.role == .assistant { Spacer(minLength: 36) }
                }
                .id(message.id)
            }
            if asking {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Thinking…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var composer: some View {
        VStack(spacing: 6) {
            Button {
                showCredits = true
            } label: {
                HStack {
                    Text(credits.balanceLabel)
                    Spacer()
                    Text("Buy more")
                }
                .font(.caption.weight(.semibold))
                .foregroundColor(credits.balance == 0 ? .orange : .purple)
            }
            .buttonStyle(.plain)
            HStack(spacing: 8) {
                TextField("Ask about this document", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.send)
                    .onSubmit { Task { await ask() } }
                Button {
                    Task { await ask() }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || asking)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var editSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Need to change it yourself?")
                .font(.headline)
            Text("Edit the pages, then come back here if you want them signed, stamped, or sent.")
                .font(.subheadline)
                .foregroundColor(.secondary)
            Button(action: onEdit) {
                Label("Edit this document", systemImage: "pencil.and.outline")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.blue)
                    .foregroundColor(.white)
                    .cornerRadius(14)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func suggestion(_ text: String) -> some View {
        Button(text) {
            draft = text
            Task { await ask() }
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.purple.opacity(0.12))
        .foregroundColor(.purple)
        .clipShape(Capsule())
    }

    private func actionButton(_ icon: String, _ title: String, _ detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .frame(width: 28)
                    .foregroundColor(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundColor(.primary)
                    Text(detail).font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
            }
            .padding(12)
            .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    private func ask() async {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !asking else { return }
        draft = ""
        messages.append(AssistantMessage(role: .user, text: question))
        if question.lowercased().contains("remind") {
            showReminderList = true
            reply("Your reminders are listed together. Add another from that screen if you need one.")
            return
        }
        if let work = pendingWork(for: question) {
            await perform(work)
            return
        }
        guard credits.balance > 0 else {
            showCredits = true
            reply("You have no AI answers left. Buy more to ask about this document. Sign, stamp, convert, and reminders stay available.")
            return
        }
        asking = true
        let reply = await DocumentBriefingService.shared.answer(
            question: question,
            documentText: documentText,
            briefing: briefing,
            history: messages.map { "\($0.role == .user ? "User" : "Assistant"): \($0.text)" }
        )
        asking = false
        messages.append(AssistantMessage(role: .assistant, text: reply))
    }

    private func loadFirebaseIntro() async {
        guard credits.balance > 0 else { return }
        asking = true
        let reply = await DocumentBriefingService.shared.firebaseAnswer(
            question: "Explain this document in plain language, including the important details. Do not mention other screens or tabs.",
            documentText: documentText,
            briefing: briefing
        )
        asking = false
        guard let reply, !reply.isEmpty else { return }
        messages.append(AssistantMessage(role: .assistant, text: reply))
    }

    private func pendingWork(for question: String) -> PendingWork? {
        let lower = question.lowercased()
        if wantsConversion(lower) {
            if lower.contains("word") || lower.contains("docx") { return .convert(.docx) }
            if lower.contains("excel") || lower.contains("xlsx") || lower.contains("spreadsheet") { return .convert(.xlsx) }
            if lower.contains("png") { return .convert(.png) }
            if lower.contains("jpeg") || lower.contains("jpg") || (lower.contains("image") && !lower.contains("pdf")) { return .convert(.jpeg) }
            if lower.contains("plain text") || lower.contains(".txt") || lower.contains("text file") { return .convert(.txt) }
            return .convert(.pdf)
        }

        let wantsSend = lower.contains("send") || lower.contains("whatsapp") || lower.contains("e-mail") || lower.contains("email")
        let wantsSign = containsAction(lower, words: ["sign it", "sign this", "add a signature", "add my signature", "sign and stamp"])
            || (lower.contains("sign") && (lower.contains("how do") || lower.contains("can you") || lower.contains("can yo") || lower.contains("please") || lower.hasPrefix("sign")))
        let wantsStamp = containsAction(lower, words: ["stamp it", "stamp this", "add a stamp", "sign and stamp"])
            || (lower.contains("stamp") && (lower.contains("how do") || lower.contains("can you") || lower.contains("can yo") || lower.contains("please") || lower.hasPrefix("stamp")))
        let wantsDate = lower.contains("date it") || lower.contains("add the date") || lower.contains("add a date") || (wantsSign && wantsStamp && lower.contains("date"))

        if wantsSend {
            let route: AssistantRoute = (lower.contains("email") || lower.contains("e-mail")) ? .email : .whatsApp
            return .send(route: route, sign: wantsSign, stamp: wantsStamp, date: wantsDate)
        }
        if wantsSign || wantsStamp {
            return .mark(sign: wantsSign, stamp: wantsStamp, date: wantsDate)
        }
        return nil
    }

    private func wantsConversion(_ lower: String) -> Bool {
        let cues = ["convert", "export", "turn this", "turn it", "make this", "make it", "save as", "save this", "into pdf", "to pdf", "as a pdf", "into word", "to word", "into powerpoint", "to powerpoint"]
        if cues.contains(where: { lower.contains($0) }) { return true }
        if lower.contains("pptx") || lower.contains("docx") { return true }
        return false
    }

    private func containsAction(_ lower: String, words: [String]) -> Bool {
        words.contains { lower.contains($0) }
    }

    private func perform(_ work: PendingWork) async {
        switch work {
        case .mark(let sign, let stamp, let date):
            if sign, savedSignature == nil {
                holdForSignature(work)
                return
            }
            applyMarks(sign: sign, stamp: stamp, date: date)
            reply(doneLine(sign: sign, stamp: stamp, date: date))
        case .send(let route, let sign, let stamp, let date):
            if sign, savedSignature == nil {
                holdForSignature(work)
                return
            }
            askConsent(route: route, sign: sign, stamp: stamp, date: date)
        case .convert(let format):
            await convert(format)
        }
    }

    private func holdForSignature(_ work: PendingWork) {
        pending = work
        switch work {
        case .send:
            noticeTitle = "Can't send yet"
        default:
            noticeTitle = "Signature needed"
        }
        notice = "Save a signature in Sign & Stamp first. I will not invent one."
        reply("I need a signature you draw yourself. Tap Add signature. When you come back, I will sign it.")
    }

    private func resumeAfterEditor() {
        let applied = editorDidApply
        let hasSignature = savedSignature != nil
        editorDidApply = false
        if let draft = pendingReminder {
            pendingReminder = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                Task {
                    if draft.action.needsSignature && !hasSignature && !applied {
                        reply("The signature was not saved, so I did not set the reminder.")
                        return
                    }
                    await scheduleReminder(draft)
                }
            }
            return
        }
        guard let work = pending else { return }
        pending = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            Task { await continueWork(work, alreadyApplied: applied, hasSignature: hasSignature) }
        }
    }

    private func commitReminder(_ draft: ReminderDraft) async -> String? {
        if draft.action.needsSignature, savedSignature == nil {
            pendingReminder = draft
            showReminderList = false
            try? await Task.sleep(nanoseconds: 450_000_000)
            noticeTitle = "Signature needed"
            notice = "Save a signature in Sign & Stamp first. I will not invent one."
            reply("I need a signature you draw yourself. Tap Add signature. When you come back, I will set the reminder.")
            return nil
        }
        return await scheduleReminder(draft)
    }

    private func scheduleReminder(_ draft: ReminderDraft) async -> String? {
        let source = workingPages.isEmpty ? pages : workingPages
        preparing = true
        defer { preparing = false }
        do {
            try await DocumentReminderService.shared.schedule(
                title: briefing.title,
                note: draft.note,
                fireAt: draft.date,
                pages: source,
                documentText: documentText,
                sign: draft.action.signs,
                stamp: draft.action.stamps,
                includeDate: draft.action.dates,
                route: draft.action.route,
                email: draft.email,
                sourceDocumentID: brandingID,
                replacing: draft.existingID
            )
            let formatted = draft.date.formatted(date: .abbreviated, time: .shortened)
            reply("Reminder set for \(formatted). Tap the notification to review the signed last page, then send that copy.")
            return nil
        } catch {
            AppAnalytics.log("reminder_save_failed", ["source": "assistant"])
            return error.localizedDescription
        }
    }

    private func continueWork(_ work: PendingWork, alreadyApplied: Bool, hasSignature: Bool) async {
        switch work {
        case .mark(let sign, let stamp, let date):
            if alreadyApplied {
                reply(doneLine(sign: sign, stamp: stamp, date: date))
                return
            }
            if sign, !hasSignature {
                reply("The signature was not saved, so I left the page unchanged.")
                return
            }
            applyMarks(sign: sign, stamp: stamp, date: date)
            reply(doneLine(sign: sign, stamp: stamp, date: date))
        case .send(let route, let sign, let stamp, let date):
            if alreadyApplied {
                askConsent(route: route, sign: false, stamp: false, date: false)
                return
            }
            if sign, !hasSignature {
                reply("The signature was not saved, so I did not send it.")
                return
            }
            askConsent(route: route, sign: sign, stamp: stamp, date: date)
        case .convert(let format):
            await convert(format)
        }
    }

    private func doneLine(sign: Bool, stamp: Bool, date: Bool) -> String {
        var parts: [String] = []
        if sign { parts.append("signed") }
        if stamp { parts.append("stamped") }
        if date { parts.append("dated") }
        let action: String
        switch parts.count {
        case 0: action = "updated"
        case 1: action = parts[0]
        case 2: action = "\(parts[0]) and \(parts[1])"
        default: action = parts.dropLast().joined(separator: ", ") + ", and " + parts[parts.count - 1]
        }
        return "Done. I \(action) this document. Use Edit this document at the bottom if you want to move anything."
    }

    private func applyMarks(sign: Bool, stamp: Bool, date: Bool) {
        let consent = SendConsent(route: .whatsApp, sign: sign, stamp: stamp, date: date)
        let marked = markedPages(consent)
        workingPages = marked
        onPagesUpdated(marked)
    }

    private func convert(_ format: ExportFormat) async {
        let source = workingPages.isEmpty ? pages : workingPages
        guard !source.isEmpty || !documentText.isEmpty else {
            reply("There are no pages to convert yet.")
            return
        }
        preparing = true
        defer { preparing = false }
        let english = Language.english
        let document = TranslatedDocument(
            fileName: briefing.title,
            originalLanguage: english,
            targetLanguage: english,
            documentType: .pdf,
            translatedText: documentText,
            originalText: documentText,
            pageCount: max(source.count, 1)
        )
        do {
            let url = try await ExportService.shared.export(
                document: document,
                as: format,
                scannedImages: source.isEmpty ? nil : source
            )
            shareItems = [url]
            showShare = true
            reply("I converted this document to \(format.rawValue). Choose where to save or send the file. Edit this document at the bottom if you still want to change the pages.")
        } catch {
            reply(error.localizedDescription)
        }
    }

    private func reply(_ text: String) {
        messages.append(AssistantMessage(role: .assistant, text: text))
    }

    private var savedSignature: UIImage? {
        SignStampService.shared.loadSavedSignatures().first?.image
    }

    private func askConsent(route: AssistantRoute, sign: Bool, stamp: Bool, date: Bool) {
        let source = workingPages.isEmpty ? pages : workingPages
        guard !source.isEmpty else {
            notice = "There is no page to send yet."
            pending = nil
            return
        }
        if sign, savedSignature == nil {
            holdForSignature(.send(route: route, sign: sign, stamp: stamp, date: date))
            return
        }
        consent = SendConsent(route: route, sign: sign, stamp: stamp, date: date)
    }

    private func handleConsent(_ item: SendConsent, choice: ConsentChoice) {
        switch choice {
        case .cancel:
            break
        case .viewFirst:
            let prepared = markedPages(item)
            preview = PreparedSend(
                pages: prepared,
                route: item.route,
                email: item.email,
                marked: item.sign || item.stamp || item.date,
                documentID: brandingID
            )
        case .sendNow:
            let prepared = markedPages(item)
            let package = PreparedSend(
                pages: prepared,
                route: item.route,
                email: item.email,
                marked: item.sign || item.stamp || item.date,
                documentID: brandingID
            )
            if shouldAskToSecure(package) {
                AppAnalytics.log("assistant_secure_prompt", ["route": package.route.rawValue])
                Task {
                    try? await Task.sleep(nanoseconds: 450_000_000)
                    secureBeforeSend = package
                }
            } else {
                Task { await deliver(package, protection: nil) }
            }
        }
    }

    private func markedPages(_ item: SendConsent) -> [UIImage] {
        let source = workingPages.isEmpty ? pages : workingPages
        guard item.sign || item.stamp || item.date, let last = source.indices.last else { return source }
        let service = SignStampService.shared
        var signature: PlacedOverlay?
        var stamp: PlacedOverlay?
        var date: PlacedOverlay?
        if item.sign, let image = savedSignature {
            signature = PlacedOverlay(image: image, centerX: 0.72, centerY: 0.80, relativeWidth: 0.28)
        }
        if item.stamp, let style = StampStyle.presets.first(where: { $0.0 == "Approved" })?.1 {
            stamp = PlacedOverlay(
                image: service.makeStamp(text: "Approved", style: style),
                centerX: 0.28,
                centerY: 0.78,
                relativeWidth: 0.28
            )
        }
        if item.date {
            date = PlacedOverlay(
                image: service.makeDateLine(date: Date()),
                centerX: 0.72,
                centerY: 0.91,
                relativeWidth: 0.34
            )
        }
        return source.enumerated().map { index, page in
            guard index == last else { return page }
            return service.composite(base: page, signature: signature, stamp: stamp, date: date)
        }
    }

    private func shouldAskToSecure(_ package: PreparedSend) -> Bool {
        guard package.marked else { return false }
        let stored = HistoryStore.shared.documents.first { $0.id == package.documentID }
        return stored?.requiresFaceID != true
    }

    private func storeSignedCopy(_ package: PreparedSend, faceID: Bool) async throws {
        var document = HistoryStore.shared.documents.first { $0.id == package.documentID }
            ?? BrandingStore.documentForShare(
                id: package.documentID,
                fileName: briefing.title,
                text: documentText,
                marked: true
            )
        if document.fileName.isEmpty { document.fileName = briefing.title }
        document.wasSigned = true
        document.pageCount = max(document.pageCount, package.pages.count)
        if faceID {
            try await ConfidentialStore.authorizeAndArm(id: package.documentID)
            document.requiresFaceID = true
        } else {
            document.requiresFaceID = false
        }
        HistoryStore.shared.add(document, images: package.pages, signed: true)
    }

    private func deliver(_ package: PreparedSend, protection: SaveProtectionChoice?) async {
        preparing = true
        defer { preparing = false }
        if let protection {
            do {
                switch protection {
                case .cancel:
                    AppAnalytics.log("assistant_secure_choice", ["choice": "cancel"])
                    return
                case .faceID:
                    try await storeSignedCopy(package, faceID: true)
                    AppAnalytics.log("assistant_secure_choice", ["choice": "face_id"])
                case .standard:
                    try await storeSignedCopy(package, faceID: false)
                    AppAnalytics.log("assistant_secure_choice", ["choice": "standard"])
                }
            } catch {
                AppAnalytics.log("assistant_secure_failed")
                notice = error.localizedDescription
                return
            }
        }
        if package.marked {
            BrandingStore.recordCompletedDocument(package.documentID)
        }
        let document = BrandingStore.documentForShare(
            id: package.documentID,
            fileName: briefing.title,
            text: documentText,
            marked: package.marked
        )
        AppAnalytics.log("assistant_send", [
            "route": package.route.rawValue,
            "marked": package.marked ? "true" : "false",
            "watermark": document.showsBrandingTag ? "true" : "false"
        ])
        do {
            let url = try await ExportService.shared.makeShareFile(document: document, images: package.pages)
            preview = nil
            if package.route == .email, MFMailComposeViewController.canSendMail() {
                mailRecipients = emailAddress(package.email).map { [$0] } ?? []
                mailFile = url
                AppAnalytics.log("assistant_mail_opened", ["watermark": document.showsBrandingTag ? "true" : "false"])
            } else {
                shareItems = [url]
                showShare = true
                AppAnalytics.log("assistant_share_opened", [
                    "route": package.route.rawValue,
                    "watermark": document.showsBrandingTag ? "true" : "false"
                ])
            }
        } catch {
            AppAnalytics.log("assistant_send_failed", ["route": package.route.rawValue])
            notice = error.localizedDescription
        }
    }

    private func emailAddress(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.contains("@"), value.contains(".") else { return nil }
        return value
    }
}

private enum ConsentChoice {
    case viewFirst
    case sendNow
    case cancel
}

private struct SendConsentSheet: View {
    let consent: SendConsent
    var hasSignature: Bool
    var onChoice: (ConsentChoice, SendConsent) -> Void
    @State private var route: AssistantRoute
    @State private var email: String

    init(consent: SendConsent, hasSignature: Bool, onChoice: @escaping (ConsentChoice, SendConsent) -> Void) {
        self.consent = consent
        self.hasSignature = hasSignature
        self.onChoice = onChoice
        _route = State(initialValue: consent.route)
        _email = State(initialValue: consent.email)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Nothing is sent until you agree here, and then confirm it in \(route.title).")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    if consent.sign || consent.stamp || consent.date {
                        Text(preparationLine)
                            .font(.subheadline)
                    }
                    Picker("Send with", selection: $route) {
                        Text("WhatsApp").tag(AssistantRoute.whatsApp)
                        Text("Email").tag(AssistantRoute.email)
                    }
                    .pickerStyle(.segmented)
                    if route == .email {
                        TextField("Email address", text: $email)
                            .textFieldStyle(.roundedBorder)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    Text(route == .whatsApp
                         ? "WhatsApp opens so you can pick the chat. The file stays here until you tap send there."
                         : "Mail opens with the PDF attached. You still tap Send in Mail.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Button {
                        onChoice(.viewFirst, edited)
                    } label: {
                        Label("View the document first", systemImage: "doc.text.magnifyingglass")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Color.blue)
                            .foregroundColor(.white)
                            .cornerRadius(14)
                    }
                    Button {
                        onChoice(.sendNow, edited)
                    } label: {
                        Label("Send without viewing", systemImage: "paperplane")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Color(.systemGray6))
                            .cornerRadius(14)
                    }
                    Button("Don't send") { onChoice(.cancel, edited) }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .padding(24)
            }
            .navigationTitle("Send this document?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { onChoice(.cancel, edited) }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var edited: SendConsent {
        var copy = consent
        copy.route = route
        copy.email = email
        return copy
    }

    private var preparationLine: String {
        var parts: [String] = []
        if consent.sign { parts.append(hasSignature ? "your saved signature" : "a signature") }
        if consent.stamp { parts.append("an Approved stamp") }
        if consent.date { parts.append("today's date") }
        return "The last page will include \(parts.joined(separator: ", "))."
    }
}

private struct SendPreview: View {
    let item: PreparedSend
    var preparing: Bool
    var fileName: String
    var asksToSecure: Bool
    var onClose: () -> Void
    var onSend: (SaveProtectionChoice?) -> Void
    @State private var page = 0
    @State private var showPaywall = false
    @State private var askSecure = false
    @ObservedObject private var branding = BrandingStore.shared

    private var showsWatermark: Bool {
        _ = branding.watermarkRevision
        guard item.marked else { return false }
        return BrandingStore.documentForShare(
            id: item.documentID,
            fileName: "",
            text: "",
            marked: true
        )        .showsBrandingTag
    }

    private func beginSend() {
        if asksToSecure {
            AppAnalytics.log("assistant_secure_prompt", ["route": item.route.rawValue])
            askSecure = true
        } else {
            onSend(nil)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                DocumentPageScroller(
                    pages: item.pages,
                    page: $page,
                    showsPaywallWatermark: showsWatermark,
                    onPaywall: { showPaywall = true }
                )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
                VStack(spacing: 10) {
                    Text(item.pages.count > 1 ? "Page \(page + 1) of \(item.pages.count). Scroll to read, swipe sideways for the next page." : "Scroll to read. Pinch, then drag to move around the page.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    Text("Send it on \(item.route.title), or close this and it will not be sent.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    Button(action: beginSend) {
                        Label(preparing ? "Preparing…" : "Send on \(item.route.title)", systemImage: "paperplane")
                            .font(.headline)
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Color.blue)
                            .cornerRadius(14)
                    }
                    .disabled(preparing)
                }
                .padding()
                .background(Color(.systemBackground))
            }
            .navigationTitle("Review before sending")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Don't send", action: onClose)
                }
            }
            .onAppear {
                if item.marked {
                    BrandingStore.recordCompletedDocument(item.documentID)
                }
            }
            .sheet(isPresented: $showPaywall) {
                RemoveTagPaymentSheet(documentID: item.documentID) {}
            }
            .sheet(isPresented: $askSecure) {
                ConfidentialSaveSheet(fileName: fileName) { choice in
                    askSecure = false
                    guard choice != .cancel else {
                        AppAnalytics.log("assistant_secure_choice", ["choice": "cancel"])
                        return
                    }
                    onSend(choice)
                }
            }
        }
    }
}

private struct ReminderDraft: Identifiable {
    let id = UUID()
    var existingID: String?
    var date: Date
    var action: ReminderAction
    var email: String
    var note: String
}

private enum ReminderAction: String, CaseIterable, Identifiable {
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

    var needsSignature: Bool {
        switch self {
        case .sign, .signStamp, .whatsApp, .email: return true
        case .notify, .stamp: return false
        }
    }

    var signs: Bool { needsSignature }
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

private struct ReminderListScreen: View {
    var suggestions: [DocumentReminder]
    var onSave: (ReminderDraft) async -> String?
    @ObservedObject private var store = DocumentReminderService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var editor: ReminderDraft?

    private var upcoming: [SavedDocumentReminder] {
        store.saved.sorted { $0.fireAt < $1.fireAt }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Reminders you set") {
                    if upcoming.isEmpty {
                        Text("None yet. Add one from a date below, or with the plus button.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(upcoming) { item in
                            Button {
                                editor = draft(from: item)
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
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(.blue)
                                }
                                .padding(.vertical, 4)
                            }
                        }
                        .onDelete { offsets in
                            let ids = offsets.map { upcoming[$0].id }
                            ids.forEach { store.cancel(id: $0) }
                        }
                    }
                }
                if !suggestions.isEmpty {
                    Section("Dates in this document") {
                        ForEach(suggestions) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(item.when)
                                    .font(.subheadline.weight(.semibold))
                                Text(item.message)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Button("Add this reminder") { editor = draft(from: item) }
                                    .font(.caption.weight(.semibold))
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("Reminders")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        editor = draft(from: suggestions.first)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add a reminder")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .sheet(item: $editor) { draft in
            ReminderScheduleSheet(draft: draft) { confirmed in
                await onSave(confirmed)
            } onSaved: {
                editor = nil
            }
        }
    }

    private func draft(from item: DocumentReminder?) -> ReminderDraft {
        let parsed = item.flatMap { DocumentReminderService.parseWhen($0.when) }
        let when = (parsed != nil && parsed! > Date().addingTimeInterval(60)) ? parsed! : Self.defaultDate()
        return ReminderDraft(
            date: when,
            action: Self.suggestedAction(item?.message ?? ""),
            email: "",
            note: item?.message ?? "Time to act on this document."
        )
    }

    private func draft(from item: SavedDocumentReminder) -> ReminderDraft {
        let when = item.fireAt > Date().addingTimeInterval(60) ? item.fireAt : Self.defaultDate()
        return ReminderDraft(
            existingID: item.id,
            date: when,
            action: Self.action(for: item),
            email: item.email,
            note: item.note
        )
    }

    private static func defaultDate() -> Date {
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        var parts = Calendar.current.dateComponents([.year, .month, .day], from: tomorrow)
        parts.hour = 9
        parts.minute = 0
        return Calendar.current.date(from: parts) ?? tomorrow
    }

    private static func suggestedAction(_ message: String) -> ReminderAction {
        let lower = message.lowercased()
        if lower.contains("pay") || lower.contains("send") { return .email }
        if lower.contains("check in") || lower.contains("check-in") || lower.contains("travel") { return .whatsApp }
        return .notify
    }

    private static func action(for item: SavedDocumentReminder) -> ReminderAction {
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

private struct ReminderScheduleSheet: View {
    @State var draft: ReminderDraft
    var onConfirm: (ReminderDraft) async -> String?
    var onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var errorText: String?
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Alert me", selection: $draft.date, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                Picker("Then do this", selection: $draft.action) {
                    ForEach(ReminderAction.allCases) { action in
                        Text(action.title).tag(action)
                    }
                }
                if draft.action == .email {
                    TextField("Email address", text: $draft.email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                TextField("Note", text: $draft.note, axis: .vertical)
                if let errorText {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundColor(.red)
                }
                Text("You get a notification at this time. The app then opens WhatsApp or Mail with the prepared file. You still confirm the send there.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            .navigationTitle(draft.existingID == nil ? "Add reminder" : "Edit reminder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(draft.existingID == nil ? "Add" : "Save") {
                        saving = true
                        Task {
                            let failure = await onConfirm(draft)
                            saving = false
                            if let failure {
                                errorText = failure
                            } else {
                                onSaved()
                            }
                        }
                    }
                    .font(.headline)
                    .disabled(saving)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct ReminderPreparedView: View {
    let item: ReminderPreparedFile
    @Environment(\.dismiss) private var dismiss
    @State private var page: Int
    @State private var outgoing: OutgoingReminderFile?
    @State private var errorText: String?
    @State private var preparing = false
    @State private var showPaywall = false
    @State private var askSecure = false
    @ObservedObject private var branding = BrandingStore.shared

    private var showsWatermark: Bool {
        _ = branding.watermarkRevision
        guard item.includeMarks else { return false }
        return BrandingStore.documentForShare(
            id: item.documentID,
            fileName: item.title,
            text: "",
            marked: true
        ).showsBrandingTag
    }

    init(item: ReminderPreparedFile) {
        self.item = item
        _page = State(initialValue: max(item.pages.count - 1, 0))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                DocumentPageScroller(
                    pages: item.pages,
                    page: $page,
                    showsPaywallWatermark: showsWatermark,
                    onPaywall: { showPaywall = true }
                )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
                VStack(spacing: 10) {
                    Text(page == item.pages.count - 1 ? "Last page" : "Page \(page + 1) of \(item.pages.count)")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                    Text(item.summary)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                    if let errorText {
                        Text(errorText)
                            .font(.footnote)
                            .foregroundColor(.red)
                            .multilineTextAlignment(.center)
                    }
                    Button(action: beginSend) {
                        Label(preparing ? "Preparing…" : sendTitle, systemImage: "paperplane")
                            .font(.headline)
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Color.blue)
                            .cornerRadius(14)
                    }
                    .disabled(preparing)
                }
                .padding()
                .background(Color(.systemBackground))
            }
            .navigationTitle(item.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Not now") { dismiss() }
                }
            }
            .onAppear {
                if item.includeMarks {
                    BrandingStore.recordCompletedDocument(item.documentID)
                }
            }
            .onDisappear {
                DocumentReminderService.shared.didClosePreview(id: item.id)
            }
            .sheet(isPresented: $showPaywall) {
                RemoveTagPaymentSheet(documentID: item.documentID) {}
            }
            .sheet(isPresented: $askSecure) {
                ConfidentialSaveSheet(fileName: item.title) { choice in
                    askSecure = false
                    guard choice != .cancel else {
                        AppAnalytics.log("reminder_secure_choice", ["choice": "cancel"])
                        return
                    }
                    Task { await send(protection: choice) }
                }
            }
        }
        .sheet(item: $outgoing) { file in
            if file.mail {
                MailComposeSheet(
                    recipients: item.email.contains("@") ? [item.email] : [],
                    subject: item.title,
                    body: "The signed document is attached.",
                    attachment: file.url
                )
            } else {
                ActivityShareSheet(items: [file.url])
                    .ignoresSafeArea()
            }
        }
    }

    private var sendTitle: String {
        if item.route == "whatsapp" { return "Send this copy on WhatsApp" }
        if item.route == "email" { return "Email this copy" }
        return "Share this copy"
    }

    private func beginSend() {
        if shouldAskToSecure {
            AppAnalytics.log("reminder_secure_prompt", ["route": item.route ?? "share"])
            askSecure = true
        } else {
            Task { await send(protection: nil) }
        }
    }

    private var shouldAskToSecure: Bool {
        guard item.includeMarks else { return false }
        let stored = HistoryStore.shared.documents.first { $0.id == item.documentID }
        return stored?.requiresFaceID != true
    }

    private func send(protection: SaveProtectionChoice?) async {
        if let protection {
            do {
                var document = HistoryStore.shared.documents.first { $0.id == item.documentID }
                    ?? BrandingStore.documentForShare(
                        id: item.documentID,
                        fileName: item.title,
                        text: "",
                        marked: true
                    )
                if document.fileName.isEmpty { document.fileName = item.title }
                document.wasSigned = true
                document.pageCount = max(document.pageCount, item.pages.count)
                switch protection {
                case .cancel:
                    return
                case .faceID:
                    try await ConfidentialStore.authorizeAndArm(id: item.documentID)
                    document.requiresFaceID = true
                    AppAnalytics.log("reminder_secure_choice", ["choice": "face_id"])
                case .standard:
                    document.requiresFaceID = false
                    AppAnalytics.log("reminder_secure_choice", ["choice": "standard"])
                }
                HistoryStore.shared.add(document, images: item.pages, signed: true)
            } catch {
                AppAnalytics.log("reminder_secure_failed")
                errorText = error.localizedDescription
                return
            }
        }
        preparing = true
        defer { preparing = false }
        do {
            if item.includeMarks {
                BrandingStore.recordCompletedDocument(item.documentID)
            }
            let document = BrandingStore.documentForShare(
                id: item.documentID,
                fileName: item.title,
                text: "",
                marked: item.includeMarks
            )
            let pages = DocumentBranding.apply(item.pages, to: document)
            let url = try DocumentReminderService.shared.renderedShareFile(pages: pages, title: item.title)
            AppAnalytics.log("reminder_sent", [
                "route": item.route ?? "share",
                "watermark": document.showsBrandingTag ? "true" : "false"
            ])
            let mail = item.route == "email" && MFMailComposeViewController.canSendMail()
            outgoing = OutgoingReminderFile(url: url, mail: mail)
        } catch {
            AppAnalytics.log("reminder_send_failed", ["route": item.route ?? "share"])
            errorText = error.localizedDescription
        }
    }
}

private struct OutgoingReminderFile: Identifiable {
    let id = UUID()
    let url: URL
    let mail: Bool
}

struct ReminderDeliverySheet: View {
    let item: ReminderDelivery
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if item.route == "email", MFMailComposeViewController.canSendMail() {
            MailComposeSheet(
                recipients: item.email.contains("@") ? [item.email] : [],
                subject: item.title,
                body: "The prepared document is attached.",
                attachment: item.fileURL
            )
        } else {
            ActivityShareSheet(items: [item.fileURL])
                .ignoresSafeArea()
        }
    }
}

struct MailComposeSheet: UIViewControllerRepresentable {
    var recipients: [String]
    var subject: String
    var body: String
    var attachment: URL
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let mail = MFMailComposeViewController()
        mail.mailComposeDelegate = context.coordinator
        mail.setToRecipients(recipients)
        mail.setSubject(subject)
        mail.setMessageBody(body, isHTML: false)
        if let data = try? Data(contentsOf: attachment) {
            mail.addAttachmentData(data, mimeType: "application/pdf", fileName: attachment.lastPathComponent)
        }
        return mail
    }

    func updateUIViewController(_ uiViewController: MFMailComposeViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(dismiss: dismiss) }

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let dismiss: DismissAction
        init(dismiss: DismissAction) { self.dismiss = dismiss }
        func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
            dismiss()
        }
    }
}
