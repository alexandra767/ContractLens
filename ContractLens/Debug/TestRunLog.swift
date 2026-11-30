#if DEBUG
import Foundation

/// Debug builds only: writes every analysis (result or error, timing, engine notes) to
/// Documents/TestRuns/ so on-device test runs can be copied back to the Mac and reviewed.
@MainActor
enum TestRunLog {
    private static var notes: [String] = []
    private static var started = Date()

    static var directory: URL {
        URL.documentsDirectory.appendingPathComponent("TestRuns", isDirectory: true)
    }

    static func begin() {
        notes = []
        started = Date()
        // Lets the Mac test script see that an analysis really started (it relaunches if not).
        let directory = URL.documentsDirectory.appendingPathComponent("TestRuns", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? ISO8601DateFormatter().string(from: started).write(to: directory.appendingPathComponent("started.marker"), atomically: true, encoding: .utf8)
        let start = started
        notes.append("thermal at start: \(thermalName)")
        ContractAnalysisEngine.debugLog = { line in
            MainActor.assumeIsolated {
                notes.append(String(format: "[%5.1fs] ", Date().timeIntervalSince(start)) + line)
            }
        }
    }

    /// The phone slows itself down when hot; long test batches made runs up to 4x slower.
    static var thermalName: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "SERIOUS (slowed down)"
        case .critical: return "CRITICAL (slowed down)"
        @unknown default: return "unknown"
        }
    }

    static func finish(document: LegalDocument, result: ContractAnalysisResult?, error: Error?) {
        notes.append("thermal at end: \(thermalName)")
        let seconds = Date().timeIntervalSince(started)
        var lines = [
            "DOCUMENT: \(document.title)",
            "CHARS: \(document.rawText.count)  PAGES: \(document.pageCount)  TIME: \(String(format: "%.1f", seconds))s",
        ]
        if let error {
            lines.append("ERROR: \(error)")
            lines.append("SHOWN TO USER: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
        }
        if let r = result {
            lines += [
                "SECTIONS: \(r.sectionsAnalyzed) analyzed, \(r.sectionsSkipped) skipped",
                "REVIEWED FOR: \(r.signerRole.isEmpty ? "(unknown)" : r.signerRole)",
                "FACT CHECK REMOVED (\(r.factCheckRemovals.count)):\n" + r.factCheckRemovals.map { "  - \($0)" }.joined(separator: "\n"),
                "TITLE: \(r.title) | TYPE: \(r.documentType) | SCORE: \(r.riskScore) \(r.riskLevel)",
                "SUMMARY: \(r.summary)",
                "RISK: \(r.riskExplanation)",
                "CONCERNS:"] + r.topConcerns.map { "  - \($0)" } + [
                "POSITIVES:"] + r.positiveAspects.map { "  - \($0)" } + [
                "QUESTIONS:"] + r.questionsToAsk.map { "  - \($0)" } + [
                "PARTIES:"] + r.parties.map { "  - \($0.name) (\($0.role))" } + [
                "DATES:"] + r.dates.map { "  - \($0.label) = \($0.value)\($0.isDeadline ? " [deadline]" : "")" } + [
                "CLAUSES (\(r.clauses.count)):"] + r.clauses.map {
                    "  - [\($0.risk)] \($0.category) | \($0.title)\n      words: \($0.quote)"
                }
        }
        lines.append("TEXT READ (first 500 chars):\n\(document.rawText.prefix(500))")
        lines.append("ENGINE NOTES:")
        lines += notes.map { "  \($0)" }

        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let name = document.title.filter { $0.isLetter || $0.isNumber || $0 == " " }.prefix(40)
        let url = directory.appendingPathComponent("\(stamp) \(name).txt")
        // The shareable PDF report, so its layout can be checked too. Written before the
        // text log, because the Mac watcher treats a new .txt as "run finished".
        if result != nil {
            let report = ExportService().generatePDFReport(for: document)
            try? report.write(to: url.deletingPathExtension().appendingPathExtension("pdf"))
        }
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        print("[TestRunLog] wrote \(url.lastPathComponent)")
    }
}
#endif

