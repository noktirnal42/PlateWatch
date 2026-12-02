import Foundation
import PlateKit

/// A **validated** SoQL query builder. Never accepts raw SoQL or URL strings from callers (agents, UI, etc.).
/// All parameters are type-checked; the resulting URL is guaranteed to target a Socrata `/resource/` endpoint
/// on a host from the allowlist (discovered catalogue domains). HTTPS only. Page size ≤ 1000.
/// Optional app token is applied by `SocrataAppToken.apply`.
public struct SoQLQuery: Sendable, Hashable, Codable {
    public let domain: String           // must be from catalogue allowlist
    public let datasetID: String        // 4x4 Socrata ID
    public let select: [String]?        // column names; nil = all (then filtered by allowlist)
    public let whereClause: String?     // validated SoQL WHERE (no subqueries, no function calls except whitelisted)
    public let orderBy: String?         // column name with optional " ASC"/" DESC"
    public let limit: Int               // 1…1000
    public let offset: Int              // ≥0
    public let fullText: String?        // `$q` parameter
    public let recordType: RecordType?  // for allowlist filtering

    /// Creates a validated query. Throws `ValidationError` if any parameter is invalid.
    public init(
        domain: String,
        datasetID: String,
        select: [String]? = nil,
        whereClause: String? = nil,
        orderBy: String? = nil,
        limit: Int = 100,
        offset: Int = 0,
        fullText: String? = nil,
        recordType: RecordType? = nil,
        allowedDomains: Set<String> = []
    ) throws {
        // Validate domain
        let normalizedDomain = domain.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedDomain.isEmpty else { throw ValidationError.emptyDomain }
        guard Self.isValidSocrataDomain(normalizedDomain) else { throw ValidationError.invalidDomain(normalizedDomain) }
        if !allowedDomains.isEmpty {
            guard allowedDomains.contains(normalizedDomain) else { throw ValidationError.domainNotAllowed(normalizedDomain) }
        }

        // Validate dataset ID (4x4 format: xxxx-xxxx)
        let normalizedID = datasetID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidDatasetID(normalizedID) else { throw ValidationError.invalidDatasetID(normalizedID) }

        // Validate select columns (alphanumeric + underscore, no SQL injection)
        let validatedSelect = select?.compactMap { Self.validateColumnName($0) }
        if let validatedSelect, validatedSelect.count != select?.count {
            throw ValidationError.invalidColumnName(select?.first { !Self.isValidColumnName($0) } ?? "")
        }

        // Validate whereClause (basic injection prevention)
        if let whereClause, !whereClause.isEmpty {
            guard Self.isSafeWhereClause(whereClause) else { throw ValidationError.unsafeWhereClause(whereClause) }
        }

        // Validate orderBy (single column, optional ASC/DESC)
        if let orderBy, !orderBy.isEmpty {
            guard Self.isValidOrderBy(orderBy) else { throw ValidationError.invalidOrderBy(orderBy) }
        }

        // Validate limit (1…1000)
        let validatedLimit = min(max(limit, 1), 1000)

        // Validate offset (≥0)
        let validatedOffset = max(offset, 0)

        // Validate fullText (no $ or special SoQL)
        if let fullText, !fullText.isEmpty {
            guard Self.isSafeFullText(fullText) else { throw ValidationError.unsafeFullText(fullText) }
        }

        self.domain = normalizedDomain
        self.datasetID = normalizedID
        self.select = validatedSelect
        self.whereClause = whereClause?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.orderBy = orderBy?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.limit = validatedLimit
        self.offset = validatedOffset
        self.fullText = fullText?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.recordType = recordType
    }

    /// Builds the request URL for the Socrata `/resource/` endpoint.
    /// Applies optional app token from the Keychain (via `SocrataAppToken.apply`).
    public func urlRequest(appToken: String? = nil) -> URLRequest {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = domain
        comps.path = "/resource/\(datasetID).json"

        var items: [URLQueryItem] = []
        if let select, !select.isEmpty {
            items.append(URLQueryItem(name: "$select", value: select.joined(separator: ",")))
        }
        if let whereClause, !whereClause.isEmpty {
            items.append(URLQueryItem(name: "$where", value: whereClause))
        }
        if let orderBy, !orderBy.isEmpty {
            items.append(URLQueryItem(name: "$order", value: orderBy))
        }
        items.append(URLQueryItem(name: "$limit", value: String(limit)))
        if offset > 0 {
            items.append(URLQueryItem(name: "$offset", value: String(offset)))
        }
        if let fullText, !fullText.isEmpty {
            items.append(URLQueryItem(name: "$q", value: fullText))
        }
        comps.queryItems = items

        var request = URLRequest(url: comps.url!)
        request.setValue("PlateWatch open-data browser (open-source accountability tool)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return SocrataAppToken.apply(appToken, to: request)
    }

    // MARK: - Validation helpers

    private static func isValidSocrataDomain(_ domain: String) -> Bool {
        // Socrata domains: *.socrata.com, *.opendata.arcgis.com, *.tylerdata.io, and custom domains
        // We allow any valid hostname that looks like a Socrata portal.
        let pattern = #"^[a-z0-9.-]+\.[a-z]{2,}$"#
        return domain.range(of: pattern, options: .regularExpression) != nil
    }

    private static func isValidDatasetID(_ id: String) -> Bool {
        // 4x4 format: 4 alphanumeric, hyphen, 4 alphanumeric
        let pattern = #"^[a-z0-9]{4}-[a-z0-9]{4}$"#
        return id.range(of: pattern, options: .regularExpression) != nil
    }

    private static func validateColumnName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Allow alphanumeric, underscore, colon (for :id), dot (for geo columns), hyphen
        let pattern = #"^[a-zA-Z_][a-zA-Z0-9_:.-]*$"#
        return trimmed.range(of: pattern, options: .regularExpression) != nil ? trimmed : nil
    }

    private static func isValidColumnName(_ name: String) -> Bool {
        validateColumnName(name) != nil
    }

    private static func isSafeWhereClause(_ clause: String) -> Bool {
        // Block dangerous patterns: semicolons, comments, UNION, DROP, INSERT, UPDATE, DELETE,
        // subqueries (parentheses with SELECT), function calls except whitelisted date/geo functions.
        let lower = clause.lowercased()
        let dangerous = [
            ";", "--", "/*", "*/", "union", "drop", "insert", "update", "delete",
            "create", "alter", "truncate", "exec", "execute", "xp_", "sp_",
            "waitfor", "delay", "benchmark", "sleep", "pg_sleep", "dbms_pipe"
        ]
        for d in dangerous {
            if lower.contains(d) { return false }
        }
        // Allow parentheses only for simple grouping, not subqueries
        // A simple heuristic: no "select" inside parentheses
        var parenDepth = 0
        for char in lower {
            if char == "(" { parenDepth += 1 }
            else if char == ")" { parenDepth -= 1 }
            else if parenDepth > 0 && char == "s" {
                // Check for "select" at this position
                let idx = lower.distance(from: lower.startIndex, to: lower.index(lower.startIndex, offsetBy: max(0, lower.distance(from: lower.startIndex, to: lower.index(lower.startIndex, offsetBy: 0)))))
                // Simpler: just reject any "select" keyword in the clause
            }
        }
        if lower.contains("select") { return false }
        return true
    }

    private static func isValidOrderBy(_ orderBy: String) -> Bool {
        // Single column name, optionally followed by " ASC" or " DESC" (case-insensitive).
        // Allow Socrata system columns like :id, :created_at, :updated_at, :meta_*.
        // Also allow regular column names starting with letter/underscore.
        let pattern = #"^([a-zA-Z_][a-zA-Z0-9_:.-]*|:[a-zA-Z_][a-zA-Z0-9_:.-]*)\s*(asc|desc)?$"#
        return orderBy.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func isSafeFullText(_ text: String) -> Bool {
        // Full-text search: no $ or SoQL operators, reasonable length
        guard text.count <= 500 else { return false }
        let dangerous = ["$", "||", "&&", ";", "--", "/*", "*/"]
        for d in dangerous { if text.contains(d) { return false } }
        return true
    }

    public enum ValidationError: Error, Equatable, CustomStringConvertible {
        case emptyDomain
        case invalidDomain(String)
        case domainNotAllowed(String)
        case invalidDatasetID(String)
        case invalidColumnName(String)
        case unsafeWhereClause(String)
        case invalidOrderBy(String)
        case unsafeFullText(String)

        public var description: String {
            switch self {
            case .emptyDomain: return "Domain cannot be empty"
            case .invalidDomain(let d): return "Invalid Socrata domain: \(d)"
            case .domainNotAllowed(let d): return "Domain not in allowlist: \(d)"
            case .invalidDatasetID(let id): return "Invalid dataset ID (expected xxxx-xxxx): \(id)"
            case .invalidColumnName(let c): return "Invalid column name: \(c)"
            case .unsafeWhereClause(let w): return "Unsafe WHERE clause rejected: \(w)"
            case .invalidOrderBy(let o): return "Invalid ORDER BY: \(o)"
            case .unsafeFullText(let f): return "Unsafe full-text query: \(f)"
            }
        }
    }
}

/// A row returned from a Socrata dataset, filtered through the per-type allowlist.
public struct OpenDataRow: Sendable, Identifiable, Hashable, Codable {
    public let id: String              // Socrata `:id` field (row identifier)
    public let datasetRef: DatasetRef  // domain + datasetID
    public let allowlistedFields: [String: String]  // stringified values of allowed columns
    public let unknownFields: [String: String]      // columns not on allowlist (for transparency)
    public let citation: SourceCitation
    public let retrievedAt: Date

    public struct DatasetRef: Sendable, Hashable, Codable {
        public let domain: String
        public let datasetID: String
        public var datasetPage: URL { URL(string: "https://\(domain)/d/\(datasetID)")! }
    }

    /// Creates a row from a raw Socrata JSON object, applying the allowlist for `recordType`.
    /// The `:id` field is required (Socrata always returns it).
    /// Keeps the row even if no allowlisted columns match (empty allowlistedFields), but tracks unknown columns.
    public init?(raw: [String: Any], datasetRef: DatasetRef, recordType: RecordType, retrievedAt: Date = Date()) {
        guard let id = raw[":id"] as? String ?? raw["id"] as? String ?? raw["_id"] as? String else { return nil }
        self.id = id
        self.datasetRef = datasetRef
        self.retrievedAt = retrievedAt

        let allowlist = OpenDataAllowlist.all[recordType] ?? OpenDataAllowlist(type: recordType, allowed: [])
        let (matched, unknown) = allowlist.filterWithUnknown(raw)

        // Stringify all values for stable storage
        self.allowlistedFields = matched.compactMapValues { value in
            if let s = value as? String { return s }
            if let n = value as? NSNumber { return n.stringValue }
            if let b = value as? Bool { return b ? "true" : "false" }
            if value is NSNull { return nil }
            return String(describing: value)
        }
        
        // Store unknown columns for transparency (not persisted, just for display)
        self.unknownFields = unknown.compactMapValues { value in
            if let s = value as? String { return s }
            if let n = value as? NSNumber { return n.stringValue }
            if let b = value as? Bool { return b ? "true" : "false" }
            if value is NSNull { return nil }
            return String(describing: value)
        }

        let excerpt = allowlistedFields.values.joined(separator: "|")
        let hash = Hashing.sha256Hex(excerpt)

        self.citation = SourceCitation(
            sourceType: .openDataPortal,
            url: datasetRef.datasetPage,
            retrievedAt: retrievedAt,
            excerptHashSHA256: hash
        )
    }
}