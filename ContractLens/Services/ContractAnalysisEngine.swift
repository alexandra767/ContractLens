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
    /// The side this analysis was written for ("Tenant", "you", or "" when unknown).
    var signerRole: String = ""
    /// Statements removed because the contract text didn't back them up (debug log only).
    var factCheckRemovals: [String] = []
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

/// Reads a contract with Apple's on-device model, one section at a time (sized to fit the
/// model's context window: 4,096 tokens on iOS 26, 8,192 on iOS 27). The model finds and rates
/// the clauses; everything else on screen is the contract's own words or the app's own text.
/// Graded on an iPhone against answer keys (11-29/30), the model's quotes were real every
/// time, but about 1 in 3 of the sentences it wrote about a contract were wrong (who must do
/// what, may vs. must, numbers), and a second "double-check" pass made that worse.
@MainActor
struct ContractAnalysisEngine {

    /// Lets tests and the Mac harness force a smaller context (e.g. 4096 on a Mac whose model has 8192).
    var contextSizeOverride: Int?
    var model: SystemLanguageModel = .default

    static let instructions = """
        You help people who are not lawyers find the terms in a contract that matter before they sign it. \
        The person using this app is the one signing; each request says which party that is. \
        Use only the contract text you are given, never invent terms that are not in it, and copy \
        quotes word for word. Rate risk for the reader: \
        high only for terms that favor the other side and can cost the reader a lot of money \
        or important rights, such as automatic renewal, large or non-refundable fees, penalties, \
        being paid late or only after approval, waiving a jury or class action, broad indemnity, \
        unlimited liability, or a long non-compete; medium for terms worth asking about; low for \
        standard terms, terms that protect the reader, and duties that bind both sides equally. \
        Always include clauses about money, fees, deposits, penalties, renewal, ending the \
        contract, liability, indemnification, disputes, or giving up rights. \
        This is general information, not legal advice.
        """

    // Token reserves for the model's answer (it shares the context window with the prompt).
    static let sectionOutputReserve = 1_200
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
        signerRole: String? = nil,
        onProgress: (AnalysisProgress) -> Void = { _ in }
    ) async throws -> ContractAnalysisResult {
        let text = ContractTextSplitter.normalize(rawText)
        guard text.count >= 20 else { throw ContractAnalysisError.emptyText }
        guard model.isAvailable else { throw ContractAnalysisError.modelUnavailable }
        // Whose side: the small model swapped who pays or protects whom when it had to guess.
        let perspective = signerRole.map { SignerRoleDetector.perspective(choosing: $0, in: text) }
            ?? SignerRoleDetector.detect(in: text)
        Self.debugLog?("reviewed for: \(perspective.signer.isEmpty ? "(unknown)" : perspective.signer), other side: \(perspective.otherSide ?? "-"), candidates: \(perspective.candidates)")
        var removals: [String] = []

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
        var unread: [String] = []
        var lastFailure: String?
        let total = sections.count
        for (index, section) in sections.enumerated() {
            try checkCancelled()
            let clausesSoFar = notes.reduce(0) { $0 + $1.clauses.count }
            onProgress(AnalysisProgress(
                message: total == 1 ? "Reading your contract…" : "Reading section \(index + 1) of \(total)…",
                fraction: 0.05 + 0.85 * Double(index) / Double(total),
                clausesFound: clausesSoFar
            ))
            Self.debugLog?("section \(index + 1)/\(total) start (\(section.count) chars)")
            let outcome = try await analyzeSection(section, label: "Section \(index + 1) of \(total)", perspective: perspective, depth: 0)
            notes.append(contentsOf: outcome.outputs)
            removals += outcome.removed
            skipped += outcome.skipped
            unread += outcome.unread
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

        // 3. Tie every clause to its own words in the contract; a clause with none there is dropped.
        try checkCancelled()
        let merged = ContractResultMerger.mergeClauses(notes.flatMap(\.clauses).map(AnalyzedClause.init))
        onProgress(AnalysisProgress(message: "Matching each clause to the contract's words…", fraction: 0.92, clausesFound: merged.count))
        let grounded = FactCheck.attachPassages(merged, contract: text, perspective: perspective)
        // A part Apple's safety filter refused is still shown, in its own words, filed by its wording.
        let fromUnread = FactCheck.unreadClauses(from: unread, existing: grounded.clauses)
        let sameTerm = FactCheck.mergeSameTerm(grounded.clauses + fromUnread, contract: text)
        let allClauses = ContractResultMerger.dropContradictions(sameTerm.clauses)
        let clauses = ContractResultMerger.capClauses(allClauses)
        removals += grounded.removed + sameTerm.removed
        if !fromUnread.isEmpty { removals.append("filed by wording (model would not read): \(fromUnread.map(\.title).joined(separator: ", "))") }
        removals += sameTerm.clauses.filter { !allClauses.contains($0) }.map { "contradicts another clause: \($0.title)" }
        removals += allClauses.filter { !clauses.contains($0) }.map { "left out of a very long list (low risk): \($0.title)" }
        let parties = FactCheck.tidyParties(FactCheck.withDefinedParties(
            FactCheck.verify(ContractResultMerger.mergeParties(notes.flatMap(\.parties)), contract: text), contract: text), perspective: perspective)
        let dates = FactCheck.verify(ContractResultMerger.mergeDates(notes.flatMap(\.dates)), contract: text)
        for removal in removals { Self.debugLog?("fact check removed \(removal)") }

        // The score comes from the clause ratings. On a real iPhone the model's own overall score sat
        // between 68 and 92 for every contract, a fair lease and a fair NDA included, while the
        // clause-based score separated them (29–36 vs 60–80 for one-sided contracts).
        // Scored on every clause found: the cap only drops low ones, which would push the score up.
        let score = ContractResultMerger.clauseRiskScore(allClauses) ?? 50
        onProgress(AnalysisProgress(message: "Saving results…", fraction: 0.97, clausesFound: clauses.count))

        // The contract's own heading names it ("Residential Lease Agreement").
        let heading = PlainTextFormat.headingTitle(in: text)
        let documentType = PlainTextFormat.documentType(from: heading + " " + text.prefix(300))
        let title = heading.isEmpty || ContractResultMerger.isGenericTitle(heading) ? documentType.defaultTitle : heading
        return ContractAnalysisResult(
            title: title,
            documentType: documentType,
            summary: ContractResultMerger.factSummary(documentType: documentType, clauses: clauses, dateCount: dates.count, reader: perspective.readerName,
                                                      blanks: ContractResultMerger.blankCount(in: text)),
            riskScore: score,
            riskLevel: ContractResultMerger.riskLevel(forScore: score),
            riskExplanation: ContractResultMerger.riskExplanation(score: score, clauses: clauses, reader: perspective.readerName),
            topConcerns: ContractResultMerger.concerns(from: clauses),
            // No "Lower-Risk Terms": graded 11-30, 6 of the clauses it listed cost the signer (a $2,400
            // whole-unit deposit, "contractor not liable for delay"). A low rating is the model's
            // least reliable call, so the app doesn't present any clause as safe.
            positiveAspects: [],
            questionsToAsk: ClauseGuide.questions(for: clauses.map { (String(describing: $0.category), $0.risk, $0.title + " " + $0.quote) }),
            parties: parties,
            dates: dates,
            clauses: clauses,
            sectionsAnalyzed: total - min(skipped, total),
            sectionsSkipped: min(skipped, total),
            signerRole: perspective.signer,
            factCheckRemovals: removals
        )
    }

    // MARK: - Sections

    private struct SectionOutcome {
        var outputs: [SectionAnalysisOutput] = []
        var skipped = 0
        var failure: String?
        var removed: [String] = []
        /// The text of each part the model would not read.
        var unread: [String] = []
    }

    private func checked(_ output: SectionAnalysisOutput, against text: String) -> SectionOutcome {
        let result = FactCheck.verify(output, against: text)
        var outcome = SectionOutcome(outputs: [result.output], removed: result.removed)
        // Nothing kept from a part that plainly holds terms (whichever mode read it): it is shown
        // in its own words, marked as not read, and counted in the notice. No part vanishes.
        if result.output.clauses.isEmpty, Self.hasTerms(text) {
            outcome.skipped = 1
            outcome.failure = "no clauses returned"
            outcome.unread = [text]
        }
        return outcome
    }

    private func analyzeSection(_ text: String, label: String, perspective: SignerPerspective, depth: Int) async throws -> SectionOutcome {
        var attempt = 0
        while true {
            try checkCancelled()
            do {
                let prompt = "\(perspective.promptLine)\n\n\(label) of the contract:\n\n\(text)"
                let model = self.model
                let instructions = Self.instructions
                let output = try await Self.limited(seconds: Self.sectionTimeLimit) {
                    let session = LanguageModelSession(model: model, instructions: instructions)
                    return try await session.respond(
                        to: prompt,
                        generating: SectionAnalysisOutput.self,
                        // Capped: on a list of definitions the model kept writing until it filled the
                        // whole context, nine minutes on an iPhone (11-30). A full answer is ~500 tokens.
                        options: GenerationOptions(temperature: 0.3, maximumResponseTokens: 1000)
                    ).content
                }
                let outcome = checked(output, against: text)
                // Nothing kept from a section that plainly has terms in it: ask once more in the
                // plain mode; failing that, show the part in its own words, marked as not read,
                // so no section disappears without a trace.
                if outcome.outputs.allSatisfy({ $0.clauses.isEmpty }), Self.hasTerms(text) {
                    Self.debugLog?("section came back empty, asking again")
                    if let fallback = await plainSection(text, label: label, perspective: perspective) {
                        let second = checked(fallback, against: text)
                        if second.outputs.contains(where: { !$0.clauses.isEmpty }) { return second }
                    }
                }
                return outcome
            } catch is SectionTimedOut {
                // The rest of the contract goes on. The short plain-text mode gets one try; failing
                // that, this part is shown in its own words, marked as not read.
                Self.debugLog?("section timed out after \(Int(Self.sectionTimeLimit)) s")
                if let fallback = await plainSection(text, label: label, perspective: perspective) {
                    return checked(fallback, against: text)
                }
                return SectionOutcome(skipped: 1, failure: "timed out", unread: [text])
            } catch {
                switch FoundationModelErrorKind(error) {
                case .cancelled:
                    throw ContractAnalysisError.cancelled
                case .guardrail:
                    // Apple's safety filter trips unpredictably on legal wording ("injury",
                    // "death", "criminal acts"). Asking again rarely helped on a real iPhone, so go
                    // straight to the plain-text mode Apple allows for transforming the person's own document.
                    if let fallback = await plainSection(text, label: label, perspective: perspective) {
                        return checked(fallback, against: text)
                    }
                    Self.debugLog?("section skipped after fallback: \(error)")
                    return SectionOutcome(skipped: 1, failure: "safety filter", unread: [text])
                case .contextOverflow where depth < 3 && text.count > 300:
                    // Too long after all — split it and read the halves.
                    var outcome = SectionOutcome()
                    let halves = ContractTextSplitter.split(text, maxChars: text.count / 2 + 40)
                    for half in halves {
                        let part = try await analyzeSection(half, label: label, perspective: perspective, depth: depth + 1)
                        outcome.outputs += part.outputs
                        outcome.removed += part.removed
                        outcome.skipped += part.skipped
                        outcome.unread += part.unread
                        outcome.failure = part.failure ?? outcome.failure
                    }
                    return outcome
                case .decoding:
                    // A reply cut off at the cap doesn't parse: the short plain-text mode instead.
                    if let fallback = await plainSection(text, label: label, perspective: perspective) {
                        return checked(fallback, against: text)
                    }
                    Self.debugLog?("section skipped after cut-off reply: \(error)")
                    return SectionOutcome(skipped: 1, failure: "cut-off reply", unread: [text])
                case .busy where attempt < 2:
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
                    return SectionOutcome(skipped: 1, failure: String(describing: error).prefix(120).description, unread: [text])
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

    private func plainSection(_ text: String, label: String, perspective: SignerPerspective) async -> SectionAnalysisOutput? {
        let prompt = PlainTextFormat.sectionPrompt(label: label, text: text, perspective: perspective.promptLine)
        do {
            // Capped: on an iPhone one reply ran on until it filled the whole 8,192-token context
            // (two minutes lost, section skipped).
            let options = GenerationOptions(temperature: 0.3, maximumResponseTokens: 900)
            let instructions = Self.instructions
            let reply = try await Self.limited(seconds: Self.sectionTimeLimit) {
                let permissive = SystemLanguageModel(guardrails: .permissiveContentTransformations)
                let session = LanguageModelSession(model: permissive, instructions: instructions)
                return try await session.respond(to: prompt, options: options).content
            }
            let parsed = PlainTextFormat.parseSection(reply)
            Self.debugLog?("plain-text section fallback: \(parsed.clauses.count) clauses\n--- raw reply ---\n\(reply.prefix(1500))\n---")
            return parsed.clauses.isEmpty && parsed.dates.isEmpty ? nil : parsed
        } catch {
            Self.debugLog?("plain-text section fallback failed: \(error)")
            return nil
        }
    }

    // MARK: - Token budgeting

    /// `target` is the size that reads best; `hardLimit` is what actually fits in the context window.
    private func sectionInputBudget() async -> (target: Int, hardLimit: Int) {
        let instructionTokens = await tokens(instructions: Self.instructions)
        let schemaTokens = await tokens(schema: SectionAnalysisOutput.generationSchema, fallback: 650)
        let safety = contextSize / 12
        // 140: the label and the "whose side" line that go with every section.
        let available = contextSize - instructionTokens - schemaTokens - Self.sectionOutputReserve - 140 - safety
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

    /// The longest one section may take. A normal section takes 5–20 s, even on a warm phone.
    /// A section long enough, with duty or money words, to hold at least one term.
    static func hasTerms(_ text: String) -> Bool {
        let lower = text.lowercased()
        guard text.split(separator: " ").count >= 80 else { return false }
        return [" shall ", " must ", " agrees to ", " may not ", "$", " will not ", " is responsible "].filter(lower.contains).count >= 2
    }

    static let sectionTimeLimit: Double = 90

    struct SectionTimedOut: Error {}

    /// Runs `work`, giving up after `seconds` even if the model call never returns.
    static func limited<T: Sendable>(seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let once = OnceFlag()
        let holder = CancelHolder()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                let job = Task {
                    do {
                        let value = try await work()
                        if once.claim() { continuation.resume(returning: value) }
                    } catch {
                        if once.claim() { continuation.resume(throwing: error) }
                    }
                }
                holder.set { job.cancel() }
                Task {
                    try? await Task.sleep(for: .seconds(seconds))
                    if once.claim() {
                        job.cancel()
                        continuation.resume(throwing: SectionTimedOut())
                    }
                }
            }
        } onCancel: {
            holder.cancel()
        }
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

    /// "No automatic renewal" next to "Automatic Renewal" in the same contract: the "No" one is wrong.
    static func dropContradictions(_ clauses: [AnalyzedClause]) -> [AnalyzedClause] {
        let keys = Set(clauses.map { singularKey($0.title) })
        return clauses.filter { clause in
            let words = clause.title.split(separator: " ")
            guard let first = words.first?.lowercased(), ["no", "not", "without"].contains(first), words.count > 1 else { return true }
            return !keys.contains(singularKey(words.dropFirst().joined(separator: " ")))
        }
    }

    static func singularKey(_ title: String) -> String {
        title.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .filter { !["the", "a", "an", "and", "of", "for", "to"].contains($0) }
            .map { word in word.count > 3 && word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : String(word) }
            .joined()
    }

    /// "Contract Overview", "Contract Terms Summary", "High-Risk Lease Terms": not a document title.
    static func isGenericTitle(_ title: String) -> Bool {
        let key = normalizedKey(title)
        return ["overview", "summary", "contractterms", "keyterms", "risk", "analysis"].contains(where: key.contains)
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

    /// Keeps a long document's list readable without losing what matters: every high and medium
    /// clause stays, then low ones in order until `limit`. (The first version kept the first 40
    /// clauses in document order, so the back half of a long contract never reached the screen:
    /// GitHub's liability and indemnity terms, T-Mobile's arbitration and bill-dispute deadline.)
    static func capClauses(_ clauses: [AnalyzedClause], limit: Int = 60) -> [AnalyzedClause] {
        guard clauses.count > limit else { return clauses }
        // Low ones always keep some room: with 60 high and medium clauses every low one was cut,
        // and the HUD lease lost its deposit refund rules.
        let lowLeft = max(12, limit - clauses.filter { $0.risk != .low }.count)
        // Among the low ones, substance stays and filler goes: GitHub's venue clause was cut
        // while three definitions at the top of the page were kept.
        func substance(_ clause: AnalyzedClause) -> Int {
            let t = clause.quote.lowercased()
            var score = 0
            if ["court", "jurisdiction", "governed by", "deposit", "refund", "$", "days", "notice", "terminat", "consent", "contact you", "marketing", "autodial", "text message"].contains(where: t.contains) { score += 2 }
            if ["\" means", "” means", " means ", "refers to", "defined", "table of contents"].contains(where: t.contains) { score -= 3 }
            if clause.quote.split(separator: " ").count < 12 { score -= 2 }
            return score
        }
        let lows = clauses.indices.filter { clauses[$0].risk == .low }
        let keep = Set(lows.sorted { (substance(clauses[$0]), -$0) > (substance(clauses[$1]), -$1) }.prefix(lowLeft))
        return clauses.indices.filter { clauses[$0].risk != .low || keep.contains($0) }.map { clauses[$0] }
    }

    static func mergeClauses(_ clauses: [AnalyzedClause], limit: Int = 400) -> [AnalyzedClause] {
        var result: [AnalyzedClause] = []
        var indexByKey: [String: Int] = [:]
        for clause in clauses {
            let title = clause.title.trimmed
            guard !title.isEmpty else { continue }
            // Same title = same clause, even if the model filed it under two categories
            // ("Monthly Payment" and "Monthly Payments" too).
            let key = singularKey(title)
            // …but only with the same words. Long sentences all get a category's default title
            // ("Penalties and Fees"), and the HUD lease's late fee was silently replaced by its
            // false-information penalties 27 sections later.
            let echo = FactCheck.isPromptEcho(clause.quote)
            let quoteKey = echo ? "" : "q|" + String(normalizedKey(clause.quote).prefix(60))
            let sameWords = quoteKey.count > 12 ? indexByKey[quoteKey] : nil
            let sameTitle = indexByKey[key].flatMap { index -> Int? in
                let mine = normalizedKey(clause.quote), theirs = normalizedKey(result[index].quote)
                let overlap = mine.isEmpty || theirs.isEmpty || mine.contains(theirs.prefix(40)) || theirs.contains(mine.prefix(40))
                return overlap && !echo ? index : nil
            }
            if let existing = sameWords ?? sameTitle {
                // The first one keeps its place and its words; only the rating can go up.
                if rank(clause.risk) > rank(result[existing].risk) { result[existing].risk = clause.risk }
                if result[existing].quote.isEmpty { result[existing].quote = clause.quote }
                continue
            }
            var cleaned = clause
            let letters = title.filter(\.isLetter)
            cleaned.title = letters.count > 3 && letters == letters.uppercased() ? PlainTextFormat.titleCased(title) : title
            result.append(cleaned)
            if indexByKey[key] == nil { indexByKey[key] = result.count - 1 }
            if quoteKey.count > 12 { indexByKey[quoteKey] = result.count - 1 }
        }
        return Array(result.prefix(limit))
    }

    static let genericPartyWords: Set<String> = [
        "landlord", "tenant", "lessor", "lessee", "party", "parties", "employer", "employee",
        "client", "contractor", "company", "buyer", "seller", "customer", "provider", "owner",
        "manager", "propertymanager", "recipient", "discloser", "consultant",
        "you", "we", "us", "our", "none", "na", "unknown",
        "government", "thirdparty", "thirdparties", "public", "affiliates", "affiliate", "user", "users", "collectionagency", "court", "arbitrator", "member", "club", "homeclub", "designer", "subtenant", "subletter",
        "sublessee", "sublessor", "receivingparty", "disclosingparty", "licensee", "licensor", "renter",
        "resident", "borrower", "lender", "purchaser", "vendor", "supplier", "freelancer", "dealer", "owners"
    ]

    /// Labels that are the prompt's own placeholders copied back by the model.
    static let promptEchoes: Set<String> = ["when", "what", "date", "whenitis", "whathappensthen", "wheninthecontractswords", "whenithappens", "whathappens",
                                            "whatitis", "thedateorperiodaswritten", "dateorperiod", "deadline"]

    static let emptyValues: Set<String> = ["none", "na", "notspecified", "nospecificdates", "notstated", "nonestated", "unknown", "nodates", "nodate"]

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
            if let existing = indexByKey[key] {
                if result[existing].role.isEmpty { result[existing].role = party.role.trimmed }
            } else {
                // No model-written obligations: they swapped sides in testing (a mutual NDA read as one-way).
                result.append(AnalyzedParty(name: name, role: party.role.trimmed, obligations: []))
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
        for var date in dates {
            // "When it happens = February 1, 2027": the label is the prompt's, the date is real.
            if promptEchoes.contains(normalizedKey(date.label)), hasCalendarDate(date.value) { date.label = "Date in the contract" }
            let label = date.label.trimmed
            let value = date.value.trimmed
            guard !label.isEmpty, !value.isEmpty,
                  !emptyValues.contains(normalizedKey(value)),
                  !normalizedKey(label).hasPrefix("nospecific"),
                  normalizedKey(label) != normalizedKey(value),
                  !isAnswerWord(value), !isAnswerWord(label),
                  hasTimeSignal(value),
                  label.range(of: #"^\d+\.\s"#, options: .regularExpression) == nil,
                  !normalizedKey(label).hasPrefix("nofixed"),
                  !promptEchoes.contains(normalizedKey(label)),
                  // "60 days = 60 days", "Section 14 = Section 14 of 14": the label must say what it is.
                  !hasTimeSignal(label),
                  // A whole sentence is not a date; neither is an age limit.
                  value.split(separator: " ").count <= 14, !normalizedKey(label).hasPrefix("age"),
                  // "Effective Date = fourteen (14) days after the Effective Date": the label is the anchor, not the event.
                  !(normalizedKey(label).count >= 6 && normalizedKey(value).contains(normalizedKey(label))),
                  label.range(of: #"\d"#, options: .regularExpression) == nil else { continue }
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

    /// A date value must say when: a number, a month, or a spelled-out amount of time
    /// ("four weeks"). Drops "assigned parking space", "how to send legal notices", etc.
    static func hasCalendarDate(_ value: String) -> Bool {
        value.range(of: #"\b(19|20)\d{2}\b"#, options: .regularExpression) != nil
    }

    static func hasTimeSignal(_ value: String) -> Bool {
        let lower = value.lowercased()
        // How often, not when ("3 times per week").
        if lower.range(of: #"\btimes?\s*(per|a|/|each)\b"#, options: .regularExpression) != nil { return false }
        let months = ["january", "february", "march", "april", "may ", "june", "july", "august", "september", "october", "november", "december"]
        if months.contains(where: (lower + " ").contains) { return true }
        if lower.range(of: #"\b\d{1,2}/\d{1,2}(/\d{2,4})?\b"#, options: .regularExpression) != nil { return true }
        if lower.range(of: #"\b(19|20)\d{2}\b"#, options: .regularExpression) != nil { return true }
        if ["annual", "monthly", "weekly", "daily", "each month", "every month", "each year", "quarterly"].contains(where: lower.contains) { return true }
        let numberWords = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
                           "fourteen", "fifteen", "twenty", "thirty", "forty", "forty-five", "sixty", "ninety", "first", "last"]
        let units = ["day", "week", "month", "year", "hour"]
        let words = Set(lower.split(whereSeparator: { !$0.isLetter && $0 != "-" }).map(String.init))
        let hasNumber = lower.contains(where: \.isNumber) || numberWords.contains(where: words.contains)
        return hasNumber && units.contains(where: lower.contains)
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

    /// Bands fitted to the clause formula (all-low ≈ 15, all-medium ≈ 50, all-high ≈ 93) and checked
    /// against 9 test contracts on an iPhone: fair lease 32 → low, one-sided contracts 61–76 → high.
    static func riskLevel(forScore score: Int) -> AIRisk {
        switch score {
        case ..<40: return .low
        // 55, not 60: one-sided test contracts scored 51–74 from run to run, fair ones 26–38.
        case 40..<55: return .medium
        default: return .high
        }
    }

    // MARK: Built from the clauses and their contract words

    /// The first words of a clause's contract text, for short lists.
    static func snippet(_ text: String, words: Int = 22) -> String {
        let parts = text.split(separator: " ")
        return parts.count > words ? parts.prefix(words).joined(separator: " ") + "…" : text
    }

    /// The most important high-risk clauses, in contract order.
    static func concerns(from clauses: [AnalyzedClause], limit: Int = 3) -> [String] {
        let priority: [AIClauseCategory] = [.autoRenewal, .penalty, .indemnification, .liability, .disputeResolution,
                                            .nonCompete, .termination, .payment, .intellectualProperty, .confidentiality, .other]
        return clauses
            .enumerated()
            .filter { $0.element.risk == .high }
            .sorted { (priority.firstIndex(of: $0.element.category) ?? 99, $0.offset) < (priority.firstIndex(of: $1.element.category) ?? 99, $1.offset) }
            .prefix(limit)
            .map { "\($0.element.title): “\(snippet($0.element.quote))”" }
    }

    /// Words that cost the reader whichever side they bind: a clause with one is never "low".
    static let costlyWords = ["non-refundable", "nonrefundable", "waive", "forfeit", "sole discretion", "in no event",
                              "not exceed", "whether or not", "regardless", "without notice", "deemed accepted", "lien",
                              "no refund", "net 90", "net ninety", "ninety (90) days", "not be accepted",
                              "not be liable", "not liable", "no liability", "not guaranteed", "disclaim", "\"as is\"", "“as is”",
                              "commercialize", "no credit", "estimate only", "only after", "only upon", "only if", "not responsible",
                              "royalty-free", "irrevocabl", "perpetual", "ai model", "machine learning", "artificial intelligence"]

    /// Wording that is one-sided whoever wrote it: a clause with it is never below "high",
    /// unless it binds both sides. (The model's medium/high call changes from run to run.)
    static let oneSidedWords = ["sole discretion", "sole and absolute discretion", "determination is final",
                                "liquidated damages", "regardless of fault", "regardless of who", "for any reason or no reason",
                                "negligence of", "all remaining", "remaining payments", "remainder of the term"]

    static func hasOneSidedWords(_ text: String) -> Bool {
        let plain = FactCheck.plain(text)
        if oneSidedWords.contains(where: plain.contains) { return true }
        // "waives any right to a jury trial", but not "nothing here waives either party's right to a jury trial".
        if plain.contains("waive"), plain.contains(" jury") || plain.contains("class action") {
            return plain.range(of: #"\b(not|nothing|neither|never|no)\b[^.]{0,80}waive"#, options: .regularExpression) == nil
        }
        // "may suspend … without notice", but not "will not enter without notice".
        if plain.contains("without notice") || plain.contains("with or without notice") {
            return plain.range(of: #"\b(not|never|no)\b[^.]{0,60}without notice"#, options: .regularExpression) == nil
        }
        return false
    }

    static func hasCostlyWords(_ text: String) -> Bool {
        let plain = FactCheck.plain(text)
        return costlyWords.contains(where: plain.contains)
    }

    /// Always agrees with the score, and names the clauses behind it.
    static func riskExplanation(score: Int, clauses: [AnalyzedClause], reader: String) -> String {
        guard !clauses.isEmpty else { return "" }
        let high = clauses.filter { $0.risk == .high }
        let medium = clauses.filter { $0.risk == .medium }.count
        let low = clauses.filter { $0.risk == .low }.count
        let total = clauses.count
        let highNames = high.prefix(3).map(\.title).joined(separator: ", ")
        func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
        switch riskLevel(forScore: score) {
        case .low:
            var text = "Most terms are standard for \(reader): \(low) of \(total) clauses are low risk."
            if medium > 0 { text += " \(count(medium, "is", "are")) worth a closer look." }
            if !high.isEmpty { text += " \(count(high.count, "is one-sided or costly", "are one-sided or costly")): \(highNames)." }
            return text
        case .medium:
            var text = "Some terms deserve a careful look for \(reader)."
            if !high.isEmpty { text += " \(count(high.count, "clause is", "clauses are")) one-sided or costly: \(highNames)." }
            text += " \(count(medium, "is", "are")) worth asking about, and \(low) \(low == 1 ? "is" : "are") standard."
            return text
        case .high:
            return "Several terms are one-sided or costly for \(reader): \(high.count) of \(total) clauses are high risk, including \(highNames). Read those clauses before signing."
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

    /// What the review did, in facts only (the model's own summary held many of the wrong statements).
    /// Fill-in blanks ("Rent: $______") in a form contract.
    static func blankCount(in text: String) -> Int {
        (try? NSRegularExpression(pattern: "_{4,}"))?.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)) ?? 0
    }

    static func factSummary(documentType: AIDocumentType, clauses: [AnalyzedClause], dateCount: Int, reader: String, blanks: Int = 0) -> String {
        guard !clauses.isEmpty else {
            return "ContractLens read this \(documentType.noun) for \(reader) but found no terms to flag. Check the Text tab to make sure the document was read correctly."
        }
        var text = "ContractLens read this \(documentType.noun) for \(reader) and marked \(clauses.count) \(clauses.count == 1 ? "term" : "terms"). "
            + "Each one on the Clauses tab shows the contract's exact words, with amounts, time limits, and duty words highlighted, plus what to check."
        if dateCount > 0 {
            text += " \(dateCount) \(dateCount == 1 ? "date or deadline is" : "dates and deadlines are") listed on the Dates tab."
        }
        if blanks > 0 {
            text += " This document has \(blanks) \(blanks == 1 ? "blank" : "blanks") to fill in: check what is written in each before you sign."
        }
        return text
    }
}

extension AnalyzedClause {
    init(_ clause: SectionClause) {
        self.init(title: clause.title, quote: clause.quote.trimmed, explanation: "", risk: clause.risk, riskReason: "", category: clause.category)
    }
}

extension AIDocumentType {
    /// "this lease", "this contract": used in the summary sentence.
    var noun: String {
        switch self {
        case .lease: return "lease"
        case .employment: return "employment agreement"
        case .nda: return "nondisclosure agreement"
        case .freelance: return "freelance agreement"
        case .service: return "service agreement"
        case .other: return "contract"
        }
    }

    /// Title when the contract has no heading line.
    var defaultTitle: String {
        switch self {
        case .lease: return "Lease Agreement"
        case .employment: return "Employment Agreement"
        case .nda: return "Nondisclosure Agreement"
        case .freelance: return "Freelance Agreement"
        case .service: return "Service Agreement"
        case .other: return "Contract"
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - Plain-text fallback format (pure, unit tested)

enum PlainTextFormat {

    static let categoryNames = "autoRenewal, termination, penalty, nonCompete, liability, indemnification, confidentiality, intellectualProperty, disputeResolution, payment, other"

    static func sectionPrompt(label: String, text: String, perspective: String = "") -> String {
        """
        \(perspective)
        List the important clauses in this part of a contract, one per line, in this format:
        CLAUSE: category | risk | title of 2 to 5 words | the sentence that states it, copied word for word
        category is one of: \(categoryNames). risk is low, medium, or high.
        List each named person or company: PARTY: name | role
        List each date, deadline, or notice period: DATE: what happens | when it happens
        Plain text only. No markdown.

        \(label) of the contract:

        \(text)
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
            // "risk is medium | termination | why…" on its own line belongs to the clause above it.
            if stripped.lowercased().hasPrefix("risk is ") || stripped.lowercased().hasPrefix("risk: "), let last = result.last, last.0 == "CLAUSE" {
                result[result.count - 1].1 = last.1 + " | " + stripped
                continue
            }
            // "CLAUSE: confidentiality | low | Confidential Information" with the contract's words
            // on the line below: they belong to that clause.
            if let last = result.last, last.0 == "CLAUSE", stripped.split(separator: " ").count >= 8,
               !last.1.split(separator: "|").contains(where: { $0.split(separator: " ").count >= 8 && !FactCheck.isPromptEcho(String($0)) }) {
                result[result.count - 1].1 = last.1 + " | " + stripped
                continue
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
        var key = ContractResultMerger.normalizedKey(text)
        if key.hasPrefix("riskis") { key = String(key.dropFirst(6)) }
        else if key.hasPrefix("risklevel") { key = String(key.dropFirst(9)) }
        else if key.hasPrefix("risk"), key.count > 4 { key = String(key.dropFirst(4)) }   // "risk: medium"
        if key.hasSuffix("risk") { key = String(key.dropLast(4)) }
        switch key {
        case "low": return .low
        case "medium", "moderate": return .medium
        case "high": return .high
        default: return nil
        }
    }

    /// Splits "High – the company can…" into (.high, "The company can…").
    static func leadingRisk(_ text: String) -> (AIRisk, String)? {
        let separators = CharacterSet(charactersIn: " –—-:,.;()").union(.whitespaces)
        var source = Substring(text)
        if source.lowercased().hasPrefix("risk is ") { source = source.dropFirst(8) }
        let word = source.prefix(while: { !String($0).unicodeScalars.allSatisfy(separators.contains) })
        guard let level = exactRisk(String(word)) else { return nil }
        var rest = source.dropFirst(word.count).drop(while: { String($0).unicodeScalars.allSatisfy(separators.contains) })
        // "High risk because the fee…" → "The fee…"; "Medium risk if rent rises…" → "If rent rises…"
        for filler in ["risk because ", "risk, because ", "risk – ", "risk - ", "risk: ", "risk. ", "risk "] where rest.lowercased().hasPrefix(filler) {
            rest = rest.dropFirst(filler.count)
            break
        }
        if rest.lowercased().hasPrefix("because ") { rest = rest.dropFirst(8) }
        let trimmed = rest.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first else { return (level, "") }
        return (level, first.uppercased() + trimmed.dropFirst())
    }

    /// "jointAndseveralLiability" → "Joint And Several Liability".
    static func spacedTitle(_ text: String) -> String {
        guard !text.contains(" "), text.count > 6 else { return text }
        var out = ""
        for ch in text {
            if ch.isUppercase, let last = out.last, last.isLowercase { out.append(" ") }
            out.append(ch)
        }
        var words = out.split(separator: " ").map(String.init)
        // "Andseveral" style joins: split known small words off the front.
        words = words.flatMap { word -> [String] in
            for small in ["And", "Of", "Or", "The"] where word.hasPrefix(small) && word.count > small.count + 2 {
                let rest = word.dropFirst(small.count)
                return [small, rest.prefix(1).uppercased() + rest.dropFirst()]
            }
            return [word]
        }
        return words.joined(separator: " ")
    }

    /// The small model doesn't keep the field order reliably: it may put the category where the
    /// risk belongs, repeat the category, or start the reason with "High –". Find each piece
    /// wherever it is; the remaining fields keep their order (title, meaning, reason).
    static func parseClause(_ value: String) -> SectionClause? {
        // "the sentence that states it, copied word for word: If the unit is damaged…": the echo
        // goes, the real words after the colon stay.
        var fields = value.split(separator: "|", omittingEmptySubsequences: false).map(cleanValue)
            .map { field -> String in
                guard FactCheck.isPromptEcho(field) else { return field }
                var tail: Substring = ""
                if let phrase = field.range(of: "copied word for word", options: .caseInsensitive) {
                    tail = field[phrase.upperBound...]
                } else if let colon = field.firstIndex(of: ":") {
                    tail = field[field.index(after: colon)...]
                }
                let rest = cleanValue(Substring(tail.trimmingCharacters(in: CharacterSet(charactersIn: " ,:;\"“”'"))))
                return rest.split(separator: " ").count >= 5 && !FactCheck.isPromptEcho(rest) ? rest : ""
            }
            .filter { !$0.isEmpty }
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
        // Leftover risk words ("risk is medium") and repeats of the category aren't the title.
        let leftovers = fields.filter { exactRisk($0) != nil || (isCategory($0) && category($0) == clauseCategory) }
        if level == nil, let first = leftovers.compactMap(exactRisk).first { level = first }
        if leftovers.count < fields.count { fields.removeAll { leftovers.contains($0) } }
        guard !fields.isEmpty else { return nil }

        // Sort the rest by shape instead of position: titles are short, explanations are sentences.
        // On a real iPhone the model wrote "Termination | START DATE AND POSITION | Your job starts…",
        // which a positional reader turned into a clause titled "Termination".
        let isShort: (String) -> Bool = { $0.split(separator: " ").count <= 9 && !$0.hasSuffix(".") }
        let shortFields = fields.filter(isShort)
        let longFields = fields.filter { !isShort($0) }
        let titleSource = shortFields.first(where: { !isCategory($0) }) ?? shortFields.first ?? ""
        guard var explanation = longFields.first ?? shortFields.dropFirst().first else { return nil }
        var reason = longFields.dropFirst().joined(separator: " ")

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

        var title = titleSource.isEmpty ? fallbackTitle(from: explanation, category: clauseCategory) : spacedTitle(titleSource)
        let letters = title.filter(\.isLetter)
        if letters.count > 3, letters == letters.uppercased() { title = title.lowercased().capitalized }
        title = title.prefix(1).uppercased() + title.dropFirst()
        // The long field is the clause's words from the contract (checked against the text later).
        return SectionClause(title: title, quote: explanation, category: clauseCategory, risk: level)
    }

    /// When the model gave only a sentence: use its opening phrase if short, else the category.
    static func fallbackTitle(from sentence: String, category: AIClauseCategory) -> String {
        let firstPhrase = sentence.split(whereSeparator: { ",;:—–".contains($0) }).first.map(String.init) ?? sentence
        let words = firstPhrase.split(separator: " ")
        if words.count <= 6 { return firstPhrase.trimmed }
        // The contract's own opening words. A category default ("Payment", "Ending the Contract")
        // sat over unrelated words: a deposit clause was titled "Ending the Contract".
        _ = category
        return words.prefix(6).joined(separator: " ") + "…"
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
        for (label, value) in labeledLines(reply) {
            let fields = value.split(separator: "|", omittingEmptySubsequences: false).map(cleanValue)
            switch label {
            case "CLAUSE":
                if let clause = parseClause(value) { clauses.append(clause) }
            case "PARTY":
                guard let name = fields.first, !name.isEmpty else { continue }
                // "PARTY: Tenant | tenant | low | Damages | Whenever damage is caused…" is a clause.
                if fields.count >= 4, fields.contains(where: { exactRisk($0) != nil }), fields.contains(where: { $0.split(separator: " ").count >= 8 }) {
                    // "name | role | risk | title | words" or "name | title | risk | words".
                    let riskAt = fields.firstIndex(where: { exactRisk($0) != nil }) ?? 2
                    let rest = riskAt >= 2 && fields.count >= 5 ? fields.dropFirst(2) : fields.dropFirst(1)
                    if let clause = parseClause(rest.joined(separator: " | ")) ?? parseClause(fields.dropFirst(1).joined(separator: " | ")) {
                        clauses.append(clause)
                    }
                    continue
                }
                parties.append(SectionParty(name: name, role: fields.count > 1 ? fields[1] : ""))
            case "DATE":
                // Seen on iPhone: "Yes if the signer must act | March 1, 2026", "Yes — rent is due | 11:59 p.m.".
                // Pull the yes/no answer out wherever it is; only a plain "yes" marks a deadline.
                var deadline = false
                var parts: [String] = []
                for rawField in fields where !rawField.isEmpty {
                    // "when it is: lease starts": the prompt's own words copied in front of the answer.
                    var field = rawField
                    if let echo = ["when it is:", "when it happens:", "what happens then:", "what happens:", "what it is:", "when:", "what:", "event:"]
                        .first(where: { rawField.lowercased().hasPrefix($0) }) {
                        field = rawField.dropFirst(echo.count).trimmingCharacters(in: .whitespaces)
                    }
                    guard !field.isEmpty else { continue }
                    let lower = field.lowercased()
                    if ContractResultMerger.normalizedKey(field) == "yes" { deadline = true; continue }
                    if ContractResultMerger.isAnswerWord(field) { continue }
                    if let prefix = ["yes —", "yes –", "yes -", "yes,", "yes:", "no —", "no –", "no -"].first(where: lower.hasPrefix) {
                        let rest = field.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                        if !rest.isEmpty { parts.append(rest.prefix(1).uppercased() + rest.dropFirst()) }
                        continue
                    }
                    parts.append(field)
                }
                guard parts.count >= 2 else { continue }
                var label = parts[0], dateValue = parts[1]
                if looksLikeDate(label) && !looksLikeDate(dateValue) { swap(&label, &dateValue) }
                // The prompt no longer asks yes/no (the model echoed it back); spot deadlines by wording.
                let combined = (label + " " + dateValue).lowercased()
                if ["deadline", "notice", "due", "no later", "before", "within", "must"].contains(where: combined.contains) {
                    deadline = true
                }
                label = label.prefix(1).uppercased() + label.dropFirst()
                dates.append(SectionDate(label: label, value: dateValue, isDeadline: deadline))
            default:
                continue
            }
        }
        // The model sometimes drops the "CLAUSE:" label ("6.1 Three-Day Right to Cancel. Member may
        // cancel… | low | Cancellation"): a line with a risk word between bars is still a clause.
        // Only when no labeled clause came back: otherwise an unlabeled line is a wrapped
        // continuation of the clause above it ("risk is medium | termination | …").
        for raw in (clauses.isEmpty ? reply.components(separatedBy: .newlines) : []) {
            let line = raw.trimmed.replacingOccurrences(of: #"^[-*•]\s*"#, with: "", options: .regularExpression)
            let upper = line.uppercased()
            guard !upper.hasPrefix("CLAUSE"), !upper.hasPrefix("PARTY"), !upper.hasPrefix("DATE"),
                  line.filter({ $0 == "|" }).count >= 2,
                  line.split(separator: "|").contains(where: { exactRisk(cleanValue($0)) != nil }),
                  let clause = parseClause(line),
                  !clauses.contains(where: { $0.quote == clause.quote }) else { continue }
            clauses.append(clause)
        }
        return SectionAnalysisOutput(clauses: Array(clauses.prefix(12)), parties: parties, dates: dates)
    }

    /// A title from the document's first heading line ("RESIDENTIAL LEASE AGREEMENT" → "Residential Lease Agreement").
    static func headingTitle(in text: String) -> String {
        let lines = text.components(separatedBy: .newlines).map(\.trimmed).filter { !$0.isEmpty }.prefix(8)
        for (index, line) in lines.enumerated() {
            // A scanned page header: "ROOMMATE SUBLEASE AGREEMENT          Thistledown Ave. #4C".
            var trimmed = (line.components(separatedBy: "   ").first ?? line).trimmed
            let letters = trimmed.filter(\.isLetter)
            // An all-caps line counts only as the first line: further down it is a section
            // heading ("GENERAL INFORMATION" became T-Mobile's title).
            guard (8...70).contains(trimmed.count), letters.count >= 6,
                  (index == 0 && letters.uppercased() == letters) || documentType(from: trimmed) != .other
                    || ["terms & conditions", "terms and conditions", "terms of use"].contains(where: trimmed.lowercased().contains) else { continue }
            // A title wrapped onto a second line: "Model Lease for Subsidized" / "Programs".
            if index + 1 < lines.count {
                let next = lines[lines.index(lines.startIndex, offsetBy: index + 1)]
                let joiner = ["for", "of", "and", "to", "the", "&"].contains(where: { trimmed.lowercased().hasSuffix(" " + $0) })
                    || trimmed.lowercased().hasSuffix("subsidized")
                if next.split(separator: " ").count <= 2, next.allSatisfy({ $0.isLetter || $0 == " " }), joiner || trimmed.split(separator: " ").count <= 4,
                   documentType(from: next) == .other || joiner {
                    trimmed += " " + next
                }
            }
            let hasLower = trimmed.contains(where: \.isLowercase)
            return hasLower ? trimmed : titleCased(trimmed)
        }
        // No title line (a web page's terms): name it from its opening words.
        let opening = text.prefix(1500).lowercased()
        for (phrase, title) in [("terms of service", "Terms of Service"), ("terms & conditions", "Terms & Conditions"),
                                ("terms and conditions", "Terms and Conditions"), ("terms of use", "Terms of Use")] where opening.contains(phrase) {
            return title
        }
        return ""
    }

    /// "SECURITY DEPOSIT" → "Security Deposit" (Foundation's capitalized makes "R00MMATE" "R00Mmate").
    static func titleCased(_ text: String) -> String {
        text.split(separator: " ").map { word in word.prefix(1).uppercased() + word.dropFirst().lowercased() }.joined(separator: " ")
    }

    /// Whole words only: "nda" inside "standard" or "calendar" made a gym membership an NDA.
    static func documentType(from text: String) -> AIDocumentType {
        let lower = " " + text.lowercased().split(whereSeparator: { !$0.isLetter }).joined(separator: " ") + " "
        func has(_ phrase: String) -> Bool { lower.contains(" \(phrase) ") || lower.contains(" \(phrase)s ") }
        if has("nda") || has("non disclosure") || has("nondisclosure") || has("confidentiality agreement") { return .nda }
        if has("lease") || has("sublease") || has("rental agreement") || has("tenancy") { return .lease }
        if has("employment") || has("offer letter") || has("job offer") || has("offer of employment") { return .employment }
        if has("freelance") || has("independent contractor") { return .freelance }
        if has("service") || has("membership") || has("subscription") || has("renovation") || has("construction")
            || has("home improvement") || has("terms of service") || has("terms conditions") || has("terms and conditions")
            || has("terms of use") { return .service }
        return .other
    }
}

/// First caller wins: a continuation is resumed once, by the result or by the timer.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

final class CancelHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (() -> Void)?
    private var cancelled = false
    func set(_ action: @escaping () -> Void) {
        lock.lock()
        let run = cancelled
        if !run { self.action = action }
        lock.unlock()
        if run { action() }
    }
    func cancel() {
        lock.lock()
        cancelled = true
        let action = self.action
        lock.unlock()
        action?()
    }
}

extension SectionAnalysisOutput: @unchecked Sendable {}
