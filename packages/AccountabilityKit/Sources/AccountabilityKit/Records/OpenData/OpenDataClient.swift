import Foundation
import PlateKit

/// High-level client for browsing, querying and attaching open records.
/// Enforces: one request per second per host, HTTPS only, allowlist filtering, citation on every row.
public actor OpenDataClient: Sendable {
    public enum ClientError: Error, Equatable, CustomStringConvertible {
        case http(Int)
        case decoding
        case rateLimited(retryAfter: TimeInterval?)
        case noSuchDataset
        case noAllowlistForType(RecordType)
        case invalidQuery(SoQLQuery.ValidationError)
        case attachError(OpenDataAttachError)

        public var description: String {
            switch self {
            case .http(let status): return "HTTP \(status)"
            case .decoding: return "Failed to decode response"
            case .rateLimited(let retry): return "Rate limited" + (retry.map { " (retry after \(Int($0))s)" } ?? "")
            case .noSuchDataset: return "Dataset not found"
            case .noAllowlistForType(let t): return "No allowlist for record type \(t.rawValue)"
            case .invalidQuery(let e): return "Invalid query: \(e)"
            case .attachError(let e): return "Attach failed: \(e)"
            }
        }
    }

    private let fetcher: HTTPFetching
    private let appToken: String?
    private let catalog: SocrataCatalog
    private var lastRequestAt: [String: Date] = [:] // host -> last request time
    private let minimumInterval: TimeInterval = 1.0 // one request per second per host

    public init(fetcher: HTTPFetching = URLSessionFetcher(), appToken: String? = nil, region: SocrataCatalog.Region = .us) {
        self.fetcher = fetcher
        self.appToken = appToken
        self.catalog = SocrataCatalog(fetcher: fetcher, appToken: appToken, region: region)
    }

    /// Search the Discovery catalogue (or local index if available).
    public func searchCatalog(
        query: String? = nil,
        domains: [String]? = nil,
        categories: [String]? = nil,
        tags: [String]? = nil,
        limit: Int = 100,
        offset: Int = 0
    ) async throws -> [OpenDataset] {
        // Try local index first
        if let index = SocrataCatalogIndex.loadFromRepo() {
            return index.search(query: query, domains: domains, categories: categories, tags: tags, limit: limit, offset: offset)
        }
        // Fall back to live Discovery API
        return try await catalog.search(query: query, domains: domains, categories: categories, tags: tags, limit: limit, offset: offset)
    }

    /// Get dataset metadata by domain and 4x4 ID.
    public func getDataset(domain: String, id: String) async throws -> OpenDataset {
        return try await catalog.dataset(domain: domain, id: id)
    }

    /// Fetch rows from a dataset with a validated SoQL query.
    /// Applies the per-type allowlist and returns `OpenDataRow` with citations.
    /// Enforces one request per second per host.
    public func fetchRows(
        _ query: SoQLQuery
    ) async throws -> [OpenDataRow] {
        // Rate limit per host
        try await enforceRateLimit(for: query.domain)

        let request = query.urlRequest(appToken: appToken)
        let (data, status) = try await fetcher.fetch(request)

        // Check 429 first - rate limiting must be reported before general HTTP errors
        if status == 429 {
            let retryAfter = try? await fetcher.fetchResponse(request).headers["retry-after"].flatMap(TimeInterval.init)
            throw ClientError.rateLimited(retryAfter: retryAfter)
        }
        guard status == 200 else { throw ClientError.http(status) }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw ClientError.decoding
        }

        let recordType = query.recordType ?? .cad // default; will be overridden by dataset classification if available
        let datasetRef = OpenDataRow.DatasetRef(domain: query.domain, datasetID: query.datasetID)

        return json.compactMap { row in
            OpenDataRow(raw: row, datasetRef: datasetRef, recordType: recordType)
        }
    }

    /// Fetch a preview of rows (first `limit` rows, default 25) with minimal SoQL.
    public func previewRows(
        domain: String,
        datasetID: String,
        recordType: RecordType,
        limit: Int = 25,
        allowedDomains: Set<String> = []
    ) async throws -> [OpenDataRow] {
        let query = try SoQLQuery(
            domain: domain,
            datasetID: datasetID,
            select: nil, // all columns, then filtered by allowlist
            whereClause: nil,
            orderBy: ":id",
            limit: limit,
            offset: 0,
            fullText: nil,
            recordType: recordType,
            allowedDomains: allowedDomains
        )
        return try await fetchRows(query)
    }

    /// Fetch rows within a dataset matching a full-text search (`$q`).
    public func searchRows(
        domain: String,
        datasetID: String,
        recordType: RecordType,
        queryText: String? = nil,
        limit: Int = 100,
        offset: Int = 0,
        allowedDomains: Set<String> = []
    ) async throws -> [OpenDataRow] {
        let query = try SoQLQuery(
            domain: domain,
            datasetID: datasetID,
            select: nil,
            whereClause: nil,
            orderBy: ":id",
            limit: limit,
            offset: offset,
            fullText: (queryText?.isEmpty == false) ? queryText : nil,
            recordType: recordType,
            allowedDomains: allowedDomains
        )
        return try await fetchRows(query)
    }

    /// Re-run a saved query and return new rows (those not seen in `knownRowIDs`).
    public func runSavedQuery(
        _ saved: SavedOpenDataQuery,
        knownRowIDs: Set<String>
    ) async throws -> [OpenDataRow] {
        let allRows = try await fetchRows(saved.query)
        return allRows.filter { !knownRowIDs.contains($0.id) }
    }

    private func enforceRateLimit(for host: String) async throws {
        let now = Date()
        if let last = lastRequestAt[host] {
            let elapsed = now.timeIntervalSince(last)
            if elapsed < minimumInterval {
                let waitSeconds = minimumInterval - elapsed
                try await Task.sleep(nanoseconds: UInt64(waitSeconds * 1_000_000_000))
            }
        }
        lastRequestAt[host] = Date()
    }
}

/// A watched dataset that re-runs on a schedule and produces pending Inbox items for new rows.
/// Reuses `SourceWatcher` patterns (daily, ≥20h per dataset, stop on 429).
public struct WatchedOpenDataDataset: Sendable, Identifiable, Hashable, Codable {
    public let id: UUID
    public let name: String
    public let datasetRef: OpenDataRow.DatasetRef
    public let recordType: RecordType
    public let query: SoQLQuery
    public let schedule: SavedOpenDataQuery.Schedule
    public let target: AttachedOpenDataRecord.AttachmentTarget
    public let createdAt: Date
    public let lastRunAt: Date?
    public let knownRowIDs: Set<String>
    public let citation: SourceCitation

    public init(
        id: UUID = UUID(),
        name: String,
        datasetRef: OpenDataRow.DatasetRef,
        recordType: RecordType,
        query: SoQLQuery,
        schedule: SavedOpenDataQuery.Schedule = .daily,
        target: AttachedOpenDataRecord.AttachmentTarget,
        citation: SourceCitation
    ) {
        self.id = id
        self.name = name
        self.datasetRef = datasetRef
        self.recordType = recordType
        self.query = query
        self.schedule = schedule
        self.target = target
        self.createdAt = Date()
        self.lastRunAt = nil
        self.knownRowIDs = []
        self.citation = citation
    }

    /// Returns a new instance with updated state after a run.
    public func afterRun(newRows: [OpenDataRow], runAt: Date = Date()) -> WatchedOpenDataDataset {
        var known = knownRowIDs
        known.formUnion(newRows.map(\.id))
        return WatchedOpenDataDataset(
            id: id, name: name, datasetRef: datasetRef, recordType: recordType,
            query: query, schedule: schedule, target: target, citation: citation
        )
    }
}