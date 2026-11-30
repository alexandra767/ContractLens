import XCTest
import SwiftData
@testable import ContractLens

final class DocumentTitleTests: XCTestCase {
    func testSectionHeadingIsNotTheTitle() {
        let text = "Effective September 1, 2026\nPrior Version\n\nThanks for choosing us! These Terms & Conditions contain important information.\n\nGENERAL INFORMATION\n\nWho is this agreement with?"
        XCTAssertEqual(PlainTextFormat.headingTitle(in: text), "Terms & Conditions")
        XCTAssertEqual(PlainTextFormat.headingTitle(in: "T-Mobile Terms & Conditions\n\nEffective September 1, 2026"), "T-Mobile Terms & Conditions")
        XCTAssertEqual(PlainTextFormat.documentType(from: "T-Mobile Terms & Conditions"), .service)
    }

    func testWrappedTitleIsJoined() {
        XCTAssertEqual(PlainTextFormat.headingTitle(in: "Model Lease for Subsidized\nPrograms\n\nU.S. Department of Housing\nand Urban Development"), "Model Lease for Subsidized Programs")
        XCTAssertEqual(PlainTextFormat.headingTitle(in: "RESIDENTIAL LEASE AGREEMENT\n\nThis Lease is made on January 10, 2027."), "Residential Lease Agreement")
    }
}

final class SectionTimeLimitTests: XCTestCase {
    func testLimitedGivesUpOnAStuckCall() async {
        do {
            _ = try await ContractAnalysisEngine.limited(seconds: 0.2) {
                try await Task.sleep(for: .seconds(30))
                return 1
            }
            XCTFail("should time out")
        } catch {
            XCTAssertTrue(error is ContractAnalysisEngine.SectionTimedOut)
        }
    }

    func testLimitedReturnsAQuickResult() async throws {
        let value = try await ContractAnalysisEngine.limited(seconds: 5) { 7 }
        XCTAssertEqual(value, 7)
    }
}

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
            clause("late fees", .high, category: .penalty),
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
            SectionParty(name: "Maple Court Apartments LLC", role: "Landlord"),
            SectionParty(name: "Landlord", role: "Landlord"),
            SectionParty(name: "Jordan Rivera", role: "Tenant"),
            SectionParty(name: "jordan rivera", role: "")
        ]
        let merged = ContractResultMerger.mergeParties(parties)
        XCTAssertEqual(merged.map(\.name), ["Maple Court Apartments LLC", "Jordan Rivera"])
        XCTAssertEqual(merged.last?.role, "Tenant")
        XCTAssertEqual(merged.last?.obligations, [], "model-written obligations are not kept")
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

    func testRiskLevels() {
        XCTAssertEqual(ContractResultMerger.riskLevel(forScore: 32), .low)
        XCTAssertEqual(ContractResultMerger.riskLevel(forScore: 45), .medium)
        XCTAssertEqual(ContractResultMerger.riskLevel(forScore: 61), .high)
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
        XCTAssertEqual(output.clauses[0].quote, "The lease renews every year unless you cancel.")
        XCTAssertEqual(output.clauses[1].category, .payment)
        XCTAssertEqual(output.clauses[1].quote, "Rent is $1,850 due on the 1st.")
        XCTAssertEqual(output.parties.first?.name, "Maple Court Apartments LLC")
        XCTAssertEqual(output.dates.count, 2)
        XCTAssertFalse(output.dates[0].isDeadline)
        XCTAssertTrue(output.dates[1].isDeadline)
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
        XCTAssertEqual(first.quote, "You must pay back a $8,000 bonus within 30 days if you leave within 18 months.")
        XCTAssertEqual(output.clauses[1].risk, .medium)
        XCTAssertEqual(output.dates[0].label, "Start date")
        XCTAssertEqual(output.dates[0].value, "April 6, 2026")
        XCTAssertFalse(output.dates[0].isDeadline)
        XCTAssertTrue(output.dates[1].isDeadline)
    }

    func testParseClauseWithHeadingInsteadOfTitle() throws {
        let reply = """
        CLAUSE: medium | termination | Termination | START DATE AND POSITION | Your job starts on April 6, 2026, but the Company can change where you work anytime with two weeks' notice. This is medium risk because the Company can move your job.
        """
        let clause = try XCTUnwrap(PlainTextFormat.parseSection(reply).clauses.first)
        XCTAssertEqual(clause.title, "Start Date And Position")
        XCTAssertTrue(clause.quote.hasPrefix("Your job starts"))
        XCTAssertFalse(clause.quote.contains("This is medium risk"))
        XCTAssertEqual(clause.risk, .medium)
        XCTAssertEqual(clause.category, .termination)
    }

    func testParseDatesFromIPhoneStyleReply() {
        let reply = """
        DATE: Yes if the signer must act | March 1, 2026
        DATE: Yes — rent must be received by this time | 11:59 p.m. on the first day of the month
        DATE: Return of keys and deposit | Forty-five (45) days after Tenant vacates | yes
        DATE: 22. PARKING | assigned parking space
        DATE: No Fixed Dates | None stated
        DATE: Notice period | sixty days | no
        DATE: When, in the contract's words | March 1, 2026
        """
        let dates = ContractResultMerger.mergeDates(PlainTextFormat.parseSection(reply).dates)
        // The last line's label is the prompt's own words, but its date is real: kept as "Date in the contract".
        XCTAssertEqual(dates.map(\.label), ["Rent must be received by this time", "Return of keys and deposit", "Notice period", "Date in the contract"])
        XCTAssertTrue(dates[1].isDeadline)
        XCTAssertTrue(dates[2].isDeadline, "notice periods count as deadlines")
    }

    /// Real replies captured on an iPhone 17 Pro Max, 11-29.
    func testParseIPhoneReplies() throws {
        let reply = """
        CLAUSE: termination | medium | Tenant may end the lease 60 days before the Expiration Date by giving written notice, paying all rent through that date, and paying a fee
        risk is medium | termination | Tenant must pay a large fee and lose the money even if the landlord finds a new tenant.
        CLAUSE: entireAgreement | medium | The lease, exhibits, and community rules are the full deal, and no verbal promises count. | Medium risk if the tenant later finds out the landlord made promises not written down.
        CLAUSE: jointAndseveralLiability | high | If more than one person signs, each person is fully responsible for all lease duties. | High risk because one person may owe the full amount.
        DATE: Return of keys and deposit | Forty-five (45) days after Tenant vacates
        DATE: Lease start | April 1, 2026
        """
        let output = PlainTextFormat.parseSection(reply)
        XCTAssertEqual(output.clauses.count, 3)
        XCTAssertEqual(output.clauses[0].title, "Tenant may end the lease 60…")
        XCTAssertTrue(output.clauses[0].quote.hasPrefix("Tenant may end the lease"))
        XCTAssertEqual(output.clauses[1].title, "Entire Agreement")
        XCTAssertEqual(output.clauses[2].title, "Joint And Several Liability")
        XCTAssertEqual(output.clauses[2].risk, .high)
        XCTAssertTrue(output.clauses[2].quote.hasPrefix("If more than one person signs"))
        XCTAssertEqual(output.dates.count, 2)
        XCTAssertFalse(output.dates[1].isDeadline)
    }

    func testParseDatesWithEchoedPromptWords() {
        let output = PlainTextFormat.parseSection("""
        DATE: February 1, 2027 | when it is: lease starts
        DATE: Deposit returned | within fourteen (14) days after the Lease ends
        """)
        XCTAssertEqual(output.dates.map(\.label), ["Lease starts", "Deposit returned"])
        XCTAssertEqual(output.dates.first?.value, "February 1, 2027")
    }

    func testSectionPromptAsksForContractWords() {
        let prompt = PlainTextFormat.sectionPrompt(label: "Section 1 of 2", text: "Rent is $1,850.", perspective: "The reader is the Tenant.")
        XCTAssertTrue(prompt.contains("copied word for word"))
        XCTAssertFalse(prompt.contains("SUMMARY"))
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
        // The app's own note is saved (older app versions show it); the model's text never is.
        XCTAssertEqual(document.clauses?.first?.plainEnglishExplanation, ClauseGuide.checkNote(category: "payment"))
        XCTAssertEqual(document.clauses?.first?.riskReason, "")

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
