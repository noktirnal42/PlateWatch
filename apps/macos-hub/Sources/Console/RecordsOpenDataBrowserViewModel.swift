import CryptoKit
import AccountabilityKit
import PlateKit
import SwiftUI

/// View model for the full-featured Open Data browser.
@MainActor
final class RecordsOpenDataBrowserViewModel: ObservableObject {
    // Search state
    @Published var searchQuery = ""
    @Published var selectedRecordType: RecordType?
    @Published var selectedDomain: String?
    @Published var datasets: [OpenDataset] = []
    @Published var availableDomains: [String] = []
    @Published var selectedDataset: OpenDataset?
    @Published var isSearching = false

    // Data browser state
    @Published var currentRows: [OpenDataRow] = []
    @Published var totalRows = 0
    @Published var currentPage = 0
    @Published var pageSize = 100
    @Published var totalPages = 0
    @Published var isLoadingData = false
    @Published var dataError: String?
    @Published var localFilter = ""
    @Published var selectedRowIDs: Set<String> = []
    @Published var rowDetail: OpenDataRow?
    @Published var showRowDetail = false

    // Column visibility
    @Published var visibleColumns: Set<String> = []

    // Save/Attach dialogs
    @Published var showSaveDialog = false
    @Published var showAttachDialog = false
    @Published var saveProgress: Double = 0
    @Published var isSaving = false
    var cancelSaveFlag = false

    // Progress state for loading
    @Published var loadingProgress: Double = 0
    @Published var loadingStatus: String = ""

    // Saved searches
    @Published var savedSearches: [SavedOpenDataQuery] = []
    @Published var showSaveSearchSheet = false

    // Allowlist for current dataset
    var allowlist: OpenDataAllowlist? {
        guard let dataset = selectedDataset,
              let recordType = dataset.recordType else { return nil }
        return OpenDataAllowlist.all[recordType]
    }

    var displayedRowCount: Int {
        currentRows.count
    }

    var visibleColumnsSorted: [String] {
        guard let allowlist else { return [] }
        return allowlist.allowed.sorted().filter { visibleColumns.contains($0) }
    }

    // Private
    private let client = OpenDataClient()
    private let workspace = RecordsWorkspace.shared
    private var allFetchedRows: [OpenDataRow] = []
    private var saveTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?

    // MARK: - Initialization

    func loadInitialData() async {
        do {
            let results = try await client.searchCatalog(limit: 500)
            let domains = Set(results.map(\.domain)).sorted()
            availableDomains = domains
        } catch {
            // Silently fail - user can still search
        }
        savedSearches = workspace.ledger.openDataSavedSearches ?? []
    }

    // MARK: - Search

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

            let filtered = selectedRecordType.map { type in
                results.filter { $0.recordType == type }
            } ?? results

            datasets = filtered
        } catch {
            datasets = []
        }
    }

    // MARK: - Data Loading

    func loadPage(_ page: Int) async {
        guard let dataset = selectedDataset,
              let recordType = dataset.recordType else {
            dataError = "No dataset selected or type unknown"
            return
        }

        // Cancel any existing load
        loadTask?.cancel()
        
        isLoadingData = true
        dataError = nil
        loadingProgress = 0
        loadingStatus = "Connecting to \(dataset.domain)..."
        defer { 
            isLoadingData = false
            loadingProgress = 0
            loadingStatus = ""
        }

        loadTask = Task {
            do {
                loadingStatus = "Fetching page \(page + 1)..."
                loadingProgress = 0.3
                
                let rows = try await client.searchRows(
                    domain: dataset.domain,
                    datasetID: dataset.id,
                    recordType: recordType,
                    queryText: localFilter.isEmpty ? nil : localFilter,
                    limit: pageSize,
                    offset: page * pageSize
                )
                
                try Task.checkCancellation()
                
                loadingStatus = "Processing \(rows.count) rows..."
                loadingProgress = 0.7
                
                currentPage = page
                currentRows = rows
                totalPages = max(1, (rows.count + pageSize - 1) / pageSize)
                totalRows = max(totalRows, (page * pageSize) + rows.count)

                // Initialize visible columns with all allowed columns on first load
                if visibleColumns.isEmpty, let allowlist {
                    visibleColumns = allowlist.allowed
                }
                
                loadingProgress = 1.0
                loadingStatus = "Loaded \(rows.count) rows"
                
                // Clear status after a moment
                try await Task.sleep(nanoseconds: 1_000_000_000)
                if !Task.isCancelled {
                    loadingStatus = ""
                }
            } catch is CancellationError {
                // Expected when cancelled
                dataError = nil
                currentRows = []
            } catch {
                // Show real error text, never empty success
                dataError = "Failed to load data: \(error.localizedDescription)"
                currentRows = []
                loadingProgress = 0
                loadingStatus = ""
            }
        }
    }

    func goToPage(_ page: Int) {
        guard page >= 0, page < totalPages else { return }
        Task { await loadPage(page) }
    }

    func applyLocalFilter() {
        Task { await loadPage(0) }
    }

    // MARK: - Save Results

    func saveResults(
        format: SaveResultsDialog.ExportFormat,
        includeAllPages: Bool,
        maxRows: Int,
        name: String?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> OfficialArtifact {
        cancelSaveFlag = false
        isSaving = true
        defer { isSaving = false }

        guard let dataset = selectedDataset,
              let recordType = dataset.recordType else {
            throw NSError(domain: "OpenDataBrowser", code: 1, userInfo: [NSLocalizedDescriptionKey: "No dataset selected"])
        }

        let allowlist = OpenDataAllowlist.all[recordType]!

        var allRows: [OpenDataRow] = []

        if includeAllPages {
            // Fetch all pages up to maxRows
            var offset = 0
            let batchSize = 1000
            var totalFetched = 0

            while totalFetched < maxRows && !cancelSaveFlag {
                let remaining = maxRows - totalFetched
                let fetchSize = min(batchSize, remaining)

                let rows = try await client.searchRows(
                    domain: dataset.domain,
                    datasetID: dataset.id,
                    recordType: recordType,
                    queryText: localFilter.isEmpty ? nil : localFilter,
                    limit: fetchSize,
                    offset: offset
                )

                if rows.isEmpty { break }
                allRows.append(contentsOf: rows)
                totalFetched += rows.count
                offset += fetchSize

                progress(Double(totalFetched) / Double(maxRows))

                if rows.count < fetchSize { break }
            }
        } else {
            allRows = currentRows
            progress(1.0)
        }

        if cancelSaveFlag { throw CancellationError() }

        progress(0.5)

        // Generate CSV or JSON
        let data: Data
        let filename: String
        let mimeType: String

        let baseName = name ?? "\(dataset.name.replacingOccurrences(of: " ", with: "_"))_\(dataset.id)"

        if format == .csv {
            data = generateCSV(rows: allRows, allowlist: allowlist)
            filename = "\(baseName).csv"
            mimeType = "text/csv"
        } else {
            data = generateJSON(rows: allRows, allowlist: allowlist)
            filename = "\(baseName).json"
            mimeType = "application/json"
        }

        progress(0.8)

        // Save to artifact vault
        let vault = ArtifactVault(
            directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("PlateWatchHub/artifacts", isDirectory: true),
            cacheDirectory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("PlateWatchHub/opened", isDirectory: true)
        )

        let stored = try vault.store(data, originalName: filename)

        // Create citation
        let excerpt = "\(allRows.count) rows from \(dataset.domain)/\(dataset.id) (\(recordType.label))"
        let hash = SHA256.hash(data: Data(excerpt.utf8)).map { String(format: "%02x", $0) }.joined()
        let citation = SourceCitation(
            sourceType: .openDataPortal,
            url: dataset.datasetPage,
            retrievedAt: Date(),
            excerptHashSHA256: hash
        )

        // Create artifact
        var artifact = OfficialArtifact(
            profileID: UUID(), // Will be set when attached
            kind: .openDataExport,
            title: filename,
            url: URL(string: "platewatch-artifact://\(stored.sha256)")!,
            citation: citation,
            at: Date()
        )
        artifact.recordCopy(
            fileName: stored.fileName,
            sha256: stored.sha256,
            bytes: stored.originalBytes,
            storedBytes: stored.storedBytes,
            originalName: filename
        )

        progress(1.0)
        return artifact
    }

    func cancelSave() {
        cancelSaveFlag = true
    }

    // MARK: - Attach Selection

    func attachSelection(
        targetType: AttachResultsDialog.AttachTargetType,
        targetID: String,
        note: String?
    ) async throws {
        guard let dataset = selectedDataset,
              let recordType = dataset.recordType else {
            throw NSError(domain: "OpenDataBrowser", code: 1, userInfo: [NSLocalizedDescriptionKey: "No dataset selected"])
        }

        let selectedRows = currentRows.filter { selectedRowIDs.contains($0.id) }
        guard !selectedRows.isEmpty else {
            throw NSError(domain: "OpenDataBrowser", code: 2, userInfo: [NSLocalizedDescriptionKey: "No rows selected"])
        }

        let workspace = RecordsWorkspace.shared

        // Parse target
        let target: AttachedOpenDataRecord.AttachmentTarget
        switch targetType {
        case .agency:
            guard let uuid = UUID(uuidString: targetID) else { throw NSError(domain: "OpenDataBrowser", code: 3, userInfo: [NSLocalizedDescriptionKey: "Invalid agency UUID"]) }
            target = .agency(uuid)
        case .official:
            guard let uuid = UUID(uuidString: targetID) else { throw NSError(domain: "OpenDataBrowser", code: 4, userInfo: [NSLocalizedDescriptionKey: "Invalid official UUID"]) }
            target = .official(uuid)
        case .unit:
            let parts = targetID.split(separator: "|")
            guard parts.count == 2 else { throw NSError(domain: "OpenDataBrowser", code: 5, userInfo: [NSLocalizedDescriptionKey: "Unit target must be 'unitNumber|agencyKey'"]) }
            target = .unit(.init(unitNumber: String(parts[0]), agencyKey: String(parts[1])))
        case .caseRecord:
            guard let uuid = UUID(uuidString: targetID) else { throw NSError(domain: "OpenDataBrowser", code: 6, userInfo: [NSLocalizedDescriptionKey: "Invalid case UUID"]) }
            target = .caseRecord(uuid)
        }

        // Attach each row
        for row in selectedRows {
            _ = try workspace.ledger.attachOpenDataRow(row, to: target, note: note)
        }
    }

    // MARK: - CSV/JSON Generation

    private func generateCSV(rows: [OpenDataRow], allowlist: OpenDataAllowlist) -> Data {
        var csv = ""
        let columns = allowlist.allowed.sorted()

        // Header
        csv += columns.joined(separator: ",") + "\n"

        // Rows
        for row in rows {
            let values = columns.map { col -> String in
                let value = row.allowlistedFields[col] ?? ""
                // Escape CSV
                if value.contains(",") || value.contains("\"") || value.contains("\n") {
                    return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
                }
                return value
            }
            csv += values.joined(separator: ",") + "\n"
        }

        return Data(csv.utf8)
    }

    private func generateJSON(rows: [OpenDataRow], allowlist: OpenDataAllowlist) -> Data {
        let columns = allowlist.allowed.sorted()

        var jsonArray: [[String: String]] = []
        for row in rows {
            var obj: [String: String] = [:]
            for col in columns {
                obj[col] = row.allowlistedFields[col] ?? ""
            }
            jsonArray.append(obj)
        }

        let wrapper = [
            "dataset": selectedDataset?.id ?? "",
            "domain": selectedDataset?.domain ?? "",
            "recordType": selectedDataset?.recordType?.rawValue ?? "",
            "exportedAt": ISO8601DateFormatter().string(from: Date()),
            "rowCount": rows.count,
            "rows": jsonArray
        ] as [String: Any]

        return try! JSONSerialization.data(withJSONObject: wrapper, options: [.prettyPrinted, .sortedKeys])
    }

    // MARK: - Other Actions

    func applySavedSearch(_ saved: SavedOpenDataQuery) {
        searchQuery = saved.query.fullText ?? ""
        selectedRecordType = saved.query.recordType
        selectedDomain = saved.query.domain
        Task { await search() }
    }

    func showRowDetail(_ row: OpenDataRow) {
        rowDetail = row
        showRowDetail = true
    }

    func copyRow(_ row: OpenDataRow) {
        let text = row.allowlistedFields.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}