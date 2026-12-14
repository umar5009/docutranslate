import Foundation
import PDFKit
import SwiftUI
import UIKit
import UserNotifications

struct SavedDocumentReminder: Identifiable, Hashable {
    var id: String
    var fireAt: Date
    var title: String
    var note: String
    var action: String
    var sign: Bool
    var stamp: Bool
    var includeDate: Bool
    var route: String?
    var email: String
    var documentText: String
    var sourceDocumentID: String
}

struct ReminderDelivery: Identifiable {
    let id: String
    var fileURL: URL
    var title: String
    var route: String?
    var email: String
}

enum ReminderScheduleError: LocalizedError {
    case past
    case noPages
    case noSignature
    case permission
    case export

    var errorDescription: String? {
        switch self {
        case .past:
            return "Pick a date and time that is still ahead."
        case .noPages:
            return "There is no page to attach to this reminder."
        case .noSignature:
            return "Save a signature in Sign & Stamp first. A signature is not invented."
        case .permission:
            return "Notifications are off. Turn them on in Settings to get this alert."
        case .export:
            return "The document could not be prepared for the reminder."
        }
    }
}

struct ReminderPreparedFile: Identifiable {
    let id: String
    var pages: [UIImage]
    var title: String
    var route: String?
    var email: String
    var summary: String
    var documentID: UUID
    var includeMarks: Bool
}

@MainActor
final class DocumentReminderService: ObservableObject {
    static let shared = DocumentReminderService()

    @Published var delivery: ReminderDelivery?
    @Published var prepared: ReminderPreparedFile?
    @Published var deliveryError: String?
    @Published private(set) var saved: [SavedDocumentReminder] = []

    private let storeKey = "documentActionReminders"
    private var showingPreviewID: String?
    private init() {
        saved = load().map(Self.display)
    }

    func schedule(
        title: String,
        note: String,
        fireAt: Date,
        pages: [UIImage],
        documentText: String,
        sign: Bool,
        stamp: Bool,
        includeDate: Bool,
        route: String?,
        email: String,
        sourceDocumentID: UUID? = nil,
        replacing existingID: String? = nil
    ) async throws {
        guard fireAt.timeIntervalSinceNow > 30 else { throw ReminderScheduleError.past }
        guard !pages.isEmpty else { throw ReminderScheduleError.noPages }
        let allowed = await PushNotificationService.shared.authorizeForReminders()
        guard allowed else { throw ReminderScheduleError.permission }

        let id = UUID().uuidString
        let pageNames = try saveOriginalPages(pages, id: id)
        let signatureName: String?
        do {
            signatureName = try saveSignatureSnapshot(id: id, required: sign)
        } catch {
            deleteFiles(id: id, pageFileNames: pageNames, fileName: "\(id).pdf")
            throw error
        }
        let destination = try remindersDirectory().appendingPathComponent(id).appendingPathExtension("pdf")

        let record = StoredReminder(
            id: id,
            fireAt: fireAt,
            title: title,
            note: note,
            sign: sign,
            stamp: stamp,
            includeDate: includeDate,
            route: route,
            email: email,
            fileName: destination.lastPathComponent,
            pageFileNames: pageNames,
            documentText: documentText,
            signatureFileName: signatureName,
            sourceDocumentID: sourceDocumentID?.uuidString
        )
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = notificationBody(sign: sign, stamp: stamp, includeDate: includeDate, route: route, note: note)
        content.sound = .default
        content.userInfo = ["reminderID": id]
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fireAt)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            deleteFiles(id: id, pageFileNames: pageNames, fileName: destination.lastPathComponent)
            throw error
        }

        var all = load()
        let previous = existingID.flatMap { oldID in all.first { $0.id == oldID } }
        all.append(record)
        if let existingID {
            all.removeAll { $0.id == existingID }
        }
        save(all)
        saved = all.map(Self.display)
        AppAnalytics.log("reminder_scheduled", [
            "action": Self.actionLabel(record),
            "route": route ?? "notify",
            "sign": sign ? "true" : "false",
            "stamp": stamp ? "true" : "false",
            "date": includeDate ? "true" : "false",
            "replaced": existingID == nil ? "false" : "true"
        ])
        if let previous {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [previous.id])
            deleteFiles(previous)
        }
    }

    func cancel(id: String) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
        var all = load()
        if let record = all.first(where: { $0.id == id }) {
            deleteFiles(record)
        }
        all.removeAll { $0.id == id }
        save(all)
        saved = all.map(Self.display)
        AppAnalytics.log("reminder_cancelled")
    }

    private func deleteFiles(_ record: StoredReminder) {
        deleteFiles(id: record.id, pageFileNames: record.pageFileNames ?? [], fileName: record.fileName)
    }

    private func deleteFiles(id: String, pageFileNames: [String], fileName: String) {
        let folder = remindersDirectoryURL()
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(fileName))
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(id).appendingPathExtension("ready.pdf"))
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(id)-signature.png"))
        for name in pageFileNames {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    func beginDelivery(id: String) async {
        guard showingPreviewID != id, prepared?.id != id else { return }
        guard let record = load().first(where: { $0.id == id }) else { return }
        let source = sourcePages(for: record)
        guard !source.isEmpty else {
            deliveryError = "The prepared document for this reminder is no longer on this iPhone."
            AppAnalytics.log("reminder_delivery_failed", ["reason": "missing_pages", "route": record.route ?? "notify"])
            NotificationCenter.default.post(name: .openRemindersTab, object: nil)
            return
        }
        let base = source.map(flattened)
        guard let marked = markedPages(base, record: record) else {
            deliveryError = "This reminder needs a saved signature. Edit it in Reminders and save a signature first. The original file was not sent."
            AppAnalytics.log("reminder_delivery_failed", ["reason": "missing_signature", "route": record.route ?? "notify"])
            NotificationCenter.default.post(name: .openRemindersTab, object: nil)
            return
        }
        if record.sign || record.stamp || record.includeDate, !pageChanged(base.last, marked.last) {
            deliveryError = "The signature, stamp, or date could not be placed on the last page. The original file was not sent."
            AppAnalytics.log("reminder_delivery_failed", ["reason": "marks_missing", "route": record.route ?? "notify"])
            NotificationCenter.default.post(name: .openRemindersTab, object: nil)
            return
        }
        NotificationCenter.default.post(name: .openRemindersTab, object: nil)
        let item = ReminderPreparedFile(
            id: record.id,
            pages: marked,
            title: record.title,
            route: record.route,
            email: record.email,
            summary: summaryLine(record),
            documentID: UUID(uuidString: record.sourceDocumentID ?? "") ?? UUID(uuidString: record.id) ?? UUID(),
            includeMarks: record.sign || record.stamp || record.includeDate
        )
        showingPreviewID = id
        AppAnalytics.log("reminder_ready", [
            "route": record.route ?? "notify",
            "sign": record.sign ? "true" : "false",
            "stamp": record.stamp ? "true" : "false",
            "date": record.includeDate ? "true" : "false"
        ])
        try? await Task.sleep(nanoseconds: 350_000_000)
        if let presenter = topViewController() {
            let host = UIHostingController(rootView: ReminderPreparedView(item: item))
            host.modalPresentationStyle = .fullScreen
            presenter.present(host, animated: true)
        } else {
            prepared = item
        }
    }

    func didClosePreview(id: String) {
        if showingPreviewID == id { showingPreviewID = nil }
        if prepared?.id == id { prepared = nil }
    }

    private func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let root = scene?.windows.first(where: \.isKeyWindow)?.rootViewController ?? scene?.windows.first?.rootViewController
        var top = root
        while let next = top?.presentedViewController { top = next }
        return top
    }

    func renderedShareFile(pages: [UIImage], title: String) throws -> URL {
        let doc = PDFDocument()
        for image in pages {
            let fitted = a4Page(image)
            guard let page = PDFPage(image: fitted) else { throw ReminderScheduleError.export }
            doc.insert(page, at: doc.pageCount)
        }
        let safe = title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (safe.isEmpty ? "Document" : safe)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Signed \(name)")
            .appendingPathExtension("pdf")
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        guard doc.write(to: url), FileManager.default.fileExists(atPath: url.path) else {
            throw ReminderScheduleError.export
        }
        return url
    }

    func pages(for id: String) -> [UIImage] {
        guard let record = load().first(where: { $0.id == id }) else { return [] }
        return sourcePages(for: record)
    }

    static func parseWhen(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let timed = [
            "d MMMM yyyy, 'from' HH:mm",
            "d MMMM yyyy, 'until' HH:mm",
            "MMMM d, yyyy h:mm a",
            "MMMM d, yyyy HH:mm"
        ]
        for format in timed {
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) { return date }
        }
        let days = ["d MMMM yyyy", "MMMM d, yyyy"]
        for format in days {
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) {
                var parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
                parts.hour = 9
                parts.minute = 0
                return Calendar.current.date(from: parts)
            }
        }
        return nil
    }

    private func notificationBody(sign: Bool, stamp: Bool, includeDate: Bool, route: String?, note: String) -> String {
        var action = "Open this document"
        if sign || stamp || includeDate {
            var parts: [String] = []
            if sign { parts.append("signed") }
            if stamp { parts.append("stamped") }
            if includeDate { parts.append("dated") }
            action = "The \(parts.joined(separator: ", ")) copy is ready"
        }
        if route == "whatsapp" {
            return "\(action). Tap to review the last page, then send that copy on WhatsApp."
        }
        if route == "email" {
            return "\(action). Tap to review the last page, then email that copy."
        }
        if !note.isEmpty { return note }
        return "\(action)."
    }

    private func markedPages(_ pages: [UIImage], record: StoredReminder) -> [UIImage]? {
        guard record.sign || record.stamp || record.includeDate, let last = pages.indices.last else { return pages }
        let service = SignStampService.shared
        var signature: PlacedOverlay?
        var stampOverlay: PlacedOverlay?
        var dateOverlay: PlacedOverlay?
        if record.sign {
            guard let image = signatureImage(for: record) else { return nil }
            signature = PlacedOverlay(image: image, centerX: 0.72, centerY: 0.78, relativeWidth: 0.36)
        }
        if record.stamp, let style = StampStyle.presets.first(where: { $0.0 == "Approved" })?.1 {
            stampOverlay = PlacedOverlay(
                image: service.makeStamp(text: "Approved", style: style),
                centerX: 0.28,
                centerY: 0.76,
                relativeWidth: 0.36
            )
        }
        if record.includeDate {
            dateOverlay = PlacedOverlay(
                image: service.makeDateLine(date: Date()),
                centerX: 0.62,
                centerY: 0.90,
                relativeWidth: 0.46
            )
        }
        let base = withMarkPanel(pages[last])
        let composited = service.composite(base: base, signature: signature, stamp: stampOverlay, date: dateOverlay)
        var result = pages
        result[last] = composited
        return result
    }

    private func summaryLine(_ record: StoredReminder) -> String {
        var parts: [String] = []
        if record.sign { parts.append("your signature") }
        if record.stamp { parts.append("an Approved stamp") }
        if record.includeDate { parts.append("today's date") }
        if parts.isEmpty { return "This is the document saved with this reminder." }
        return "The last page includes \(parts.joined(separator: ", ")). Send this copy."
    }

    private func signatureImage(for record: StoredReminder) -> UIImage? {
        if let name = record.signatureFileName {
            let url = remindersDirectoryURL().appendingPathComponent(name)
            if let image = UIImage(contentsOfFile: url.path) { return image }
        }
        return SignStampService.shared.loadSavedSignatures().first?.image
    }

    private func saveSignatureSnapshot(id: String, required: Bool) throws -> String? {
        guard required else { return nil }
        guard let image = SignStampService.shared.loadSavedSignatures().first?.image,
              let data = image.pngData() else {
            throw ReminderScheduleError.noSignature
        }
        let name = "\(id)-signature.png"
        try data.write(to: try remindersDirectory().appendingPathComponent(name), options: .atomic)
        return name
    }

    private func withMarkPanel(_ image: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(image.scale, 1)
        format.opaque = true
        let size = image.size
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor.white.setFill()
            UIBezierPath(rect: CGRect(origin: .zero, size: size)).fill()
            image.draw(in: CGRect(origin: .zero, size: size))
            let panel = CGRect(
                x: size.width * 0.06,
                y: size.height * 0.68,
                width: size.width * 0.88,
                height: size.height * 0.28
            )
            UIColor(red: 1, green: 0.97, blue: 0.88, alpha: 0.94).setFill()
            UIBezierPath(roundedRect: panel, cornerRadius: size.width * 0.02).fill()
        }
    }

    private func a4Page(_ image: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let size = CGSize(width: 595, height: 842)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor.white.setFill()
            UIBezierPath(rect: CGRect(origin: .zero, size: size)).fill()
            let margin: CGFloat = 20
            let maxW = size.width - margin * 2
            let maxH = size.height - margin * 2
            let scale = min(maxW / max(image.size.width, 1), maxH / max(image.size.height, 1))
            let width = image.size.width * scale
            let height = image.size.height * scale
            let origin = CGPoint(x: (size.width - width) / 2, y: (size.height - height) / 2)
            image.draw(in: CGRect(origin: origin, size: CGSize(width: width, height: height)))
        }
    }

    private struct StoredReminder: Codable {
        var id: String
        var fireAt: Date
        var title: String
        var note: String
        var sign: Bool
        var stamp: Bool
        var includeDate: Bool
        var route: String?
        var email: String
        var fileName: String
        var pageFileNames: [String]?
        var documentText: String?
        var signatureFileName: String?
        var sourceDocumentID: String?
    }

    private func saveOriginalPages(_ pages: [UIImage], id: String) throws -> [String] {
        let folder = try remindersDirectory()
        var names: [String] = []
        for (index, page) in pages.enumerated() {
            guard let data = page.jpegData(compressionQuality: 0.92) else { throw ReminderScheduleError.export }
            let name = "\(id)-page-\(index).jpg"
            try data.write(to: folder.appendingPathComponent(name), options: .atomic)
            names.append(name)
        }
        return names
    }

    private func sourcePages(for record: StoredReminder) -> [UIImage] {
        let folder = remindersDirectoryURL()
        if let names = record.pageFileNames, !names.isEmpty {
            let images = names.compactMap { UIImage(contentsOfFile: folder.appendingPathComponent($0).path) }
            if images.count == names.count { return images }
        }
        let pdf = folder.appendingPathComponent(record.fileName)
        return DocumentProcessor.shared.renderPages(from: pdf)
    }

    private func flattened(_ image: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(image.scale, 1)
        format.opaque = true
        let size = image.size
        guard size.width > 1, size.height > 1 else { return image }
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor.white.setFill()
            UIBezierPath(rect: CGRect(origin: .zero, size: size)).fill()
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    private func pageChanged(_ before: UIImage?, _ after: UIImage?) -> Bool {
        guard let before, let after else { return false }
        if before === after { return false }
        let left = before.jpegData(compressionQuality: 0.4)
        let right = after.jpegData(compressionQuality: 0.4)
        return left != right
    }

    private static func display(_ record: StoredReminder) -> SavedDocumentReminder {
        SavedDocumentReminder(
            id: record.id,
            fireAt: record.fireAt,
            title: record.title,
            note: record.note,
            action: actionLabel(record),
            sign: record.sign,
            stamp: record.stamp,
            includeDate: record.includeDate,
            route: record.route,
            email: record.email,
            documentText: record.documentText ?? "",
            sourceDocumentID: record.sourceDocumentID ?? ""
        )
    }

    private static func actionLabel(_ record: StoredReminder) -> String {
        if record.route == "whatsapp" { return "Sign, stamp, date, then WhatsApp" }
        if record.route == "email" { return "Sign, stamp, date, then email" }
        if record.sign && record.stamp && record.includeDate { return "Sign, stamp, and date it" }
        if record.sign { return "Sign it" }
        if record.stamp { return "Stamp it" }
        return "Only remind me"
    }

    private func load() -> [StoredReminder] {
        guard let data = UserDefaults.standard.data(forKey: storeKey),
              let items = try? JSONDecoder().decode([StoredReminder].self, from: data) else { return [] }
        return items
    }

    private func save(_ items: [StoredReminder]) {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: storeKey)
        }
    }

    private func remindersDirectoryURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("ActionReminders", isDirectory: true)
    }

    private func remindersDirectory() throws -> URL {
        let dir = remindersDirectoryURL()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
