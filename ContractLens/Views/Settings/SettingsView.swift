import SwiftUI
import SwiftData
import LocalAuthentication

struct SettingsView: View {
    @Environment(AIAvailabilityService.self) private var aiAvailability
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @AppStorage("iCloudSyncEnabled") private var iCloudSyncEnabled = false
    @AppStorage("appLockEnabled") private var appLockEnabled = false
    @AppStorage("cloudKitInitialized") private var cloudKitInitialized = false
    @AppStorage("cloudKitError") private var cloudKitError = ""

    @State private var launchedWithICloud = UserDefaults.standard.bool(forKey: "iCloudSyncEnabled")
    @State private var showDeleteConfirmation = false
    @State private var appLockError: String?
    @State private var message: String?

    var body: some View {
        // One NavigationStack only (1.0 nested two, which doubled the navigation bar).
        NavigationStack {
            List {
                aiSection
                securitySection
                cloudSyncSection
                aboutSection
                legalSection
                dataSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert("Delete All Documents?", isPresented: $showDeleteConfirmation) {
                Button("Cancel", role: .cancel) {}
                Button("Delete All", role: .destructive) {
                    deleteAllDocuments()
                }
            } message: {
                Text("This permanently deletes every document and its analysis\(iCloudSyncEnabled ? " on all your devices" : ""). This can't be undone.")
            }
            .alert("App Lock", isPresented: .init(
                get: { appLockError != nil },
                set: { if !$0 { appLockError = nil } }
            )) {
                Button("OK", role: .cancel) { appLockError = nil }
            } message: {
                Text(appLockError ?? "")
            }
            .alert("ContractLens", isPresented: .init(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )) {
                Button("OK", role: .cancel) { message = nil }
            } message: {
                Text(message ?? "")
            }
            .onAppear { aiAvailability.refresh() }
        }
    }

    // MARK: - Sections

    private var aiSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: aiAvailability.systemImage)
                    .foregroundStyle(aiAvailability.isAvailable ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(aiAvailability.title)
                    Text(aiAvailability.message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Apple Intelligence")
        }
    }

    private var securitySection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { appLockEnabled },
                set: { newValue in setAppLock(newValue) }
            )) {
                Label("App Lock", systemImage: "faceid")
            }
        } header: {
            Text("Security")
        } footer: {
            Text("Require Face ID, Touch ID, or your passcode to open ContractLens.")
        }
    }

    private var cloudSyncSection: some View {
        Section {
            Toggle(isOn: $iCloudSyncEnabled) {
                Label("iCloud Sync", systemImage: "icloud.fill")
            }

            if iCloudSyncEnabled != launchedWithICloud {
                Label("Close and reopen ContractLens to finish turning iCloud Sync \(iCloudSyncEnabled ? "on" : "off"). Your documents come with you.", systemImage: "arrow.clockwise")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if iCloudSyncEnabled {
                Label(cloudKitInitialized ? "Syncing with your iCloud account" : "iCloud isn't available. Check that you're signed in to iCloud, then reopen ContractLens.",
                      systemImage: cloudKitInitialized ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(cloudKitInitialized ? .green : .orange)
            }
        } header: {
            Text("Cloud Sync")
        } footer: {
            Text("Keeps your documents and analyses in your private iCloud on all your iPhones and iPads. Only you can see them.")
        }
    }

    private var aboutSection: some View {
        Section("About") {
            HStack {
                Label("Version", systemImage: "info.circle")
                Spacer()
                Text(appVersion)
                    .foregroundStyle(.secondary)
            }

            NavigationLink {
                HelpView()
            } label: {
                Label("Help & Support", systemImage: "questionmark.circle.fill")
            }

            NavigationLink {
                AboutView()
            } label: {
                Label("About ContractLens", systemImage: "doc.text.magnifyingglass")
            }

            NavigationLink {
                PrivacyPolicyView()
            } label: {
                Label("Privacy Policy", systemImage: "hand.raised.fill")
            }
        }
    }

    private var legalSection: some View {
        Section("Legal") {
            Text(AppConstants.legalDisclaimer)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var dataSection: some View {
        Section("Data") {
            Button(role: .destructive) {
                showDeleteConfirmation = true
            } label: {
                Label("Delete All Documents", systemImage: "trash")
                    .foregroundStyle(.red)
            }
        }
    }

    // MARK: - Helpers

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    /// Turning App Lock on first proves the device can unlock it, so nobody locks themselves out.
    private func setAppLock(_ enabled: Bool) {
        guard enabled else {
            appLockEnabled = false
            return
        }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            appLockError = "Set up a passcode or Face ID in the Settings app first, then turn on App Lock."
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Turn on App Lock for ContractLens") { success, _ in
            Task { @MainActor in
                if success { appLockEnabled = true }
            }
        }
    }

    /// Deletes clauses and analyses explicitly: a bulk delete of documents alone does not run
    /// the cascade rule, which left orphaned analyses behind in 1.0.
    private func deleteAllDocuments() {
        do {
            try modelContext.delete(model: ContractClause.self)
            try modelContext.delete(model: DocumentAnalysis.self)
            try modelContext.delete(model: LegalDocument.self)
            try modelContext.save()
            message = "All documents were deleted."
        } catch {
            message = "Couldn't delete everything: \(error.localizedDescription)"
        }
    }
}

#Preview {
    SettingsView()
        .environment(AIAvailabilityService())
}
