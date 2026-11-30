import SwiftUI

/// The contract's own words, with amounts and time limits marked like a highlighter, duty words
/// ("shall", "may") in bold, and words that often cost people ("waive", "non-refundable") in orange.
struct HighlightedContractText: View {
    let text: String
    var font: Font = .callout

    var body: some View {
        Text(Self.attributed(text))
            .font(font)
    }

    static func attributed(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        for span in ContractHighlighter.spans(in: text) {
            guard let lower = AttributedString.Index(span.range.lowerBound, within: result),
                  let upper = AttributedString.Index(span.range.upperBound, within: result) else { continue }
            let range = lower..<upper
            result[range].inlinePresentationIntent = .stronglyEmphasized
            switch span.kind {
            case .amount, .time:
                result[range].backgroundColor = Color.yellow.opacity(0.35)
            case .watch:
                result[range].foregroundColor = Color.orange
            case .duty:
                break
            }
        }
        return result
    }
}

/// One line under the contract words saying what the marks mean.
struct HighlightLegend: View {
    var body: some View {
        HStack(spacing: 10) {
            Text("12 days")
                .bold()
                .padding(.horizontal, 3)
                .background(Color.yellow.opacity(0.35), in: RoundedRectangle(cornerRadius: 3))
            Text("amounts, time limits")
            Text("must").bold()
            Text("who acts")
            Text("waive").bold().foregroundStyle(.orange)
            Text("watch")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Highlighted: amounts and time limits. Bold: who must or may act. Orange: words to watch.")
    }
}

#Preview {
    VStack(alignment: .leading, spacing: 12) {
        HighlightedContractText(text: "Tenant shall pay a late fee of $75 if rent is more than five (5) days late. Tenant waives any right to a jury trial. The deposit is non-refundable and due by March 1, 2027.")
        HighlightLegend()
    }
    .padding()
}
