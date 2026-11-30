import SwiftUI

struct ClauseListView: View {
    let clauses: [ContractClause]

    @State private var sortByRisk = false
    @State private var selectedClause: ContractClause?

    private var displayedClauses: [ContractClause] {
        var result = clauses
        if sortByRisk {
            result.sort { riskOrder($0.riskLevel) > riskOrder($1.riskLevel) }
        }
        return result
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                HStack {
                    Text("\(clauses.count) Clause\(clauses.count == 1 ? "" : "s") Found")
                        .font(.headline)
                    Spacer()
                    Button {
                        withAnimation { sortByRisk.toggle() }
                    } label: {
                        Label(
                            sortByRisk ? "Sort by Order" : "Sort by Risk",
                            systemImage: sortByRisk ? "list.number" : "exclamationmark.triangle"
                        )
                        .font(.subheadline)
                    }
                }
                .padding(.horizontal)

                if clauses.isEmpty {
                    ContentUnavailableView(
                        "No Clauses Found",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("Apple Intelligence didn't find clauses to flag. Try Re-Analyze, or check the Text tab to make sure the document was read correctly.")
                    )
                }

                // 1.0 had two competing tap gestures here, so the clause detail (original text,
                // flag button) could never open. Now one tap opens it.
                ForEach(displayedClauses) { clause in
                    Button {
                        selectedClause = clause
                    } label: {
                        ClauseCardView(clause: clause)
                    }
                    .buttonStyle(.plain)
                }

            }
            .padding(.vertical)
        }
        .sheet(item: $selectedClause) { clause in
            NavigationStack {
                ClauseDetailView(clause: clause)
            }
        }
    }

    private func riskOrder(_ level: RiskLevel) -> Int {
        switch level {
        case .low: return 0
        case .medium: return 1
        case .high: return 2
        }
    }
}

struct ClauseCardView: View {
    let clause: ContractClause

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Rectangle()
                .fill(clause.riskLevel.color)
                .frame(width: 4)
                .clipShape(Capsule())

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: clause.category.icon)
                        .foregroundStyle(.secondary)
                        .font(.caption)

                    Text(clause.category.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if clause.isFlagged {
                        Image(systemName: "flag.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .accessibilityLabel("Flagged")
                    }

                    Spacer()

                    RiskBadge(riskLevel: clause.riskLevel)
                }

                Text(clause.title)
                    .font(.subheadline.bold())
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)

                Text(clause.plainEnglishExplanation)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)

                HStack {
                    Spacer()
                    Text("Details")
                        .font(.caption.bold())
                        .foregroundStyle(.clSky)
                    Image(systemName: "chevron.right")
                        .font(.caption2.bold())
                        .foregroundStyle(.clSky)
                }
            }
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(clause.title), \(clause.category.displayName), \(clause.riskLevel.rawValue) risk\(clause.isFlagged ? ", flagged" : ""). \(clause.plainEnglishExplanation)")
        .accessibilityHint("Double tap for details")
    }
}
