import XCTest
import SwiftData
@testable import ContractLens

final class ContractTextSplitterTests: XCTestCase {

    func testNormalizeCollapsesWhitespaceAndKeepsParagraphs() {
        let text = "Line one  \r\n\r\n\r\n\r\nLine   two\u{00A0}here"
        let normalized = ContractTextSplitter.normalize(text)
        XCTAssertFalse(normalized.contains("\r"))
        XCTAssertFalse(normalized.contains("\n\n\n"))
        XCTAssertTrue(normalized.contains("Line one"))
        XCTAssertTrue(normalized.contains("\n\n"))
    }

    func testSplitKeepsEveryWordAndRespectsLimit() {
        let paragraph = String(repeating: "The tenant shall pay rent on time. ", count: 40)
        let text = (1...6).map { "\($0). SECTION\n\(paragraph)" }.joined(separator: "\n\n")
        let sections = ContractTextSplitter.split(text, maxChars: 900)
        XCTAssertGreaterThan(sections.count, 1)
        for section in sections {
            XCTAssertLessThanOrEqual(section.count, 900, "section too long: \(section.count)")
        }
        let originalWords = text.split(whereSeparator: \.isWhitespace).count
        let splitWords = sections.joined(separator: " ").split(whereSeparator: \.isWhitespace).count
        XCTAssertEqual(originalWords, splitWords, "no words may be lost or duplicated")
    }

    func testSplitSingleHugeWordDoesNotHang() {
        let text = String(repeating: "x", count: 5000)
        let sections = ContractTextSplitter.split(text, maxChars: 1000)
        XCTAssertFalse(sections.isEmpty)
        XCTAssertEqual(sections.joined().count, 5000)
    }

    func testShortTextIsOneSection() {
        XCTAssertEqual(ContractTextSplitter.split("Short contract.", maxChars: 1000), ["Short contract."])
    }

    func testFixtureLeaseSplitsIntoSeveralSections() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sample_lease", withExtension: "txt"))
        let text = try String(contentsOf: url, encoding: .utf8)
        let sections = ContractTextSplitter.split(ContractTextSplitter.normalize(text), maxChars: 2800)
        XCTAssertGreaterThanOrEqual(sections.count, 4)
        XCTAssertTrue(sections.last?.contains("Joint and Several") ?? false || sections.joined().contains("JOINT AND SEVERAL"))
    }
}

final class ContractResultMergerTests: XCTestCase {

    private func clause(_ title: String, _ risk: AIRisk, quote: String = "", category: AIClauseCategory = .payment) -> AnalyzedClause {
        AnalyzedClause(title: title, quote: quote, explanation: "Explains \(title).", risk: risk, riskReason: "Because.", category: category)
    }

    func testMergeClausesDedupesAndKeepsHigherRisk() {
        let merged = ContractResultMerger.mergeClauses([
            clause("Late Fees", .medium),
            clause("late fees", .high),
            clause("Security Deposit", .low)
        ])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged.first?.risk, .high)
    }

    func testMergeClausesDropsEmptyTitles() {
        let merged = ContractResultMerger.mergeClauses([clause("  ", .high), clause("Rent", .low)])
        XCTAssertEqual(merged.map(\.title), ["Rent"])
    }

    func testMergePartiesDropsGenericWhenRealPartyHasRole() {
        let parties = [
            SectionParty(name: "Maple Court Apartments LLC", role: "Landlord", obligations: ""),
            SectionParty(name: "Landlord", role: "Landlord", obligations: ""),
            SectionParty(name: "Jordan Rivera", role: "Tenant", obligations: "Pay rent"),
            SectionParty(name: "jordan rivera", role: "Tenant", obligations: "Keep the unit clean")
        ]
        let merged = ContractResultMerger.mergeParties(parties)
        XCTAssertEqual(merged.map(\.name), ["Maple Court Apartments LLC", "Jordan Rivera"])
        XCTAssertEqual(merged.last?.obligations.count, 2)
    }

    func testDisplayNameFixesAllCaps() {
        XCTAssertEqual(ContractResultMerger.displayName("BRIGHTWAVE ANALYTICS, INC."), "Brightwave Analytics, Inc.")
        XCTAssertEqual(ContractResultMerger.displayName("MAPLE COURT APARTMENTS LLC"), "Maple Court Apartments LLC")
        XCTAssertEqual(ContractResultMerger.displayName("IBM"), "IBM")
        XCTAssertEqual(ContractResultMerger.displayName("Sam Patel"), "Sam Patel")
    }

    func testMergeDatesFiltersJunk() {
        let dates = [
            SectionDate(label: "Lease start", value: "April 1, 2026", isDeadline: false),
            SectionDate(label: "Lease start", value: "April 1, 2026", isDeadline: true),
            SectionDate(label: "Expiration Date", value: "Expiration Date", isDeadline: false),
            SectionDate(label: "Renewal", value: "none", isDeadline: false),
            SectionDate(label: "March 1, 2026", value: "yes", isDeadline: false),
            SectionDate(label: "Notice", value: "No later than 60 days before the end", isDeadline: true)
        ]
        let merged = ContractResultMerger.mergeDates(dates)
        XCTAssertEqual(merged.map(\.label), ["Lease start", "Notice"])
        XCTAssertTrue(merged[0].isDeadline)
    }

    func testClauseRiskScoreDoesNotSaturate() throws {
        let mostlyHigh = (0..<15).map { clause("High \($0)", .high) } + (0..<5).map { clause("Med \($0)", .medium) }
        let score = try XCTUnwrap(ContractResultMerger.clauseRiskScore(mostlyHigh))
        XCTAssertLessThan(score, 100)
        XCTAssertGreaterThan(score, 66)

        let allLow = (0..<10).map { clause("Low \($0)", .low) }
        XCTAssertLessThan(try XCTUnwrap(ContractResultMerger.clauseRiskScore(allLow)), 34)
        XCTAssertNil(ContractResultMerger.clauseRiskScore([]))
    }

    func testBlendedScoreAndLevels() {
        XCTAssertEqual(ContractResultMerger.blendedScore(modelScore: 80, clauseScore: 60), 70)
        XCTAssertEqual(ContractResultMerger.blendedScore(modelScore: nil, clauseScore: 40), 40)
        XCTAssertEqual(ContractResultMerger.blendedScore(modelScore: 150, clauseScore: nil), 100)
        XCTAssertEqual(ContractResultMerger.blendedScore(modelScore: nil, clauseScore: nil), 50)
        XCTAssertEqual(ContractResultMerger.riskLevel(forScore: 20), .low)
        XCTAssertEqual(ContractResultMerger.riskLevel(forScore: 50), .medium)
        XCTAssertEqual(ContractResultMerger.riskLevel(forScore: 67), .high)
    }

    func testCleanListDedupesAndLimits() {
        let list = ContractResultMerger.cleanList(["Ask about fees.", "ask about fees", "", "Ask about pets.", "Third"], limit: 2)
        XCTAssertEqual(list, ["Ask about fees.", "Ask about pets."])
    }
}

final class PlainTextFormatTests: XCTestCase {

    func testParseSectionHandlesSwappedFieldsAndMarkdown() {
        let reply = """
        **CLAUSE:** autoRenewal | high | automatic renewal | The lease renews every year unless you cancel. This is risky because the rent can rise.
        - CLAUSE: medium | payment | Rent | Rent is $1,850 due on the 1st. | Late fees add up.
        CLAUSE: not a valid line
        PARTY: Maple Court Apartments LLC | Landlord
        DATE: Lease start | April 1, 2026 | no
        DATE: Notice to end | 60 days before March 31, 2027 | yes
        SUMMARY: Covers the term, renewal, and rent.
        """
        let output = PlainTextFormat.parseSection(reply)
        XCTAssertEqual(output.clauses.count, 2)
        XCTAssertEqual(output.clauses[0].risk, .high)
        XCTAssertEqual(output.clauses[0].category, .autoRenewal)
        XCTAssertEqual(output.clauses[0].title, "Automatic renewal")
        XCTAssertTrue(output.clauses[0].riskReason.hasPrefix("This is"))
        XCTAssertEqual(output.clauses[1].category, .payment)
        XCTAssertEqual(output.clauses[1].riskReason, "Late fees add up.")
        XCTAssertEqual(output.parties.first?.name, "Maple Court Apartments LLC")
        XCTAssertEqual(output.dates.count, 2)
        XCTAssertFalse(output.dates[0].isDeadline)
        XCTAssertTrue(output.dates[1].isDeadline)
        XCTAssertEqual(output.sectionSummary, "Covers the term, renewal, and rent.")
    }

    func testParseClauseWithCategoryFirstAndRiskInReason() throws {
        let reply = """
        CLAUSE: penalty | penalty | signing bonus repayment | You must pay back a $8,000 bonus within 30 days if you leave within 18 months. | High – a large sum must be repaid quickly.
        CLAUSE: payment | payment | salary and bonus | You earn $96,000 a year. | Medium – pay can change anytime.
        DATE: April 6, 2026 | start date | yes if signer must act
        DATE: Signing deadline | March 10, 2026 | yes
        """
        let output = PlainTextFormat.parseSection(reply)
        XCTAssertEqual(output.clauses.count, 2)
        let first = try XCTUnwrap(output.clauses.first)
        XCTAssertEqual(first.title, "Signing bonus repayment")
        XCTAssertEqual(first.risk, .high)
        XCTAssertEqual(first.category, .penalty)
        XCTAssertEqual(first.riskReason, "A large sum must be repaid quickly.")
        XCTAssertEqual(output.clauses[1].risk, .medium)
        XCTAssertEqual(output.dates[0].label, "Start date")
        XCTAssertEqual(output.dates[0].value, "April 6, 2026")
        XCTAssertFalse(output.dates[0].isDeadline)
        XCTAssertTrue(output.dates[1].isDeadline)
    }

    func testParseOverallReadsListsUnderHeaders() throws {
        let reply = """
        TITLE: Apartment Lease Review
        TYPE: Residential lease
        SCORE: 78/100
        SUMMARY: A one-year lease with strict fees.
        RISK: The lease favors the landlord.
        CONCERNS:
        1. Automatic renewal with a rent increase.
        2. You give up a jury trial.
        POSITIVE: Rent is fixed for the first year.
        QUESTION 1: Can the renewal increase be capped?
        QUESTION 2: Can the non-refundable fee be removed?
        """
        let overall = try XCTUnwrap(PlainTextFormat.parseOverall(reply))
        XCTAssertEqual(overall.title, "Apartment Lease Review")
        XCTAssertEqual(overall.documentType, .lease)
        XCTAssertEqual(overall.riskScore, 78)
        XCTAssertEqual(overall.topConcerns.count, 2)
        XCTAssertEqual(overall.positiveAspects, ["Rent is fixed for the first year."])
        XCTAssertEqual(overall.questionsToAsk.count, 2)
    }

    func testParseOverallNeedsSummaryAndScore() {
        XCTAssertNil(PlainTextFormat.parseOverall("TITLE: Something"))
    }
}

@MainActor
final class AnalysisSaveTests: XCTestCase {

    func testSaveReplacesPreviousAnalysisAndPlaceholderTitle() throws {
        let container = try ModelContainer(
            for: LegalDocument.self, DocumentAnalysis.self, ContractClause.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        let document = LegalDocument(title: "Scanned Document", documentType: .other, rawText: "text", sourceType: .camera)
        context.insert(document)

        let result = ContractAnalysisResult(
            title: "Maple Court Lease",
            documentType: .lease,
            summary: "Summary",
            riskScore: 70,
            riskLevel: .high,
            riskExplanation: "Why",
            topConcerns: ["A"],
            positiveAspects: ["B"],
            questionsToAsk: ["Q1", "Q2"],
            parties: [AnalyzedParty(name: "Maple Court", role: "Landlord", obligations: [])],
            dates: [AnalyzedDate(label: "Start", value: "April 1", isDeadline: false)],
            clauses: [AnalyzedClause(title: "Rent", quote: "", explanation: "Pay rent", risk: .low, riskReason: "", category: .payment)],
            sectionsAnalyzed: 1,
            sectionsSkipped: 0
        )
        try AIAnalysisService.save(result, to: document, in: context)
        try AIAnalysisService.save(result, to: document, in: context)

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DocumentAnalysis>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ContractClause>()), 1)
        XCTAssertEqual(document.title, "Maple Court Lease")
        XCTAssertEqual(document.documentType, .lease)
        XCTAssertEqual(document.analysis?.questionsToAsk, ["Q1", "Q2"])

        document.title = "My Lease"
        try AIAnalysisService.save(result, to: document, in: context)
        XCTAssertEqual(document.title, "My Lease", "a name the person chose is never replaced")
    }
}

final class FallbackTitleTests: XCTestCase {
    func testHeadingTitleAndType() {
        let text = "RESIDENTIAL LEASE AGREEMENT\n\nThis Residential Lease Agreement is entered into…"
        XCTAssertEqual(PlainTextFormat.headingTitle(in: text), "Residential Lease Agreement")
        XCTAssertEqual(PlainTextFormat.documentType(from: text), .lease)
        XCTAssertEqual(PlainTextFormat.documentType(from: "MUTUAL NON-DISCLOSURE AGREEMENT"), .nda)
        XCTAssertEqual(PlainTextFormat.documentType(from: "Offer Letter — Employment Terms"), .employment)
        XCTAssertEqual(PlainTextFormat.headingTitle(in: "short\nok"), "")
    }
}

final class TailTests: XCTestCase {
    func testTinyTailIsAbsorbed() {
        XCTAssertEqual(ContractTextSplitter.absorbTinyTail(["a long section", "Sincerely"], minChars: 50), ["a long section\n\nSincerely"])
        XCTAssertEqual(ContractTextSplitter.absorbTinyTail(["only"], minChars: 50), ["only"])
        let big = String(repeating: "x", count: 60)
        XCTAssertEqual(ContractTextSplitter.absorbTinyTail(["a", big], minChars: 50), ["a", big])
    }
}

final class ErrorMessageTests: XCTestCase {
    func testMessagesNeverShowTechnicalDetail() {
        let message = ContractAnalysisError.failed("Error Domain=FoundationModels Code=-1").errorDescription ?? ""
        XCTAssertFalse(message.contains("Domain"))
        XCTAssertTrue(message.contains("Try Again"))
    }
}
