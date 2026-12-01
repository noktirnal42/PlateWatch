import Foundation
import PlateKit

/// A party to a case as the court service lists it. Only the name and the role the docket gives (e.g. "Defendant") are kept.
public struct CaseParty: Sendable, Hashable, Codable {
    public var name: String
    public var role: String
    public init(name: String, role: String) { self.name = name; self.role = role }
}

public extension CourtListenerClient {
    /// The parties of one docket. CourtListener serves this only to token holders; without a token this throws rather than guess.
    func parties(docketID: Int) async throws -> [CaseParty] {
        guard let token, !token.isEmpty else { throw CourtClientError.notAllowed("The CourtListener parties list needs an API token.") }
        var c = URLComponents(string: "https://www.courtlistener.com/api/rest/v4/parties/")!
        c.queryItems = [.init(name: "docket", value: String(docketID)), .init(name: "page_size", value: "50")]
        var r = URLRequest(url: c.url!)
        r.setValue("PlateWatch records workspace (open-source accountability tool)", forHTTPHeaderField: "User-Agent")
        r.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        let (data, status) = try await fetcher.fetch(r)
        guard status == 200 else { throw CourtClientError.http(status) }
        struct Response: Decodable { var results: [Row] }
        struct Row: Decodable { var name: String?; var party_types: [PartyType]? }
        struct PartyType: Decodable { var name: String? }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { throw CourtClientError.decoding }
        return response.results.compactMap { row in
            guard let name = row.name, !name.isEmpty else { return nil }
            return CaseParty(name: name, role: (row.party_types ?? []).compactMap(\.name).joined(separator: ", "))
        }
    }
}

/// Finds the **individual defendants** of a watched case. Plaintiffs, organisations and one-word surnames are never returned:
/// a file is only started for a named person who is a defendant, and even then only on roster evidence (see `identifyOfficers`).
public enum CaseOfficerFinder {
    public static func docketID(from url: URL) -> Int? {
        let parts = url.pathComponents
        guard url.host?.hasSuffix("courtlistener.com") == true, let i = parts.firstIndex(of: "docket"), i + 1 < parts.count else { return nil }
        return Int(parts[i + 1])
    }

    public static func individualDefendants(_ parties: [CaseParty]) -> [CaseParty] {
        parties.compactMap { party in
            guard party.role.lowercased().contains("defendant"), let name = personName(party.name) else { return nil }
            return CaseParty(name: name, role: party.role)
        }
    }

    /// Defendants named in a caption ("A v. B and C"), kept only when they are full personal names.
    public static func defendantsFromCaption(_ caption: String) -> [String] {
        let lower = caption.lowercased()
        guard let range = [" v. ", " vs. ", " v "].compactMap({ lower.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) else { return [] }
        let right = String(caption[range.upperBound...])
        return right.components(separatedBy: " and ").compactMap { personName($0.replacingOccurrences(of: ", et al.", with: "").replacingOccurrences(of: " et al.", with: "")) }
    }

    private static let orgWords: Set<String> = ["city", "county", "state", "department", "dept", "inc", "llc", "corp", "corporation", "company", "co", "university",
        "board", "authority", "district", "united", "america", "office", "bureau", "agency", "sheriff's", "sheriffs", "police", "town", "village", "commission",
        "school", "hospital", "ltd", "lp", "association", "trust", "of", "the"]
    private static let titles: Set<String> = ["officer", "off", "det", "detective", "sgt", "sergeant", "chief", "deputy", "lt", "lieutenant", "capt", "captain", "trooper", "dr", "mr", "mrs", "ms"]
    private static let suffixes: Set<String> = ["jr", "sr", "ii", "iii", "iv"]

    /// A cleaned "First [M.] Last", or nil when the text is an organisation, a lone surname or a placeholder ("John Doe").
    static func personName(_ raw: String) -> String? {
        var s = raw.replacingOccurrences(of: "\\(.*?\\)", with: "", options: .regularExpression)
        for phrase in ["in his official capacity", "in her official capacity", "in their official capacity", "in his individual capacity",
                       "in her individual capacity", "individually", "an individual"] { s = s.replacingOccurrences(of: phrase, with: "", options: .caseInsensitive) }
        var parts = s.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        parts.removeAll { suffixes.contains($0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))) }
        guard !parts.isEmpty, parts.count <= 2 else { return nil }
        let ordered = parts.count == 2 ? "\(parts[1]) \(parts[0])" : parts[0]
        var tokens = ordered.split(separator: " ").map(String.init)
        while let first = tokens.first, titles.contains(first.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))) { tokens.removeFirst() }
        let words = tokens.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
        if words.count == 2, words[1] == "doe", ["john", "jane"].contains(words[0]) { return nil }   // placeholder defendants
        guard tokens.count >= 2, tokens.count <= 4, !words.contains(where: orgWords.contains),
              tokens.allSatisfy({ $0.allSatisfy { $0.isLetter || $0 == "." || $0 == "-" || $0 == "'" } }),
              tokens.filter({ $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")).count >= 2 }).count >= 2 else { return nil }
        return tokens.joined(separator: " ")
    }

    /// "first last" key (initials dropped) used to compare a party with a roster entry or an existing profile.
    static func key(_ name: String) -> String {
        let t = PersonMatcher.normalise(name).split(separator: " ").map(String.init).filter { $0.count >= 2 }
        guard let first = t.first, let last = t.last, t.count >= 2 else { return "" }
        return first + " " + last
    }
}

/// Names from imported agency rosters, for deciding whether a case defendant is a known public employee. A name is only usable
/// when it appears **exactly once**: a common name shared by several employees proves nothing.
public struct RosterNameIndex: Sendable {
    public struct Entry: Sendable, Hashable {
        public var name: String, role: String, citation: SourceCitation
        public init(name: String, role: String, citation: SourceCitation) { self.name = name; self.role = role; self.citation = citation }
    }
    private let byKey: [String: [Entry]]
    public init(entries: [Entry]) {
        byKey = Dictionary(grouping: entries.filter { !CaseOfficerFinder.key($0.name).isEmpty }, by: { CaseOfficerFinder.key($0.name) })
    }
    public func uniqueMatch(for name: String) -> Entry? {
        let hits = byKey[CaseOfficerFinder.key(name)] ?? []
        return hits.count == 1 ? hits[0] : nil
    }
}

public struct OfficerProposal: Sendable, Identifiable, Hashable, Codable {
    public enum Status: String, Sendable, Codable { case pending, started, dismissed }
    public let id: UUID
    public var name: String
    public var partyRole: String
    public var incidentID: IncidentRecord.ID
    public var evidence: String
    public var status: Status
    public var profileID: OfficialProfile.ID?
    public var at: Date
    public init(id: UUID = UUID(), name: String, partyRole: String, incidentID: IncidentRecord.ID, evidence: String,
                status: Status = .pending, profileID: OfficialProfile.ID? = nil, at: Date) {
        self.id = id; self.name = name; self.partyRole = partyRole; self.incidentID = incidentID; self.evidence = evidence
        self.status = status; self.profileID = profileID; self.at = at
    }
}

public struct CaseOfficerReport: Sendable, Equatable { public var filesStarted = 0, proposed = 0, attached = 0 }

public extension RecordsLedger {
    /// Identifies the officers in a watched case.
    /// - An existing official with the same name: the case is attached to their file (if it has no subject yet).
    /// - A defendant matching **exactly one** imported roster entry: a cited file is started automatically and the case attached.
    /// - Any other individual defendant: filed as a proposal for review. Plaintiffs and organisations are never considered.
    @discardableResult
    mutating func identifyOfficers(in incident: IncidentRecord, parties: [CaseParty], roster: RosterNameIndex, now: Date = Date()) -> CaseOfficerReport {
        var report = CaseOfficerReport()
        guard let incidentIndex = incidents.firstIndex(where: { $0.id == incident.id }) else { return report }
        let docketCitation = incident.citations.first { $0.sourceType == .courtDocket } ?? incident.citations[0]
        for person in CaseOfficerFinder.individualDefendants(parties) {
            let key = CaseOfficerFinder.key(person.name)
            guard !key.isEmpty else { continue }
            if let existing = profiles.first(where: { CaseOfficerFinder.key($0.name) == key }) {
                if incidents[incidentIndex].subjectID == nil { incidents[incidentIndex].subjectID = existing.id; report.attached += 1 }
                continue
            }
            if officerProposals.contains(where: { $0.incidentID == incident.id && CaseOfficerFinder.key($0.name) == key }) { continue }
            if let match = roster.uniqueMatch(for: person.name), let profile = try? addProfile(name: person.name, role: match.role, citation: match.citation) {
                if let i = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[i].citations.append(docketCitation) }
                if incidents[incidentIndex].subjectID == nil { incidents[incidentIndex].subjectID = profile.id }
                officerProposals.append(OfficerProposal(name: person.name, partyRole: person.role, incidentID: incident.id,
                    evidence: "File started automatically: named \(person.role.lowercased()) in the case and the only roster entry with this name (name match only; confirm identity)",
                    status: .started, profileID: profile.id, at: now))
                report.filesStarted += 1
            } else {
                officerProposals.append(OfficerProposal(name: person.name, partyRole: person.role, incidentID: incident.id,
                    evidence: roster.uniqueMatch(for: person.name) == nil ? "Named \(person.role.lowercased()) in the case; no unique roster match, so a person decides whether this is a public official" : "",
                    at: now))
                report.proposed += 1
            }
        }
        return report
    }

    /// A person decides the proposed defendant is a public official: start a cited file (citing the docket) and attach the case.
    mutating func startFile(from proposalID: OfficerProposal.ID) throws {
        guard let p = officerProposals.firstIndex(where: { $0.id == proposalID }), officerProposals[p].status == .pending else { throw PeopleError.unknownProfile }
        guard let i = incidents.firstIndex(where: { $0.id == officerProposals[p].incidentID }) else { throw PeopleError.unknownIncident }
        let citation = incidents[i].citations.first { $0.sourceType == .courtDocket } ?? incidents[i].citations[0]
        let profile = try addProfile(name: officerProposals[p].name, role: "", citation: citation)
        if incidents[i].subjectID == nil { incidents[i].subjectID = profile.id }
        officerProposals[p].status = .started; officerProposals[p].profileID = profile.id
    }

    mutating func dismissOfficerProposal(id: OfficerProposal.ID) throws {
        guard let p = officerProposals.firstIndex(where: { $0.id == id }) else { throw PeopleError.unknownProfile }
        officerProposals[p].status = .dismissed
    }

    var pendingOfficerProposals: [OfficerProposal] { officerProposals.filter { $0.status == .pending } }
}
