import AccountabilityKit
import PlateKit
import SwiftUI

/// Open Data tab — search, browse, and attach Socrata open records.
struct RecordsOpenDataView: View {
    @StateObject private var viewModel = RecordsOpenDataViewModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Search bar
            searchBar

            // Dataset list or detail
            if viewModel.selectedDataset == nil {
                datasetList
            } else {
                datasetDetail
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            await viewModel.loadInitialData()
        }
    }

    // MARK: - Search Bar

    private var searchBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search datasets (name, description, tags…)",
                          text: $viewModel.searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await viewModel.search() } }

                Picker("Type", selection: $viewModel.selectedRecordType) {
                    Text("All types").tag(nil as RecordType?)
                    ForEach(RecordType.allCases) { type in
                        Text(type.label).tag(type as RecordType?)
                    }
                }
                .frame(width: 220)
                .onChange(of: viewModel.selectedRecordType) { _, _ in
                    Task { await viewModel.search() }
                }

                Picker("Jurisdiction", selection: $viewModel.selectedDomain) {
                    Text("All portals").tag(nil as String?)
                    ForEach(viewModel.availableDomains, id: \.self) { domain in
                        Text(domain).tag(domain as String?)
                    }
                }
                .frame(width: 200)
                .onChange(of: viewModel.selectedDomain) { _, _ in
                    Task { await viewModel.search() }
                }

                Button("Search") { Task { await viewModel.search() } }
                    .keyboardShortcut(.return, modifiers: [])
                    .disabled(viewModel.isSearching)

                if viewModel.isSearching {
                    ProgressView().controlSize(.small)
                }
            }

            // Saved searches
            if !viewModel.savedSearches.isEmpty {
                HStack {
                    Text("Saved searches:").font(.caption).foregroundStyle(.secondary)
                    Menu {
                        ForEach(viewModel.savedSearches) { saved in
                            Button(saved.name) {
                                viewModel.applySavedSearch(saved)
                            }
                        }
                        Divider()
                        Button("Save current search…") {
                            viewModel.showSaveSearchSheet = true
                        }
                    } label: {
                        Image(systemName: "bookmark")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    Spacer()
                }
            }
        }
    }

    // MARK: - Dataset List

    private var datasetList: some View {
        Group {
            if viewModel.datasets.isEmpty && !viewModel.isSearching {
                ContentUnavailableView("No datasets found",
                    systemImage: "magnifyingglass",
                    description: Text("Search the Socrata Discovery catalogue for open records"))
            } else if viewModel.datasets.isEmpty && viewModel.isSearching {
                ProgressView("Searching…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(viewModel.datasets, id: \.id, selection: $viewModel.selectedDataset) { dataset in
                    DatasetRow(dataset: dataset)
                        .tag(dataset)
                }
                .listStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Dataset Detail

    private var datasetDetail: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button("Back to results") {
                    viewModel.selectedDataset = nil
                }
                .buttonStyle(.bordered)

                Spacer()

                if let dataset = viewModel.selectedDataset {
                    Link("Open in portal", destination: dataset.datasetPage)
                        .buttonStyle(.bordered)
                }
            }

            if let dataset = viewModel.selectedDataset {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        // Metadata
                        DatasetMetadataView(dataset: dataset)

                        Divider()

                        // Row preview
                        if viewModel.isLoadingPreview {
                            ProgressView("Loading preview…")
                                .frame(maxWidth: .infinity, minHeight: 200)
                        } else if let preview = viewModel.rowPreview {
                            DatasetPreviewView(
                                preview: preview,
                                allowlist: viewModel.allowlistForSelectedDataset,
                                onAttach: { rows in
                                    viewModel.showAttachSheet(rows: rows)
                                }
                            )
                        } else if let error = viewModel.previewError {
                            ContentUnavailableView("Preview failed",
                                systemImage: "exclamationmark.triangle",
                                description: Text(error))
                                .frame(maxWidth: .infinity, minHeight: 200)
                        } else {
                            Button("Load preview (25 rows)") {
                                Task { await viewModel.loadPreview() }
                            }
                            .frame(maxWidth: .infinity, minHeight: 200)
                        }
                    }
                    .padding()
                }
            }
        }
    }
}

// MARK: - Dataset Row

private struct DatasetRow: View {
    let dataset: OpenDataset

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(dataset.name)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                if let type = dataset.recordType {
                    Label(type.label, systemImage: type.family.iconName)
                        .font(.caption)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                }
            }

            Text(dataset.domain)
                .font(.caption)
                .foregroundStyle(.secondary)

            if let description = dataset.description {
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            HStack(spacing: 12) {
                if let count = dataset.rowCount {
                    Label("\(count.formatted()) rows", systemImage: "tablecells")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                if let updated = dataset.updatedAt {
                    Label(updated.formatted(date: .abbreviated, time: .omitted),
                          systemImage: "clock")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                if let license = dataset.license {
                    Label(license, systemImage: "doc.text")
                        .font(.caption2).foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Dataset Metadata View

private struct DatasetMetadataView: View {
    let dataset: OpenDataset

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(dataset.name).font(.title2).bold()
            Text(dataset.domain).font(.subheadline).foregroundStyle(.secondary)

            if let description = dataset.description {
                Text(description).font(.body)
            }

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    Text("Dataset ID:").foregroundStyle(.secondary)
                    Text(dataset.id).font(.system(.body, design: .monospaced))
                }
                GridRow {
                    Text("Portal:").foregroundStyle(.secondary)
                    Link(dataset.domain, destination: URL(string: "https://\(dataset.domain)")!)
                }
                GridRow {
                    Text("Record type:").foregroundStyle(.secondary)
                    if let type = dataset.recordType {
                        HStack {
                            Image(systemName: type.family.iconName)
                            Text(type.label)
                            if type.isAggregateOnlyDefault {
                                Image(systemName: "lock.shield")
                                    .foregroundStyle(.orange)
                                    .help("Aggregate/agency-level only — rows may contain private-individual data")
                            }
                        }
                    } else {
                        Text("Unclassified").foregroundStyle(.secondary)
                    }
                }
                if let count = dataset.rowCount {
                    GridRow {
                        Text("Row count:").foregroundStyle(.secondary)
                        Text(count.formatted())
                    }
                }
                if let updated = dataset.updatedAt {
                    GridRow {
                        Text("Last updated:").foregroundStyle(.secondary)
                        Text(updated.formatted(date: .complete, time: .shortened))
                    }
                }
                if let license = dataset.license {
                    GridRow {
                        Text("License:").foregroundStyle(.secondary)
                        Text(license)
                    }
                }
                if let category = dataset.category {
                    GridRow {
                        Text("Category:").foregroundStyle(.secondary)
                        Text(category)
                    }
                }
                if let tags = dataset.tags, !tags.isEmpty {
                    GridRow {
                        Text("Tags:").foregroundStyle(.secondary)
                        Text(tags.joined(separator: ", "))
                    }
                }
            }
        }
    }
}

// MARK: - Dataset Preview View

private struct DatasetPreviewView: View {
    let preview: [OpenDataRow]
    let allowlist: OpenDataAllowlist?
    let onAttach: ([OpenDataRow]) -> Void

    @State private var selectedRows: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Preview (\(preview.count) rows)").font(.headline)
                Spacer()
                if !selectedRows.isEmpty {
                    Button("Attach \(selectedRows.count) selected") {
                        let rows = preview.filter { selectedRows.contains($0.id) }
                        onAttach(rows)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            if let allowlist {
                HStack {
                    Image(systemName: "checkmark.shield")
                        .foregroundStyle(.green)
                    Text("Showing \(allowlist.allowed.count) allowlisted fields for \(allowlist.type.label)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if allowlist.defaultSelectAllowedOnly {
                        Image(systemName: "lock.shield")
                            .foregroundStyle(.orange)
                            .help("Aggregate/agency-level only by default")
                    }
                }
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(preview) { row in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Row \(row.id)").font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                            ForEach(row.allowlistedFields.keys.sorted(), id: \.self) { key in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(key).font(.caption2).foregroundStyle(.secondary).frame(width: 150, alignment: .leading)
                                    Text(row.allowlistedFields[key] ?? "").font(.caption).lineLimit(2).textSelection(.enabled)
                                }
                            }
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 300, maxHeight: 500)
        }
    }
}

// MARK: - View Model

@MainActor
final class RecordsOpenDataViewModel: ObservableObject {
    @Published var searchQuery = ""
    @Published var selectedRecordType: RecordType?
    @Published var selectedDomain: String?
    @Published var datasets: [OpenDataset] = []
    @Published var availableDomains: [String] = []
    @Published var selectedDataset: OpenDataset?
    @Published var rowPreview: [OpenDataRow]?
    @Published var isSearching = false
    @Published var isLoadingPreview = false
    @Published var previewError: String?
    @Published var savedSearches: [SavedOpenDataQuery] = []
    @Published var showSaveSearchSheet = false
    @Published var showAttachSheet = false
    @Published var rowsToAttach: [OpenDataRow] = []

    private let client = OpenDataClient()
    private let workspace = RecordsWorkspace.shared

    func loadInitialData() async {
        // Load available domains from catalog
        do {
            let results = try await client.searchCatalog(limit: 500)
            let domains = Set(results.map(\.domain)).sorted()
            availableDomains = domains
        } catch {
            // Silently fail - user can still search
        }
        // Load saved searches from workspace
        savedSearches = workspace.ledger.openDataSavedSearches ?? []
    }

    func search() async {
        isSearching = true
        defer { isSearching = false }

        do {
            let results = try await client.searchCatalog(
                query: searchQuery.isEmpty ? nil : searchQuery,
                domains: selectedDomain.map { [$0] },
                categories: nil,
                tags: nil,
                limit: 100,
                offset: 0
            )

            // Filter by record type if selected
            let filtered = selectedRecordType.map { type in
                results.filter { $0.recordType == type }
            } ?? results

            datasets = filtered
        } catch {
            // Could show error toast
            datasets = []
        }
    }

    func loadPreview() async {
        guard let dataset = selectedDataset,
              let recordType = dataset.recordType else {
            previewError = "No dataset selected or type unknown"
            return
        }

        isLoadingPreview = true
        previewError = nil
        defer { isLoadingPreview = false }

        do {
            let rows = try await client.previewRows(
                domain: dataset.domain,
                datasetID: dataset.id,
                recordType: recordType,
                limit: 25
            )
            rowPreview = rows
        } catch {
            previewError = error.localizedDescription
            rowPreview = nil
        }
    }

    var allowlistForSelectedDataset: OpenDataAllowlist? {
        guard let dataset = selectedDataset,
              let recordType = dataset.recordType else { return nil }
        return OpenDataAllowlist.all[recordType]
    }

    func applySavedSearch(_ saved: SavedOpenDataQuery) {
        searchQuery = saved.query.fullText ?? ""
        selectedRecordType = saved.query.recordType
        selectedDomain = saved.query.domain
        Task { await search() }
    }

    func showAttachSheet(rows: [OpenDataRow]) {
        rowsToAttach = rows
        showAttachSheet = true
    }
}

// MARK: - RecordType Family Icons

extension RecordType.Family {
    var iconName: String {
        switch self {
        case .policePublicSafety: return "shield.lefthalf.filled"
        case .peoplePay: return "person.2"
        case .money: return "dollarsign.circle"
        case .vehiclesAssets: return "car"
        case .trafficCameras: return "camera"
        case .governmentOperations: return "building.columns"
        }
    }
}