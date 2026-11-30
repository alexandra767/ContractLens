import SwiftUI
import SwiftData
import PhotosUI

enum DocumentRoute: Hashable {
    case document(LegalDocument, autoStart: Bool)
}

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \LegalDocument.dateModified, order: .reverse) private var documents: [LegalDocument]

    @State private var path: [DocumentRoute] = []
    @State private var showingImportSheet = false
    @State private var showingSettings = false
    @State private var sharedImportError: String?
    @State private var isImportingShared = false

    var body: some View {
        NavigationStack(path: $path) {
            DocumentListView(
                documents: documents,
                showingImportSheet: $showingImportSheet,
                showingSettings: $showingSettings
            )
            .navigationDestination(for: DocumentRoute.self) { route in
                switch route {
                case .document(let document, let autoStart):
                    AnalysisView(document: document, autoStart: autoStart)
                }
            }
        }
        .overlay {
            if isImportingShared {
                ProgressView("Opening document…")
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .sheet(isPresented: $showingImportSheet) {
            DocumentImportSheet { document in
                open(document)
            }
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
        }
        // "Open in ContractLens" from Files, Mail, Safari, etc.
        .onOpenURL { url in
            Task { await importShared(url) }
        }
        #if DEBUG
        // Simulator testing: SIMCTL_CHILD_CL_SEED_FILE=/path/contract.pdf opens a file at launch.
        .task {
            let env = ProcessInfo.processInfo.environment
            // Relative paths are inside the app's Documents folder (how files reach a real iPhone).
            let seedURL = env["CL_SEED_FILE"].flatMap { seed -> URL? in
                guard !seed.isEmpty else { return nil }
                return seed.hasPrefix("/") ? URL(fileURLWithPath: seed) : URL.documentsDirectory.appendingPathComponent(seed)
            }
            if env["CL_DEMO_ANALYSIS"] != nil, let seedURL,
               let document = try? await DocumentImportService().importFile(at: seedURL, context: modelContext) {
                try? AIAnalysisService.save(DemoAnalysis.sample(), to: document, in: modelContext)
                path = [.document(document, autoStart: false)]
            } else if let seedURL {
                print("[Seed] \(seedURL.lastPathComponent) exists=\(FileManager.default.fileExists(atPath: seedURL.path))")
                await importShared(seedURL)
            } else if ProcessInfo.processInfo.environment["CL_OPEN_FIRST"] != nil, let first = documents.first {
                path = [.document(first, autoStart: false)]
            }
        }
        #endif
        .alert("Couldn't Open Document", isPresented: .init(
            get: { sharedImportError != nil },
            set: { if !$0 { sharedImportError = nil } }
        )) {
            Button("OK", role: .cancel) { sharedImportError = nil }
        } message: {
            Text(sharedImportError ?? "")
        }
    }

    private func open(_ document: LegalDocument) {
        path = [.document(document, autoStart: true)]
    }

    private func importShared(_ url: URL) async {
        guard url.isFileURL else { return }
        isImportingShared = true
        defer { isImportingShared = false }
        do {
            let document = try await DocumentImportService().importFile(at: url, context: modelContext)
            showingImportSheet = false
            showingSettings = false
            open(document)
        } catch {
            #if DEBUG
            print("[Seed] import failed: \(error)")
            #endif
            sharedImportError = error.localizedDescription
        }
    }
}

struct DocumentImportSheet: View {
    let onImported: (LegalDocument) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var viewModel = DocumentImportViewModel()
    @State private var selectedPhotoItems: [PhotosPickerItem] = []

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Text("Import Document")
                    .font(.title2.bold())
                    .padding(.top)

                VStack(spacing: 16) {
                    ImportOptionButton(
                        title: "Scan Document",
                        subtitle: "Use your camera to scan pages",
                        icon: "camera.fill",
                        color: .clSky
                    ) {
                        viewModel.showingCamera = true
                    }
                    .disabled(viewModel.isProcessing)

                    ImportOptionButton(
                        title: "Import PDF",
                        subtitle: "Choose a PDF from Files",
                        icon: "doc.fill",
                        color: .clNavy
                    ) {
                        viewModel.showingFileImporter = true
                    }
                    .disabled(viewModel.isProcessing)

                    PhotosPicker(
                        selection: $selectedPhotoItems,
                        maxSelectionCount: 30,
                        selectionBehavior: .ordered,
                        matching: .images
                    ) {
                        ImportOptionRow(
                            title: "Import from Photos",
                            subtitle: "Pick one or more photos of the pages, in order",
                            icon: "photo.fill",
                            color: .green
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isProcessing)
                }
                .padding(.horizontal)

                if viewModel.isProcessing {
                    ProgressView("Reading the text…")
                        .padding()
                }

                Text("You can also open a PDF from Files, Mail, or Safari: tap Share, then ContractLens.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)

                Spacer()
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .fullScreenCover(isPresented: $viewModel.showingCamera) {
                CameraScannerView { images in
                    Task { await finish(viewModel.importCameraImages(images, context: modelContext)) }
                }
                .ignoresSafeArea()
            }
            .fileImporter(
                isPresented: $viewModel.showingFileImporter,
                allowedContentTypes: [.pdf],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        Task { await finish(viewModel.importPDF(from: url, context: modelContext)) }
                    }
                case .failure(let error):
                    viewModel.errorMessage = error.localizedDescription
                }
            }
            .onChange(of: selectedPhotoItems) {
                let items = selectedPhotoItems
                guard !items.isEmpty else { return }
                selectedPhotoItems = []
                Task {
                    var images: [UIImage] = []
                    for item in items {
                        if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                            images.append(image)
                        }
                    }
                    guard !images.isEmpty else {
                        viewModel.errorMessage = "Failed to load the selected photos."
                        return
                    }
                    await finish(viewModel.importPhotos(images, context: modelContext))
                }
            }
            .alert("Import Error", isPresented: .init(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { viewModel.errorMessage = nil }
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
        }
        .interactiveDismissDisabled(viewModel.isProcessing)
    }

    private func finish(_ document: LegalDocument?) async {
        guard let document else { return }
        dismiss()
        // Let the sheet finish closing before pushing the document screen.
        try? await Task.sleep(for: .milliseconds(350))
        onImported(document)
    }
}

struct ImportOptionButton: View {
    let title: String
    let subtitle: String
    let icon: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ImportOptionRow(title: title, subtitle: subtitle, icon: icon, color: color)
        }
        .buttonStyle(.plain)
    }
}

struct ImportOptionRow: View {
    let title: String
    let subtitle: String
    let icon: String
    let color: Color

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.white)
                .frame(width: 48, height: 48)
                .background(color, in: RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .foregroundStyle(.tertiary)
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .contentShape(Rectangle())
    }
}
