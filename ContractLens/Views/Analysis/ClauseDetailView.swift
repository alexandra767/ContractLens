import SwiftUI
import SwiftData

struct ClauseDetailView: View {
    let clause: ContractClause
    /// Shown beside the clause list (iPad, Mac) instead of in its own sheet: no Done button.
    var embedded = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header
                HStack {
                    Image(systemName: clause.category.icon)
                        .font(.title2)
                        .foregroundStyle(clause.riskLevel.color)

                    VStack(alignment: .leading) {
                        Text(clause.category.displayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(clause.title)
                            .font(.title3.bold())
                    }

                    Spacer()

                    RiskBadge(riskLevel: clause.riskLevel)
                }

                Divider()

                // The contract's own words come first: that is what the person signs.
                if !clause.originalText.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("In the Contract", systemImage: "text.quote")
                            .font(.headline)

                        HighlightedContractText(text: clause.originalText, font: .body)
                            .textSelection(.enabled)
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))

                        HighlightLegend()
                    }
                } else if !clause.plainEnglishExplanation.isEmpty {
                    // Older analyses saved without the contract's words.
                    VStack(alignment: .leading, spacing: 8) {
                        Label("What This Means", systemImage: "lightbulb.fill")
                            .font(.headline)
                            .foregroundStyle(.clSky)
                        Text(clause.plainEnglishExplanation)
                            .font(.body)
                        Text("Re-Analyze from the ··· menu to see this clause in the contract's own words.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Label("What to Check", systemImage: "checklist")
                        .font(.headline)
                        .foregroundStyle(.clSky)

                    ForEach(clause.checkNotes, id: \.self) { note in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "arrow.right.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.clSky)
                                .padding(.top, 3)
                            Text(note)
                                .font(.body)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    // A part the model refused to read is filed by its wording, and says so.
                    Text(clause.riskReason.isEmpty
                         ? "The risk color is Apple Intelligence's rating, raised when the wording is one-sided. Always read the contract's words yourself."
                         : clause.riskReason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // Flag Button
                Button {
                    clause.isFlagged.toggle()
                    try? modelContext.save()
                } label: {
                    Label(
                        clause.isFlagged ? "Unflag This Clause" : "Flag for Review",
                        systemImage: clause.isFlagged ? "flag.fill" : "flag"
                    )
                    .font(.headline)
                    .foregroundStyle(clause.isFlagged ? .red : .clSky)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(
                        (clause.isFlagged ? Color.red : Color.clSky).opacity(0.1),
                        in: RoundedRectangle(cornerRadius: 12)
                    )
                }
                .accessibilityLabel(clause.isFlagged ? "Unflag this clause" : "Flag this clause for review")
                .accessibilityHint("Marks this clause for later review")
            }
            .padding()
        }
        .modifier(SheetChrome(embedded: embedded) { dismiss() })
    }
}

/// The title and Done button, only when the detail is in its own sheet (beside the list, the
/// document's own title stays in the bar).
private struct SheetChrome: ViewModifier {
    let embedded: Bool
    let done: () -> Void

    func body(content: Content) -> some View {
        if embedded {
            content
        } else {
            content
                .navigationTitle("Clause Detail")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: done)
                    }
                }
        }
    }
}
