import Foundation
import FoundationModels

// MARK: - Results (plain values, no SwiftData, so the engine can be tested on its own)

struct AnalyzedClause: Equatable, Sendable {
    var title: String
    var quote: String
    var explanation: String
    var risk: AIRisk
    var riskReason: String
    var category: AIClauseCategory
}

struct AnalyzedParty: Equatable, Sendable {
    var name: String
    var role: String
    var obligations: [String]
}

struct AnalyzedDate: Equatable, Sendable {
    var label: String
    var value: String
    var isDeadline: Bool
}

struct ContractAnalysisResult: Sendable {
    var title: String
    var documentType: AIDocumentType
    var summary: String
    var riskScore: Int
    var riskLevel: AIRisk
    var riskExplanation: String
    var topConcerns: [String]
    var positiveAspects: [String]
    var questionsToAsk: [String]
    var parties: [AnalyzedParty]
    var dates: [AnalyzedDate]
    var clauses: [AnalyzedClause]
    var sectionsAnalyzed: Int
    var sectionsSkipped: Int
}

struct AnalysisProgress: Sendable, Equatable {
    var message: String
    var fraction: Double
    var clausesFound: Int
}

enum ContractAnalysisError: LocalizedError, Equatable {
    case emptyText
    case modelUnavailable
    case unsupportedLanguage
    case nothingAnalyzed
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .emptyText:
            return "This document has no readable text. Try scanning it again in good light, or import the original PDF."
        case .modelUnavailable:
            return "Apple Intelligence isn't ready on this device right now. Make sure it's turned on in Settings → Apple Intelligence & Siri, then try again."
        case .unsupportedLanguage:
            return "This document's language isn't supported by Apple Intelligence yet."
        case .nothingAnalyzed:
            return "Apple Intelligence couldn't read any part of this document. Try a clearer scan or the original PDF."
        case .cancelled:
            return "Analysis was cancelled."
        case .failed:
            // The technical detail goes to the debug log only; people see what to do next.
            return "Apple Intelligence couldn't finish reading this document. This can happen while it's updating or busy. Keep your device on Wi-Fi and charging for a few minutes, then tap Try Again."
        }
    }
}

// MARK: - Engine

/// Reads a contract with Apple's on-device model in two passes:
///   1. every section of the contract, sized to fit the model's context window
///      (4,096 tokens on iOS 26 — the old version sent up to 12,000 characters at
///      once and failed on most real contracts), then
///   2. one overall assessment built from the notes of every section, so nothing
///      after page 3 is ignored.
@MainActor
struct ContractAnalysisEngine {

    /// Lets tests and the Mac harness force a smaller context (e.g. 4096 on a Mac whose model has 8192).
    var contextSizeOverride: Int?
    var model: SystemLanguageModel = .default

    static let instructions = """
        You help people who are not lawyers understand a contract before they sign it. \
        The person using this app is the one signing, for example the tenant, employee, \
        contractor, or customer. Use only the contract text you are given and never invent \
        terms that are not in it. Write in plain, everyday English. Judge risk from the \
        signer's point of view: high means one-sided, unusual, or costly terms such as \
        automatic renewals, large penalties, broad liability, or giving up rights; medium \
        means terms worth negotiating or watching; low means standard, fair terms. \
        Always include clauses about money, fees, deposits, penalties, renewal, ending the \
        contract, liability, indemnification, disputes, or giving up rights. \
        This is general information, not legal advice.
        """

    // Token reserves for the model's answer (it shares the context window with the prompt).
    static let sectionOutputReserve = 1_200
    static let overallOutputReserve = 1_000
    /// Small sections read better. In testing, a 6,500-character section made the model skip
    /// its first half (auto-renewal, late fee and deposit clauses), and ~1,900-character
    /// sections of a job offer still dropped the non-compete and IP clauses. ~1,100 characters
    /// caught every clause in both test contracts.
    static let maxSectionInputTokens = 400
    static let minSectionInputTokens = 250
    /// A final section shorter than this (often just the signature block) is read together with
    /// the one before it; alone it produced junk "clauses" like "Accepted" and "Date".
    static let minTailCharacters = 400

    /// Optional diagnostics hook (tests and the Mac harness print through it).
    static var debugLog: ((String) -> Void)?

    init(contextSizeOverride: Int? = nil, model: SystemLanguageModel = .default) {
        self.contextSizeOverride = contextSizeOverride
        self.model = model
    }

    var contextSize: Int { contextSizeOverride ?? model.contextSize }

    /// Loads the model ahead of time so the first section starts faster.
    func prewarm() {
        guard model.isAvailable else { return }
        LanguageModelSession(model: model, instructions: Self.instructions).prewarm()
    }

    func analyze(
        text rawText: String,
        onProgress: (AnalysisProgress) -> Void = { _ in }
    ) async throws -> ContractAnalysisResult {
        let text = ContractTextSplitter.normalize(rawText)
        guard text.count >= 20 else { throw ContractAnalysisError.emptyText }
        guard model.isAvailable else { throw ContractAnalysisError.modelUnavailable }

        onProgress(AnalysisProgress(message: "Preparing your document…", fraction: 0.02, clausesFound: 0))

        // 1. Size the sections to the model's real budget.
        let ratio = await charsPerToken(sample: String(text.prefix(6_000)))
        let budget = await sectionInputBudget()
        let maxChars = max(700, Int(Double(budget.target) * ratio * 0.95))
        var sections = ContractTextSplitter.split(text, maxChars: maxChars)
        sections = ContractTextSplitter.absorbTinyTail(sections, minChars: Self.minTailCharacters)
        sections = await enforceTokenLimit(sections, budget: budget.hardLimit)

        // 2. Read every section.
        var notes: [SectionAnalysisOutput] = []
        var skipped = 0
        var lastFailure: String?
        let total = sections.count
        for (index, section) in sections.enumerated() {
            try checkCancelled()
            let clausesSoFar = notes.reduce(0) { $0 + $1.clauses.count }
            onProgress(AnalysisProgress(
                message: total == 1 ? "Reading your contract…" : "Reading section \(index + 1) of \(total)…",
                fraction: 0.05 + 0.80 * Double(index) / Double(total),
                clausesFound: clausesSoFar
            ))
            let outcome = try await analyzeSection(section, label: "Section \(index + 1) of \(total)", depth: 0)
            notes.append(contentsOf: outcome.outputs)
            skipped += outcome.skipped
            if let failure = outcome.failure { lastFailure = failure }
            // The model says it's available but every request fails (seen while its files were
            // out of date): stop after two sections instead of grinding through the whole document.
            if notes.isEmpty, index >= 1, let lastFailure, lastFailure != "safety filter" {
                Self.debugLog?("stopping early, model keeps failing: \(lastFailure)")
                throw ContractAnalysisError.failed(lastFailure)
            }
        }
        guard !notes.isEmpty else {
            if let lastFailure { throw ContractAnalysisError.failed(lastFailure) }
            throw ContractAnalysisError.nothingAnalyzed
        }

        let clauses = ContractResultMerger.mergeClauses(notes.flatMap(\.clauses).map(AnalyzedClause.init))
        let parties = ContractResultMerger.mergeParties(notes.flatMap(\.parties))
        let dates = ContractResultMerger.mergeDates(notes.flatMap(\.dates))

        // 3. Whole-contract assessment from the section notes.
        try checkCancelled()
        onProgress(AnalysisProgress(message: "Scoring overall risk…", fraction: 0.88, clausesFound: clauses.count))
        let overall = try await assessOverall(
            opening: String(text.prefix(900)),
            notes: notes,
            clauses: clauses,
            parties: parties
        )

        let clauseScore = ContractResultMerger.clauseRiskScore(clauses)
        let score = ContractResultMerger.blendedScore(modelScore: overall?.riskScore, clauseScore: clauseScore)
        onProgress(AnalysisProgress(message: "Saving results…", fraction: 0.97, clausesFound: clauses.count))

        let fallbackConcerns = clauses.filter { $0.risk == .high }.prefix(3).map { "\($0.title): \($0.riskReason)" }
        let opening = String(text.prefix(600))
        var documentType = overall?.documentType ?? .other
        if documentType == .other { documentType = PlainTextFormat.documentType(from: opening) }
        var title = overall?.title.trimmed ?? ""
        if title.isEmpty { title = PlainTextFormat.headingTitle(in: text) }
        return ContractAnalysisResult(
            title: title,
            documentType: documentType,
            summary: overall?.summary.trimmed
                ?? notes.prefix(4).map(\.sectionSummary).joined(separator: " "),
            riskScore: score,
            riskLevel: ContractResultMerger.riskLevel(forScore: score),
            riskExplanation: overall?.riskExplanation.trimmed ?? "",
            topConcerns: ContractResultMerger.cleanList(overall?.topConcerns ?? Array(fallbackConcerns), limit: 3),
            positiveAspects: ContractResultMerger.cleanList(overall?.positiveAspects ?? [], limit: 3),
            questionsToAsk: ContractResultMerger.cleanList(overall?.questionsToAsk ?? [], limit: 5),
            parties: parties,
            dates: dates,
            clauses: clauses,
            sectionsAnalyzed: total - min(skipped, total),
            sectionsSkipped: min(skipped, total)
        )
    }

    // MARK: - Sections

    private struct SectionOutcome {
        var outputs: [SectionAnalysisOutput] = []
        var skipped = 0
        var failure: String?
    }

    private func analyzeSection(_ text: String, label: String, depth: Int) async throws -> SectionOutcome {
        var attempt = 0
        while true {
            try checkCancelled()
            do {
                let session = LanguageModelSession(model: model, instructions: Self.instructions)
                let prompt = "\(label) of the contract:\n\n\(text)"
                let response = try await session.respond(
                    to: prompt,
                    generating: SectionAnalysisOutput.self,
                    options: GenerationOptions(temperature: 0.3)
                )
                return SectionOutcome(outputs: [response.content])
            } catch {
                switch FoundationModelErrorKind(error) {
                case .cancelled:
                    throw ContractAnalysisError.cancelled
                case .guardrail:
                    // Apple's safety filter trips unpredictably on legal wording ("injury",
                    // "death", "criminal acts"). Try once more, then the plain-text mode that
                    // Apple allows for transforming the person's own document.
                    if attempt < 1 { attempt += 1; continue }
                    if let fallback = await plainSection(text, label: label) {
                        return SectionOutcome(outputs: [fallback])
                    }
                    Self.debugLog?("section skipped after fallback: \(error)")
                    return SectionOutcome(skipped: 1, failure: "safety filter")
                case .contextOverflow where depth < 3 && text.count > 300:
                    // Too long after all — split it and read the halves.
                    var outcome = SectionOutcome()
                    let halves = ContractTextSplitter.split(text, maxChars: text.count / 2 + 40)
                    for half in halves {
                        let part = try await analyzeSection(half, label: label, depth: depth + 1)
                        outcome.outputs += part.outputs
                        outcome.skipped += part.skipped
                        outcome.failure = part.failure ?? outcome.failure
                    }
                    return outcome
                case .busy where attempt < 2, .decoding where attempt < 1:
                    attempt += 1
                    try await Task.sleep(for: .milliseconds(800 * attempt))
                    continue
                case .unsupportedLanguage:
                    throw ContractAnalysisError.unsupportedLanguage
                case .modelUnavailable:
                    throw ContractAnalysisError.modelUnavailable
                default:
                    // Guardrail hits, unreadable OCR, etc.: skip this section, keep going.
                    Self.debugLog?("section skipped: \(error)")
                    return SectionOutcome(skipped: 1, failure: String(describing: error).prefix(120).description)
                }
            }
        }
    }

    // MARK: - Overall assessment

    private func assessOverall(
        opening: String,
        notes: [SectionAnalysisOutput],
        clauses: [AnalyzedClause],
        parties: [AnalyzedParty]
    ) async throws -> OverallAssessmentOutput? {
        let instructionTokens = await tokens(instructions: Self.instructions)
        let schemaTokens = await tokens(schema: OverallAssessmentOutput.generationSchema, fallback: 650)
        let available = contextSize - instructionTokens - schemaTokens - Self.overallOutputReserve - 80 - contextSize / 12
        var budget = max(300, available)

        var attempt = 0
        var lean = false
        while true {
            try checkCancelled()
            let digest = lean
                ? ContractResultMerger.leanDigest(clauses: clauses, parties: parties)
                : await fittedDigest(opening: opening, notes: notes, clauses: clauses, parties: parties, budget: budget)
            do {
                let session = LanguageModelSession(model: model, instructions: Self.instructions)
                let response = try await session.respond(
                    to: digest,
                    generating: OverallAssessmentOutput.self,
                    options: GenerationOptions(temperature: 0.3)
                )
                return response.content
            } catch {
                switch FoundationModelErrorKind(error) {
                case .cancelled:
                    throw ContractAnalysisError.cancelled
                case .contextOverflow where budget > 400:
                    budget = Int(Double(budget) * 0.6)
                    continue
                case .busy where attempt < 2, .decoding where attempt < 1:
                    attempt += 1
                    try await Task.sleep(for: .milliseconds(800 * attempt))
                    continue
                case .guardrail where !lean:
                    // Retry with clause titles only, which rarely trip the safety filter.
                    Self.debugLog?("overall assessment hit the safety filter, retrying lean")
                    lean = true
                    continue
                case .guardrail:
                    Self.debugLog?("overall assessment blocked again, using plain-text mode")
                    return await plainOverall(digest: digest)
                case .modelUnavailable:
                    throw ContractAnalysisError.modelUnavailable
                default:
                    // The section results are still worth showing; fall back to computed values.
                    Self.debugLog?("overall assessment failed: \(error)")
                    return nil
                }
            }
        }
    }

    /// Apple allows permissive guardrails for plain-text output that transforms the person's
    /// own content. Used only when the structured (guided) request was blocked.
    private func plainSession() -> LanguageModelSession {
        let permissive = SystemLanguageModel(guardrails: .permissiveContentTransformations)
        return LanguageModelSession(model: permissive, instructions: Self.instructions)
    }

    private func plainSection(_ text: String, label: String) async -> SectionAnalysisOutput? {
        let prompt = PlainTextFormat.sectionPrompt(label: label, text: text)
        do {
            let reply = try await plainSession().respond(to: prompt, options: GenerationOptions(temperature: 0.3)).content
            let parsed = PlainTextFormat.parseSection(reply)
            Self.debugLog?("plain-text section fallback: \(parsed.clauses.count) clauses")
            return parsed.clauses.isEmpty && parsed.sectionSummary.isEmpty ? nil : parsed
        } catch {
            Self.debugLog?("plain-text section fallback failed: \(error)")
            return nil
        }
    }

    private func plainOverall(digest: String) async -> OverallAssessmentOutput? {
        let prompt = PlainTextFormat.overallPrompt(digest: digest)
        do {
            let reply = try await plainSession().respond(to: prompt, options: GenerationOptions(temperature: 0.3)).content
            return PlainTextFormat.parseOverall(reply)
        } catch {
            Self.debugLog?("plain-text overall fallback failed: \(error)")
            return nil
        }
    }

    private func fittedDigest(
        opening: String,
        notes: [SectionAnalysisOutput],
        clauses: [AnalyzedClause],
        parties: [AnalyzedParty],
        budget: Int
    ) async -> String {
        var clauseLines = ContractResultMerger.digestLines(for: clauses)
        var summaries = notes.map { $0.sectionSummary.trimmed }.filter { !$0.isEmpty }
        var openingText = opening
        while true {
            let digest = ContractResultMerger.digest(
                opening: openingText,
                sectionSummaries: summaries,
                clauseLines: clauseLines,
                parties: parties
            )
            let count = await tokens(prompt: digest)
            if count <= budget { return digest }
            // Drop the least important material first.
            if clauseLines.count > 6 { clauseLines.removeLast(max(1, clauseLines.count / 5)); continue }
            if summaries.count > 3 { summaries.removeLast(max(1, summaries.count / 4)); continue }
            if openingText.count > 200 { openingText = String(openingText.prefix(openingText.count / 2)); continue }
            if !clauseLines.isEmpty { clauseLines.removeLast(); continue }
            if !summaries.isEmpty { summaries.removeLast(); continue }
            return digest
        }
    }

    // MARK: - Token budgeting

    /// `target` is the size that reads best; `hardLimit` is what actually fits in the context window.
    private func sectionInputBudget() async -> (target: Int, hardLimit: Int) {
        let instructionTokens = await tokens(instructions: Self.instructions)
        let schemaTokens = await tokens(schema: SectionAnalysisOutput.generationSchema, fallback: 650)
        let safety = contextSize / 12
        let available = contextSize - instructionTokens - schemaTokens - Self.sectionOutputReserve - 60 - safety
        let hardLimit = max(Self.minSectionInputTokens, available)
        return (min(Self.maxSectionInputTokens, hardLimit), hardLimit)
    }

    /// Splits again any section that still measures over budget (only possible when exact counting exists).
    private func enforceTokenLimit(_ sections: [String], budget: Int) async -> [String] {
        guard canCountTokens else { return sections }
        var result: [String] = []
        for section in sections {
            if await tokens(prompt: section) <= budget || section.count < 400 {
                result.append(section)
            } else {
                let smaller = ContractTextSplitter.split(section, maxChars: section.count / 2 + 40)
                result += await enforceTokenLimit(smaller, budget: budget)
            }
        }
        return result
    }

    private func charsPerToken(sample: String) async -> Double {
        guard canCountTokens, !sample.isEmpty else { return 3.0 }
        let count = await tokens(prompt: sample)
        guard count > 0 else { return 3.0 }
        return min(5.5, max(2.2, Double(sample.count) / Double(count)))
    }

    private var canCountTokens: Bool {
        if #available(iOS 26.4, macOS 26.4, *) { return true }
        return false
    }

    private func tokens(prompt: String) async -> Int {
        if #available(iOS 26.4, macOS 26.4, *) {
            if let count = try? await model.tokenCount(for: Prompt(prompt)) { return count }
        }
        return Int((Double(prompt.count) / 3.0).rounded(.up))
    }

    private func tokens(instructions: String) async -> Int {
        if #available(iOS 26.4, macOS 26.4, *) {
            if let count = try? await model.tokenCount(for: Instructions(instructions)) { return count }
        }
        return Int((Double(instructions.count) / 3.0).rounded(.up)) + 20
    }

    private func tokens(schema: GenerationSchema, fallback: Int) async -> Int {
        if #available(iOS 26.4, macOS 26.4, *) {
            if let count = try? await model.tokenCount(for: schema) { return count }
        }
        return fallback
    }

    private func checkCancelled() throws {
        if Task.isCancelled { throw ContractAnalysisError.cancelled }
    }
}

// MARK: - Error classification

enum FoundationModelErrorKind: Equatable {
    case contextOverflow
    case guardrail
    case decoding
    case busy
    case unsupportedLanguage
    case modelUnavailable
    case cancelled
    case other

    init(_ error: Error) {
        if error is CancellationError { self = .cancelled; return }
        if let error = error as? ContractAnalysisError, error == .cancelled { self = .cancelled; return }

        if #available(iOS 27.0, macOS 27.0, *) {
            if let error = error as? LanguageModelError {
                switch error {
                case .contextSizeExceeded: self = .contextOverflow
                case .guardrailViolation, .refusal: self = .guardrail
                case .rateLimited, .timeout: self = .busy
                case .unsupportedLanguageOrLocale: self = .unsupportedLanguage
                default: self = .other
                }
                return
            }
            if error is SystemLanguageModel.Error { self = .modelUnavailable; return }
            if error is LanguageModelSession.Error { self = .busy; return }
            if error is GeneratedContent.ParsingError { self = .decoding; return }
        }

        if let error = error as? LanguageModelSession.GenerationError {
            switch error {
            case .exceededContextWindowSize: self = .contextOverflow
            case .guardrailViolation, .refusal: self = .guardrail
            case .decodingFailure: self = .decoding
            case .rateLimited, .concurrentRequests: self = .busy
            case .unsupportedLanguageOrLocale: self = .unsupportedLanguage
            case .assetsUnavailable: self = .modelUnavailable
            default: self = .other
            }
            return
        }
        self = .other
    }
}

// MARK: - Text splitting (pure, unit tested)

enum ContractTextSplitter {

    /// Tidies OCR/PDF text: unifies line endings, trims trailing spaces, collapses runs of blank lines.
    static func normalize(_ text: String) -> String {
        let unified = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var lines: [String] = []
        var blankRun = 0
        for line in unified.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                blankRun += 1
                if blankRun == 1 { lines.append("") }
            } else {
                blankRun = 0
                lines.append(trimmed)
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Splits text into pieces of at most `maxChars`, preferring paragraph, then line,
    /// then sentence, then word boundaries. Never returns empty pieces.
    static func split(_ text: String, maxChars: Int) -> [String] {
        let limit = max(50, maxChars)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard trimmed.count > limit else { return [trimmed] }

        let atoms = atomsForPacking(trimmed, limit: limit)
        var chunks: [String] = []
        var current = ""
        for atom in atoms {
            let joiner = atom.joiner
            let candidate = current.isEmpty ? atom.text : current + joiner + atom.text
            if candidate.count > limit && !current.isEmpty {
                chunks.append(current)
                current = atom.text
            } else {
                current = candidate
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// Folds a very short last piece into the one before it.
    static func absorbTinyTail(_ sections: [String], minChars: Int) -> [String] {
        guard sections.count >= 2, let last = sections.last, last.count < minChars else { return sections }
        var result = Array(sections.dropLast())
        result[result.count - 1] += "\n\n" + last
        return result
    }

    private struct Atom { var text: String; var joiner: String }

    private static func atomsForPacking(_ text: String, limit: Int) -> [Atom] {
        var atoms: [Atom] = []
        for paragraph in text.components(separatedBy: "\n\n") where !paragraph.isEmpty {
            if paragraph.count <= limit {
                atoms.append(Atom(text: paragraph, joiner: "\n\n"))
                continue
            }
            var first = true
            for line in paragraph.components(separatedBy: "\n") where !line.isEmpty {
                let joiner = first ? "\n\n" : "\n"
                first = false
                if line.count <= limit {
                    atoms.append(Atom(text: line, joiner: joiner))
                } else {
                    var firstPiece = true
                    for piece in splitLongLine(line, limit: limit) {
                        atoms.append(Atom(text: piece, joiner: firstPiece ? joiner : " "))
                        firstPiece = false
                    }
                }
            }
        }
        return atoms
    }

    private static func splitLongLine(_ line: String, limit: Int) -> [String] {
        // Sentence boundaries first.
        var sentences: [String] = []
        line.enumerateSubstrings(in: line.startIndex..<line.endIndex, options: .bySentences) { sub, _, _, _ in
            if let sub = sub?.trimmingCharacters(in: .whitespaces), !sub.isEmpty { sentences.append(sub) }
        }
        if sentences.isEmpty { sentences = [line] }

        var pieces: [String] = []
        for sentence in sentences {
            if sentence.count <= limit {
                pieces.append(sentence)
            } else {
                // Hard split at word boundaries.
                var current = ""
                for word in sentence.split(separator: " ", omittingEmptySubsequences: true) {
                    let w = String(word)
                    if w.count > limit {
                        if !current.isEmpty { pieces.append(current); current = "" }
                        var rest = Substring(w)
                        while rest.count > limit {
                            pieces.append(String(rest.prefix(limit)))
                            rest = rest.dropFirst(limit)
                        }
                        current = String(rest)
                        continue
                    }
                    let candidate = current.isEmpty ? w : current + " " + w
                    if candidate.count > limit { pieces.append(current); current = w } else { current = candidate }
                }
                if !current.isEmpty { pieces.append(current) }
            }
        }
        return pieces
    }
}

// MARK: - Merging & scoring (pure, unit tested)

enum ContractResultMerger {

    static func normalizedKey(_ text: String) -> String {
        let lowered = text.lowercased()
        let kept = lowered.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        let key = String(String.UnicodeScalarView(kept))
        return key.isEmpty ? lowered : key
    }

    static func partyKey(_ name: String) -> String {
        var words = name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if let first = words.first, ["the", "a", "an"].contains(first), words.count > 1 { words.removeFirst() }
        return words.joined()
    }

    static func rank(_ risk: AIRisk) -> Int {
        switch risk {
        case .low: return 0
        case .medium: return 1
        case .high: return 2
        }
    }

    static func mergeClauses(_ clauses: [AnalyzedClause], limit: Int = 40) -> [AnalyzedClause] {
        var result: [AnalyzedClause] = []
        var indexByKey: [String: Int] = [:]
        for clause in clauses {
            let title = clause.title.trimmed
            guard !title.isEmpty, !clause.explanation.trimmed.isEmpty else { continue }
            let key = normalizedKey(title) + "|" + String(describing: clause.category)
            let quoteKey = "q|" + String(normalizedKey(clause.quote).prefix(60))
            if let existing = indexByKey[key] ?? (quoteKey.count > 12 ? indexByKey[quoteKey] : nil) {
                if rank(clause.risk) > rank(result[existing].risk) { result[existing] = clause }
                continue
            }
            var cleaned = clause
            cleaned.title = title
            result.append(cleaned)
            indexByKey[key] = result.count - 1
            if quoteKey.count > 12 { indexByKey[quoteKey] = result.count - 1 }
        }
        return Array(result.prefix(limit))
    }

    static let genericPartyWords: Set<String> = [
        "landlord", "tenant", "lessor", "lessee", "party", "parties", "employer", "employee",
        "client", "contractor", "company", "buyer", "seller", "customer", "provider", "owner",
        "manager", "propertymanager", "recipient", "discloser", "consultant"
    ]

    static let emptyValues: Set<String> = ["none", "na", "notspecified", "nospecificdates", "notstated", "unknown", "nodates", "nodate"]

    static func mergeParties(_ parties: [SectionParty]) -> [AnalyzedParty] {
        let merged = mergePartiesKeepingGeneric(parties)
        // Drop placeholder entries like "Tenant (Tenant)" when a real named party has that role.
        let realRoles = Set(merged.filter { !genericPartyWords.contains(partyKey($0.name)) }.map { partyKey($0.role) })
        return merged.filter { party in
            let key = partyKey(party.name)
            return !(genericPartyWords.contains(key) && (realRoles.contains(key) || realRoles.contains(partyKey(party.role))))
        }
    }

    private static func mergePartiesKeepingGeneric(_ parties: [SectionParty]) -> [AnalyzedParty] {
        var result: [AnalyzedParty] = []
        var indexByKey: [String: Int] = [:]
        for party in parties {
            let name = displayName(party.name.trimmed)
            let key = partyKey(name)
            guard key.count >= 2 else { continue }
            let obligation = party.obligations.trimmed
            if let existing = indexByKey[key] {
                if !obligation.isEmpty,
                   !result[existing].obligations.contains(where: { normalizedKey($0) == normalizedKey(obligation) }) {
                    result[existing].obligations.append(obligation)
                }
                if result[existing].role.isEmpty { result[existing].role = party.role.trimmed }
            } else {
                result.append(AnalyzedParty(name: name, role: party.role.trimmed, obligations: obligation.isEmpty ? [] : [obligation]))
                indexByKey[key] = result.count - 1
            }
        }
        return Array(result.prefix(12))
    }

    /// "BRIGHTWAVE ANALYTICS, INC." → "Brightwave Analytics, Inc." (short all-caps names like "ABC" stay).
    static func displayName(_ name: String) -> String {
        let letters = name.filter(\.isLetter)
        guard letters.count > 4, letters == letters.uppercased() else { return name }
        return name.lowercased().capitalized
            .replacingOccurrences(of: "Llc", with: "LLC")
    }

    static func mergeDates(_ dates: [SectionDate]) -> [AnalyzedDate] {
        var result: [AnalyzedDate] = []
        var indexByKey: [String: Int] = [:]
        for date in dates {
            let label = date.label.trimmed
            let value = date.value.trimmed
            guard !label.isEmpty, !value.isEmpty,
                  !emptyValues.contains(normalizedKey(value)),
                  !normalizedKey(label).hasPrefix("nospecific"),
                  normalizedKey(label) != normalizedKey(value),
                  !isAnswerWord(value) else { continue }
            let key = normalizedKey(label) + "|" + normalizedKey(value)
            if let existing = indexByKey[key] {
                result[existing].isDeadline = result[existing].isDeadline || date.isDeadline
            } else {
                result.append(AnalyzedDate(label: label, value: value, isDeadline: date.isDeadline))
                indexByKey[key] = result.count - 1
            }
        }
        return Array(result.prefix(20))
    }

    /// The plain-text fallback sometimes puts its "yes/no" deadline answer in the value slot.
    static func isAnswerWord(_ value: String) -> Bool {
        let lowered = value.lowercased().trimmed
        return ["yes", "no"].contains(normalizedKey(lowered)) || lowered.hasPrefix("yes if") || lowered.hasPrefix("no if")
    }

    /// A score from the clause mix alone, so the number is steady even when the model's own guess wobbles.
    static func clauseRiskScore(_ clauses: [AnalyzedClause]) -> Int? {
        guard !clauses.isEmpty else { return nil }
        let high = clauses.filter { $0.risk == .high }.count
        let medium = clauses.filter { $0.risk == .medium }.count
        let low = clauses.count - high - medium
        // Average clause risk, nudged up a little by the number of high-risk clauses.
        let average = Double(high * 85 + medium * 50 + low * 15) / Double(clauses.count)
        return min(100, Int(average.rounded()) + min(8, high))
    }

    static func blendedScore(modelScore: Int?, clauseScore: Int?) -> Int {
        switch (modelScore.map { min(max($0, 0), 100) }, clauseScore) {
        case let (model?, clauses?): return Int((Double(model) * 0.5 + Double(clauses) * 0.5).rounded())
        case let (model?, nil): return model
        case let (nil, clauses?): return clauses
        case (nil, nil): return 50
        }
    }

    static func riskLevel(forScore score: Int) -> AIRisk {
        switch score {
        case ..<34: return .low
        case 34..<67: return .medium
        default: return .high
        }
    }

    static func cleanList(_ items: [String], limit: Int) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in items {
            let text = item.trimmed
            let key = normalizedKey(text)
            guard !text.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(text)
            if result.count == limit { break }
        }
        return result
    }

    static func digestLines(for clauses: [AnalyzedClause]) -> [String] {
        clauses
            .enumerated()
            .sorted { lhs, rhs in
                let l = rank(lhs.element.risk), r = rank(rhs.element.risk)
                return l != r ? l > r : lhs.offset < rhs.offset
            }
            .map { "- [\(String(describing: $0.element.risk).uppercased())] \($0.element.title): \($0.element.riskReason.trimmed)" }
    }

    static func leanDigest(clauses: [AnalyzedClause], parties: [AnalyzedParty]) -> String {
        var parts = ["These are the key clauses of one contract with their risk level. Assess the whole contract for the person signing it."]
        if !parties.isEmpty { parts.append("PARTIES: " + parties.map { "\($0.name) (\($0.role))" }.joined(separator: ", ")) }
        let lines = clauses.prefix(30).map { "- [\(String(describing: $0.risk).uppercased())] \($0.title)" }
        parts.append("CLAUSES:\n" + lines.joined(separator: "\n"))
        return parts.joined(separator: "\n\n")
    }

    static func digest(
        opening: String,
        sectionSummaries: [String],
        clauseLines: [String],
        parties: [AnalyzedParty]
    ) -> String {
        var parts: [String] = ["These are notes from every section of one contract. Assess the whole contract for the person signing it."]
        let openingText = opening.trimmed
        if !openingText.isEmpty { parts.append("OPENING OF THE CONTRACT:\n\(openingText)") }
        if !parties.isEmpty {
            parts.append("PARTIES:\n" + parties.map { "- \($0.name) (\($0.role))" }.joined(separator: "\n"))
        }
        if !sectionSummaries.isEmpty {
            parts.append("SECTION NOTES:\n" + sectionSummaries.map { "- \($0)" }.joined(separator: "\n"))
        }
        if !clauseLines.isEmpty {
            parts.append("KEY CLAUSES AND THEIR RISK:\n" + clauseLines.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }
}

extension AnalyzedClause {
    init(_ clause: SectionClause) {
        self.init(
            title: clause.title,
            quote: clause.quote.trimmed,
            explanation: clause.explanation.trimmed,
            risk: clause.risk,
            riskReason: clause.riskReason.trimmed,
            category: clause.category
        )
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - Plain-text fallback format (pure, unit tested)

enum PlainTextFormat {

    static let categoryNames = "autoRenewal, termination, penalty, nonCompete, liability, indemnification, confidentiality, intellectualProperty, disputeResolution, payment, other"

    static func sectionPrompt(label: String, text: String) -> String {
        """
        List the important clauses in this part of a contract, one per line, using exactly this format:
        CLAUSE: risk | category | short title | what it means for the signer in one sentence | why it has that risk in one sentence
        risk is low, medium, or high. category is one of: \(categoryNames).
        Also list each named person or company as PARTY: name | role
        and each date, deadline, or notice period as DATE: what it is | the date or period as written | yes if the signer must act, otherwise no
        Then one final line:
        SUMMARY: one sentence on what this part covers
        Plain text only, no markdown, no other lines.

        \(label) of the contract:

        \(text)
        """
    }

    static func overallPrompt(digest: String) -> String {
        """
        \(digest)

        Answer in plain text with no markdown, using exactly these line labels:
        TITLE: a short descriptive title, 2 to 6 words
        TYPE: lease, employment, nda, freelance, service, or other
        SCORE: overall risk to the signer from 0 to 100
        SUMMARY: a plain-English summary in 3 to 5 sentences
        RISK: two sentences explaining the overall risk
        CONCERN: one biggest concern (write up to 3 CONCERN lines)
        POSITIVE: one protection that favors the signer (up to 3 POSITIVE lines)
        QUESTION: one question to ask before signing (up to 5 QUESTION lines)
        """
    }

    static func cleanValue(_ raw: Substring) -> String {
        raw.trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "*_#`\""))
            .trimmingCharacters(in: .whitespaces)
    }

    static let knownLabels = ["CLAUSE", "PARTY", "DATE", "SUMMARY", "TITLE", "TYPE", "SCORE", "RISK", "CONCERN", "POSITIVE", "QUESTION"]

    /// Returns (label, value) pairs. Accepts "**CLAUSE:** …", "CONCERN 1: …", "Questions:" followed by
    /// bullet lines, and similar variations small models produce.
    static func labeledLines(_ text: String) -> [(String, String)] {
        var result: [(String, String)] = []
        var openList: String?
        for line in text.components(separatedBy: .newlines) {
            let stripped = line.trimmingCharacters(in: CharacterSet(charactersIn: " -•*_#\t"))
            guard !stripped.isEmpty else { continue }
            if let colon = stripped.firstIndex(of: ":") {
                let rawLabel = cleanValue(stripped[..<colon]).uppercased()
                let letters = rawLabel.filter(\.isLetter)
                if let label = knownLabels.first(where: { letters == $0 || letters == $0 + "S" || (letters.hasPrefix($0) && letters.count <= $0.count + 2) }) {
                    let value = cleanValue(stripped[stripped.index(after: colon)...])
                    if value.isEmpty {
                        openList = label
                    } else {
                        result.append((label, value))
                        openList = nil
                    }
                    continue
                }
            }
            // Numbered or bulleted line under a "CONCERNS:" style header.
            if let openList {
                let value = cleanValue(Substring(stripped.drop(while: { $0.isNumber || $0 == "." || $0 == ")" || $0 == " " })))
                if !value.isEmpty { result.append((openList, value)) }
            }
        }
        return result
    }

    static func risk(_ text: String) -> AIRisk? {
        let t = text.lowercased()
        if t.contains("high") { return .high }
        if t.contains("medium") || t.contains("moderate") { return .medium }
        if t.contains("low") { return .low }
        return nil
    }

    static func category(_ text: String) -> AIClauseCategory {
        let key = ContractResultMerger.normalizedKey(text)
        let all: [(String, AIClauseCategory)] = [
            ("autorenewal", .autoRenewal), ("termination", .termination), ("penalty", .penalty),
            ("noncompete", .nonCompete), ("liability", .liability), ("indemnification", .indemnification),
            ("confidentiality", .confidentiality), ("intellectualproperty", .intellectualProperty),
            ("disputeresolution", .disputeResolution), ("payment", .payment)
        ]
        return all.first { key.hasPrefix($0.0) }?.1 ?? .other
    }

    static func isCategory(_ text: String) -> Bool {
        let key = ContractResultMerger.normalizedKey(text)
        return key == "other" || category(text) != .other
    }

    static func exactRisk(_ text: String) -> AIRisk? {
        switch ContractResultMerger.normalizedKey(text) {
        case "low": return .low
        case "medium", "moderate": return .medium
        case "high": return .high
        default: return nil
        }
    }

    /// Splits "High – the company can…" into (.high, "The company can…").
    static func leadingRisk(_ text: String) -> (AIRisk, String)? {
        let separators = CharacterSet(charactersIn: " –—-:,.;()")
        let word = text.prefix(while: { !String($0).unicodeScalars.allSatisfy(separators.contains) })
        guard let level = exactRisk(String(word)) else { return nil }
        let rest = text.dropFirst(word.count)
            .drop(while: { String($0).unicodeScalars.allSatisfy(separators.union(.whitespaces).contains) })
            .trimmingCharacters(in: .whitespaces)
        guard let first = rest.first else { return (level, "") }
        return (level, first.uppercased() + rest.dropFirst())
    }

    /// The small model doesn't keep the field order reliably: it may put the category where the
    /// risk belongs, repeat the category, or start the reason with "High –". Find each piece
    /// wherever it is; the remaining fields keep their order (title, meaning, reason).
    static func parseClause(_ value: String) -> SectionClause? {
        var fields = value.split(separator: "|", omittingEmptySubsequences: false).map(cleanValue).filter { !$0.isEmpty }
        guard fields.count >= 3 else { return nil }

        var level: AIRisk?
        if let riskIndex = (0..<min(3, fields.count)).first(where: { exactRisk(fields[$0]) != nil }) {
            level = exactRisk(fields[riskIndex])
            fields.remove(at: riskIndex)
        }

        var clauseCategory: AIClauseCategory = .other
        if let catIndex = (0..<min(2, fields.count)).first(where: { isCategory(fields[$0]) }) {
            clauseCategory = category(fields[catIndex])
            fields.remove(at: catIndex)
            // "termination | termination | …": drop the repeat too.
            if let first = fields.first, isCategory(first), category(first) == clauseCategory, fields.count > 2 {
                fields.removeFirst()
            }
        }
        guard fields.count >= 2 else { return nil }

        var explanation = fields[1]
        var reason = fields.count > 2 ? fields[2...].joined(separator: " ") : ""
        if let (found, rest) = leadingRisk(reason) {
            level = level ?? found
            reason = rest
        }
        if reason.isEmpty, let range = explanation.range(of: " This is ", options: .backwards) {
            reason = "This is " + String(explanation[range.upperBound...]).trimmed
            explanation = String(explanation[..<range.lowerBound]).trimmed
        }
        if level == nil, let (found, _) = leadingRisk(reason.isEmpty ? explanation : reason) { level = found }
        if level == nil { level = risk(reason) }
        guard let level else { return nil }

        let title = fields[0].prefix(1).uppercased() + fields[0].dropFirst()
        return SectionClause(title: title, quote: "", explanation: explanation, risk: level, riskReason: reason, category: clauseCategory)
    }

    /// True for "April 6, 2026", "3/10/2026", "within 30 days" style values.
    static func looksLikeDate(_ text: String) -> Bool {
        let lowered = text.lowercased()
        let months = ["january", "february", "march", "april", "may ", "june", "july", "august", "september", "october", "november", "december"]
        if months.contains(where: lowered.contains) && lowered.contains(where: \.isNumber) { return true }
        if lowered.range(of: #"\d{1,2}/\d{1,2}/\d{2,4}"#, options: .regularExpression) != nil { return true }
        return lowered.contains(where: \.isNumber) && ["day", "week", "month", "year"].contains(where: lowered.contains)
    }

    static func parseSection(_ reply: String) -> SectionAnalysisOutput {
        var clauses: [SectionClause] = []
        var parties: [SectionParty] = []
        var dates: [SectionDate] = []
        var summary = ""
        for (label, value) in labeledLines(reply) {
            let fields = value.split(separator: "|", omittingEmptySubsequences: false).map(cleanValue)
            switch label {
            case "CLAUSE":
                if let clause = parseClause(value) { clauses.append(clause) }
            case "PARTY":
                guard let name = fields.first, !name.isEmpty else { continue }
                parties.append(SectionParty(name: name, role: fields.count > 1 ? fields[1] : "", obligations: ""))
            case "DATE":
                guard fields.count >= 2 else { continue }
                var label = fields[0], dateValue = fields[1]
                // "April 6, 2026 | start date" → label "Start date", value "April 6, 2026".
                if looksLikeDate(label) && !looksLikeDate(dateValue) { swap(&label, &dateValue) }
                label = label.prefix(1).uppercased() + label.dropFirst()
                // Only a plain "yes" counts; "yes if signer must act" is the prompt echoed back.
                let deadline = fields.count > 2 && ContractResultMerger.normalizedKey(fields[2]) == "yes"
                dates.append(SectionDate(label: label, value: dateValue, isDeadline: deadline))
            case "SUMMARY":
                summary = value
            default:
                continue
            }
        }
        return SectionAnalysisOutput(sectionSummary: summary, clauses: Array(clauses.prefix(6)), parties: parties, dates: dates)
    }

    /// A title from the document's first heading line ("RESIDENTIAL LEASE AGREEMENT" → "Residential Lease Agreement").
    static func headingTitle(in text: String) -> String {
        for line in text.components(separatedBy: .newlines).prefix(8) {
            let trimmed = line.trimmed
            let letters = trimmed.filter(\.isLetter)
            guard (8...70).contains(trimmed.count), letters.count >= 6,
                  letters.uppercased() == letters || documentType(from: trimmed) != .other else { continue }
            return trimmed.lowercased().capitalized
        }
        return ""
    }

    static func documentType(from text: String) -> AIDocumentType {
        let key = ContractResultMerger.normalizedKey(text)
        if key.contains("nda") || key.contains("nondisclosure") || key.contains("confidentialityagreement") { return .nda }
        if key.contains("lease") || key.contains("rental") || key.contains("tenancy") { return .lease }
        if key.contains("employ") || key.contains("offerletter") || key.contains("joboffer") { return .employment }
        if key.contains("freelance") || key.contains("independentcontractor") { return .freelance }
        if key.contains("service") { return .service }
        return .other
    }

    static func parseOverall(_ reply: String) -> OverallAssessmentOutput? {
        var title = "", summary = "", explanation = ""
        var type: AIDocumentType = .other
        var score: Int?
        var concerns: [String] = [], positives: [String] = [], questions: [String] = []
        for (label, value) in labeledLines(reply) {
            switch label {
            case "TITLE": title = value
            case "TYPE":
                type = documentType(from: value)
            case "SCORE":
                // First number only: "78/100" is 78, not 100.
                let digits = value.drop(while: { !$0.isNumber }).prefix(while: \.isNumber)
                score = Int(digits.prefix(3)).map { min(max($0, 0), 100) }
            case "SUMMARY": summary = value
            case "RISK": explanation = value
            case "CONCERN": concerns.append(value)
            case "POSITIVE": positives.append(value)
            case "QUESTION": questions.append(value)
            default: continue
            }
        }
        guard !summary.isEmpty, let score else { return nil }
        return OverallAssessmentOutput(
            title: title, documentType: type, summary: summary, riskScore: score,
            riskExplanation: explanation, topConcerns: concerns, positiveAspects: positives, questionsToAsk: questions
        )
    }
}
