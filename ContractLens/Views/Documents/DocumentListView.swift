import SwiftUI
import SwiftData

struct DocumentListView: View {
    let documents: [LegalDocument]
    @Binding var showingImportSheet: Bool
    @Binding var showingSettings: Bool

    @Environment(AIAvailabilityService.self) private var aiAvailability
    @Environment(\.modelContext) private var modelContext

    @State private var viewModel = DocumentListViewModel()
    @State private var renamingDocument: LegalDocument?
    @State private var renameText = ""

    private let columns = [
        GridItem(.adaptive(minimum: 160), spacing: 16)
    ]

    var body: some View {
        Group {
            if documents.isEmpty {
                emptyState
            } else {
                documentGrid
            }
        }
        .navigationTitle("ContractLens")
        .searchable(text: $viewModel.searchText, prompt: "Search contracts")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingImportSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Import document")
            }
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    showingSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort", selection: $viewModel.sortOrder) {
                        ForEach(DocumentListViewModel.SortOrder.allCases, id: \.self) { order in
                            Text(order.rawValue).tag(order)
                        }
                    }

                    Divider()

                    Menu("Filter by Type") {
                        Button("All Types") { viewModel.selectedDocumentType = nil }
                        ForEach(DocumentType.allCases) { type in
                            Button(type.displayName) {
                                viewModel.selectedDocumentType = type
                            }
                        }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }
                .accessibilityLabel("Sort and filter")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !aiAvailability.isAvailable {
                AIUnavailableBanner()
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            }
        }
        .alert("Delete Document?", isPresented: $viewModel.showingDeleteConfirmation) {
            Button("Delete", role: .destructive) {
                viewModel.deleteDocument(context: modelContext)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will permanently delete the document and its analysis.")
        }
        .alert("Rename Document", isPresented: .init(
            get: { renamingDocument != nil },
            set: { if !$0 { renamingDocument = nil } }
        )) {
            TextField("Name", text: $renameText)
            Button("Save") {
                if let document = renamingDocument {
                    viewModel.renameDocument(document, to: renameText, context: modelContext)
                }
                renamingDocument = nil
            }
            Button("Cancel", role: .cancel) { renamingDocument = nil }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Documents", systemImage: "doc.text.magnifyingglass")
        } description: {
            Text("Scan or import a lease, job offer, NDA, or any contract. ContractLens flags the risky parts and shows them in the contract's own words.")
        } actions: {
            Button {
                showingImportSheet = true
            } label: {
                Text("Import Document")
                    .font(.headline)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var documentGrid: some View {
        let shown = viewModel.filteredDocuments(documents)
        return ScrollView {
            if shown.isEmpty {
                ContentUnavailableView.search(text: viewModel.searchText)
                    .padding(.top, 40)
            }
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(shown) { document in
                    NavigationLink(value: DocumentRoute.document(document, autoStart: false)) {
                        DocumentCardView(document: document)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            renameText = document.title
                            renamingDocument = document
                        } label: {
                            Label("Rename", systemImage: "pencil")
                        }

                        Button {
                            viewModel.toggleFavorite(document, context: modelContext)
                        } label: {
                            Label(
                                document.isFavorite ? "Unfavorite" : "Favorite",
                                systemImage: document.isFavorite ? "star.slash" : "star"
                            )
                        }

                        Divider()

                        Button(role: .destructive) {
                            viewModel.confirmDelete(document)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
            .padding()
        }
    }
}

/// Shown when Apple Intelligence can't run: explains why and what to do.
struct AIUnavailableBanner: View {
    @Environment(AIAvailabilityService.self) private var aiAvailability
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: aiAvailability.systemImage)
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(aiAvailability.title)
                    .font(.subheadline.bold())
                Text(aiAvailability.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if aiAvailability.canOpenSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                    Button("Open Settings") { openURL(url) }
                        .font(.caption.bold())
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

struct DocumentCardView: View {
    let document: LegalDocument

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                DocumentTypeIcon(documentType: document.documentType)
                Spacer()
                if document.isFavorite {
                    Image(systemName: "star.fill")
                        .foregroundStyle(.yellow)
                        .font(.caption)
                }
                if let analysis = document.analysis {
                    RiskBadge(riskLevel: analysis.overallRiskLevel)
                }
            }

            Text(document.title)
                .font(.headline)
                .lineLimit(2)

            Text(document.analysis == nil ? "Not analyzed yet" : document.documentType.displayName)
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer(minLength: 0)

            Text(document.dateModified.formatted(date: .abbreviated, time: .omitted))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding()
        .frame(maxWidth: .infinity, minHeight: 140, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(document.title), \(document.analysis == nil ? "not analyzed" : document.documentType.displayName + " document, " + (document.analysis?.overallRiskLevel.rawValue ?? "") + " risk")\(document.isFavorite ? ", favorited" : "")")
        .accessibilityHint("Double tap to open")
    }
}
