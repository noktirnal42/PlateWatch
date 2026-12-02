import Foundation
import PlateKit

/// A document or exhibit from a case attached to an official's file (a filing, an exhibit, a transcript). It is *linked* to its public
/// source and can optionally be saved as a local copy (court archive PDFs only) so the file keeps working if the source disappears.
public struct OfficialArtifact: Sendable, Identifiable, Hashable, Codable {
    /// `file` is anything the operator adds by hand (an attachment, a screenshot, a saved page).
    /// `snapshot` is a PDF snapshot of a confirmed finding's web page, captured on-device into the vault.
    /// `openDataExport` is a CSV/JSON export of a Socrata open-data result set saved to the artifact vault.
    public enum Kind: String, Sendable, Codable { case document, exhibit, file, snapshot, openDataExport }
    public let id: UUID
    public var profileID: OfficialProfile.ID
    public var incidentID: IncidentRecord.ID?
    public var kind: Kind
    public var title: String
    public var url: URL
    public var pageCount: Int?
    public var citation: SourceCitation
    public var at: Date
    /// Set once a local copy has been saved: the file name inside the Hub's artifacts folder, its SHA-256 and size.
    public var localFileName: String?
    public var localSHA256: String?
    public var localBytes: Int?
    /// Size on disk after compression, and the file's original name (for opening it under its real name).
    public var storedBytes: Int?
    public var originalFileName: String?

    public var hasLocalCopy: Bool { localFileName != nil }

    public init(id: UUID = UUID(), profileID: OfficialProfile.ID, incidentID: IncidentRecord.ID? = nil, kind: Kind, title: String, url: URL,
                pageCount: Int? = nil, citation: SourceCitation, at: Date) {
        self.id = id; self.profileID = profileID; self.incidentID = incidentID; self.kind = kind; self.title = title; self.url = url
        self.pageCount = pageCount; self.citation = citation; self.at = at
    }

    public mutating func recordCopy(fileName: String, sha256: String, bytes: Int, storedBytes: Int? = nil, originalName: String? = nil) {
        localFileName = fileName; localSHA256 = sha256; localBytes = bytes
        self.storedBytes = storedBytes; originalFileName = originalName
    }

    /// Copies are only taken from the court archive's file host, over https, and only for files (not docket pages).
    public static func isSavable(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "storage.courtlistener.com" && url.pathExtension.lowercased() == "pdf"
    }
    public static let maxCopyBytes = 25_000_000
}

public struct ArtifactReport: Sendable, Equatable { public var added = 0, skipped = 0; public init() {} }

/// Gathers the public documents of a case that is attached to an official, from CourtListener's RECAP archive (search, no token
/// required). The documents are the court's own public filings; nothing is downloaded here, only links and descriptions are filed.
public struct CaseArtifactCollector: Sendable {
    public static let maxPerCase = 60
    private let court: CourtListenerClient
    public init(court: CourtListenerClient = CourtListenerClient()) { self.court = court }

    @discardableResult
    public func collect(for incident: IncidentRecord, into ledger: inout RecordsLedger, now: Date = Date()) async throws -> ArtifactReport {
        var report = ArtifactReport()
        guard let profileID = incident.subjectID, ledger.profiles.contains(where: { $0.id == profileID }),
              let docketURL = incident.citations.first?.url, let docket = CaseOfficerFinder.docketID(from: docketURL) else { return report }
        var c = URLComponents(url: CourtListenerClient.searchURL, resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "q", value: "docket_id:\(docket)"), .init(name: "type", value: "rd"), .init(name: "page_size", value: String(Self.maxPerCase))]
        var request = URLRequest(url: c.url!)
        request.setValue("PlateWatch records workspace (open-source accountability tool)", forHTTPHeaderField: "User-Agent")
        if let token = court.token, !token.isEmpty { request.setValue("Token \(token)", forHTTPHeaderField: "Authorization") }
        let (data, status) = try await court.fetcher.fetch(request)
        guard status == 200 else { throw CourtClientError.http(status) }
        struct Response: Decodable { var results: [Row] }
        struct Row: Decodable {
            var description: String?; var document_number: String?; var attachment_number: Int?
            var page_count: Int?; var filepath_local: String?; var absolute_url: String?; var is_available: Bool?
            // CourtListener sends document_number as a string or a number depending on the row.
            enum CodingKeys: String, CodingKey { case description, document_number, attachment_number, page_count, filepath_local, absolute_url, is_available }
            init(from d: Decoder) throws {
                let k = try d.container(keyedBy: CodingKeys.self)
                description = try? k.decodeIfPresent(String.self, forKey: .description)
                if let s = try? k.decodeIfPresent(String.self, forKey: .document_number) { document_number = s }
                else if let n = try? k.decodeIfPresent(Int.self, forKey: .document_number) { document_number = String(n) }
                attachment_number = try? k.decodeIfPresent(Int.self, forKey: .attachment_number)
                page_count = try? k.decodeIfPresent(Int.self, forKey: .page_count)
                filepath_local = try? k.decodeIfPresent(String.self, forKey: .filepath_local)
                absolute_url = try? k.decodeIfPresent(String.self, forKey: .absolute_url)
                is_available = try? k.decodeIfPresent(Bool.self, forKey: .is_available)
            }
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { throw CourtClientError.decoding }
        for row in response.results.prefix(Self.maxPerCase) {
            let archived = (row.is_available ?? true) ? row.filepath_local.flatMap { $0.isEmpty ? nil : URL(string: "https://storage.courtlistener.com/" + $0) } : nil
            guard let url = archived ?? row.absolute_url.flatMap({ URL(string: "https://www.courtlistener.com" + $0) }) else { continue }
            if ledger.artifacts.contains(where: { $0.profileID == profileID && $0.url == url }) { report.skipped += 1; continue }
            let isExhibit = (row.attachment_number ?? 0) > 0
            let number = row.document_number.map { "Doc. \($0)" + (isExhibit ? "-\(row.attachment_number!)" : "") }
            let title = [row.description.flatMap { $0.isEmpty ? nil : $0 }, number].compactMap { $0 }.joined(separator: " · ")
            ledger.artifacts.append(OfficialArtifact(profileID: profileID, incidentID: incident.id, kind: isExhibit ? .exhibit : .document,
                title: title.isEmpty ? "Court document" : title, url: url, pageCount: row.page_count,
                citation: SourceCitation(sourceType: .courtDocket, url: docketURL, retrievedAt: now, excerptHashSHA256: Hashing.sha256Hex(url.absoluteString)), at: now))
            report.added += 1
        }
        ledger.trimArtifacts(for: profileID)
        return report
    }
}

public extension RecordsLedger {
    static let maxArtifactsPerOfficial = 300

    func artifacts(for profileID: OfficialProfile.ID) -> [OfficialArtifact] { artifacts.filter { $0.profileID == profileID } }

    /// Everything viewable in an official's file: case documents/exhibits, confirmed photos, confirmed web/news pages. Unverified
    /// findings are deliberately not part of the file until a person confirms them.
    func fileContents(for profileID: OfficialProfile.ID) -> (documents: [OfficialArtifact], photos: [OfficialProfile.CitedPhoto], pages: [OfficialFinding]) {
        (artifacts(for: profileID), profiles.first { $0.id == profileID }?.photos ?? [],
         findings.filter { $0.profileID == profileID && $0.status == .confirmed && $0.kind == .website })
    }

    /// Keeps the newest `maxArtifactsPerOfficial` records for one official (copies already saved are never trimmed away silently).
    mutating func trimArtifacts(for profileID: OfficialProfile.ID) {
        let mine = artifacts(for: profileID)
        guard mine.count > Self.maxArtifactsPerOfficial else { return }
        let keep = Set(mine.sorted { ($0.hasLocalCopy ? 1 : 0, $0.at) > ($1.hasLocalCopy ? 1 : 0, $1.at) }.prefix(Self.maxArtifactsPerOfficial).map(\.id))
        artifacts.removeAll { $0.profileID == profileID && !keep.contains($0.id) }
    }
}
