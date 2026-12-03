import Foundation
import UIKit
import UserNotifications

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

    private let storeKey = "documentActionReminders"
    private init() {}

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
        email: String
    ) async throws {
        guard fireAt.timeIntervalSinceNow > 30 else { throw ReminderScheduleError.past }
        guard !pages.isEmpty else { throw ReminderScheduleError.noPages }
        let allowed = await PushNotificationService.shared.authorizeForReminders()
        guard allowed else { throw ReminderScheduleError.permission }

        let prepared = marked(pages, sign: sign, stamp: stamp, includeDate: includeDate, on: fireAt)
        let english = Language.english
        let document = TranslatedDocument(
            fileName: title,
            originalLanguage: english,
            targetLanguage: english,
            documentType: .pdf,
            translatedText: documentText,
            originalText: documentText,
            pageCount: max(prepared.count, 1)
        )
        let exported: URL
        do {
            exported = try await ExportService.shared.makeShareFile(document: document, images: prepared)
        } catch {
            throw ReminderScheduleError.export
        }

        let id = UUID().uuidString
        let folder = try remindersDirectory()
        let destination = folder.appendingPathComponent(id).appendingPathExtension("pdf")
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: exported, to: destination)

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
            fileName: destination.lastPathComponent
        )
        var all = load()
        all.append(record)
        save(all)

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = notificationBody(sign: sign, stamp: stamp, includeDate: includeDate, route: route, note: note)
        content.sound = .default
        content.userInfo = ["reminderID": id]
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fireAt)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        try await UNUserNotificationCenter.current().add(request)
    }

    func beginDelivery(id: String) {
        guard delivery?.id != id else { return }
        guard let record = load().first(where: { $0.id == id }) else { return }
        let url = remindersDirectoryURL().appendingPathComponent(record.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            deliveryError = "The prepared document for this reminder is no longer on this iPhone."
            return
        }
        delivery = ReminderDelivery(
            id: record.id,
            fileURL: url,
            title: record.title,
            route: record.route,
            email: record.email
        )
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
