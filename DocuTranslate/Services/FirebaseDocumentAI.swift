import Foundation

#if canImport(FirebaseAI)
import FirebaseAI
#endif
#if canImport(FirebaseCore)
import FirebaseCore
#endif

/// Answers document questions with the Firebase AI (Gemini) API already configured for this app.
enum FirebaseDocumentAI {
    private static let systemPrompt = """
    You are the assistant inside the DocuTranslate iPhone app.
    Answer in plain language, usually 2 to 6 sentences.
    The user has just scanned, imported, translated, or converted a document.
    Use only the document text for facts about that file. If a name, date, amount, or detail is not in the text, say you cannot see it. Do not guess.
    Signing, stamping, converting, and sending happen on this same screen.
    Do not tell the user to open another tab or another screen.
    A signature is added only from one the user already saved. The app does not invent a signature.
    Nothing is sent until the user agrees. They can preview the pages first or skip the preview.
    Never say you have already signed, stamped, translated, converted, or sent the file.
    This is a reading aid, not legal advice.
    """

    static func complete(user prompt: String) async -> String? {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard await AICreditStore.shared.hasCredit else {
            AppAnalytics.log("ai_credit_blocked", ["balance": 0])
            return nil
        }
        AppAnalytics.configure()
        guard AppAnalytics.isConfigured else { return nil }

        #if canImport(FirebaseAI) && canImport(FirebaseCore)
        guard FirebaseApp.app() != nil else { return nil }
        let charged = await AICreditStore.shared.spend()
        guard charged else { return nil }
        do {
            let model = FirebaseAI.firebaseAI().generativeModel(
                modelName: "gemini-3.8-flash",
                systemInstruction: ModelContent(role: "system", parts: systemPrompt)
            )
            let response = try await model.generateContent(trimmed)
            let text = response.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard text.count >= 8 else {
                await AICreditStore.shared.refundOne()
                return nil
            }
            return text
        } catch {
            await AICreditStore.shared.refundOne()
            return nil
        }
        #else
        return nil
        #endif
    }
}
