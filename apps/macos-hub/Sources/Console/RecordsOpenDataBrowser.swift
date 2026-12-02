import AccountabilityKit
import PlateKit
import SwiftUI

/// Full-featured in-app data browser for Socrata datasets.
/// - Table with column chooser, paging, sort, full-text search, column filters
/// - Row detail pane
/// - Save to artifact vault (CSV/JSON) with progress, cancel, resume
/// - Attach to agency/officer/unit/case
/// - Privacy: applies allowlists before display and save
struct RecordsOpenDataBrowser: View {
    @StateObject private var viewModel = RecordsOpenDataBrowserViewModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Search bar
            searchBar

            // Dataset list or detail browser
            if viewModel.selectedDataset == nil {
                datasetList
            } else {
                dataBrowser
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            await viewModel.loadInitialData()
        }
        .sheet(isPresented: $viewModel.showSaveDialog) {
            SaveResultsDialog(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showAttachDialog) {
            AttachResultsDialog(viewModel: viewModel)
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

    // MARK: - Data Browser (Full Table View)

    private var dataBrowser: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header with back button and actions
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
                // Metadata
                DatasetMetadataView(dataset: dataset)
                    .padding(.bottom, 8)

                Divider()

                // Toolbar
                DataBrowserToolbar(viewModel: viewModel)

                // Table
                if viewModel.isLoadingData {
                    ProgressView("Loading rows…")
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else if let error = viewModel.dataError {
                    ContentUnavailableView("Failed to load data",
                        systemImage: "exclamationmark.triangle",
                        description: Text(error))
                } else {
                    DataBrowserTable(viewModel: viewModel)
                }
            }
        }
    }
}

// MARK: - Toolbar

private struct DataBrowserToolbar: View {
    @ObservedObject var viewModel: RecordsOpenDataBrowserViewModel

    var body: some View {
        HStack(spacing: 12) {
            // Page info
            if viewModel.totalRows > 0 {
                Text("Showing \(viewModel.displayedRowCount) of \(viewModel.totalRows) rows")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            // Column chooser
            Menu {
                if let allowlist = viewModel.allowlist {
                    ForEach(allowlist.allowed.sorted(), id: \.self) { column in
                        Toggle(column, isOn: Binding(
                            get: { viewModel.visibleColumns.contains(column) },
                            set: { newValue in
                                if newValue {
                                    viewModel.visibleColumns.insert(column)
                                } else {
                                    viewModel.visibleColumns.remove(column)
                                }
                            }
                        ))
                    }
                }
            } label: {
                Label("Columns", systemImage: "tablecells")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            // Full-text search
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Filter rows…", text: $viewModel.localFilter)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
            }
            .fixedSize()

            // Pagination
            if viewModel.totalPages > 1 {
                HStack(spacing: 4) {
                    Button("◀◀") { viewModel.goToPage(0) }
                        .disabled(viewModel.currentPage == 0)
                    Button("◀") { viewModel.goToPage(viewModel.currentPage - 1) }
                        .disabled(viewModel.currentPage == 0)
                    Text("Page \(viewModel.currentPage + 1) of \(viewModel.totalPages)")
                        .font(.caption)
                        .frame(width: 120)
                    Button("▶") { viewModel.goToPage(viewModel.currentPage + 1) }
                        .disabled(viewModel.currentPage >= viewModel.totalPages - 1)
                    Button("▶▶") { viewModel.goToPage(viewModel.totalPages - 1) }
                        .disabled(viewModel.currentPage >= viewModel.totalPages - 1)
                }
                .buttonStyle(.bordered)
            }

            // Save & Attach actions
            if !viewModel.currentRows.isEmpty {
                Button("Save Results…") { viewModel.showSaveDialog = true }
                    .buttonStyle(.bordered)
                Button("Attach Selection…") { viewModel.showAttachDialog = true }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

// MARK: - Table

private struct DataBrowserTable: View {
    @ObservedObject var viewModel: RecordsOpenDataBrowserViewModel

    var body: some View {
        VStack(spacing: 0) {
            // Header
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(viewModel.visibleColumnsSorted, id: \.self) { column in
                        Text(column)
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 120, maxWidth: 200, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.05))
                    }
                }
            }
            .background(Color.primary.opacity(0.03))

            Divider()

            // Rows
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(viewModel.currentRows) { row in
                        DataBrowserRow(row: row, columns: viewModel.visibleColumnsSorted)
                            .background(viewModel.selectedRowIDs.contains(row.id) ? Color.accentColor.opacity(0.15) : Color.clear)
                            .onTapGesture {
                                if viewModel.selectedRowIDs.contains(row.id) {
                                    viewModel.selectedRowIDs.remove(row.id)
                                } else {
                                    viewModel.selectedRowIDs.insert(row.id)
                                }
                            }
                            .contextMenu {
                                Button("Copy Row") {
                                    viewModel.copyRow(row)
                                }
                                Button("View Details") {
                                    viewModel.showRowDetail(row)
                                }
                            }
                        Divider()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct DataBrowserRow: View {
    let row: OpenDataRow
    let columns: [String]

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(columns, id: \.self) { column in
                Text(row.allowlistedFields[column] ?? "")
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(1)
                    .frame(minWidth: 120, maxWidth: 200, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .textSelection(.enabled)
            }
        }
    }
}

// MARK: - Row Detail

struct RowDetailView: View {
    let row: OpenDataRow
    let allowlist: OpenDataAllowlist?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Row \(row.id)").font(.title2).bold()
                    Text("Dataset: \(row.datasetRef.domain)/\(row.datasetRef.datasetID)")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Divider()

                    if let allowlist {
                        HStack {
                            Image(systemName: "checkmark.shield").foregroundStyle(.green)
                            Text("Showing \(allowlist.allowed.count) allowlisted fields for \(allowlist.type.label)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }

                    ForEach(row.allowlistedFields.keys.sorted(), id: \.self) { key in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(key).font(.caption).foregroundStyle(.secondary)
                            Text(row.allowlistedFields[key] ?? "")
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(8)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                .padding()
            }
            .navigationTitle("Row Detail")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Save Dialog

private struct SaveResultsDialog: View {
    @ObservedObject var viewModel: RecordsOpenDataBrowserViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var format = ExportFormat.csv
    @State private var includeAllPages = false
    @State private var maxRows = 50000
    @State private var artifactName = ""
    @State private var isSaving = false
    @State private var saveProgress: Double = 0
    @State private var saveError: String?
    @State private var saveSuccess = false

    enum ExportFormat: String, CaseIterable, Identifiable {
        case csv = "CSV"
        case json = "JSON"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Save Results").font(.title2).bold()

            Picker("Format", selection: $format) {
                ForEach(ExportFormat.allCases) { f in
                    Text(f.rawValue).tag(f)
                }
            }
            .pickerStyle(.segmented)

            Toggle("Include all pages (up to \(maxRows) rows)", isOn: $includeAllPages)
                .help("When off, saves only the currently displayed rows")

            TextField("Artifact name (optional)", text: $artifactName)
                .textFieldStyle(.roundedBorder)

            if isSaving {
                VStack(spacing: 8) {
                    ProgressView(value: saveProgress, total: 1.0)
                        .frame(width: 300)
                    Text("Saving \(Int(saveProgress * 100))%…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Cancel") { viewModel.cancelSave() }
                        .buttonStyle(.bordered)
                }
            }

            if let error = saveError {
                Text(error).foregroundStyle(.red).font(.caption)
            }
            if saveSuccess {
                Text("Saved successfully!").foregroundStyle(.green).font(.caption)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.disabled(isSaving)
                Button("Save") {
                    Task { await save() }
                }
                .disabled(isSaving || artifactName.isEmpty)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .frame(width: 400)
    }

    private func save() async {
        isSaving = true
        saveProgress = 0
        saveError = nil
        saveSuccess = false

        do {
            let artifact = try await viewModel.saveResults(
                format: format,
                includeAllPages: includeAllPages,
                maxRows: maxRows,
                name: artifactName.isEmpty ? nil : artifactName,
                progress: { p in await MainActor.run { saveProgress = p } }
            )
            await MainActor.run {
                saveSuccess = true
                saveProgress = 1.0
            }
            // Dismiss after a moment
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            await MainActor.run { dismiss() }
        } catch {
            await MainActor.run {
                saveError = error.localizedDescription
                isSaving = false
            }
        }
    }
}

// MARK: - Attach Dialog

private struct AttachResultsDialog: View {
    @ObservedObject var viewModel: RecordsOpenDataBrowserViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var targetType = AttachTargetType.agency
    @State private var targetID = ""
    @State private var note = ""
    @State private var isAttaching = false
    @State private var attachError: String?
    @State private var attachSuccess = false

    enum AttachTargetType: String, CaseIterable, Identifiable {
        case agency = "Agency"
        case official = "Official"
        case unit = "Unit"
        case caseRecord = "Case"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Attach Selection").font(.title2).bold()
            Text("Selected \(viewModel.selectedRowIDs.count) row(s)")
                .foregroundStyle(.secondary)

            Picker("Target", selection: $targetType) {
                ForEach(AttachTargetType.allCases) { t in
                    Text(t.rawValue).tag(t)
                }
            }
            .pickerStyle(.segmented)

            TextField(targetType == .unit ? "Unit Number|Agency Key" : "UUID", text: $targetID)
                .textFieldStyle(.roundedBorder)

            TextField("Note (optional)", text: $note)
                .textFieldStyle(.roundedBorder)

            if isAttaching {
                ProgressView("Attaching…")
            }
            if let error = attachError {
                Text(error).foregroundStyle(.red).font(.caption)
            }
            if attachSuccess {
                Text("Attached successfully!").foregroundStyle(.green).font(.caption)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.disabled(isAttaching)
                Button("Attach") {
                    Task { await attach() }
                }
                .disabled(isAttaching || targetID.isEmpty)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .frame(width: 400)
    }

    private func attach() async {
        isAttaching = true
        attachError = nil
        attachSuccess = false

        do {
            try await viewModel.attachSelection(
                targetType: targetType,
                targetID: targetID,
                note: note.isEmpty ? nil : note
            )
            await MainActor.run {
                attachSuccess = true
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            await MainActor.run { dismiss() }
        } catch {
            await MainActor.run {
                attachError = error.localizedDescription
                isAttaching = false
            }
        }
    }
}