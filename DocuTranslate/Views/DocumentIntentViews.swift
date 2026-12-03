import SwiftUI

struct ImportIntentSheet: View {
    var pageCount: Int
    var fileName: String
    var onSelect: (ImportIntent) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundColor(.secondary)

                intentButton(
                    icon: "pencil.and.outline",
                    color: .blue,
                    title: "Edit this document",
                    detail: "Change text, highlight, and mark it up"
                ) {
                    AppAnalytics.tap("import_intent_edit")
                    onSelect(.edit)
                    dismiss()
                }

                intentButton(
                    icon: "text.quote",
                    color: .purple,
                    title: "Summarize what it says",
                    detail: "One short summary of the document"
                ) {
                    AppAnalytics.tap("import_intent_summary")
                    onSelect(.summarize)
                    dismiss()
                }

                Button {
                    AppAnalytics.tap("import_intent_later")
                    dismiss()
                } label: {
                    Text("Not now")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color(.systemGray6))
                        .cornerRadius(14)
                }
                .buttonStyle(.plain)

                Spacer()
            }
            .padding(24)
            .navigationTitle("What do you want to do?")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    private var subtitle: String {
        let pages = pageCount == 1 ? "1 page is ready" : "\(pageCount) pages are ready"
        let name = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "Scanned document" {
            return "\(pages). Edit it, or read one summary of what it says."
        }
        return "\(name) is ready. Edit it, or read one summary of what it says."
    }

    private func intentButton(
        icon: String,
        color: Color,
        title: String,
        detail: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(color)
                    .frame(width: 48, height: 48)
                    .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                    Text(detail)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
            }
            .padding(14)
            .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }
}

struct DocumentCautionSheet: View {
    let briefing: DocumentBriefing
    let purpose: DocumentActionPurpose
    var onContinue: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.system(size: 36, weight: .light))
                        .foregroundColor(.orange)
                    Text(purpose.title)
                        .font(.title3.weight(.semibold))
                    Text(briefing.sensitivity.title)
                        .font(.caption.weight(.bold))
                        .foregroundColor(.orange)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.orange.opacity(0.12), in: Capsule())

                    sectionTitle("What this document is about")
                    Text(briefing.title)
                        .font(.headline)
                    Text(briefing.summary)
                        .font(.body)
                        .fixedSize(horizontal: false, vertical: true)
                    if let note = briefing.pageNote {
                        Text(note)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    sectionTitle("What you need to do")
                    ForEach(briefing.actions, id: \.self) { step in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.orange)
                                .padding(.top, 2)
                            Text(step)
                                .font(.subheadline)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    ForEach(briefing.cautions, id: \.self) { note in
                        Text(note)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Button {
                        AppAnalytics.tap(purpose == .sign ? "caution_continue_sign" : "caution_continue_send")
                        onContinue()
                    } label: {
                        Text(purpose.continueTitle)
                            .font(.headline)
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Color.orange)
                            .cornerRadius(14)
                    }
                    .buttonStyle(.plain)

                    Button {
                        AppAnalytics.tap("caution_go_back")
                        dismiss()
                    } label: {
                        Text("Go back")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Color(.systemGray6))
                            .cornerRadius(14)
                    }
                    .buttonStyle(.plain)
                }
                .padding(24)
            }
            .navigationTitle(briefing.sensitivity.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundColor(.secondary)
            .textCase(.uppercase)
    }
}

struct DocumentCautionModifier: ViewModifier {
    @Binding var pending: PendingDocumentCaution?
    var isReading: Bool

    func body(content: Content) -> some View {
        content
            .sheet(item: $pending) { item in
                DocumentCautionSheet(briefing: item.briefing, purpose: item.purpose) {
                    let proceed = item.proceed
                    pending = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                        proceed()
                    }
                }
            }
            .overlay {
                if isReading {
                    ExportingOverlay(message: "Reading the document…")
                }
            }
    }
}

extension View {
    func documentCaution(pending: Binding<PendingDocumentCaution?>, isReading: Bool) -> some View {
        modifier(DocumentCautionModifier(pending: pending, isReading: isReading))
    }
}
