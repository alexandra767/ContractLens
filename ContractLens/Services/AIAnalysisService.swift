import Foundation
import SwiftData

/// Runs the on-device analysis and saves the result to SwiftData.
@Observable @MainActor
final class AIAnalysisService {

    private(set) var progress = AnalysisProgress(message: "", fraction: 0, clausesFound: 0)
    private let engine = ContractAnalysisEngine()

    func prewarm() {
        engine.prewarm()
    }

    func reset() {
        progress = AnalysisProgress(message: "", fraction: 0, clausesFound: 0)
    }

    /// Analyzes the document and replaces any previous analysis.
    @discardableResult
    func analyzeDocument(_ document: LegalDocument, signerRole: String? = nil, modelContext: ModelContext) async throws -> ContractAnalysisResult {
        let result = try await engine.analyze(text: document.rawText, signerRole: signerRole) { [weak self] update in
            self?.progress = update
        }
        if Task.isCancelled { throw ContractAnalysisError.cancelled }
        try Self.save(result, to: document, in: modelContext)
        progress = AnalysisProgress(message: "Done", fraction: 1, clausesFound: result.clauses.count)
        return result
    }

    // MARK: - Saving

    static func save(_ result: ContractAnalysisResult, to document: LegalDocument, in context: ModelContext) throws {
        // Remove the old analysis first. Re-analyzing used to add a second set of clauses
        // next to the first and leave the old analysis behind as an orphan.
        if let old = document.analysis {
            document.analysis = nil
            context.delete(old)
        }
        for clause in document.clauses ?? [] {
            context.delete(clause)
        }
        document.clauses = []

        document.documentType = DocumentType(result.documentType)
        let newTitle = result.title.trimmed
        if !newTitle.isEmpty, AppConstants.placeholderTitles.contains(document.title) {
            document.title = String(newTitle.prefix(80))
        }

        let partyInfos = result.parties.map { PartyInfo(name: $0.name, role: $0.role, obligations: $0.obligations) }
        let obligationInfos = result.parties.flatMap { party in
            party.obligations.map { ObligationInfo(party: party.name, description: $0, isRecurring: false) }
        }
        let dateInfos = result.dates.map { KeyDateInfo(label: $0.label, dateString: $0.value, isDeadline: $0.isDeadline) }

        let analysis = DocumentAnalysis(
            plainEnglishSummary: result.summary,
            overallRiskLevel: RiskLevel(result.riskLevel),
            riskScore: result.riskScore,
            partiesJSON: encode(partyInfos),
            keyDatesJSON: encode(dateInfos),
            obligationsJSON: encode(obligationInfos),
            riskExplanation: result.riskExplanation,
            topConcernsJSON: encode(result.topConcerns),
            positiveAspectsJSON: encode(result.positiveAspects),
            questionsJSON: encode(result.questionsToAsk),
            signerRole: result.signerRole,
            document: document
        )
        context.insert(analysis)
        document.analysis = analysis

        var clauses: [ContractClause] = []
        for (index, clause) in result.clauses.enumerated() {
            let contractClause = ContractClause(
                title: clause.title,
                originalText: clause.quote,
                // The app shows the contract's words plus its own "What to Check" notes; the notes are
                // also saved here so an older version of the app on another device still shows text.
                plainEnglishExplanation: ClauseGuide.notes(category: String(describing: clause.category), text: clause.title + " " + clause.quote).joined(separator: " "),
                riskLevel: RiskLevel(clause.risk),
                riskReason: clause.riskReason,
                category: ClauseCategory(clause.category),
                sortOrder: index,
                document: document
            )
            context.insert(contractClause)
            clauses.append(contractClause)
        }
        document.clauses = clauses
        document.dateModified = Date()
        try context.save()
    }

    private static func encode<T: Encodable>(_ value: T) -> String {
        (try? String(data: JSONEncoder().encode(value), encoding: .utf8)) ?? "[]"
    }
}

// MARK: - AI enum → stored enum

extension RiskLevel {
    init(_ risk: AIRisk) {
        switch risk {
        case .low: self = .low
        case .medium: self = .medium
        case .high: self = .high
        }
    }
}

extension ClauseCategory {
    init(_ category: AIClauseCategory) {
        switch category {
        case .autoRenewal: self = .autoRenewal
        case .termination: self = .termination
        case .penalty: self = .penalty
        case .nonCompete: self = .nonCompete
        case .liability: self = .liability
        case .indemnification: self = .indemnification
        case .confidentiality: self = .confidentiality
        case .intellectualProperty: self = .intellectualProperty
        case .disputeResolution: self = .disputeResolution
        case .payment: self = .payment
        case .other: self = .other
        }
    }
}

extension DocumentType {
    init(_ type: AIDocumentType) {
        switch type {
        case .lease: self = .lease
        case .employment: self = .employment
        case .nda: self = .nda
        case .freelance: self = .freelance
        case .service: self = .service
        case .other: self = .other
        }
    }

    var displayName: String {
        switch self {
        case .lease: return "Lease"
        case .employment: return "Employment"
        case .nda: return "NDA"
        case .freelance: return "Freelance"
        case .service: return "Service"
        case .other: return "Other"
        }
    }
}
