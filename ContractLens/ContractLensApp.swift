import SwiftUI
import SwiftData

@main
struct ContractLensApp: App {
    @AppStorage("hasSeenOnboarding") private var hasSeenOnboarding = false
    @AppStorage("appLockEnabled") private var appLockEnabled = false
    @State private var isUnlocked = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var aiAvailability = AIAvailabilityService()

    let sharedModelContainer: ModelContainer = StoreSetup.makeContainer()

    var body: some Scene {
        WindowGroup {
            Group {
                if appLockEnabled && !isUnlocked {
                    AppLockView(isUnlocked: $isUnlocked)
                } else if hasSeenOnboarding {
                    ContentView()
                } else {
                    OnboardingView(hasSeenOnboarding: $hasSeenOnboarding)
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .background && appLockEnabled {
                    isUnlocked = false
                }
                if newPhase == .active {
                    // Apple Intelligence may have been turned on, or finished downloading.
                    aiAvailability.refresh()
                }
            }
        }
        .modelContainer(sharedModelContainer)
        .environment(aiAvailability)
    }
}

/// Builds the SwiftData store. iCloud Sync uses its own store file ("CloudStore") because
/// CloudKit needs history tracking from the start. In 1.0, switching sync on or off opened the
/// other file and every existing document seemed to vanish. Now documents are copied across.
enum StoreSetup {
    static let schema = Schema([LegalDocument.self, DocumentAnalysis.self, ContractClause.self])
    static let containerID = "iCloud.com.contractlens.app"

    static func localConfiguration() -> ModelConfiguration {
        ModelConfiguration(schema: schema, isStoredInMemoryOnly: false, cloudKitDatabase: .none)
    }

    static func cloudConfiguration(syncing: Bool) -> ModelConfiguration {
        ModelConfiguration(
            "CloudStore",
            schema: schema,
            isStoredInMemoryOnly: false,
            cloudKitDatabase: syncing ? .private(containerID) : .none
        )
    }

    @MainActor
    static func makeContainer() -> ModelContainer {
        // SwiftData doesn't always create Application Support on a fresh install, and then
        // falls back to an in-memory store that loses everything on quit.
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        }
        let defaults = UserDefaults.standard
        let wantsCloud = defaults.bool(forKey: "iCloudSyncEnabled")
        let previousMode = defaults.string(forKey: "lastStoreMode")

        var container: ModelContainer?
        var activeMode = "local"
        if wantsCloud {
            do {
                container = try ModelContainer(for: schema, configurations: [cloudConfiguration(syncing: true)])
                activeMode = "cloud"
                defaults.set(true, forKey: "cloudKitInitialized")
                defaults.set("", forKey: "cloudKitError")
            } catch {
                defaults.set(false, forKey: "cloudKitInitialized")
                defaults.set(error.localizedDescription, forKey: "cloudKitError")
            }
        }
        if container == nil {
            do {
                container = try ModelContainer(for: schema, configurations: [localConfiguration()])
            } catch {
                // Last resort so the app still opens; documents are not lost on disk.
                container = try? ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
            }
        }
        guard let container else { fatalError("Could not create any ModelContainer") }

        // Bring documents across when the active store changed (or on the first 1.0.1 launch with sync on).
        let sourceMode: String? = {
            if let previousMode, previousMode != activeMode { return previousMode }
            if previousMode == nil, activeMode == "cloud" { return "local" }
            return nil
        }()
        if let sourceMode {
            let source = sourceMode == "cloud" ? cloudConfiguration(syncing: false) : localConfiguration()
            copyDocuments(from: source, into: container)
        }
        defaults.set(activeMode, forKey: "lastStoreMode")
        return container
    }

    @MainActor
    static func copyDocuments(from configuration: ModelConfiguration, into destination: ModelContainer) {
        guard FileManager.default.fileExists(atPath: configuration.url.path(percentEncoded: false)),
              let sourceContainer = try? ModelContainer(for: schema, configurations: [configuration]) else { return }
        let source = sourceContainer.mainContext
        let target = destination.mainContext
        guard let documents = try? source.fetch(FetchDescriptor<LegalDocument>()), !documents.isEmpty else { return }
        let existingIDs = Set(((try? target.fetch(FetchDescriptor<LegalDocument>())) ?? []).map(\.id))

        for original in documents where !existingIDs.contains(original.id) {
            let copy = LegalDocument(
                id: original.id,
                title: original.title,
                documentType: original.documentType,
                rawText: original.rawText,
                sourceType: original.sourceType,
                pageCount: original.pageCount,
                thumbnailData: original.thumbnailData,
                dateCreated: original.dateCreated,
                dateModified: original.dateModified,
                isFavorite: original.isFavorite
            )
            target.insert(copy)
            if let analysis = original.analysis {
                let analysisCopy = DocumentAnalysis(
                    plainEnglishSummary: analysis.plainEnglishSummary,
                    overallRiskLevel: analysis.overallRiskLevel,
                    riskScore: analysis.riskScore,
                    partiesJSON: analysis.partiesJSON,
                    keyDatesJSON: analysis.keyDatesJSON,
                    obligationsJSON: analysis.obligationsJSON,
                    riskExplanation: analysis.riskExplanation,
                    topConcernsJSON: analysis.topConcernsJSON,
                    positiveAspectsJSON: analysis.positiveAspectsJSON,
                    questionsJSON: analysis.questionsJSON,
                    signerRole: analysis.signerRole,
                    dateAnalyzed: analysis.dateAnalyzed,
                    document: copy
                )
                target.insert(analysisCopy)
                copy.analysis = analysisCopy
            }
            var clauses: [ContractClause] = []
            for clause in original.clauses ?? [] {
                let clauseCopy = ContractClause(
                    title: clause.title,
                    originalText: clause.originalText,
                    plainEnglishExplanation: clause.plainEnglishExplanation,
                    riskLevel: clause.riskLevel,
                    riskReason: clause.riskReason,
                    category: clause.category,
                    isFlagged: clause.isFlagged,
                    sortOrder: clause.sortOrder,
                    document: copy
                )
                target.insert(clauseCopy)
                clauses.append(clauseCopy)
            }
            copy.clauses = clauses
        }
        try? target.save()
    }
}
