import SwiftUI

struct FullTextView: View {
    let text: String
    @State private var searchText = ""
    @State private var matchCount = 0
    @State private var currentMatchIndex = 0

    var body: some View {
        VStack(spacing: 0) {
            if !text.isEmpty {
                searchBar

                ScrollView {
                    if searchText.isEmpty {
                        Text(text)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        highlightedText
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                ContentUnavailableView(
                    "No Text Available",
                    systemImage: "doc.text",
                    description: Text("The document text could not be extracted.")
                )
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search in document...", text: $searchText)
                    .textFieldStyle(.plain)
                    .onChange(of: searchText) {
                        updateMatchCount()
                    }
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(8)
            .background(Color(.systemGray6))
            .clipShape(RoundedRectangle(cornerRadius: 8))

            if !searchText.isEmpty && matchCount > 0 {
                Text("\(matchCount) found")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var highlightedText: some View {
        let attributed = buildHighlightedText()
        return Text(attributed)
            .font(.system(.body, design: .monospaced))
            .textSelection(.enabled)
    }

    /// Case-insensitive matches found on the original string (1.0 searched a lowercased copy and
    /// reused its positions, which can point at the wrong letters for some characters).
    private func matchRanges() -> [Range<String.Index>] {
        guard !searchText.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: searchText, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<text.endIndex) {
            ranges.append(range)
            searchStart = range.upperBound
        }
        return ranges
    }

    private func buildHighlightedText() -> AttributedString {
        var attributedString = AttributedString(text)
        for range in matchRanges() {
            if let start = AttributedString.Index(range.lowerBound, within: attributedString),
               let end = AttributedString.Index(range.upperBound, within: attributedString) {
                attributedString[start..<end].backgroundColor = .yellow
                attributedString[start..<end].foregroundColor = .black
            }
        }
        return attributedString
    }

    private func updateMatchCount() {
        matchCount = matchRanges().count
        currentMatchIndex = matchCount > 0 ? 1 : 0
    }
}
