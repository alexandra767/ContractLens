import Foundation
import SwiftData
import UIKit

@Observable @MainActor
final class AnalysisViewModel {

    enum AnalysisState: Equatable {
        case idle
        case analyzing
        case completed
        case error(String)
    }

    private(set) var state: AnalysisState = .idle
    /// Sections the model refused or couldn't read (shown once after the analysis).
    private(set) var skippedSections = 0

    var progress: AnalysisProgress { analysisService.progress }

    private let analysisService = AIAnalysisService()
    private var analysisTask: Task<Void, Never>?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    var isAnalyzing: Bool { state == .analyzing }

    var errorMessage: String? {
        if case .error(let message) = state { return message }
        return nil
    }

    func prewarm() {
        analysisService.prewarm()
    }

    // MARK: - Analysis

    /// Starts (or restarts) the on-device analysis. Replaces any earlier analysis of the document.
    /// `signerRole` re-reads the contract for the other side ("Client" instead of "Designer").
    func analyze(document: LegalDocument, context: ModelContext, signerRole: String? = nil) {
        guard state != .analyzing else { return }

        state = .analyzing
        skippedSections = 0
        analysisService.reset()
        keepAwake(true)

        #if DEBUG
        TestRunLog.begin()
        #endif
        analysisTask = Task {
            defer { keepAwake(false) }
            do {
                let result = try await analysisService.analyzeDocument(document, signerRole: signerRole, modelContext: context)
                #if DEBUG
                TestRunLog.finish(document: document, result: result, error: nil)
                #endif
                guard state == .analyzing else { return }
                skippedSections = result.sectionsSkipped
                state = .completed
            } catch ContractAnalysisError.cancelled {
                state = .idle
            } catch is CancellationError {
                state = .idle
            } catch {
                #if DEBUG
                TestRunLog.finish(document: document, result: nil, error: error)
                #endif
                guard state == .analyzing else { return }
                state = .error((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    func cancelAnalysis() {
        analysisTask?.cancel()
        analysisTask = nil
        state = .idle
        keepAwake(false)
    }

    func dismissError() {
        if case .error = state { state = .idle }
    }

    func dismissSkippedNotice() {
        skippedSections = 0
    }

    // MARK: - Keep the analysis alive

    /// Stops the screen locking mid-analysis and asks iOS for extra time if the person switches apps.
    private func keepAwake(_ on: Bool) {
        UIApplication.shared.isIdleTimerDisabled = on
        if on {
            guard backgroundTask == .invalid else { return }
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "ContractAnalysis") { [weak self] in
                MainActor.assumeIsolated { self?.endBackgroundTask() }
            }
        } else {
            endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
