import SwiftUI

struct SummaryTabView: View {
    let analysis: DocumentAnalysis

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                // Score, explanation, concerns, and positives (one card; 1.0 showed the score twice)
                RiskOverviewView(analysis: analysis)

                if !firstLooks.isEmpty {
                    LookFirstCard(clauses: firstLooks)
                }

                if !analysis.questionsToAsk.isEmpty {
                    QuestionsCard(questions: analysis.questionsToAsk)
                }

                if !analysis.plainEnglishSummary.isEmpty {
                    SummaryCard(title: "About This Review", text: analysis.plainEnglishSummary)
                }

                LegalDisclaimerBanner()
            }
            .padding()
        }
    }

    /// High-risk clauses first, then medium, in contract order, with their own words.
    private var firstLooks: [ContractClause] {
        let clauses = (analysis.document?.clauses ?? [])
            .filter { !$0.originalText.isEmpty && $0.riskLevel != .low }
            .sorted { $0.sortOrder < $1.sortOrder }
        return Array((clauses.filter { $0.riskLevel == .high } + clauses.filter { $0.riskLevel == .medium }).prefix(4))
    }
}

/// The riskiest clauses, each in the contract's own words. Tap one for the full text and what to check.
struct LookFirstCard: View {
    let clauses: [ContractClause]
    @State private var selected: ContractClause?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Look at These First", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.clNavy)

            ForEach(clauses) { clause in
                Button {
                    selected = clause
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(clause.title)
                                .font(.subheadline.bold())
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                            Spacer()
                            RiskBadge(riskLevel: clause.riskLevel)
                        }
                        HighlightedContractText(text: clause.originalText, font: .subheadline)
                            .foregroundStyle(.primary.opacity(0.85))
                            .lineLimit(5)
                            .multilineTextAlignment(.leading)
                        HStack {
                            Spacer()
                            Text("What to check")
                                .font(.caption.bold())
                                .foregroundStyle(.clSky)
                            Image(systemName: "chevron.right")
                                .font(.caption2.bold())
                                .foregroundStyle(.clSky)
                        }
                    }
                    .padding(12)
                    .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))
                    .contentShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(clause.title), \(clause.riskLevel.rawValue) risk. \(clause.originalText)")
                .accessibilityHint("Double tap for what to check")
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .sheet(item: $selected) { clause in
            NavigationStack {
                ClauseDetailView(clause: clause)
            }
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
