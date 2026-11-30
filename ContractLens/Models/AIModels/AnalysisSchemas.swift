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

// MARK: - One section of the contract
// The model finds and rates clauses; it no longer explains them. On an iPhone, about 1 in 3 of
// its plain-English sentences got who, may/must, or a number wrong, while its quotes were real
// contract words every time. The app shows those words, highlighted, with its own notes.

@Generable
struct SectionAnalysisOutput {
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

    @Guide(description: "The sentence that states this term, copied word for word from the text above")
    var quote: String

    var category: AIClauseCategory

    @Guide(description: "Risk to the reader: high only if it favors the other side and can cost the reader a lot; low for standard, protective, or mutual terms")
    var risk: AIRisk
}

@Generable
struct SectionParty {
    @Guide(description: "Name of the person or organization as written")
    var name: String

    @Guide(description: "Role, using the word this contract uses for this party")
    var role: String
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
