import Foundation
import FoundationModels

// Structured outputs for Apple's on-device model.
// Enums (instead of free-text strings) guarantee the model can only answer
// with values the app understands — "High" vs "high" can no longer turn a
// high-risk clause into a medium one.

@Generable
enum AIRisk: Equatable {
    case low
    case medium
    case high
}

@Generable
enum AIClauseCategory: Equatable {
    case autoRenewal
    case termination
    case penalty
    case nonCompete
    case liability
    case indemnification
    case confidentiality
    case intellectualProperty
    case disputeResolution
    case payment
    case other
}

@Generable
enum AIDocumentType: Equatable {
    case lease
    case employment
    case nda
    case freelance
    case service
    case other
}

// MARK: - Pass 1: one section of the contract

@Generable
struct SectionAnalysisOutput {
    @Guide(description: "One or two sentences on what this section of the contract covers")
    var sectionSummary: String

    @Guide(description: "The clauses in this section that most affect the signer's money, rights, or obligations. Go through the section in order from its first line. Skip boilerplate.", .maximumCount(5))
    var clauses: [SectionClause]

    @Guide(description: "People or organizations named in this section", .maximumCount(4))
    var parties: [SectionParty]

    @Guide(description: "Dates, deadlines, notice periods, and time limits stated in this section", .maximumCount(5))
    var dates: [SectionDate]
}

@Generable
struct SectionClause {
    @Guide(description: "Short title, 2 to 6 words")
    var title: String

    @Guide(description: "A short exact quote from the contract, at most 30 words")
    var quote: String

    @Guide(description: "What this clause means for the signer, in one or two plain-English sentences")
    var explanation: String

    @Guide(description: "How risky this clause is for the person signing")
    var risk: AIRisk

    @Guide(description: "One sentence on why it has this risk level")
    var riskReason: String

    var category: AIClauseCategory
}

@Generable
struct SectionParty {
    @Guide(description: "Name of the person or organization as written")
    var name: String

    @Guide(description: "Role, for example Landlord, Tenant, Employer, Employee, Client, Contractor")
    var role: String

    @Guide(description: "This party's main obligations in this section, in one sentence")
    var obligations: String
}

@Generable
struct SectionDate {
    @Guide(description: "What the date is, for example Lease Start, Rent Due, Notice Period")
    var label: String

    @Guide(description: "The date or time period exactly as stated in the contract")
    var value: String

    @Guide(description: "True only if the signer must do something by this date or within this period, such as pay, give notice, or move out")
    var isDeadline: Bool
}

// MARK: - Pass 2: the whole contract

@Generable
struct OverallAssessmentOutput {
    @Guide(description: "A short descriptive title for this document, 2 to 6 words, for example Apartment Lease - 12 Months")
    var title: String

    var documentType: AIDocumentType

    @Guide(description: "A plain-English summary in 3 to 5 sentences for someone with no legal training")
    var summary: String

    @Guide(description: "Overall risk to the signer from 0 (no risk) to 100 (extreme risk)", .range(0...100))
    var riskScore: Int

    @Guide(description: "Two or three sentences explaining the overall risk")
    var riskExplanation: String

    @Guide(description: "The biggest concerns or red flags for the signer, one sentence each", .maximumCount(3))
    var topConcerns: [String]

    @Guide(description: "Protections or fair terms that favor the signer, one sentence each", .maximumCount(3))
    var positiveAspects: [String]

    @Guide(description: "Practical questions the signer could ask the other party before signing, one sentence each", .maximumCount(5))
    var questionsToAsk: [String]
}
