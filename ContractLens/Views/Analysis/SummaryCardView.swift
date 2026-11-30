import SwiftUI

struct SummaryTabView: View {
    let analysis: DocumentAnalysis

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                // Score, explanation, concerns, and positives (one card; 1.0 showed the score twice)
                RiskOverviewView(analysis: analysis)

                SummaryCard(title: "Plain-English Summary", text: analysis.plainEnglishSummary)

                if !analysis.questionsToAsk.isEmpty {
                    QuestionsCard(questions: analysis.questionsToAsk)
                }

                LegalDisclaimerBanner()
            }
            .padding()
        }
    }
}

struct SummaryCard: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)

            Text(text)
                .font(.body)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

/// "Questions to ask before signing" — new in 1.0.1.
struct QuestionsCard: View {
    let questions: [String]
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Questions to Ask Before Signing", systemImage: "questionmark.bubble.fill")
                    .font(.headline)
                    .foregroundStyle(.clNavy)
                Spacer()
                Button {
                    UIPasteboard.general.string = questions.enumerated()
                        .map { "\($0.offset + 1). \($0.element)" }
                        .joined(separator: "\n")
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption.bold())
                }
                .accessibilityLabel(copied ? "Copied questions" : "Copy questions")
            }

            ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                HStack(alignment: .top, spacing: 10) {
                    Text("\(index + 1)")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Color.clSky, in: Circle())
                    Text(question)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}
