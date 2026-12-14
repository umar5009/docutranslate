import Foundation
import UIKit

#if canImport(FoundationModels)
import FoundationModels
#endif

enum DocumentSensitivity: String {
    case ordinary
    case legal
    case secure
    case legalAndSecure

    var title: String {
        switch self {
        case .ordinary: return "Document"
        case .legal: return "Legal document"
        case .secure: return "Sensitive document"
        case .legalAndSecure: return "Legal and sensitive"
        }
    }

    var needsCaution: Bool { self != .ordinary }

    func union(_ other: DocumentSensitivity) -> DocumentSensitivity {
        switch (self, other) {
        case (.legalAndSecure, _), (_, .legalAndSecure): return .legalAndSecure
        case (.legal, .secure), (.secure, .legal): return .legalAndSecure
        case (.legal, _), (_, .legal): return .legal
        case (.secure, _), (_, .secure): return .secure
        default: return .ordinary
        }
    }
}

enum DocumentActionPurpose {
    case sign
    case send

    var title: String {
        switch self {
        case .sign: return "Read this before you sign"
        case .send: return "Read this before you send"
        }
    }

    var continueTitle: String {
        switch self {
        case .sign: return "I understand. Continue to sign"
        case .send: return "I understand. Continue to send"
        }
    }
}

struct DocumentDetail: Identifiable, Hashable {
    let id = UUID()
    var label: String
    var value: String
}

struct DocumentReminder: Identifiable, Hashable {
    let id = UUID()
    var when: String
    var message: String
}

struct DocumentBriefing: Identifiable {
    let id = UUID()
    var title: String
    var summary: String
    var highlights: [String] = []
    var details: [DocumentDetail] = []
    var reminders: [DocumentReminder] = []
    var sensitivity: DocumentSensitivity
    var actions: [String]
    var cautions: [String]
    var pageNote: String?

    var needsCaution: Bool { sensitivity.needsCaution }
}

enum ImportIntent {
    case edit
    case summarize
}

struct PendingDocumentCaution: Identifiable {
    let id = UUID()
    var briefing: DocumentBriefing
    var purpose: DocumentActionPurpose
    var proceed: () -> Void
}

enum DocumentActionGuard {
    @MainActor
    static func confirm(
        purpose: DocumentActionPurpose,
        fileName: String,
        text: String,
        images: [UIImage],
        confidential: Bool,
        setReading: @escaping (Bool) -> Void,
        setCaution: @escaping (PendingDocumentCaution?) -> Void,
        proceed: @escaping () -> Void
    ) {
        Task {
            setReading(true)
            let briefing = await DocumentBriefingService.shared.briefForAction(
                fileName: fileName,
                text: text,
                images: images,
                confidential: confidential
            )
            setReading(false)
            if briefing.needsCaution {
                setCaution(PendingDocumentCaution(briefing: briefing, purpose: purpose, proceed: proceed))
            } else {
                proceed()
            }
        }
    }
}

class DocumentBriefingService {
    static let shared = DocumentBriefingService()
    private init() {}

    private let strongLegal = [
        "non-disclosure", "nondisclosure", "non disclosure", "power of attorney",
        "hereby", "whereas", "indemnif", "arbitration", "governing law",
        "plaintiff", "defendant", "notary", "affidavit", "lease agreement",
        "rental agreement", "this agreement", "this contract", "terms and conditions",
        "waiver of", "in witness whereof", "jurisdiction", "promissory note"
    ]

    private let weakLegal = [
        "agreement", "contract", "tenant", "landlord", "mortgage", "liability",
        "undersigned", "witness", "clause", "attorney", "statute", "settlement",
        "deed", "subpoena", "lawsuit", "addendum", "amendment"
    ]

    private let strongSecure = [
        "social security", "passport", "bank account", "routing number",
        "account number", "confidential", "hipaa", "attorney-client",
        "privileged", "do not distribute", "classified", "medical record",
        "date of birth", "driver's license", "drivers license", "credit card",
        "password", "tax identification", "national id", "ssn", "credit card number"
    ]

    private let weakSecure = [
        "restricted", "diagnosis", "patient", "salary", "private and", "credit card"
    ]

    func briefForAction(
        fileName: String,
        text: String,
        images: [UIImage],
        confidential: Bool
    ) async -> DocumentBriefing {
        let (source, pageNote) = await readableText(text: text, images: images)
        return brief(text: source, fileName: fileName, confidential: confidential, pageNote: pageNote)
    }

    func prepare(
        fileName: String,
        text: String,
        images: [UIImage],
        confidential: Bool
    ) async -> DocumentBriefing {
        guard await AICreditStore.shared.hasCredit else {
            AppAnalytics.log("ai_credit_blocked", ["source": "summary"])
            return brief(text: "", fileName: fileName, confidential: confidential)
        }
        let (source, pageNote) = await readableText(text: text, images: images)
        let local = brief(text: source, fileName: fileName, confidential: confidential, pageNote: pageNote)
        guard source.count >= 80 else { return local }

        if let refined = await refineWithFirebase(text: source, fileName: fileName, base: local) {
            return refined
        }
        if #available(iOS 26.0, *) {
            if let refined = await refineWithAppleIntelligence(text: source, fileName: fileName, base: local) {
                return refined
            }
        }
        return local
    }

    private func readableText(
        text: String,
        images: [UIImage],
        pageLimit: Int = 6
    ) async -> (String, String?) {
        var source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard source.count < 40, !images.isEmpty else { return (source, nil) }
        let limit = min(images.count, pageLimit)
        var pages: [String] = []
        for image in images.prefix(limit) {
            let page = (try? await DocumentProcessor.shared.extractText(from: image)) ?? ""
            pages.append(page)
        }
        source = pages.joined(separator: "\n")
        let note = images.count > limit ? "This summary uses the first \(limit) of \(images.count) pages." : nil
        return (source, note)
    }

    func brief(
        text: String,
        fileName: String,
        confidential: Bool,
        pageNote: String? = nil
    ) -> DocumentBriefing {
        let cleaned = normalize(text)
        let lowered = cleaned.lowercased()
        let name = fileName.lowercased()
        var sensitivity = classify(text: lowered, fileName: name)
        if confidential {
            sensitivity = sensitivity.union(.secure)
        }

        let readable = cleaned.filter { !$0.isWhitespace }.count
        let facts = extractKeyFacts(from: cleaned, fileName: name)
        var title = facts.kind ?? inferTitle(text: lowered, fileName: fileName, sensitivity: sensitivity)
        if isResume(lowered) { title = "Resume" }
        let writeup: (summary: String, highlights: [String])
        if isResume(lowered) || facts.summary.isEmpty {
            writeup = explain(
                raw: text,
                cleaned: cleaned,
                title: title,
                sensitivity: sensitivity,
                readable: readable
            )
        } else {
            writeup = (facts.summary, [])
        }
        let summary = redact(writeup.summary)
        let highlights = writeup.highlights.map { redact($0) }
        let details = facts.details.map { DocumentDetail(label: $0.label, value: redact($0.value)) }
        let reminders = facts.reminders.map { DocumentReminder(when: $0.when, message: redact($0.message)) }

        var briefing = DocumentBriefing(
            title: title,
            summary: summary,
            highlights: highlights,
            details: details,
            reminders: reminders,
            sensitivity: sensitivity,
            actions: actions(for: sensitivity),
            cautions: cautions(for: sensitivity, text: lowered, readable: readable),
            pageNote: pageNote
        )
        if readable < 80, sensitivity.needsCaution {
            briefing.summary = "Only a little of this document could be read. Look at every page yourself before you sign or send it."
        }
        return briefing
    }

    // MARK: - Classification

    private func classify(text: String, fileName: String) -> DocumentSensitivity {
        let legal = hit(strongLegal, in: text, fileName: fileName, strong: true)
            || hit(weakLegal, in: text, fileName: fileName, strong: false)
        let secure = hit(strongSecure, in: text, fileName: fileName, strong: true)
            || hit(weakSecure, in: text, fileName: fileName, strong: false)
            || text.range(of: #"\b\d{3}-\d{2}-\d{4}\b"#, options: .regularExpression) != nil
        switch (legal, secure) {
        case (true, true): return .legalAndSecure
        case (true, false): return .legal
        case (false, true): return .secure
        case (false, false): return .ordinary
        }
    }

    private func hit(_ phrases: [String], in text: String, fileName: String, strong: Bool) -> Bool {
        let textHits = phrases.filter { text.contains($0) }.count
        let nameHits = phrases.filter { fileName.contains($0) }.count
        if strong { return textHits + nameHits >= 1 }
        return textHits >= 2 || nameHits >= 1
    }

    // MARK: - Summary

    private func inferTitle(text: String, fileName: String, sensitivity: DocumentSensitivity) -> String {
        let labels: [(String, String)] = [
            ("non-disclosure", "Non-disclosure agreement"),
            ("nondisclosure", "Non-disclosure agreement"),
            ("power of attorney", "Power of attorney"),
            ("lease agreement", "Lease agreement"),
            ("rental agreement", "Rental agreement"),
            ("employment agreement", "Employment agreement"),
            ("offer letter", "Offer letter"),
            ("promissory note", "Promissory note"),
            ("bank statement", "Bank statement"),
            ("passport", "Passport"),
            ("medical record", "Medical document"),
            ("prescription", "Prescription"),
            ("invoice number", "Invoice"),
            ("insurance", "Insurance document"),
            ("mortgage", "Mortgage document"),
            ("w-2", "Tax form"),
            ("1099", "Tax form"),
            ("terms and conditions", "Terms and conditions"),
            ("privacy policy", "Privacy policy"),
            ("affidavit", "Affidavit"),
            ("subpoena", "Subpoena"),
            ("curriculum vitae", "Resume"),
            ("resume", "Resume"),
            ("résumé", "Resume")
        ]
        if let match = labels.first(where: { text.contains($0.0) || fileName.lowercased().contains($0.0) }) {
            return match.1
        }
        let cleanedName = fileName
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        let generic = ["scanned document", "signed document", "photo", "photos", "document", "converted document"]
        if !cleanedName.isEmpty, !generic.contains(cleanedName.lowercased()), cleanedName.count > 2 {
            return cleanedName
        }
        switch sensitivity {
        case .legal, .legalAndSecure: return "Legal document"
        case .secure: return "Sensitive document"
        case .ordinary: return "Scanned document"
        }
    }

    private struct KeyFacts {
        var kind: String?
        var summary: String = ""
        var details: [DocumentDetail] = []
        var reminders: [DocumentReminder] = []
    }

    private func extractKeyFacts(from text: String, fileName: String) -> KeyFacts {
        var facts = KeyFacts()
        let kind = documentKind(text: text, fileName: fileName)
        facts.kind = kind

        let dated = labeledDates(in: text)
        let total = primaryAmount(in: text)
        let references = labeledValues(in: text)
        let guest = labeledCapture(labels: ["guest name", "passenger name", "patient name", "billed to", "bill to"], in: text, max: 48)
        let property = propertyName(in: text)
        let party = guest ?? labeledCapture(labels: ["guest", "passenger", "patient", "client"], in: text, max: 48)
        let nightHit = regexMatches(#"(?i)(\d+)\s+nights|nights\s+(\d+)"#, in: text).first
        let nights = nightHit?.group(1) ?? nightHit?.group(2)
        let guests = guestCount(in: text)
        let payLater = text.contains("no prepayment")
            || text.contains("pay during your stay")
            || text.contains("pay at the property")
            || text.contains("you'll pay")
            || text.contains("you will pay")

        func add(_ label: String, _ value: String?) {
            guard let value else { return }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2 else { return }
            guard !facts.details.contains(where: { $0.label == label }) else { return }
            facts.details.append(DocumentDetail(label: label, value: trimmed))
        }

        for item in references { add(item.label, item.value) }
        add("Name", party)
        add("Place", property)
        for item in dated where item.label != "Date" { add(item.label, item.display) }
        add("Guests", guests)
        add("Nights", nights.map { "\($0)" })
        add("Total", total)

        var reminders: [DocumentReminder] = []
        for item in dated {
            if let message = reminderMessage(label: item.label, when: item.display, total: total, text: text) {
                reminders.append(DocumentReminder(when: item.display, message: message))
            }
        }
        if payLater, let stay = dated.first(where: { $0.label == "Check-in" })?.display ?? dated.first?.display {
            let amount = total.map { " The amount shown is \($0)." } ?? ""
            reminders.append(DocumentReminder(
                when: stay,
                message: "Payment is due around this date, not before. Bring a card.\(amount)"
            ))
        } else if let due = dated.first(where: { $0.label == "Due date" || $0.label == "Respond by" }), let total {
            reminders.append(DocumentReminder(
                when: due.display,
                message: "Send the payment of \(total) by this date."
            ))
        }
        var seen = Set<String>()
        facts.reminders = reminders.filter { seen.insert($0.when + $0.message).inserted }.prefix(5).map { $0 }

        guard !facts.details.isEmpty || kind != nil else { return facts }
        facts.summary = summarySentence(
            kind: kind,
            property: property,
            party: party,
            references: references,
            dates: dated,
            total: total,
            payLater: payLater
        )
        return facts
    }

    private func documentKind(text: String, fileName: String) -> String? {
        let blob = text + " " + fileName
        func score(_ phrases: [String]) -> Int {
            phrases.reduce(0) { $0 + (blob.contains($1) ? 1 : 0) }
        }
        let booking = score(["booking confirmation", "confirmation number", "check-in", "check-out", "reservation number", "pin code", "guest name", "booking.com"])
            + (fileName.contains("booking") ? 2 : 0)
        let invoice = score(["invoice number", "invoice no", "amount due", "invoice date", "bill to"])
        let itinerary = score(["itinerary", "boarding pass", "departure", "flight number"])
        let receipt = score(["receipt number", "payment received", "paid in full"])
        let appointment = score(["appointment date", "appointment time", "your appointment"])
        let medical = score(["medical record", "prescription", "diagnosis", "lab result", "patient name"])
        let ranked: [(Int, String)] = [
            (booking, "Booking confirmation"),
            (invoice, "Invoice"),
            (itinerary, "Travel itinerary"),
            (receipt, "Receipt"),
            (appointment, "Appointment"),
            (medical, "Medical document")
        ]
        guard let best = ranked.max(by: { $0.0 < $1.0 }), best.0 >= 2 else { return nil }
        return best.1
    }

    private struct FoundDate {
        var label: String
        var display: String
    }

    private func labeledDates(in text: String) -> [FoundDate] {
        let monthCore = "jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?"
        let month = "(?:\(monthCore))"
        var found: [FoundDate] = []
        let year = dominantYear(in: text)

        let patterns = [
            #"(?i)\#(month)\s+\d{1,2},?\s+\d{4}(?:\s+\d{1,2}:\d{2}\s*(?:am|pm))?"#,
            #"(?i)\d{1,2}\s+\#(month)\s+\d{4}"#,
            #"(?i)\d{4}-\d{2}-\d{2}"#
        ]
        for pattern in patterns {
            for match in regexMatches(pattern, in: text) {
                guard let value = match.full else { continue }
                let label = dateLabel(in: match.prefix)
                let display = tidyDate(value)
                if found.contains(where: { $0.display.caseInsensitiveCompare(display) == .orderedSame && $0.label == label }) { continue }
                found.append(FoundDate(label: label, display: display))
            }
        }

        let stay = #"(?i)(check-?in|check-?out)\s+(\d{1,2})\s+(\#(monthCore))\b(?:\s+[A-Za-z]+)?(?:\s+(from|until)\s+(\d{1,2}:\d{2}))?"#
        for match in regexMatches(stay, in: text) {
            guard let kind = match.group(1)?.lowercased(), let day = match.group(2), let monthName = match.group(3) else { continue }
            let label = kind.contains("out") ? "Check-out" : "Check-in"
            var display = "\(day) \(monthName.capitalized)"
            if let year { display += " \(year)" }
            if let clock = match.group(5) {
                let relation = (match.group(4) ?? "from").lowercased()
                display += relation == "until" ? ", until \(clock)" : ", from \(clock)"
            }
            if let index = found.firstIndex(where: { $0.label == label }) {
                found[index] = FoundDate(label: label, display: display)
            } else {
                found.append(FoundDate(label: label, display: display))
            }
        }
        return found
    }

    private func dateLabel(in prefix: String) -> String {
        let immediate = String(prefix.suffix(72)).lowercased()
        let pairs: [(String, [String])] = [
            ("Check-in", ["check-in", "check in"]),
            ("Check-out", ["check-out", "check out"]),
            ("Valid until", ["valid until", "expires", "expiry"]),
            ("Cancellation deadline", ["cancel", "until"]),
            ("Charge from", ["from"]),
            ("Departure", ["depart", "flight"]),
            ("Arrival", ["arriv"]),
            ("Due date", ["amount due", "payment due", "pay by", "payable", "due"]),
            ("Respond by", ["submit", "respond", "reply by", "send by", "return by"]),
            ("Appointment", ["appointment"]),
            ("Travel date", ["travel"])
        ]
        var best: (label: String, end: String.Index, length: Int)?
        for (label, keys) in pairs {
            for key in keys {
                guard let range = immediate.range(of: key, options: .backwards) else { continue }
                let end = range.upperBound
                if best == nil || end > best!.end || (end == best!.end && key.count > best!.length) {
                    best = (label, end, key.count)
                }
            }
        }
        return best?.label ?? "Date"
    }

    private func reminderMessage(label: String, when: String, total: String?, text: String) -> String? {
        switch label {
        case "Check-in":
            return "Be ready to check in on \(when). Bring this confirmation and a photo ID."
        case "Check-out":
            return "Check out by \(when)."
        case "Cancellation deadline":
            return "Cancel or change this booking before \(when) if you will not use it. After this time a fee can apply."
        case "Charge from":
            return "A charge can apply from \(when). Act before then if you need to cancel or change the booking."
        case "Departure", "Travel date":
            return "This is a travel date (\(when)). Plan to leave in time and keep this document with you."
        case "Arrival":
            return "Arrival is \(when). Keep this document ready."
        case "Due date":
            if let total { return "Send the payment of \(total) by \(when)." }
            return "A payment or reply is due by \(when). Send it before this date."
        case "Respond by":
            return "Send or respond by \(when)."
        case "Valid until":
            return "This document is valid until \(when). Use it or renew it before then."
        case "Appointment":
            return "Be there on \(when) and bring this document."
        default:
            if text.contains("due") || text.contains("payable") { return nil }
            return nil
        }
    }

    private func primaryAmount(in text: String) -> String? {
        let pattern = #"(?i)(?:(?:usd|eur|gbp|pkr|aed|inr|sar|cad|aud|chf|jpy|cny|€|\$|£)\s?\d{1,3}(?:[,\s]\d{3})*(?:\.\d{2})?|\d{1,3}(?:[,\s]\d{3})*(?:\.\d{2})?\s?(?:usd|eur|gbp|pkr|€|\$|£))"#
        let hits = regexMatches(pattern, in: text)
        var best: (score: Int, value: String, location: Int)?
        for hit in hits {
            guard let raw = hit.full else { continue }
            let value = raw.replacingOccurrences(of: " ", with: " ").trimmingCharacters(in: .whitespaces)
            if value.contains(" 0") || value.hasSuffix(" 0") || value == "€ 0" || value == "€0" { continue }
            let prefix = hit.prefix.lowercased()
            var score = 0
            if prefix.contains("approx") || prefix.contains("total") || prefix.contains("amount due") || prefix.contains("balance") { score += 6 }
            if prefix.contains("you'll pay") || prefix.contains("you will pay") || prefix.contains("to pay") { score += 5 }
            if prefix.contains("price") { score += 2 }
            if prefix.contains("vat") || prefix.contains("tax") || prefix.contains("fee") { score -= 3 }
            let location = hit.range.location
            if best == nil || score > best!.score { best = (score, tidyAmount(value), location) }
        }
        guard var chosen = best else { return nil }
        let chosenTag = currencyTag(chosen.value)
        if let other = hits.compactMap({ hit -> (Int, String)? in
            guard let raw = hit.full else { return nil }
            let tidy = tidyAmount(raw)
            let tag = currencyTag(tidy)
            guard tidy != chosen.value, !tag.isEmpty, tag != chosenTag else { return nil }
            return (abs(hit.range.location - chosen.location), tidy)
        }).min(by: { $0.0 < $1.0 }), other.0 < 80 {
            chosen.value += " (\(other.1))"
        }
        return chosen.score > 0 ? chosen.value : nil
    }

    private func currencyTag(_ value: String) -> String {
        let upper = value.uppercased()
        for tag in ["PKR", "USD", "EUR", "GBP", "AED", "INR", "SAR", "CAD", "AUD", "CHF", "JPY", "CNY", "€", "$", "£"] where upper.contains(tag) {
            return tag
        }
        return ""
    }

    private func tidyAmount(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: " ,", with: ",")
            .trimmingCharacters(in: .whitespaces)
    }

    private func tidyDate(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private func labeledValues(in text: String) -> [(label: String, value: String)] {
        let labels: [(String, String)] = [
            ("Confirmation number", "confirmation number"),
            ("Booking number", "booking number"),
            ("Invoice number", "invoice number"),
            ("Invoice number", "invoice no"),
            ("Order number", "order number"),
            ("Reference", "reference number"),
            ("Reservation", "reservation number"),
            ("Policy number", "policy number"),
            ("Ticket", "ticket number"),
            ("PIN", "pin code")
        ]
        var results: [(String, String)] = []
        for (title, label) in labels {
            guard let value = labeledCapture(labels: [label], in: text, max: 28, pattern: #"[A-Za-z0-9][A-Za-z0-9.\-/]{2,}"#) else { continue }
            if results.contains(where: { $0.1 == value }) { continue }
            results.append((title, value))
        }
        return results
    }

    private func labeledCapture(labels: [String], in text: String, max: Int, pattern: String = #"[A-Z][A-Za-z'’-]+(?:\s+[A-Z][A-Za-z'’-]+){0,3}"#) -> String? {
        for label in labels {
            let expression = "(?i)\(NSRegularExpression.escapedPattern(for: label))\\s*[:#]?\\s*(\(pattern))"
            if let value = firstMatch(expression, in: text, group: 1) {
                var trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = trimmed.lowercased()
                let stops = [" number", " phone", " email", " address", " check", " pin", " confirmation", " meal", " room"]
                var cut = trimmed.endIndex
                for stop in stops {
                    guard let range = lower.range(of: stop) else { continue }
                    let delta = lower.distance(from: lower.startIndex, to: range.lowerBound)
                    let index = trimmed.index(trimmed.startIndex, offsetBy: delta)
                    if index < cut { cut = index }
                }
                trimmed = String(trimmed[..<cut])
                if trimmed.count > max { trimmed = String(trimmed.prefix(max)) }
                let cleaned = trimmed.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
                guard cleaned.count >= 2 else { continue }
                return cleaned
            }
        }
        return nil
    }

    private func propertyName(in text: String) -> String? {
        guard let value = firstMatch(#"(?i)^(.{3,70}?)\s+address\s*:"#, in: text, group: 1) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let letters = trimmed.filter(\.isLetter).count
        guard letters > 3, !trimmed.lowercased().hasPrefix("http") else { return nil }
        return trimmed
    }

    private func guestCount(in text: String) -> String? {
        guard let adults = firstMatch(#"(\d+)\s+adults"#, in: text, group: 1) else { return nil }
        if let children = firstMatch(#"(\d+)\s+children"#, in: text, group: 1) {
            return "\(adults) adults, \(children) children"
        }
        return "\(adults) adults"
    }

    private func dominantYear(in text: String) -> Int? {
        var counts: [Int: Int] = [:]
        for match in regexMatches(#"\b(20\d{2})\b"#, in: text) {
            if let raw = match.group(1), let year = Int(raw) {
                counts[year, default: 0] += 1
            }
        }
        return counts.max { $0.value < $1.value }?.key
    }

    private func summarySentence(
        kind: String?,
        property: String?,
        party: String?,
        references: [(label: String, value: String)],
        dates: [FoundDate],
        total: String?,
        payLater: Bool
    ) -> String {
        var sentences: [String] = []
        let name = (kind ?? "document").lowercased()
        if let property, kind == "Booking confirmation" || kind == "Travel itinerary" {
            sentences.append("This is a \(name) for \(property).")
        } else if let kind {
            sentences.append("This is a \(name).")
        } else {
            sentences.append("These are the important details in this document.")
        }
        if let party { sentences.append("Name on it: \(party).") }
        if let ref = references.first(where: { $0.label != "PIN" }) {
            sentences.append("\(ref.label): \(ref.value).")
        }
        let checkIn = dates.first { $0.label == "Check-in" }?.display
        let checkOut = dates.first { $0.label == "Check-out" }?.display
        if let checkIn, let checkOut {
            sentences.append("Stay from \(checkIn) to \(checkOut).")
        } else if let when = dates.first(where: { $0.label != "Date" }) {
            sentences.append("\(when.label): \(when.display).")
        }
        if let total { sentences.append("Total shown: \(total).") }
        if payLater { sentences.append("Payment is collected during the stay, not before.") }
        return sentences.joined(separator: " ")
    }

    private struct RegexHit {
        var range: NSRange
        var full: String?
        var prefix: String
        var groups: [String?]
        func group(_ index: Int) -> String? { groups.indices.contains(index) ? groups[index] : nil }
    }

    private func regexMatches(_ pattern: String, in text: String) -> [RegexHit] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, options: [], range: range).map { result in
            let full = Range(result.range, in: text).map { String(text[$0]) }
            let prefixStart = max(0, result.range.location - 70)
            let prefixRange = NSRange(location: prefixStart, length: result.range.location - prefixStart)
            let prefix = Range(prefixRange, in: text).map { String(text[$0]) } ?? ""
            let groups = (0..<result.numberOfRanges).map { index -> String? in
                let part = result.range(at: index)
                guard part.location != NSNotFound, let slice = Range(part, in: text) else { return nil }
                return String(text[slice])
            }
            return RegexHit(range: result.range, full: full, prefix: prefix, groups: groups)
        }
    }

    private func firstMatch(_ pattern: String, in text: String, group: Int) -> String? {
        regexMatches(pattern, in: text).first?.group(group)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func explain(
        raw: String,
        cleaned: String,
        title: String,
        sensitivity: DocumentSensitivity,
        readable: Int
    ) -> (summary: String, highlights: [String]) {
        guard readable >= 40 else {
            return (
                "Not enough text could be read to explain this document. Use a clearer photo, or the Text Boost filter, and try again.",
                []
            )
        }
        if isResume(cleaned.lowercased()) {
            return explainResume(cleaned)
        }
        return explainGeneral(raw: raw, cleaned: cleaned, title: title, sensitivity: sensitivity)
    }

    private func isResume(_ lower: String) -> Bool {
        let markers = ["curriculum vitae", "résumé", "resume", "github", "linkedin", "portfolio", "work experience", "education", "skills"]
        let hits = markers.filter { lower.contains($0) }.count
        let hasRole = ["engineer", "developer", "architect", "manager", "designer"].contains { lower.contains($0) }
        return hits >= 2 || (hits >= 1 && hasRole && lower.contains("experience"))
    }

    private func explainResume(_ text: String) -> (summary: String, highlights: [String]) {
        let lower = text.lowercased()
        var sentences: [String] = []
        var highlights: [String] = []

        if let name = personName(in: text) {
            sentences.append("This is a resume for \(name).")
        } else {
            sentences.append("This is a resume.")
        }

        let roles = listedRoles(in: text)
        if !roles.isEmpty {
            sentences.append("The roles written on it are \(joined(roles)).")
            highlights.append(contentsOf: roles.map { "Role: \($0)" })
        }

        if let place = capture(after: "based in ", in: text, max: 40) {
            sentences.append("It says they are based in \(place).")
            highlights.append("Based in \(place)")
        }

        if let years = text.range(of: #"\d+\+?\s+years"#, options: .regularExpression) {
            let value = String(text[years])
            sentences.append("Experience listed: \(value).")
            highlights.append(value.prefix(1).uppercased() + value.dropFirst() + " of experience")
        }

        var options: [String] = []
        if lower.contains("relocation") { options.append("relocation") }
        for option in ["on-site", "hybrid", "remote"] where lower.contains(option) {
            options.append(option)
        }
        if !options.isEmpty {
            let line = "Open to \(joined(options))"
            sentences.append(line + ".")
            highlights.append(line)
        }

        if let led = sentence(startingWith: "led ", in: text) {
            sentences.append(led)
            highlights.append(led)
        }
        if let skills = capture(after: "strong in ", in: text, max: 140) {
            sentences.append("Skills mentioned: \(skills).")
            highlights.append("Skills: \(skills)")
        }

        if sentences.count == 1, let extra = firstRealSentence(in: text) {
            sentences.append(extra)
        }
        return (sentences.joined(separator: " "), Array(highlights.prefix(6)))
    }

    private func explainGeneral(
        raw: String,
        cleaned: String,
        title: String,
        sensitivity: DocumentSensitivity
    ) -> (summary: String, highlights: [String]) {
        let lead: String
        switch sensitivity {
        case .legal:
            lead = "This reads as a \(title.lowercased())."
        case .secure:
            lead = "This looks like a private document (\(title.lowercased()))."
        case .legalAndSecure:
            lead = "This reads as a \(title.lowercased()) and it contains private details."
        case .ordinary:
            lead = "This \(title.lowercased()) covers the following."
        }
        let pieces = detailPieces(in: raw.isEmpty ? cleaned : raw)
        let body = pieces.prefix(3).map { $0.hasSuffix(".") ? $0 : $0 + "." }.joined(separator: " ")
        let summary = body.isEmpty
            ? lead + " The pages are hard to read as complete sentences. Review them before you act on them."
            : lead + " " + body
        let highlights = pieces.dropFirst().prefix(5).map { String($0.prefix(180)) }
        return (summary, Array(highlights))
    }

    private func detailPieces(in text: String) -> [String] {
        let broken = text
            .components(separatedBy: CharacterSet(charactersIn: ".\n|"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { piece in
                piece.count >= 28 && piece.filter(\.isLetter).count > 16
            }
        var unique: [String] = []
        for piece in broken where !unique.contains(where: { $0.caseInsensitiveCompare(piece) == .orderedSame }) {
            unique.append(piece)
            if unique.count == 8 { break }
        }
        return unique
    }

    private func personName(in text: String) -> String? {
        let head = text.components(separatedBy: "|").first ?? text
        let stop: Set<String> = [
            "senior", "lead", "junior", "principal", "staff", "head", "chief",
            "ios", "android", "engineer", "developer", "architect", "manager",
            "designer", "director", "consultant", "analyst", "mobile", "profile"
        ]
        var names: [String] = []
        for raw in head.split(separator: " ") {
            let word = String(raw).trimmingCharacters(in: .punctuationCharacters)
            if word.isEmpty { continue }
            if stop.contains(word.lowercased()) { break }
            guard let first = word.first, first.isUppercase else { break }
            guard word.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "-" }) else { break }
            names.append(word)
            if names.count == 4 { break }
        }
        guard names.count >= 2 else { return nil }
        return names.joined(separator: " ")
    }

    private func listedRoles(in text: String) -> [String] {
        let hints = ["engineer", "developer", "architect", "manager", "designer", "director"]
        var roles: [String] = []
        for chunk in text.components(separatedBy: "|") {
            var part = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = part.lowercased()
            guard hints.contains(where: { lower.contains($0) }) else { continue }
            if let range = lower.range(of: "portfolio") {
                part = String(part[..<range.lowerBound])
            }
            part = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard part.count >= 4, part.count < 48 else { continue }
            if !roles.contains(where: { $0.caseInsensitiveCompare(part) == .orderedSame }) {
                roles.append(part)
            }
        }
        return Array(roles.prefix(4))
    }

    private func capture(after needle: String, in text: String, max: Int) -> String? {
        guard let range = text.range(of: needle, options: .caseInsensitive) else { return nil }
        let rest = text[range.upperBound...]
        let end = rest.firstIndex(where: { $0 == "|" || $0 == "." || $0 == "\n" }) ?? rest.endIndex
        var value = String(rest[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        if value.count > max { value = String(value.prefix(max)) }
        guard value.count >= 2 else { return nil }
        return value
    }

    private func sentence(startingWith needle: String, in text: String) -> String? {
        guard let range = text.range(of: needle, options: .caseInsensitive) else { return nil }
        let rest = text[range.lowerBound...]
        let end = rest.firstIndex(of: ".") ?? rest.endIndex
        var value = String(rest[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count >= 12, value.count < 200 else { return nil }
        if let first = value.first {
            value.replaceSubrange(value.startIndex...value.startIndex, with: String(first).uppercased())
        }
        return value
    }

    private func firstRealSentence(in text: String) -> String? {
        detailPieces(in: text).first.map { $0.hasSuffix(".") ? $0 : $0 + "." }
    }

    private func joined(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) and \(items[1])"
        default: return items.dropLast().joined(separator: ", ") + ", and " + items[items.count - 1]
        }
    }

    func answer(
        question: String,
        documentText: String,
        briefing: DocumentBriefing,
        history: [String] = []
    ) async -> String {
        let canAskCloud = await AICreditStore.shared.hasCredit
        if canAskCloud, let remote = await answerWithFirebase(
            question: question,
            documentText: documentText,
            briefing: briefing,
            history: history
        ) {
            return remote
        }
        let local = answerLocally(question: question, documentText: documentText, briefing: briefing)
        guard documentText.count >= 40 else { return local }
        if #available(iOS 26.0, *) {
            if let refined = await answerWithAppleIntelligence(question: question, documentText: documentText, fallback: local) {
                return refined
            }
        }
        return local
    }

    /// Firebase reply only. Nil when the API is unavailable, so the screen can keep the local explanation.
    func firebaseAnswer(
        question: String,
        documentText: String,
        briefing: DocumentBriefing,
        history: [String] = []
    ) async -> String? {
        await answerWithFirebase(
            question: question,
            documentText: documentText,
            briefing: briefing,
            history: history
        )
    }

    private func answerWithFirebase(
        question: String,
        documentText: String,
        briefing: DocumentBriefing,
        history: [String]
    ) async -> String? {
        guard await AICreditStore.shared.hasCredit else { return nil }
        let prior = history.suffix(6).joined(separator: "\n")
        let clipped = String(documentText.prefix(12000))
        let prompt = """
        Document title: \(briefing.title)
        What the app already explained: \(briefing.summary)
        Key details: \(briefing.details.map { "\($0.label): \($0.value)" }.joined(separator: " | "))
        Reminders: \(briefing.reminders.map { "\($0.when): \($0.message)" }.joined(separator: " | "))
        Highlights: \(briefing.highlights.joined(separator: " | "))
        Document text:
        \(clipped.isEmpty ? "(No text could be read from the pages.)" : clipped)

        Recent conversation:
        \(prior.isEmpty ? "(none)" : prior)

        User question: \(question)
        """
        guard let reply = await FirebaseDocumentAI.complete(user: prompt) else { return nil }
        return redact(reply)
    }

    private func refineWithFirebase(text: String, fileName: String, base: DocumentBriefing    ) async -> DocumentBriefing? {
        guard await AICreditStore.shared.hasCredit else { return nil }
        let clipped = String(text.prefix(12000))
        let prompt = """
        Explain this imported document for the person who just scanned or converted it.
        File name: \(fileName)
        Text:
        \(clipped)

        Return ONLY compact JSON with keys:
        title (short document name),
        summary (2 to 4 sentences explaining what it is and the important facts; do not paste the raw header),
        highlights (up to 6 short factual bullets from the text).
        Use only facts in the text.
        """
        guard let raw = await FirebaseDocumentAI.complete(user: prompt),
              let parsed = parseAI(raw, base: base) else { return nil }
        return parsed
    }

    private func answerLocally(question: String, documentText: String, briefing: DocumentBriefing) -> String {
        let asked = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = asked.lowercased()
        if lower.isEmpty { return "Ask me what the document says, who it is about, or what you should do next." }

        if lower.contains("translat") {
            return "Tell me the language and I will translate this document here."
        }
        if lower.contains("convert") || lower.contains("powerpoint") || lower.contains("pptx") || lower.contains("docx") || lower.contains("word") || lower.contains("pdf") {
            return "Say the format you want, such as PDF or Word, and I will convert this document here."
        }
        if lower.contains("stamp") && !lower.contains("sign") {
            return "Say stamp it and I will add the stamp on this screen."
        }
        if lower.contains("what should") || lower.contains("next") || lower.contains("whatsapp") || lower.contains("email") || lower.contains("sign") {
            return "Tell me to sign it, stamp it, convert it, or send it on WhatsApp or email. I will do that here. Nothing is sent until you agree, and you can read the pages first."
        }
        if lower.contains("who") {
            if let name = personName(in: documentText) {
                return "The document names \(name). " + briefing.summary
            }
        }
        if lower.contains("what is") || lower.contains("summar") || lower.contains("explain") || lower.contains("elaborate") || lower.contains("about") {
            if briefing.highlights.isEmpty { return briefing.summary }
            return briefing.summary + "\n\n" + briefing.highlights.map { "• \($0)" }.joined(separator: "\n")
        }

        let stops: Set<String> = ["what", "who", "where", "when", "does", "this", "that", "with", "from", "about", "have", "the", "and", "for"]
        let words = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count > 3 && !stops.contains($0) }
        let pieces = detailPieces(in: documentText)
        let hits = pieces.filter { piece in
            let hay = piece.lowercased()
            return words.contains { hay.contains($0) }
        }
        if hits.isEmpty {
            return "I don't see that in this document, so I won't guess. Ask about something that is written on the pages."
        }
        return "From the document: " + hits.prefix(3).joined(separator: " ")
    }

    private func oneSummary(from text: String, title: String, sensitivity: DocumentSensitivity, readable: Int) -> String {
        guard readable >= 40 else {
            return "Not enough text could be read to summarize this document. Use a clearer photo, or the Text Boost filter, and try again."
        }
        let picked = meaningfulSentences(in: text)
        var body = picked.joined(separator: " ")
        if body.count > 520 {
            let end = body.index(body.startIndex, offsetBy: 520)
            body = String(body[..<end])
            if let space = body.lastIndex(of: " ") {
                body = String(body[..<space])
            }
            body += "…"
        }
        let lead: String
        switch sensitivity {
        case .legal:
            lead = "This reads as a \(title.lowercased()). "
        case .secure:
            lead = "This looks like a private document (\(title.lowercased())). "
        case .legalAndSecure:
            lead = "This reads as a \(title.lowercased()) and it contains private details. "
        case .ordinary:
            lead = ""
        }
        if body.isEmpty { return lead + "The pages are hard to read as continuous sentences. Review them before you act on them." }
        return lead + body
    }

    private func meaningfulSentences(in text: String) -> [String] {
        var sentences: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .localized]) { piece, _, _, _ in
            guard let piece else { return }
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            if self.keep(trimmed) { sentences.append(trimmed) }
        }
        if sentences.count >= 2 {
            return Array(sentences.prefix(3))
        }
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter(keep)
        if !lines.isEmpty {
            return [lines.prefix(4).joined(separator: " ")]
        }
        return Array(sentences.prefix(3))
    }

    private func keep(_ line: String) -> Bool {
        guard line.count >= 18 else { return false }
        let letters = line.filter(\.isLetter).count
        guard letters > line.count / 3 else { return false }
        let lower = line.lowercased()
        if lower.hasPrefix("page ") || lower == "confidential" { return false }
        return true
    }

    private func actions(for sensitivity: DocumentSensitivity) -> [String] {
        switch sensitivity {
        case .ordinary:
            return []
        case .legal:
            return [
                "Read who the parties are, the dates, and any amount you must pay or receive.",
                "Check what you are agreeing to do, give, or give up.",
                "Do not sign if a name, date, or blank line is wrong.",
                "Keep a copy after you sign. If you are unsure, ask a qualified person before you send it."
            ]
        case .secure:
            return [
                "Confirm you know exactly who will receive this before you send it.",
                "Cover account numbers, ID numbers, and other private details the other person does not need.",
                "Do not forward it in a group chat or to someone who should not see it.",
                "If you are keeping it in the app, you can lock it with Face ID when you save."
            ]
        case .legalAndSecure:
            return [
                "Read the parties, dates, amounts, and what you are agreeing to before you sign.",
                "Do not sign while a name, date, or blank is wrong.",
                "Send it only to the person who must receive it, and do not forward private numbers.",
                "Keep a copy. If you are unsure what it requires, ask a qualified person first."
            ]
        }
    }

    private func cautions(for sensitivity: DocumentSensitivity, text: String, readable: Int) -> [String] {
        guard sensitivity.needsCaution else { return [] }
        var notes: [String] = []
        if readable < 80 {
            notes.append("The scan is incomplete. Missing lines can change what you are agreeing to.")
        }
        if text.contains("____") || (text.contains("signature") && text.contains("date")) {
            notes.append("Look for blank date and signature lines and fill only the ones that are yours.")
        }
        if text.range(of: #"[$€£]\s?\d"#, options: .regularExpression) != nil || text.contains("amount") {
            notes.append("Check every amount before you agree or pay.")
        }
        if sensitivity == .secure || sensitivity == .legalAndSecure {
            notes.append("This is a reading aid. It does not replace your own review.")
        } else {
            notes.append("This is a reading aid, not legal advice.")
        }
        return Array(notes.prefix(3))
    }

    private func normalize(_ text: String) -> String {
        let collapsed = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func redact(_ text: String) -> String {
        var result = text
        let patterns = [
            #"\b\d{3}-\d{2}-\d{4}\b"#,
            #"\b(?:\d[ -]?){13,19}\b"#
        ]
        for pattern in patterns {
            result = result.replacingOccurrences(
                of: pattern,
                with: "[hidden number]",
                options: .regularExpression
            )
        }
        return result
    }

    // MARK: - Apple Intelligence

    @available(iOS 26.0, *)
    private func refineWithAppleIntelligence(
        text: String,
        fileName: String,
        base: DocumentBriefing
    ) async -> DocumentBriefing? {
        #if canImport(FoundationModels)
        do {
            let clipped = String(text.prefix(7000))
            let session = LanguageModelSession(instructions: """
            You explain a document in plain language for the person who scanned it.
            Return ONLY compact JSON with keys:
            title (short document name),
            summary (2 to 4 sentences explaining what the document is, who it concerns, and the important facts. Do not paste the raw header.),
            highlights (up to 6 short factual bullets copied only from the text),
            actions (up to 4 short steps the person should take before signing or sending),
            cautions (up to 3 specific things to check),
            kind (general, legal, secure, or legal_and_secure).
            Use only facts present in the text. Do not invent parties, dates, or amounts.
            Do not give legal advice. If the text is incomplete, say so in the summary.
            Hide account numbers and ID numbers.
            """)
            let response = try await session.respond(to: """
            File name: \(fileName)
            Text:
            \(clipped)
            """)
            guard let parsed = parseAI(String(describing: response), base: base) else { return nil }
            return parsed
        } catch {
            return nil
        }
        #else
        return nil
        #endif
    }

    private func parseAI(_ raw: String, base: DocumentBriefing) -> DocumentBriefing? {
        guard let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}"), start < end else { return nil }
        let json = String(raw[start...end])
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }

        var result = base
        if let title = object["title"] as? String {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 3, trimmed.count < 80 { result.title = trimmed }
        }
        if let summary = object["summary"] as? String {
            let trimmed = redact(summary.trimmingCharacters(in: .whitespacesAndNewlines))
            let pastedHeader = trimmed.components(separatedBy: "|").count > 3
            if trimmed.count >= 40, !pastedHeader { result.summary = trimmed }
        }
        if let points = stringList(object["highlights"]) {
            let cleaned = points.map { redact($0) }.filter { $0.count > 2 }
            if !cleaned.isEmpty { result.highlights = Array(cleaned.prefix(6)) }
        }
        if !base.details.isEmpty {
            result.details = base.details
            result.reminders = base.reminders
            result.title = base.title
            let grounded = base.details.contains { detail in
                let probe = String(detail.value.prefix(12))
                return probe.count >= 3 && result.summary.localizedCaseInsensitiveContains(probe)
            }
            if !grounded {
                result.summary = base.summary
                result.highlights = base.highlights
            }
        }
        let aiKind = sensitivity(from: object["kind"] as? String)
        result.sensitivity = base.sensitivity.union(aiKind)

        if !base.needsCaution, let actions = stringList(object["actions"]), !actions.isEmpty {
            result.actions = actions
        }
        if result.needsCaution, result.actions.isEmpty {
            result.actions = self.actions(for: result.sensitivity)
        }
        if let extra = stringList(object["cautions"]) {
            var notes = result.cautions
            for item in extra where !notes.contains(item) && item.count > 8 {
                notes.append(item)
            }
            result.cautions = Array(notes.prefix(4))
        }
        if result.needsCaution && result.cautions.isEmpty {
            result.cautions = ["This is a reading aid, not legal advice."]
        }
        return result
    }

    @available(iOS 26.0, *)
    private func answerWithAppleIntelligence(question: String, documentText: String, fallback: String) async -> String? {
        #if canImport(FoundationModels)
        do {
            let clipped = String(documentText.prefix(6000))
            let session = LanguageModelSession(instructions: """
            You answer questions about one document for the person who scanned it.
            Use only the document text. If the answer is not in the text, say you cannot see it and do not guess.
            Write 2 to 5 sentences in plain language. Do not give legal advice.
            Do not offer to send, sign, or share the document yourself.
            """)
            let response = try await session.respond(to: """
            Document:
            \(clipped)

            Question: \(question)
            """)
            let content = String(describing: response).trimmingCharacters(in: .whitespacesAndNewlines)
            guard content.count >= 12, content.count < 1200 else { return nil }
            return redact(content)
        } catch {
            return nil
        }
        #else
        _ = fallback
        return nil
        #endif
    }

    private func sensitivity(from raw: String?) -> DocumentSensitivity {
        switch raw?.lowercased() {
        case "legal": return .legal
        case "secure", "sensitive", "confidential": return .secure
        case "legal_and_secure", "legal and secure", "both": return .legalAndSecure
        default: return .ordinary
        }
    }

    private func stringList(_ value: Any?) -> [String]? {
        if let list = value as? [String] {
            return list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        return nil
    }
}

extension TranslatedDocument {
    var briefingText: String {
        let original = originalText.trimmingCharacters(in: .whitespacesAndNewlines)
        let translated = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if original.isEmpty { return translated }
        if translated.isEmpty || original == translated { return original }
        return original
    }

    var isConfidential: Bool { requiresFaceID == true }
}
