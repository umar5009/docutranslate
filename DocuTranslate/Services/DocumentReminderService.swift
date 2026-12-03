import Foundation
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
    case permission
    case export

    var errorDescription: String? {
        switch self {
        case .past:
            return "Pick a date and time that is still ahead."
        case .noPages:
            return "There is no page to attach to this reminder."
        case .permission:
            return "Notifications are off. Turn them on in Settings to get this alert."
        case .export:
            return "The document could not be prepared for the reminder."
        }
    }
}

@MainActor
final class DocumentReminderService: ObservableObject {
    static let shared = DocumentReminderService()

    @Published var delivery: ReminderDelivery?
    @Published var deliveryError: String?
    @Published private(set) var saved: [SavedDocumentReminder] = []

    private let storeKey = "documentActionReminders"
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
        replacing existingID: String? = nil
    ) async throws {
        guard fireAt.timeIntervalSinceNow > 30 else { throw ReminderScheduleError.past }
        guard !pages.isEmpty else { throw ReminderScheduleError.noPages }
        let allowed = await PushNotificationService.shared.authorizeForReminders()
        guard allowed else { throw ReminderScheduleError.permission }

        let id = UUID().uuidString
        let pageNames = try saveOriginalPages(pages, id: id)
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
            documentText: documentText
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
    }

    private func deleteFiles(_ record: StoredReminder) {
        deleteFiles(id: record.id, pageFileNames: record.pageFileNames ?? [], fileName: record.fileName)
    }

    private func deleteFiles(id: String, pageFileNames: [String], fileName: String) {
        let folder = remindersDirectoryURL()
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(fileName))
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(id).appendingPathExtension("ready.pdf"))
        for name in pageFileNames {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    func beginDelivery(id: String) async {
        guard delivery?.id != id else { return }
        guard let record = load().first(where: { $0.id == id }) else { return }
        let source = sourcePages(for: record)
        guard !source.isEmpty else {
            deliveryError = "The prepared document for this reminder is no longer on this iPhone."
            return
        }
        let prepared = marked(
            source,
            sign: record.sign,
            stamp: record.stamp,
            includeDate: record.includeDate,
            on: Date()
        )
        do {
            let exported = try await exportReadyFile(record: record, pages: prepared)
            delivery = ReminderDelivery(
                id: record.id,
                fileURL: exported,
                title: record.title,
                route: record.route,
                email: record.email
            )
        } catch {
            deliveryError = error.localizedDescription
        }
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
            return "\(action). Tap to open WhatsApp and send it."
        }
        if route == "email" {
            return "\(action). Tap to open Mail and send it."
        }
        if !note.isEmpty { return note }
        return "\(action)."
    }

    private func marked(_ pages: [UIImage], sign: Bool, stamp: Bool, includeDate: Bool, on date: Date) -> [UIImage] {
        guard sign || stamp || includeDate, let last = pages.indices.last else { return pages }
        let service = SignStampService.shared
        var signature: PlacedOverlay?
        var stampOverlay: PlacedOverlay?
        var dateOverlay: PlacedOverlay?
        if sign, let image = service.loadSavedSignatures().first?.image {
            signature = PlacedOverlay(image: image, centerX: 0.72, centerY: 0.80, relativeWidth: 0.28)
        }
        if stamp, let style = StampStyle.presets.first(where: { $0.0 == "Approved" })?.1 {
            stampOverlay = PlacedOverlay(
                image: service.makeStamp(text: "Approved", style: style),
                centerX: 0.28,
                centerY: 0.78,
                relativeWidth: 0.28
            )
        }
        if includeDate {
            dateOverlay = PlacedOverlay(
                image: service.makeDateLine(date: date),
                centerX: 0.72,
                centerY: 0.91,
                relativeWidth: 0.34
            )
        }
        return pages.enumerated().map { index, page in
            guard index == last else { return page }
            return service.composite(base: page, signature: signature, stamp: stampOverlay, date: dateOverlay)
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

    private func exportReadyFile(record: StoredReminder, pages: [UIImage]) async throws -> URL {
        let english = Language.english
        let document = TranslatedDocument(
            fileName: record.title,
            originalLanguage: english,
            targetLanguage: english,
            documentType: .pdf,
            translatedText: record.documentText ?? "",
            originalText: record.documentText ?? "",
            pageCount: max(pages.count, 1),
            wasSigned: true,
            brandingRemoved: true
        )
        let exported = try await ExportService.shared.makeShareFile(document: document, images: pages)
        let destination = try remindersDirectory()
            .appendingPathComponent(record.id)
            .appendingPathExtension("ready.pdf")
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: exported, to: destination)
        return destination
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
            email: record.email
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
