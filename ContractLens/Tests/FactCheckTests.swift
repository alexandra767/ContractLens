import XCTest
@testable import ContractLens

/// Cases taken from the iPhone test run of 11-29, graded against answer keys.
final class FactCheckTests: XCTestCase {

    private func clause(_ title: String, quote: String = "", risk: AIRisk = .medium, category: AIClauseCategory = .other) -> SectionClause {
        SectionClause(title: title, quote: quote, category: category, risk: risk)
    }

    private func output(_ clauses: [SectionClause]) -> SectionAnalysisOutput {
        SectionAnalysisOutput(clauses: clauses, parties: [], dates: [])
    }

    // MARK: Whose side

    func testDetectsTheSignerFromDefinedTerms() {
        let lease = String(repeating: "The Tenant shall pay the Landlord. ", count: 4)
        XCTAssertEqual(SignerRoleDetector.detect(in: lease).signer, "Tenant")
        XCTAssertEqual(SignerRoleDetector.detect(in: lease).otherSide, "Landlord")

        let freelance = String(repeating: "Designer shall deliver to Client. Client may terminate. ", count: 4)
        XCTAssertEqual(SignerRoleDetector.detect(in: freelance).signer, "Designer")

        let remodel = String(repeating: "Owner shall pay Contractor. Contractor may stop work. ", count: 4)
        XCTAssertEqual(SignerRoleDetector.detect(in: remodel).signer, "Owner")

        let carLease = String(repeating: "You must pay us. Your payment is due. Lessor may repossess. ", count: 5)
        XCTAssertEqual(SignerRoleDetector.detect(in: carLease).signer, "you")

        let nda = String(repeating: "Each Receiving Party shall protect information of the Disclosing Party. ", count: 4)
        XCTAssertEqual(SignerRoleDetector.detect(in: nda).signer, "")
    }

    func testChoosingTheOtherSide() {
        let freelance = String(repeating: "Designer shall deliver to Client. Client may terminate. ", count: 4)
        let chosen = SignerRoleDetector.perspective(choosing: "Client", in: freelance)
        XCTAssertEqual(chosen.signer, "Client")
        XCTAssertEqual(chosen.otherSide, "Designer")
        XCTAssertTrue(chosen.promptLine.contains("The reader is the Client"))
        // The long "Rate every risk…" line came back as an invented duty ("you must rate every risk").
        XCTAssertFalse(chosen.promptLine.lowercased().contains("rate every risk"))
    }

    // MARK: Invented topics

    func testRemovesInventedAutoRenewal() {
        // The freelance contract has no renewal; the model filed the IP clause as one.
        let section = "5.2 Assignment. All rights in the Deliverables transfer to Client effective automatically upon delivery, whether or not the Fee has been paid."
        let made = clause("Automatic Renewal", quote: "effective automatically upon delivery", risk: .high, category: .autoRenewal)
        let checked = FactCheck.verify(output([made]), against: section)
        XCTAssertTrue(checked.output.clauses.isEmpty)
        XCTAssertFalse(checked.removed.isEmpty)
    }

    func testKeepsClauseWithRealWords() {
        let section = "This Lease ends on January 31, 2028. Tenant may stay only under a new written lease."
        let honest = clause("End of Term", quote: "This Lease ends on January 31, 2028", risk: .low)
        let checked = FactCheck.verify(output([honest]), against: section)
        XCTAssertEqual(checked.output.clauses.first?.quote, "This Lease ends on January 31, 2028")
    }

    func testDropsClauseWithNoContractWords() {
        let section = "Rent is $1,950.00 per month, due on the first day of each month."
        let made = clause("Pet Fee", quote: "Tenant pays a $500 pet fee", risk: .high, category: .payment)
        let checked = FactCheck.verify(output([made]), against: section)
        XCTAssertTrue(checked.output.clauses.isEmpty)
        XCTAssertEqual(checked.removed, ["no matching contract words: Pet Fee"])
    }

    func testNumbersWrittenInWordsCount() {
        let section = "Landlord shall return the deposit within forty-five (45) days and fourteen days after move-out."
        XCTAssertTrue(FactCheck.statedNumbers(in: section).contains("45"))
        XCTAssertTrue(FactCheck.statedNumbers(in: section).contains("14"))
        XCTAssertTrue(FactCheck.statedNumbers(in: "within forty five days").contains("45"))
    }

    func testRefilesWrongCategoryInsteadOfDropping() {
        let section = "5.4 Portfolio. Designer shall not display the Deliverables in any portfolio without Client's prior written consent."
        let real = clause("Portfolio Use", quote: "Designer shall not display the Deliverables in any portfolio", risk: .medium, category: .nonCompete)
        let checked = FactCheck.verify(output([real]), against: section)
        XCTAssertEqual(checked.output.clauses.first?.category, .other)
    }

    func testMutualDutyIsNotHighRisk() {
        let section = "Each party shall keep the other party's Confidential Information secret for two (2) years. Each party waives trial by jury."
        let checked = FactCheck.verify(output([
            clause("Confidentiality", quote: "Each party shall keep the other party's Confidential Information secret", risk: .high, category: .confidentiality),
            clause("Jury Waiver", quote: "Each party waives trial by jury", risk: .high, category: .disputeResolution)
        ]), against: section)
        XCTAssertEqual(checked.output.clauses.map(\.risk), [.medium, .high])
    }

    func testMutualContractIsDetected() {
        let nda = String(repeating: "Each party shall protect the information of the other party. This mutual agreement binds both parties. ", count: 2)
        XCTAssertTrue(SignerRoleDetector.detect(in: nda).isMutual)
        XCTAssertTrue(SignerRoleDetector.detect(in: nda).promptLine.contains("mutual"))
    }

    func testDropsBoilerplate() {
        let section = "If any provision is invalid, the rest remains in effect. This Agreement may be signed in counterparts."
        let checked = FactCheck.verify(output([
            clause("Severability", quote: "If any provision is invalid", risk: .high),
            clause("Signing methods", quote: "may be signed in counterparts", risk: .low)
        ]), against: section)
        XCTAssertTrue(checked.output.clauses.isEmpty)
    }

    // MARK: Quotes

    func testQuoteMustBeInTheContract() {
        let section = "Tenant shall pay a late charge of $75 if rent is not received by the fifth day of the month. Tenant shall keep the Premises clean."
        XCTAssertEqual(
            FactCheck.groundedQuote("pay a late charge of $75", explanation: "", in: section),
            "pay a late charge of $75"
        )
        // A paraphrase is replaced by the contract's own sentence.
        XCTAssertEqual(
            FactCheck.groundedQuote("Tenant must pay $75 late charge when rent arrives after the fifth", explanation: "", in: section),
            "Tenant shall pay a late charge of $75 if rent is not received by the fifth day of the month."
        )
        // Nothing like it in the text: no quote at all.
        XCTAssertEqual(FactCheck.groundedQuote("Club may sell your personal data to partners", explanation: "", in: section), "")
    }

    // MARK: Whole contract

    func testQuestionsComeFromRiskyClauseKinds() {
        let questions = ClauseGuide.questions(for: [
            ("payment", .low, "Rent is due on the first."),
            ("autoRenewal", .high, "This membership automatically renews for 12 months."),
            ("penalty", .medium, "The enrollment fee is non-refundable."),
            ("other", .high, "Member shall follow club rules.")
        ])
        XCTAssertEqual(questions, [
            "Does this renew automatically, and how and by when would I cancel?",
            "Which fees or penalties could apply to me, and can any be lowered or removed?",
            "Which payments are non-refundable, and could any be refunded if I cancel?"
        ])
    }

    func testPartiesUseOnlyTheContractsWords() {
        let contract = "Ironline Fitness Club (\"Club\") and the Member agree. Member shall pay dues to Club."
        let parties = FactCheck.verify([
            AnalyzedParty(name: "Member (Tenant/Customer/Subscriber)", role: "", obligations: []),
            AnalyzedParty(name: "Ironline Fitness Club", role: "Club / Landlord", obligations: []),
            AnalyzedParty(name: "Privacy Policy", role: "Third-Party Service", obligations: [])
        ], contract: contract)
        // "Member" is a role, not a party.
        XCTAssertEqual(parties.map(\.name), ["Ironline Fitness Club"])
        XCTAssertEqual(parties[0].role, "Club")
    }

    func testDatesNeedARealLabelAndAWhen() {
        let dates = ContractResultMerger.mergeDates([
            SectionDate(label: "Lease start", value: "April 1, 2026", isDeadline: false),
            SectionDate(label: "60 days", value: "sixty (60) days", isDeadline: true),
            SectionDate(label: "Section 14", value: "Section 14 of 14", isDeadline: false),
            SectionDate(label: "Entry Time Window", value: "between 8:00 a.m. and 8:00 p.m.", isDeadline: true),
            SectionDate(label: "Showing Frequency", value: "3 times per week", isDeadline: false),
            SectionDate(label: "Deposit return", value: "within fourteen (14) days", isDeadline: true)
        ])
        XCTAssertEqual(dates.map(\.label), ["Lease start", "Deposit return"])
    }

    func testGenericTitlesAreReplaced() {
        XCTAssertTrue(ContractResultMerger.isGenericTitle("Contract Overview"))
        XCTAssertTrue(ContractResultMerger.isGenericTitle("High-Risk Lease Terms"))
        XCTAssertFalse(ContractResultMerger.isGenericTitle("Residential Lease Agreement - 12 Months"))
    }

    func testPluralTitlesMerge() {
        let merged = ContractResultMerger.mergeClauses([
            AnalyzedClause(title: "Monthly Payment", quote: "", explanation: "Pay $412 a month.", risk: .low, riskReason: "", category: .payment),
            AnalyzedClause(title: "Monthly Payments", quote: "", explanation: "Payments are $412.", risk: .medium, riskReason: "", category: .payment)
        ])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first?.risk, .medium)
    }

    // MARK: Contract words

    func testSourcePassageFindsTheFullSentence() {
        let sentences = FactCheck.sentences("3.1 Payment. Owner shall pay Contractor $3,420.00 upon Substantial Completion, within three (3) days of invoice. Late payments accrue interest.")
        let passage = FactCheck.sourcePassage(for: "pay Contractor $3,420.00 upon Substantial Completion", in: sentences)
        XCTAssertNotNil(passage)
        XCTAssertTrue(passage?.contains("Owner shall pay Contractor $3,420.00") == true, passage ?? "")
        XCTAssertNil(FactCheck.sourcePassage(for: "", in: sentences))
        // A full sentence doesn't swallow the next term.
        let two = FactCheck.sentences("The Owner shall make all selections within ten (10) days after Contractor's request. The Owner shall pay the Contract Price as follows.")
        XCTAssertEqual(FactCheck.sourcePassage(for: "make all selections within ten (10) days", in: two),
                       "The Owner shall make all selections within ten (10) days after Contractor's request.")
        // A heading borrows the sentence after it.
        let heading = FactCheck.sentences("Late Charges. Tenant shall pay $75 if rent is late.")
        XCTAssertEqual(FactCheck.sourcePassage(for: "Late Charges", in: heading), "Late Charges. Tenant shall pay $75 if rent is late.")
    }

    func testListIntroTakesItsItems() {
        let sentences = FactCheck.sentences("The Owner shall pay the Contract Price as follows: (a) a deposit of $34,200.00 upon signing; (b) $17,100.00 at rough-in. Contractor shall keep the site clean.")
        let passage = FactCheck.sourcePassage(for: "pay the Contract Price as follows", in: sentences) ?? ""
        XCTAssertTrue(passage.contains("$34,200.00"), passage)
        XCTAssertFalse(passage.contains("site clean"), passage)
    }

    func testConcernsAndExplanationComeFromClauses() {
        let clauses = [
            AnalyzedClause(title: "Deposit Return", quote: "Landlord shall return the deposit within fourteen (14) days.", explanation: "", risk: .low, riskReason: "", category: .payment),
            AnalyzedClause(title: "Early Termination Fee", quote: "Tenant may end this Lease early by giving thirty (30) days' notice and paying one month's rent.", explanation: "", risk: .high, riskReason: "", category: .termination),
            AnalyzedClause(title: "Entry", quote: "Landlord shall give 24 hours' notice before entering.", explanation: "", risk: .low, riskReason: "", category: .other)
        ]
        XCTAssertEqual(ContractResultMerger.concerns(from: clauses),
                       ["Early Termination Fee: “Tenant may end this Lease early by giving thirty (30) days' notice and paying one month's rent.”"])
        let low = ContractResultMerger.riskExplanation(score: 30, clauses: clauses, reader: "the Tenant")
        XCTAssertTrue(low.hasPrefix("Most terms are standard for the Tenant: 2 of 3 clauses are low risk."), low)
        XCTAssertTrue(low.contains("Early Termination Fee"))
        let high = ContractResultMerger.riskExplanation(score: 75, clauses: clauses, reader: "you")
        XCTAssertTrue(high.contains("1 of 3 clauses are high risk"), high)
    }

    func testDocumentTypeUsesWholeWords() {
        XCTAssertEqual(PlainTextFormat.documentType(from: "MEMBERSHIP AGREEMENT. Standard monthly dues are due on a calendar basis."), .service)
        XCTAssertEqual(PlainTextFormat.documentType(from: "Mutual Nondisclosure Agreement"), .nda)
        XCTAssertEqual(PlainTextFormat.documentType(from: "Freelance Design Services Agreement"), .freelance)
        XCTAssertEqual(PlainTextFormat.documentType(from: "Residential Lease Agreement"), .lease)
    }

    func testNoXNextToXIsDropped() {
        let clauses = [
            AnalyzedClause(title: "Automatic Renewal", quote: "", explanation: "It renews for 12 months.", risk: .high, riskReason: "", category: .autoRenewal),
            AnalyzedClause(title: "No automatic renewal", quote: "", explanation: "It doesn't renew.", risk: .low, riskReason: "", category: .other)
        ]
        XCTAssertEqual(ContractResultMerger.dropContradictions(clauses).map(\.title), ["Automatic Renewal"])
        XCTAssertEqual(ContractResultMerger.dropContradictions([clauses[1]]).count, 1)
    }

    func testBestSentenceForClauseWithoutQuote() {
        let sentences = FactCheck.sentences("Member may freeze the membership for $15 per month. The Club may change dues on thirty (30) days' notice.")
        XCTAssertEqual(FactCheck.bestSentence(matching: "Membership Freeze The Member can pause the membership for $15 a month", in: sentences),
                       "Member may freeze the membership for $15 per month.")
        XCTAssertNil(FactCheck.bestSentence(matching: "Arbitration of all disputes with no jury", in: sentences))
    }

    func testAttachPassagesShowsContractWordsAndDropsTheRest() {
        let contract = "Late Charges. Tenant shall pay $75 if rent is late. Landlord shall make all repairs within ten (10) days. Tenant shall keep the Premises clean."
        let clauses = [
            AnalyzedClause(title: "Late Fee", quote: "Late Charges", explanation: "", risk: .high, riskReason: "", category: .penalty),
            AnalyzedClause(title: "Late Charges", quote: "Tenant shall pay $75 if rent is late", explanation: "", risk: .medium, riskReason: "", category: .penalty),
            AnalyzedClause(title: "Repairs", quote: "", explanation: "", risk: .low, riskReason: "", category: .other),
            AnalyzedClause(title: "Landlord Repairs Within Days", quote: "", explanation: "", risk: .low, riskReason: "", category: .other),
            AnalyzedClause(title: "Pet Deposit", quote: "Tenant pays a $400 pet deposit", explanation: "", risk: .high, riskReason: "", category: .payment)
        ]
        let attached = FactCheck.attachPassages(clauses, contract: contract)
        XCTAssertEqual(attached.clauses.map(\.title), ["Late Fee", "Landlord Repairs Within Days"])
        XCTAssertEqual(attached.clauses.first?.quote, "Late Charges. Tenant shall pay $75 if rent is late.")
        // The rest of the term comes along, up to the next clause's own sentence.
        XCTAssertEqual(attached.clauses.last?.quote, "Landlord shall make all repairs within ten (10) days. Tenant shall keep the Premises clean.")
        XCTAssertEqual(attached.removed.count, 3, attached.removed.joined(separator: "; "))
    }

    func testFactSummaryStatesOnlyFacts() {
        let clauses = [AnalyzedClause(title: "Rent", quote: "Rent is $1,850.", explanation: "", risk: .low, riskReason: "", category: .payment)]
        let text = ContractResultMerger.factSummary(documentType: .lease, clauses: clauses, dateCount: 3, reader: "the Tenant")
        XCTAssertTrue(text.hasPrefix("ContractLens read this lease for the Tenant and marked 1 term."), text)
        XCTAssertTrue(text.contains("3 dates and deadlines are listed on the Dates tab."), text)
        XCTAssertTrue(ContractResultMerger.factSummary(documentType: .other, clauses: [], dateCount: 0, reader: "you").contains("found no terms to flag"))
    }

    // MARK: Highlights and notes

    func testHighlighterMarksAmountsTimesDutiesAndWatchWords() {
        let text = "Tenant shall pay a late fee of $75 if rent is more than five (5) days late. Tenant waives a jury trial. The fee is non-refundable and due by March 1, 2027, and Landlord may enter."
        let spans = ContractHighlighter.spans(in: text).map { (String(text[$0.range]), $0.kind) }
        func kind(of word: String) -> ContractHighlighter.Kind? { spans.first { $0.0 == word }?.1 }
        XCTAssertEqual(kind(of: "$75"), .amount)
        XCTAssertEqual(kind(of: "five (5) days"), .time)
        XCTAssertEqual(kind(of: "March 1, 2027"), .time)
        XCTAssertEqual(kind(of: "shall"), .duty)
        XCTAssertEqual(kind(of: "may"), .duty)
        XCTAssertEqual(kind(of: "late fee"), .watch)
        XCTAssertEqual(kind(of: "waives"), .watch)
        XCTAssertEqual(kind(of: "jury"), .watch)
        XCTAssertEqual(kind(of: "non-refundable"), .watch)
        // No overlaps, in order.
        let ranges = ContractHighlighter.spans(in: text).map(\.range)
        for (a, b) in zip(ranges, ranges.dropFirst()) { XCTAssertLessThanOrEqual(a.upperBound, b.lowerBound) }
    }

    func testWordNotesQuoteOnlyWordsThatAreThere() {
        XCTAssertTrue(ClauseGuide.wordNotes(for: "Rent is due on the first.").isEmpty)
        XCTAssertEqual(ClauseGuide.wordNotes(for: "This membership automatically renews.").count, 1)
        // "does not renew automatically" is not an automatic renewal.
        XCTAssertTrue(ClauseGuide.wordNotes(for: "This Lease does not renew automatically.").isEmpty)
        XCTAssertTrue(ClauseGuide.wordNotes(for: "Member waives any claim. Fees are non-refundable.").count == 2)
        XCTAssertEqual(ClauseGuide.notes(category: "payment", text: "").first, ClauseGuide.checkNote(category: "payment"))
    }

    // MARK: PDFs and scans

    func testLinesAreJoinedBackIntoSentences() {
        let pdf = "This Lease is made between Ophelia\nBrandvold (\"Landlord\") and Wen Okonkwo-Reyes.\nPage 1 of 3\n3. RENT. Tenant shall pay the Mas-\nter Lease rent.\nparking space\nNo. 7 is included."
        let text = FactCheck.unwrapped(pdf)
        XCTAssertTrue(text.contains("between Ophelia Brandvold"), text)
        XCTAssertTrue(text.contains("\n3. RENT. Tenant shall pay the Master Lease rent."), text)
        XCTAssertTrue(text.contains("parking space No. 7"), text)
        XCTAssertFalse(text.contains("Page 1"), text)
        XCTAssertEqual(FactCheck.sentences(pdf).first, "This Lease is made between Ophelia Brandvold (\"Landlord\") and Wen Okonkwo-Reyes.")
    }

    func testScanErrorsStillMatchTheQuote() {
        // From the scanned sublease: the model quotes "month" where the scan read "rnonth".
        let scan = "3. RENT. Subtenant shall pay Subletter $875.00 per rnonth,\nin advance, on the 1st day of each month."
        XCTAssertEqual(FactCheck.groundedQuote("Subtenant shall pay Subletter $875.00 per month", explanation: "Rent", in: scan),
                       "Subtenant shall pay Subletter $875.00 per month")
        let passage = FactCheck.sourcePassage(for: "Subtenant shall pay Subletter $875.00 per month", in: FactCheck.sentences(scan))
        XCTAssertEqual(passage, "Subtenant shall pay Subletter $875.00 per rnonth, in advance, on the 1st day of each month.")
    }

    func testScannedHeadingTitle() {
        XCTAssertEqual(PlainTextFormat.headingTitle(in: "R00MMATE SUBLEASE AGREEMENT          Thistledown Ave. #4C\n____"), "R00mmate Sublease Agreement")
        XCTAssertEqual(ContractResultMerger.mergeClauses([
            AnalyzedClause(title: "SECURITY DEPOSIT", quote: "x", explanation: "", risk: .low, riskReason: "", category: .payment)
        ]).first?.title, "Security Deposit")
    }

    func testHeadingsStayOnTheirOwnLine() {
        let text = FactCheck.unwrapped("2. PAYMENT AUTHORIZATION\nMember authorizes Club to draft dues\non the 1st of each month.\nAT THE END OF THE TERM, THIS AGREEMENT\nWILL AUTOMATICALLY RENEW.")
        XCTAssertTrue(text.contains("2. PAYMENT AUTHORIZATION\nMember authorizes Club to draft dues on the 1st of each month."), text)
        XCTAssertTrue(text.contains("THIS AGREEMENT WILL AUTOMATICALLY RENEW."), text)
    }

    func testClauseKindMustFitItsOwnWords() {
        let contract = "This Agreement will automatically renew for twelve (12) months. Except as stated, all dues and fees are non-refundable."
        let clauses = [AnalyzedClause(title: "No refunds", quote: "all dues and fees are non-refundable", explanation: "", risk: .medium, riskReason: "", category: .autoRenewal)]
        XCTAssertEqual(FactCheck.attachPassages(clauses, contract: contract).clauses.first?.category, .payment)

        // From the gym contract on a Mac, 11-30.
        let gym = "Member voluntarily assumes all risks of injury and releases Club from all claims, including those arising from Club's negligence. Member agrees to pay all costs of collection, including agency fees and reasonable attorneys' fees."
        let attached = FactCheck.attachPassages([
            AnalyzedClause(title: "Liability and release", quote: "Member voluntarily assumes all risks of injury", explanation: "", risk: .high, riskReason: "", category: .disputeResolution),
            AnalyzedClause(title: "Indemnity", quote: "Member agrees to pay all costs of collection", explanation: "", risk: .medium, riskReason: "", category: .other)
        ], contract: gym).clauses
        XCTAssertEqual(attached.first?.category, .liability)
        XCTAssertEqual(attached.last?.title, "Member agrees to pay all costs…")
        // Words inside other words don't count: "immediately" is not mediation, "competent" not a non-compete.
        XCTAssertEqual(FactCheck.bestCategory(for: "Club may bring an action in any court of competent jurisdiction."), .disputeResolution)
        XCTAssertFalse(FactCheck.fits(.disputeResolution, words: "Designer shall immediately stop work."))
    }

    func testTitleFindsTheNeighborSentenceThatNamesIt() {
        // Fair lease on a Mac, 11-30: "Late fee" came with the sentence before the late fee.
        let contract = "Rent is due on the first day of each month. If the fifth day falls on a weekend, rent is due the next business day. A late fee of $50 applies to rent received after the fifth day."
        let attached = FactCheck.attachPassages([
            AnalyzedClause(title: "Late fee", quote: "If the fifth day falls on a weekend", explanation: "", risk: .medium, riskReason: "", category: .penalty)
        ], contract: contract).clauses
        XCTAssertEqual(attached.first?.title, "Late fee")
        XCTAssertEqual(attached.first?.quote, "A late fee of $50 applies to rent received after the fifth day.")
        XCTAssertEqual(attached.first?.category, .penalty)
    }

    func testRefilingOnlyUsesClearKinds() {
        XCTAssertEqual(FactCheck.bestCategory(for: "Designer shall provide unlimited revisions to the Deliverables until Client approves."), .other)
        XCTAssertEqual(FactCheck.bestCategory(for: "Except as stated, all dues and fees are non-refundable."), .payment)
    }

    func testCostlyWordsAreNeverLowRisk() {
        let contract = "Except as stated, all dues and fees are non-refundable. Member may use the pool."
        let attached = FactCheck.attachPassages([
            AnalyzedClause(title: "Dues and fees", quote: "all dues and fees are non-refundable", explanation: "", risk: .low, riskReason: "", category: .payment),
            AnalyzedClause(title: "Pool", quote: "Member may use the pool", explanation: "", risk: .low, riskReason: "", category: .other)
        ], contract: contract).clauses
        XCTAssertEqual(attached.map(\.risk), [.medium, .low])
    }

    func testPassageTakesTheRestOfTheTermUpToTheNextClause() {
        // Sublease scan, 11-30: the Rent words stopped before the late charge.
        let contract = "3. RENT. Subtenant shall pay Subletter $875.00 per month, on the 1st day of each month. Any payment received after the 3rd shall incur a late charge of $50.00 plus $10.00 for each additional day.\n4. SECURITY DEPOSIT. Subtenant shall pay $2,400.00. Subletter shall return the balance only after Landlord has refunded the deposit."
        let attached = FactCheck.attachPassages([
            AnalyzedClause(title: "Rent", quote: "Subtenant shall pay Subletter $875.00 per month", explanation: "", risk: .medium, riskReason: "", category: .payment),
            AnalyzedClause(title: "Security Deposit", quote: "Subtenant shall pay $2,400.00", explanation: "", risk: .low, riskReason: "", category: .payment)
        ], contract: contract).clauses
        XCTAssertTrue(attached[0].quote.hasSuffix("$10.00 for each additional day."), attached[0].quote)
        XCTAssertFalse(attached[0].quote.contains("SECURITY"), attached[0].quote)
        XCTAssertTrue(attached[1].quote.contains("only after Landlord has refunded"), attached[1].quote)
    }

    func testAbbreviationsDontEndSentences() {
        let sentences = FactCheck.sentences("Mail it to P.O. Box 12, Merrow Falls. U.S. law applies to this Agreement.")
        XCTAssertEqual(sentences.first, "Mail it to P.O. Box 12, Merrow Falls.")
    }

    func testBoilerplateWordsAreDropped() {
        let contract = "If any provision of this Agreement is held invalid or unenforceable, the rest remains in effect. Club may charge a $25 fee."
        let attached = FactCheck.attachPassages([
            AnalyzedClause(title: "General", quote: "If any provision of this Agreement is held invalid", explanation: "", risk: .low, riskReason: "", category: .other),
            AnalyzedClause(title: "Fee", quote: "Club may charge a $25 fee", explanation: "", risk: .medium, riskReason: "", category: .payment)
        ], contract: contract).clauses
        XCTAssertEqual(attached.map(\.title), ["Fee"])
    }

    func testDateLabelThatIsTheAnchorIsDropped() {
        let dates = ContractResultMerger.mergeDates([
            SectionDate(label: "Effective Date", value: "fourteen (14) days after the Effective Date", isDeadline: true),
            SectionDate(label: "When it happens", value: "sixty (60) days", isDeadline: true),
            SectionDate(label: "Concepts due", value: "fourteen (14) days after the Effective Date", isDeadline: true)
        ])
        XCTAssertEqual(dates.map(\.label), ["Concepts due"])
    }

    func testNumberedSubItemKeepsItsOwnWordsAndTheRestOfTheTerm() {
        // Graded 11-30: "2.2 …$2,800. CONTRACT PRICE AND ALLOWANCES", and the 18% charge was missing.
        let contract = "2.\nCONTRACT PRICE AND ALLOWANCES\n\n2.1 Owner will pay Contractor $68,400.00.\n\n2.2 The Contract Price includes these allowances: cabinets $14,000; tile $3,200. If Owner's selections exceed an allowance, Owner will pay the difference plus a handling charge of eighteen percent (18%).\n\n3.\nPAYMENT SCHEDULE"
        let attached = FactCheck.attachPassages([
            AnalyzedClause(title: "Allowances", quote: "The Contract Price includes these allowances", explanation: "", risk: .medium, riskReason: "", category: .payment)
        ], contract: contract).clauses
        XCTAssertFalse(attached[0].quote.contains("CONTRACT PRICE AND"), attached[0].quote)
        XCTAssertTrue(attached[0].quote.hasSuffix("eighteen percent (18%)."), attached[0].quote)
    }

    func testDefinedPartiesFillInTheSideTheModelLeftOut() {
        let lease = "This Residential Lease Agreement (this \"Lease\") is made on January 10, 2027, between Ophelia Brandvold (\"Landlord\") and Theo Marchetti and Wen Okonkwo-Reyes (together, \"Tenant\")."
        XCTAssertEqual(FactCheck.definedParties(in: lease).map(\.name), ["Ophelia Brandvold", "Theo Marchetti and Wen Okonkwo-Reyes"])
        let have = [AnalyzedParty(name: "Theo Marchetti and Wen Okonkwo-Reyes", role: "Tenant", obligations: [])]
        XCTAssertEqual(FactCheck.withDefinedParties(have, contract: lease).map(\.name), ["Theo Marchetti and Wen Okonkwo-Reyes", "Ophelia Brandvold"])
        let sublease = "This Sublease Agreement is made April 4, 2027 between Kendra Oyelaran-Pike (\"Subletter\"), tenant under a lease with Glenmarrow Residential Partners (\"Landlord\") (the \"Master Lease\"), and Milo Ashgrove (\"Subtenant\")."
        XCTAssertEqual(FactCheck.definedParties(in: sublease).map(\.name), ["Kendra Oyelaran-Pike", "Glenmarrow Residential Partners", "Milo Ashgrove"])
        let freelance = "This Agreement (the \"Agreement\") is entered into as of January 12, 2027 (the \"Effective Date\") by and between Larkmoor Provisions Co., an Ohio corporation with its principal place of business at 2210 Coldwater Mill Road, Ohio (\"Client\"), and Marisol Ferreira-Haskett (\"Designer\")."
        XCTAssertEqual(FactCheck.definedParties(in: freelance).map(\.name), ["Larkmoor Provisions Co.", "Marisol Ferreira-Haskett"])
    }

    func testEchoLabelKeepsARealDate() {
        let dates = ContractResultMerger.mergeDates([
            SectionDate(label: "When it happens", value: "February 1, 2027", isDeadline: false),
            SectionDate(label: "When it happens", value: "sixty (60) days", isDeadline: true)
        ])
        XCTAssertEqual(dates.map(\.label), ["Date in the contract"])
    }

    func testNonSolicitGetsItsOwnNote() {
        let notes = ClauseGuide.notes(category: "nonCompete", text: "Neither Party will solicit the other's employees for 12 months.")
        XCTAssertFalse(notes[0].contains("earning a living"))
        XCTAssertTrue(ClauseGuide.notes(category: "nonCompete", text: "Employee will not compete or solicit clients.")[0].contains("earning a living"))
    }

    func testOneSidedWordingIsNeverBelowHigh() {
        let contract = "Client may reject any Deliverable in its sole discretion. Landlord will not enter the Premises without notice. Each party shall keep the other's information secret."
        let attached = FactCheck.attachPassages([
            AnalyzedClause(title: "Revisions", quote: "Client may reject any Deliverable in its sole discretion", explanation: "", risk: .medium, riskReason: "", category: .other)
        ], contract: "Client may reject any Deliverable in its sole discretion.").clauses
        XCTAssertEqual(attached.first?.risk, .high)
        XCTAssertFalse(ContractResultMerger.hasOneSidedWords("Landlord will not enter the Premises without notice."))
        XCTAssertTrue(ContractResultMerger.hasOneSidedWords("Provider may suspend the Services with or without notice."))
        XCTAssertTrue(ContractResultMerger.hasOneSidedWords("Member waives any right to a jury trial."))
        XCTAssertFalse(ContractResultMerger.hasOneSidedWords("Nothing in this Lease requires arbitration or waives either party's right to a jury trial."))
        _ = contract
    }

    func testUnreadSectionIsShownAndFiledByItsWording() {
        let part = "18. INDEMNIFICATION\nCustomer will defend, indemnify, and hold harmless Provider from any claim arising from Customer Data, and Provider may control the defense at Customer's cost.\n\n19. GENERAL\nIf any provision is unenforceable, the rest remains in effect and this is the entire agreement."
        let clauses = FactCheck.unreadClauses(from: [part], existing: [])
        XCTAssertEqual(clauses.count, 1)
        XCTAssertEqual(clauses.first?.title, "Indemnification")
        XCTAssertEqual(clauses.first?.category, .indemnification)
        XCTAssertEqual(clauses.first?.risk, .high)
        XCTAssertEqual(clauses.first?.riskReason, FactCheck.unreadNote)
        XCTAssertTrue(clauses.first?.quote.hasPrefix("Customer will defend") == true)
    }

    func testSummaryBoxCopyMergesWithTheFullTerm() {
        let merged = FactCheck.mergeSameTerm([
            AnalyzedClause(title: "Purchase Option at End of Lease Term", quote: "You have an option to purchase.", explanation: "", risk: .medium, riskReason: "", category: .payment),
            AnalyzedClause(title: "Late Charges", quote: "You will pay a late charge.", explanation: "", risk: .medium, riskReason: "", category: .payment),
            AnalyzedClause(title: "Purchase Option", quote: "If you are not in default, you may purchase the Vehicle AS IS for $23,100.00.", explanation: "", risk: .high, riskReason: "", category: .payment),
            AnalyzedClause(title: "Termination", quote: "Either side may end it.", explanation: "", risk: .low, riskReason: "", category: .termination),
            AnalyzedClause(title: "Termination by Provider", quote: "Provider may end it.", explanation: "", risk: .high, riskReason: "", category: .termination)
        ]).clauses
        XCTAssertEqual(merged.map(\.title), ["Purchase Option", "Late Charges", "Termination", "Termination by Provider"])
        XCTAssertEqual(merged[0].risk, .high)
        XCTAssertTrue(merged[0].quote.hasPrefix("You have an option to purchase. … If you are not in default"), merged[0].quote)
    }

    func testTitleThatIsNotInItsWordsTakesTheContractsHeading() {
        let contract = "8.\nGAP WAIVER\n\nIf the Vehicle is stolen and not recovered, or is declared a total loss by your insurer, we will waive the amount by which your early termination balance exceeds the insurance proceeds.\n\n9.\nPAYMENTS\n\nLien waivers will be provided only upon receipt of final payment in full."
        let attached = FactCheck.attachPassages([
            AnalyzedClause(title: "Late Payment Requirement", quote: "If the Vehicle is stolen and not recovered", explanation: "", risk: .medium, riskReason: "", category: .other),
            AnalyzedClause(title: "Lien Waivers on Final Payment", quote: "Lien waivers will be provided only upon receipt", explanation: "", risk: .medium, riskReason: "", category: .payment)
        ], contract: contract).clauses
        XCTAssertEqual(attached.map(\.title), ["Gap Waiver", "Lien Waivers on Final Payment"])
        // A synonym in the title is not a reason to replace it.
        let refund = "8.\nSECURITY DEPOSIT\n\nLandlord will refund the deposit within twenty-one (21) days after Tenant moves out."
        XCTAssertEqual(FactCheck.attachPassages([
            AnalyzedClause(title: "Return of Deposit", quote: "Landlord will refund the deposit", explanation: "", risk: .low, riskReason: "", category: .payment)
        ], contract: refund).clauses.first?.title, "Return of Deposit")
        XCTAssertEqual(FactCheck.titleSupport("Late Payment Requirement", in: "Lien waivers will be provided only upon receipt of final payment in full.").matched, 1)
    }

    func testLongContractsKeepEveryRiskyClause() {
        // Real terms of service, 11-30: 68–80 clauses came back and only the first 40 were kept.
        var clauses = (0..<70).map { AnalyzedClause(title: "Low \($0)", quote: "words \($0)", explanation: "", risk: .low, riskReason: "", category: .other) }
        clauses += (0..<20).map { AnalyzedClause(title: "High \($0)", quote: "risky \($0)", explanation: "", risk: .high, riskReason: "", category: .liability) }
        let capped = ContractResultMerger.capClauses(clauses)
        XCTAssertEqual(capped.count, 60)
        XCTAssertEqual(capped.filter { $0.risk == .high }.count, 20)
        XCTAssertEqual(capped.first?.title, "Low 0")
        XCTAssertEqual(ContractResultMerger.mergeClauses(clauses).count, 90)
    }

    func testListAfterAColonComesWithItsClause() {
        let contract = "25. PENALTIES\nIf the Tenant fails to report, the Landlord may impose the following penalties:\na. Require the Tenant to pay the higher, HUD-approved market rent for the unit.\nb. Implement any increase in rent without the 30-day notice.\n26. NEXT\nThe Tenant agrees to something else entirely here."
        let attached = FactCheck.attachPassages([
            AnalyzedClause(title: "Penalties", quote: "the Landlord may impose the following penalties", explanation: "", risk: .high, riskReason: "", category: .penalty)
        ], contract: contract).clauses
        XCTAssertTrue(attached[0].quote.contains("market rent"), attached[0].quote)
        XCTAssertTrue(attached[0].quote.contains("without the 30-day notice"), attached[0].quote)
        XCTAssertFalse(attached[0].quote.contains("something else"), attached[0].quote)
    }

    func testBlanksAreCalledOut() {
        XCTAssertEqual(ContractResultMerger.blankCount(in: "Rent: $______ per month. Deposit: $________."), 2)
        XCTAssertTrue(ClauseGuide.notes(category: "payment", text: "The Tenant agrees to pay $______ per month.").contains { $0.contains("blank") })
        XCTAssertTrue(ContractResultMerger.factSummary(documentType: .lease, clauses: [AnalyzedClause(title: "Rent", quote: "x", explanation: "", risk: .low, riskReason: "", category: .payment)], dateCount: 0, reader: "the Tenant", blanks: 2).contains("2 blanks"))
    }

    func testPromptEchoQuoteFallsBackToTheTitle() {
        let contract = "Whenever damage is caused by carelessness, misuse, or neglect on the part of the Tenant, the Tenant agrees to pay the cost of all repairs within 30 days."
        let attached = FactCheck.attachPassages([
            AnalyzedClause(title: "Damage repairs cost Tenant", quote: "the sentence that states it, copied word for word", explanation: "", risk: .high, riskReason: "", category: .liability)
        ], contract: contract).clauses
        XCTAssertEqual(attached.count, 1)
    }

    func testListItemsReturnedAsClausesGoUnderTheirIntro() {
        let contract = "23. TERMINATION\nThe Landlord may terminate this Agreement for the following reasons:\na. The Tenant's material noncompliance with the terms of this Agreement;\nb. Drug related criminal activity engaged in on or near the premises.\n24. NEXT\nThe Tenant agrees to something else entirely here."
        let attached = FactCheck.attachPassages([
            AnalyzedClause(title: "Termination by Landlord", quote: "The Landlord may terminate this Agreement for the following reasons", explanation: "", risk: .medium, riskReason: "", category: .termination),
            AnalyzedClause(title: "Material noncompliance", quote: "The Tenant's material noncompliance with the terms", explanation: "", risk: .high, riskReason: "", category: .termination),
            AnalyzedClause(title: "Drug activity", quote: "Drug related criminal activity engaged in", explanation: "", risk: .high, riskReason: "", category: .termination)
        ], contract: contract).clauses
        XCTAssertEqual(attached.map(\.title), ["Termination by Landlord"])
        XCTAssertEqual(attached[0].risk, .high)
        XCTAssertTrue(attached[0].quote.contains("Drug related"), attached[0].quote)
    }

    func testInjuryIsNotAJury() {
        // Graded 11-30: the gym's negligence release was removed as "jury in title".
        XCTAssertNil(FactCheck.unsupportedTopic(in: "Member assumes risk of injury", evidence: "Member assumes all risks of injury, illness, and death."))
        XCTAssertNotNil(FactCheck.unsupportedTopic(in: "Jury trial waiver", evidence: "Rent is due on the 1st."))
    }

    func testShortRepeatedLineIsKept() {
        let text = "required by paragraph 12 of this\nAgreement.\nThe Landlord may act.\nthe terms of this\nAgreement.\nMore words follow here now.\nform HUD-90105-A (12/2007) page footer\nNext sentence here.\nform HUD-90105-A (12/2007) page footer\nLast one."
        let out = FactCheck.unwrapped(text)
        XCTAssertEqual(out.components(separatedBy: "Agreement.").count - 1, 2, out)
        XCTAssertEqual(out.components(separatedBy: "page footer").count - 1, 1, out)
    }

    func testOrphanListItemGoesBackToItsIntroAndNextSectionIsNotAnItem() {
        let contract = "21. DAMAGES\nThe Tenant agrees to pay for the following when damage is caused by carelessness:\na. The cost of all repairs, within 30 days after receipt of the Landlord's demand;\nb. Rent for the period the unit is damaged whether or not the unit is habitable.\n22. Hazards\nThe Tenant shall not undertake any hazardous acts or do anything that will increase the project's insurance premiums."
        let attached = FactCheck.attachPassages([
            AnalyzedClause(title: "Repair costs", quote: "The cost of all repairs, within 30 days after receipt", explanation: "", risk: .high, riskReason: "", category: .payment)
        ], contract: contract).clauses
        XCTAssertEqual(attached.count, 1)
        XCTAssertTrue(attached[0].quote.hasPrefix("The Tenant agrees to pay for the following"), attached[0].quote)
        XCTAssertTrue(attached[0].quote.contains("whether or not the unit is habitable"), attached[0].quote)
        XCTAssertFalse(attached[0].quote.contains("Hazards"), attached[0].quote)
    }

    func testEchoTitleAndGuessedSentenceAreNeverHigh() {
        let contract = "The charges discussed in this paragraph are in addition to the regular monthly rent payable by the Tenant under this Agreement."
        let dropped = FactCheck.attachPassages([
            AnalyzedClause(title: "When it happens", quote: "the sentence that states it, copied word for word", explanation: "", risk: .high, riskReason: "", category: .payment)
        ], contract: contract).clauses
        XCTAssertTrue(dropped.isEmpty)
        let guessed = FactCheck.attachPassages([
            AnalyzedClause(title: "Charges in addition to monthly rent", quote: "copied word for word", explanation: "", risk: .high, riskReason: "", category: .payment)
        ], contract: contract).clauses
        XCTAssertEqual(guessed.first?.risk, .medium)
    }

    func testUnlabeledClauseLineIsParsed() {
        let reply = "6.1 Three-Day Right to Cancel. Member may cancel this Agreement within three (3) business days after signing by delivering written notice to the Home Club. | low | Cancellation | the sentence that states it, copied word for word"
        let clauses = PlainTextFormat.parseSection(reply).clauses
        XCTAssertEqual(clauses.count, 1)
        XCTAssertEqual(clauses.first?.title, "Cancellation")
        XCTAssertTrue(clauses.first?.quote.hasPrefix("6.1 Three-Day") == true)
    }

    func testDutyOnTheOtherSideIsNotHigh() {
        let tenant = SignerPerspective(signer: "Tenant", otherSide: "Landlord", candidates: ["Tenant", "Landlord"])
        XCTAssertTrue(FactCheck.protectsSigner("The Landlord agrees to give the Tenant written notice of any change at least 30 days before it takes effect.", perspective: tenant))
        XCTAssertFalse(FactCheck.protectsSigner("The Landlord may terminate this Agreement and the Tenant shall vacate.", perspective: tenant))
        XCTAssertFalse(FactCheck.protectsSigner("The Landlord shall keep the deposit and the Tenant must pay the cost of repairs.", perspective: tenant))
        XCTAssertFalse(FactCheck.protectsSigner("The Landlord may enter the unit at any time.", perspective: tenant))
        XCTAssertFalse(FactCheck.protectsSigner("The Landlord agrees to give notice.", perspective: .unknown))
        let contract = "The Landlord agrees to give the Tenant written notice of any change at least 30 days before it takes effect."
        let attached = FactCheck.attachPassages([
            AnalyzedClause(title: "Notice of changes", quote: "The Landlord agrees to give the Tenant written notice", explanation: "", risk: .high, riskReason: "", category: .other)
        ], contract: contract, perspective: tenant).clauses
        XCTAssertEqual(attached.first?.risk, .medium)
    }

    func testPartyListIsTidy() {
        func party(_ name: String, _ role: String = "") -> AnalyzedParty { AnalyzedParty(name: name, role: role, obligations: []) }
        let customer = SignerPerspective(signer: "Customer", otherSide: "GitHub", candidates: [])
        XCTAssertEqual(FactCheck.tidyParties([party("GitHub"), party("GitHub and our Affiliates")], perspective: customer).map(\.name), ["GitHub", "You"])
        let tenant = SignerPerspective(signer: "Tenant", otherSide: "Landlord", candidates: [])
        XCTAssertEqual(FactCheck.tidyParties([party("Theo Marchetti and Wen Okonkwo-Reyes", "Tenant"), party("Ophelia Brandvold", "Landlord"), party("Theo Marchetti", "Tenant"), party("Wen Okonkwo-Reyes", "Tenant")], perspective: tenant).map(\.name),
                       ["Ophelia Brandvold", "Theo Marchetti", "Wen Okonkwo-Reyes"])
        XCTAssertEqual(FactCheck.tidyParties([party("U.S. Department of Housing and Urban Development", "Landlord"), party("HUD", "Landlord"), party("HUD–90105–A"), party("Owner of the project", "Owner")], perspective: tenant).map(\.name),
                       ["Owner of the project", "You"])
    }

    func testSameTitleDifferentWordsAreBothKept() {
        let merged = ContractResultMerger.mergeClauses([
            AnalyzedClause(title: "Penalties and Fees", quote: "The Landlord may collect a fee of $5 on the 6th day of the month.", explanation: "", risk: .medium, riskReason: "", category: .penalty),
            AnalyzedClause(title: "Penalties and Fees", quote: "Knowingly giving the Landlord false information is cause for termination.", explanation: "", risk: .high, riskReason: "", category: .penalty),
            AnalyzedClause(title: "Penalties and Fees", quote: "The Landlord may collect a fee of $5 on the 6th day of the month.", explanation: "", risk: .high, riskReason: "", category: .penalty)
        ])
        XCTAssertEqual(merged.count, 2)
        XCTAssertTrue(merged[0].quote.contains("$5"))
        XCTAssertEqual(merged[0].risk, .high)
    }

    func testQuoteGoesToTheSentenceItMatchesFurthest() {
        let sentences = ["The Receiving Party may disclose Confidential Information to its employees who need to know it.",
                         "The Receiving Party may disclose Confidential Information to the extent required by law, subpoena or court order."]
        let found = FactCheck.locatedPassage(for: "The Receiving Party may disclose Confidential Information to the extent required by law", in: sentences)
        XCTAssertEqual(found?.start, 1)
    }

    func testFarApartTermsAreNotStitched() {
        let filler = String(repeating: "Other words fill the space between the two sections of this lease. ", count: 40)
        let contract = "The Tenant agrees to pay rent of $500 due on the first day of the month. " + filler + "The Landlord may raise the rent amount after a recertification of income."
        let merged = FactCheck.mergeSameTerm([
            AnalyzedClause(title: "Rent amount", quote: "The Tenant agrees to pay rent of $500 due on the first day of the month.", explanation: "", risk: .medium, riskReason: "", category: .payment),
            AnalyzedClause(title: "Rent amount change", quote: "The Landlord may raise the rent amount after a recertification of income.", explanation: "", risk: .medium, riskReason: "", category: .payment)
        ], contract: contract).clauses
        XCTAssertEqual(merged.count, 2)
    }

    func testGoverningLawIsKeptAndDeleteRightIsNotAProtection() {
        XCTAssertFalse(FactCheck.isBoilerplate("Governing Law"))
        let customer = SignerPerspective(signer: "Customer", otherSide: "Provider", candidates: [])
        XCTAssertFalse(FactCheck.protectsSigner("Provider shall have no obligation to maintain Customer Data and may, without further notice, permanently delete it.", perspective: customer))
        let tenant = SignerPerspective(signer: "Tenant", otherSide: "Landlord", candidates: [])
        XCTAssertTrue(FactCheck.protectsSigner("The Landlord may not enter the unit unless the Landlord gives two days of written warning first.", perspective: tenant))
    }

    func testParserKeepsWhatTheModelActuallyWrites() {
        // All three seen on real contracts, 11-30.
        let echo = PlainTextFormat.parseSection("CLAUSE: liability | high | Damage | the sentence that states it, copied word for word: If the unit is damaged by fire the Tenant will be responsible for rent.").clauses
        XCTAssertTrue(echo.first?.quote.hasPrefix("If the unit is damaged") == true)
        let nextLine = PlainTextFormat.parseSection("CLAUSE: confidentiality | low | Disclosures Required by Law\nThe Receiving Party may disclose Confidential Information to the extent required by law.").clauses
        XCTAssertTrue(nextLine.first?.quote.hasPrefix("The Receiving Party may disclose") == true)
        let party = PlainTextFormat.parseSection("PARTY: Tenant | tenant | low | Damages | Whenever damage is caused by carelessness the Tenant agrees to pay the cost of all repairs.")
        XCTAssertEqual(party.clauses.count, 1)
        XCTAssertTrue(party.parties.isEmpty)
    }

    func testCapKeepsVenueOverDefinitions() {
        var clauses = (0..<70).map { AnalyzedClause(title: "Def \($0)", quote: "The \"Term \($0)\" means something defined here for the purposes of this page.", explanation: "", risk: .low, riskReason: "", category: .other) }
        clauses.append(AnalyzedClause(title: "Venue", quote: "Any dispute will be heard only in the courts located in San Francisco, California.", explanation: "", risk: .low, riskReason: "", category: .disputeResolution))
        XCTAssertEqual(ContractResultMerger.capClauses(clauses).last?.title, "Venue")
    }

    func testBanOnTheOtherSideIsAProtection() {
        let tenant = SignerPerspective(signer: "Tenant", otherSide: "Landlord", candidates: [])
        XCTAssertTrue(FactCheck.protectsSigner("The Landlord may not consider any increase in the earned income of the family when it sets the rent.", perspective: tenant))
        XCTAssertFalse(FactCheck.protectsSigner("The Landlord may not accept rent late and the Tenant must pay a charge.", perspective: tenant))
        XCTAssertFalse(FactCheck.isBoilerplate("Amendments"))
    }

    func testMoreReplyShapes() {
        let risk = PlainTextFormat.parseSection("CLAUSE: indemnification | risk: medium | Customer Indemnity | Customer shall defend and indemnify Provider against any claim arising from Customer Data.").clauses
        XCTAssertEqual(risk.first?.risk, .medium)
        let comma = PlainTextFormat.parseSection("CLAUSE: disputeResolution | high | Arbitration | the sentence that states it, copied word for word, \"For all disputes you and we agree to binding arbitration instead of court.\"").clauses
        XCTAssertTrue(comma.first?.quote.hasPrefix("For all disputes") == true, comma.first?.quote ?? "nil")
        let echoThenLine = PlainTextFormat.parseSection("CLAUSE: payment | medium | Rent | the sentence that states it, copied word for word\nThe Tenant agrees to pay the rent on the first day of each month.").clauses
        XCTAssertTrue(echoThenLine.first?.quote.hasPrefix("The Tenant agrees to pay") == true, echoThenLine.first?.quote ?? "nil")
    }

    func testQuoteAcrossAListBreakIsFound() {
        let sentences = FactCheck.sentences("Whenever damage is caused by carelessness, the Tenant agrees to pay:\na. The cost of all repairs within 30 days;\nb. Rent for the period the unit is damaged.")
        XCTAssertNotNil(FactCheck.locatedPassage(for: "the Tenant agrees to pay: a. The cost of all repairs within 30 days", in: sentences))
    }

    func testLastSmallParserAndCapCases() {
        let party = PlainTextFormat.parseSection("PARTY: CUSTOMER | Indemnification | high | Customer shall defend, indemnify and hold harmless Provider from any claim arising from Customer Data.")
        XCTAssertEqual(party.clauses.count, 1)
        XCTAssertTrue(party.clauses.first?.quote.hasPrefix("Customer shall defend") == true)
        // Low clauses keep room even when 60 high and medium ones exist.
        var clauses = (0..<62).map { AnalyzedClause(title: "High \($0)", quote: "risky words number \($0) in this long contract for the test here", explanation: "", risk: .high, riskReason: "", category: .liability) }
        clauses.append(AnalyzedClause(title: "Deposit refund", quote: "The Landlord will refund the deposit within 30 days after the Tenant moves out of the unit.", explanation: "", risk: .low, riskReason: "", category: .payment))
        XCTAssertTrue(ContractResultMerger.capClauses(clauses).contains { $0.title == "Deposit refund" })
        XCTAssertEqual(FactCheck.neutralTitle(for: "4. Disclosures Required by Law The Receiving Party may disclose", category: .other), "Disclosures Required by Law The Receiving…")
        XCTAssertNil(FactCheck.headingTitle(before: 1, in: ["; 24 C.F.R", "The Tenant agrees to the rules."]))
    }
}
