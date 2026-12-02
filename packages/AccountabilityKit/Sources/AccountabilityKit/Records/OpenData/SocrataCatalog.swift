import Foundation
import PlateKit

/// A dataset discovered via the Socrata Discovery API (`api.us.socrata.com/api/catalog/v1` or EU equivalent).
public struct OpenDataset: Sendable, Identifiable, Hashable, Codable {
    public let id: String              // 4x4 Socrata ID (e.g. "abcd-1234")
    public let domain: String          // e.g. "data.seattle.gov"
    public let name: String
    public let description: String?
    public let columnNames: [String]
    public let rowCount: Int?
    public let updatedAt: Date?
    public let license: String?
    public let category: String?
    public let tags: [String]?
    public let recordType: RecordType? // classified from metadata

    public var datasetPage: URL {
        URL(string: "https://\(domain)/d/\(id)")!
    }

    public var resourceURL: URL {
        URL(string: "https://\(domain)/resource/\(id).json")!
    }

    public var apiURL: URL {
        URL(string: "https://\(domain)/api/views/\(id).json")!
    }
}

/// A Socrata Discovery API catalogue client. Uses the keyless public endpoint;
/// optional app token from the Keychain slot `socrata` is attached to data requests only.
public struct SocrataCatalog: Sendable {
    public enum Region: String, Sendable, CaseIterable, Codable {
        case us = "api.us.socrata.com"
        case eu = "api.eu.socrata.com"

        var baseURL: URL {
            URL(string: "https://\(rawValue)/api/catalog/v1")!
        }
    }

    public enum CatalogError: Error, Equatable, CustomStringConvertible {
        case http(Int)
        case decoding
        case invalidRegion
        case rateLimited(retryAfter: TimeInterval?)

        public var description: String {
            switch self {
            case .http(let status): return "HTTP \(status)"
            case .decoding: return "Failed to decode catalogue response"
            case .invalidRegion: return "Invalid region"
            case .rateLimited(let retry): return "Rate limited" + (retry.map { " (retry after \(Int($0))s)" } ?? "")
            }
        }
    }

    private let fetcher: HTTPFetching
    private let appToken: String?
    private let region: Region

    /// `fetcher` is the network seam (default `URLSessionFetcher`). `appToken` is an optional Socrata app token
    /// (validated by `SocrataAppToken.isValid`); it is only attached to https `/resource/` and `/api/` calls.
    /// `region` selects US or EU discovery endpoint.
    public init(fetcher: HTTPFetching = URLSessionFetcher(), appToken: String? = nil, region: Region = .us) {
        self.fetcher = fetcher
        self.appToken = appToken
        self.region = region
    }

    /// Search the Discovery catalogue. All parameters are optional; at least one should be provided.
    /// - Parameters:
    ///   - query: Full-text search across name, description, tags.
    ///   - domains: Limit to specific Socrata domains (e.g. ["data.seattle.gov", "data.cityofchicago.org"]).
    ///   - categories: Limit to Socrata categories.
    ///   - tags: Limit to datasets having all of these tags.
    ///   - limit: Page size (max 1000, default 100).
    ///   - offset: Pagination offset.
    /// - Returns: Array of `OpenDataset` with `recordType` classified from metadata.
    public func search(
        query: String? = nil,
        domains: [String]? = nil,
        categories: [String]? = nil,
        tags: [String]? = nil,
        limit: Int = 100,
        offset: Int = 0
    ) async throws -> [OpenDataset] {
        var comps = URLComponents(url: region.baseURL, resolvingAgainstBaseURL: false)!
        var items: [URLQueryItem] = []

        if let query, !query.isEmpty { items.append(URLQueryItem(name: "q", value: query)) }
        if let domains, !domains.isEmpty {
            items.append(URLQueryItem(name: "domains", value: domains.joined(separator: ",")))
            // Some portals (e.g. data.seattle.gov) return nothing unless the search context is that portal.
            if domains.count == 1 { items.append(URLQueryItem(name: "search_context", value: domains[0])) }
        }
        if let categories, !categories.isEmpty { items.append(URLQueryItem(name: "categories", value: categories.joined(separator: ","))) }
        if let tags, !tags.isEmpty { items.append(URLQueryItem(name: "tags", value: tags.joined(separator: ","))) }
        items.append(URLQueryItem(name: "limit", value: String(min(max(limit, 1), 1000))))
        items.append(URLQueryItem(name: "offset", value: String(max(offset, 0))))
        items.append(URLQueryItem(name: "only", value: "datasets"))

        comps.queryItems = items.isEmpty ? nil : items

        var request = URLRequest(url: comps.url!)
        request.setValue("PlateWatch open-data browser (open-source accountability tool)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, status) = try await fetcher.fetch(request)
        guard status == 200 else { throw CatalogError.http(status) }
        if status == 429 { throw CatalogError.rateLimited(retryAfter: nil) }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else {
            throw CatalogError.decoding
        }

        return results.compactMap { parseDataset($0) }
    }

    /// Fetch a single dataset by its 4x4 ID and domain.
    public func dataset(domain: String, id: String) async throws -> OpenDataset {
        var comps = URLComponents(url: region.baseURL, resolvingAgainstBaseURL: false)!
        comps.path += "/\(id)"
        comps.queryItems = [URLQueryItem(name: "domains", value: domain), URLQueryItem(name: "search_context", value: domain)]

        var request = URLRequest(url: comps.url!)
        request.setValue("PlateWatch open-data browser (open-source accountability tool)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, status) = try await fetcher.fetch(request)
        guard status == 200 else { throw CatalogError.http(status) }
        if status == 429 { throw CatalogError.rateLimited(retryAfter: nil) }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataset = parseDataset(json) else {
            throw CatalogError.decoding
        }
        return dataset
    }

    private func parseDataset(_ json: [String: Any]) -> OpenDataset? {
        // The Socrata Discovery API v1 returns dataset info nested under "resource", "metadata", and "classification"
        let resource = json["resource"] as? [String: Any] ?? json
        let metadata = json["metadata"] as? [String: Any] ?? [:]
        let classification = json["classification"] as? [String: Any] ?? [:]

        // ID: from resource.id (4x4 format)
        guard let id = resource["id"] as? String, id.count == 9 && id[id.index(id.startIndex, offsetBy: 4)] == "-" else { return nil }
        
        // Domain: from metadata.domain
        guard let domain = metadata["domain"] as? String else { return nil }
        
        // Name: from resource.name
        guard let name = resource["name"] as? String else { return nil }

        let description = resource["description"] as? String
        let columnNames = (resource["columns_name"] as? [String]) ?? (resource["columns_field_name"] as? [String]) ?? []
        let rowCount = (resource["rows"] as? NSNumber)?.intValue ?? (resource["download_count"] as? NSNumber)?.intValue
        let updatedAt = (resource["updatedAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
            ?? (resource["data_updated_at"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
            ?? (resource["publication_date"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        let license = metadata["license"] as? String
        let category = classification["domain_category"] as? String ?? classification["category"] as? String
        let tags = (classification["tags"] as? [String]) ?? (classification["domain_tags"] as? [String]) ?? (classification["categories"] as? [String]) ?? []

        let recordType = RecordType.classify(
            category: category,
            tags: tags,
            name: name,
            columnNames: columnNames
        )

        return OpenDataset(
            id: id,
            domain: domain,
            name: name,
            description: description,
            columnNames: columnNames,
            rowCount: rowCount,
            updatedAt: updatedAt,
            license: license,
            category: category,
            tags: tags,
            recordType: recordType
        )
    }
}

/// A curated catalogue index generated by `scripts/socrata_catalog.py` and stored under `docs/records/socrata/`.
/// When present, this is preferred over live Discovery API calls (faster, stable classification, licence notes).
public struct SocrataCatalogIndex: Sendable, Codable, Hashable {
    public let schema: String
    public let generatedAt: Date
    public let jurisdictions: [JurisdictionIndex]

    public struct JurisdictionIndex: Sendable, Codable, Hashable {
        public let domain: String
        public let jurisdiction: String
        public let jurisdictionType: String
        public let state: String
        public let bucket: String
        public let cell: String
        public let portal: String
        public let datasetCount: Int
        public let records: [String: String?] // record_type_key -> dataset_id (null if not found)
    }

    /// Load the index from `docs/records/socrata/index.json` relative to the repo root.
    /// Returns `nil` if the file doesn't exist or is malformed.
    public static func loadFromRepo() -> SocrataCatalogIndex? {
        // The repo root is found by walking up from this file's location.
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile.deletingLastPathComponent() // OpenData
            .deletingLastPathComponent() // Records
            .deletingLastPathComponent() // AccountabilityKit
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // packages
            .deletingLastPathComponent() // repo root
        let indexURL = repoRoot.appendingPathComponent("docs/records/socrata/index.json")
        guard let data = try? Data(contentsOf: indexURL) else { return nil }
        return try? JSONDecoder().decode(SocrataCatalogIndex.self, from: data)
    }

    /// Search the local index (same parameters as `SocrataCatalog.search`).
    public func search(
        query: String? = nil,
        domains: [String]? = nil,
        categories: [String]? = nil,
        tags: [String]? = nil,
        limit: Int = 100,
        offset: Int = 0
    ) -> [OpenDataset] {
        // Build datasets from the index
        var all: [OpenDataset] = []
        for jur in self.jurisdictions {
            if let domainFilter = domains, !domainFilter.contains(jur.domain) { continue }
            
            // For each record type that has a dataset ID, create an OpenDataset
            for (recordTypeKey, datasetId) in jur.records {
                guard let datasetId = datasetId, !datasetId.isEmpty else { continue }
                
                // Map the catalog's record_type_key to our RecordType
                let recordType = Self.mapRecordTypeKey(recordTypeKey)
                
                let dataset = OpenDataset(
                    id: datasetId,
                    domain: jur.domain,
                    name: Self.titleForRecordTypeKey(recordTypeKey),
                    description: nil,
                    columnNames: [],
                    rowCount: nil,
                    updatedAt: nil,
                    license: nil,
                    category: recordType?.family.rawValue,
                    tags: nil,
                    recordType: recordType
                )
                all.append(dataset)
            }
        }

        var filtered = all
        if let query, !query.isEmpty {
            let q = query.lowercased()
            filtered = filtered.filter { $0.name.lowercased().contains(q) || $0.description?.lowercased().contains(q) == true }
        }
        if let domains, !domains.isEmpty {
            filtered = filtered.filter { domains.contains($0.domain) }
        }
        if let categories, !categories.isEmpty {
            filtered = filtered.filter { $0.category.map { categories.contains($0) } ?? false }
        }
        if let tags, !tags.isEmpty {
            filtered = filtered.filter { dataset in
                tags.allSatisfy { tag in dataset.tags?.contains(tag) ?? false }
            }
        }

        let sorted = filtered.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        return Array(sorted.dropFirst(offset).prefix(limit))
    }

    private static func mapRecordTypeKey(_ key: String) -> RecordType? {
        // Map catalog keys to our RecordType enum
        switch key {
        case "cad_calls_911": return .cad
        case "arrests_bookings": return .arrests
        case "use_of_force": return .useOfForce
        case "traffic_stops": return .stops
        case "officer_involved_shootings": return .ois
        case "citizen_complaints": return .complaints
        case "training_certifications": return .training
        case "alpr_surveillance": return .alprSurveillance
        case "body_camera": return .bodycam
        case "jail_population": return .jail
        case "crime_stats": return .crimeStats
        case "tows_impounds": return .tows
        case "fire_ems": return .fireEms
        case "employee_roster": return .roster
        case "payroll": return .payroll
        case "overtime": return .overtime
        case "positions_orgchart": return .positionsOrg
        case "pensions": return .pension
        case "discipline": return .discipline
        case "financial_disclosure": return .disclosures
        case "workforce_diversity": return .diversity
        case "checkbook_vendor": return .checkbook
        case "contracts_procurement": return .contracts
        case "purchase_orders": return .purchaseOrders
        case "budgets": return .budgets
        case "grants": return .grants
        case "lawsuits_claims": return .claimsSettlements
        case "surplus_auctions": return .surplus
        case "lobbyists_campaign_finance": return .lobbyistsCampaign
        case "vehicle_inventory": return .fleetInventory
        case "fuel": return .fuel
        case "fleet_maintenance": return .fleetMaintenance
        case "avl_gps": return .avlGps
        case "equipment_registry": return .assets
        case "parking_citations": return .parkingCitations
        case "traffic_cameras": return .trafficCameras
        case "traffic_crashes": return .crashes
        case "redlight_speed_citations": return .redlightSpeedCameras
        case "street_maintenance": return .streetMaintenance
        case "meetings_minutes": return .meetings
        case "foia_logs": return .foiaLog
        case "building_permits": return .permitsCode
        case "business_licenses": return .businessLicenses
        case "property_assessments": return .property
        case "health_inspections": return .inspections
        case "311_requests": return .three11
        case "court_cases": return .courtCases
        case "elections": return .elections
        default: return nil
        }
    }

    private static func titleForRecordTypeKey(_ key: String) -> String {
        return mapRecordTypeKey(key)?.label ?? key.replacingOccurrences(of: "_", with: " ").capitalized
    }
}