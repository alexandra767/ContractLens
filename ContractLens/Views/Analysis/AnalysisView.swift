import SwiftUI
import SwiftData

struct AnalysisView: View {
    let document: LegalDocument
    var autoStart: Bool = false

    @Environment(AIAvailabilityService.self) private var aiAvailability
    @Environment(\.modelContext) private var modelContext

    @State private var viewModel = AnalysisViewModel()
    @State private var selectedTab: Int = {
        #if DEBUG
        return Int(ProcessInfo.processInfo.environment["CL_START_TAB"] ?? "") ?? 0
        #else
        return 0
        #endif
    }()
    @State private var didAutoStart = false
    @State private var showingRename = false
    @State private var renameText = ""
    @State private var showingReanalyzeConfirm = false
    @State private var exportItem: ExportFile?
    @State private var pendingRole: String?

    var body: some View {
        Group {
            if viewModel.isAnalyzing {
                AnalysisProgressView(viewModel: viewModel)
            } else if let analysis = document.analysis {
                analysisContent(analysis)
            } else {
                noAnalysisView
            }
        }
        .navigationTitle(document.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if document.analysis != nil {
                        Button {
                            exportPDF()
                        } label: {
                            Label("Share PDF Report", systemImage: "square.and.arrow.up")
                        }
                        Button {
                            showingReanalyzeConfirm = true
                        } label: {
                            Label("Re-Analyze", systemImage: "arrow.clockwise")
                        }
                        .disabled(!aiAvailability.isAvailable || viewModel.isAnalyzing)
                    }
                    Button {
                        renameText = document.title
                        showingRename = true
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("More")
            }
        }
        .sheet(item: $exportItem) { item in
            ActivityView(items: [item.url])
                .presentationDetents([.medium, .large])
        }
        .alert("Analysis Didn't Finish", isPresented: .init(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.dismissError() } }
        )) {
            Button("Try Again") {
                viewModel.dismissError()
                startAnalysis()
            }
            Button("OK", role: .cancel) { viewModel.dismissError() }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .alert("Review for the \(pendingRole ?? "")?", isPresented: .init(
            get: { pendingRole != nil },
            set: { if !$0 { pendingRole = nil } }
        )) {
            Button("Re-Analyze") {
                let role = pendingRole
                pendingRole = nil
                startAnalysis(signerRole: role)
            }
            Button("Cancel", role: .cancel) { pendingRole = nil }
        } message: {
            Text("Apple Intelligence reads the contract again from the \(pendingRole ?? "other side")'s point of view. The current results are replaced.")
        }
        .alert("Re-Analyze This Document?", isPresented: $showingReanalyzeConfirm) {
            Button("Re-Analyze") { startAnalysis() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The current results will be replaced, including any clauses you flagged.")
        }
        .alert("Rename Document", isPresented: $showingRename) {
            TextField("Name", text: $renameText)
            Button("Save") {
                let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                document.title = trimmed
                document.dateModified = Date()
                try? modelContext.save()
            }
            Button("Cancel", role: .cancel) {}
        }
        .task {
            aiAvailability.refresh()
            #if DEBUG
            print("[Seed] analysis view: available=\(aiAvailability.isAvailable) status=\(aiAvailability.title) autoStart=\(autoStart) hasAnalysis=\(document.analysis != nil)")
            #endif
            guard aiAvailability.isAvailable else { return }
            viewModel.prewarm()
            if autoStart, !didAutoStart, document.analysis == nil {
                didAutoStart = true
                startAnalysis()
            }
        }
    }

    private func startAnalysis(signerRole: String? = nil) {
        aiAvailability.refresh()
        guard aiAvailability.isAvailable else { return }
        // Re-Analyze keeps the side the person chose.
        let role = signerRole ?? document.analysis.map(\.signerRole).flatMap { $0.isEmpty ? nil : $0 }
        viewModel.analyze(document: document, context: modelContext, signerRole: role)
    }

    /// Sides this contract names, for "Reviewed for".
    private var roleChoices: [String] {
        var roles = SignerRoleDetector.detect(in: document.rawText).candidates
        if let current = document.analysis?.signerRole, !current.isEmpty, current != "you", !roles.contains(current) {
            roles.insert(current, at: 0)
        }
        return roles
    }

    @ViewBuilder
    private func reviewedForBar(_ analysis: DocumentAnalysis) -> some View {
        let choices = roleChoices.filter { $0 != analysis.signerRole }
        if !analysis.reviewedForText.isEmpty || !choices.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "person.fill.checkmark").foregroundStyle(.clSky)
                Text(analysis.reviewedForText.isEmpty ? "Whose side are you on?" : "Reviewed for \(analysis.reviewedForText)")
                    .font(.caption)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !choices.isEmpty {
                    Menu {
                        Section("Review it for") {
                            ForEach(choices, id: \.self) { role in
                                Button("The \(role)") { pendingRole = role }
                            }
                        }
                    } label: {
                        Text("Change").font(.caption.bold())
                    }
                    .disabled(!aiAvailability.isAvailable || viewModel.isAnalyzing)
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
    }

    private func exportPDF() {
        let data = ExportService().generatePDFReport(for: document)
        let safeTitle = document.title
            .components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Reports", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(safeTitle.isEmpty ? "Contract" : safeTitle) - ContractLens Report.pdf")
        do {
            try data.write(to: url, options: .atomic)
            exportItem = ExportFile(url: url)
        } catch {
            viewModel.dismissError()
        }
    }

    // MARK: - No Analysis View

    private var noAnalysisView: some View {
        ScrollView {
            VStack(spacing: 24) {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 60))
                    .foregroundStyle(.clSky)
                    .padding(.top, 40)

                Text("Ready to Analyze")
                    .font(.title2.bold())

                Text("Apple Intelligence will read every page and flag the risky clauses. You'll see each one in the contract's own words, with amounts and deadlines highlighted and what to check. It takes a minute or two and stays on this device.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)

                if aiAvailability.isAvailable {
                    Button {
                        startAnalysis()
                    } label: {
                        Label("Analyze Document", systemImage: "sparkles")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(.clSky, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .padding(.horizontal, 40)
                } else {
                    AIUnavailableBanner()
                        .padding(.horizontal)
                }

                Text("\(document.rawText.count.formatted()) characters of text · \(document.pageCount) page\(document.pageCount == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.tertiary)

                LegalDisclaimerBanner()
                    .padding(.horizontal)
            }
            .padding(.bottom, 32)
        }
    }

    // MARK: - Analysis Content

    private func analysisContent(_ analysis: DocumentAnalysis) -> some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $selectedTab) {
                Text("Summary").tag(0)
                Text("Clauses").tag(1)
                Text("Parties").tag(2)
                Text("Dates").tag(3)
                Text("Text").tag(4)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 760)
            .padding()

            reviewedForBar(analysis)

            if viewModel.skippedSections > 0 {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    Text("Apple Intelligence couldn't read \(viewModel.skippedSections) part\(viewModel.skippedSections == 1 ? "" : "s") of this document, so those parts are shown in their own words, marked as not read. Re-Analyze from the ··· menu usually gets it.")
                        .font(.caption)
                    Spacer(minLength: 0)
                    Button {
                        viewModel.dismissSkippedNotice()
                    } label: {
                        Image(systemName: "xmark").font(.caption.bold())
                    }
                    .accessibilityLabel("Dismiss")
                }
                .padding(10)
                .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal)
                .padding(.bottom, 8)
            }

            TabView(selection: $selectedTab) {
                SummaryTabView(analysis: analysis)
                    .readableWidth()
                    .tag(0)

                ClauseListView(clauses: (document.clauses ?? []).sorted { $0.sortOrder < $1.sortOrder })
                    .tag(1)

                PartiesView(parties: analysis.parties)
                    .readableWidth()
                    .tag(2)

                KeyDatesView(dates: analysis.keyDates)
                    .readableWidth()
                    .tag(3)

                FullTextView(text: document.rawText)
                    .readableWidth()
                    .tag(4)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
    }
}

struct ExportFile: Identifiable {
    let url: URL
    var id: URL { url }
}

/// Standard iOS share sheet.
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
