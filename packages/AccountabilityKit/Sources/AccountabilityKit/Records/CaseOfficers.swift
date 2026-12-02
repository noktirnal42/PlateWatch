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
        // An exact host, not a suffix: "https://evilcourtlistener.com/docket/1/" is not CourtListener.
        guard let host = url.host?.lowercased(), ["courtlistener.com", "www.courtlistener.com"].contains(host),
              let i = parts.firstIndex(of: "docket"), i + 1 < parts.count else { return nil }
        return Int(parts[i + 1])
    }

    public static func individualDefendants(_ parties: [CaseParty]) -> [CaseParty] {
        parties.compactMap { party in
            guard party.role.lowercased().contains("defendant"), let name = personName(party.name) else { return nil }
            return CaseParty(name: name, role: party.role)
        }
    }

    /// Defendants named in a caption ("A v. B and C"), kept only when they are full personal names. This is the fallback when
    /// the parties API is unavailable, and it deliberately accepts fewer names rather than a wrong one: a comma in a caption
    /// is a party separator ("Roe v. Smith, Jones"), not "Last, First", so a comma-bearing piece is skipped. Treating it as
    /// "Last, First" produced a person called "Jones Smith".
    public static func defendantsFromCaption(_ caption: String) -> [String] {
        let lower = caption.lowercased()
        guard let range = [" v. ", " vs. ", " v "].compactMap({ lower.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) else { return [] }
        let right = String(caption[range.upperBound...])
        return right.replacingOccurrences(of: ", et al.", with: "").replacingOccurrences(of: " et al.", with: "")
            .components(separatedBy: " and ").compactMap { piece in
                guard !piece.contains(",") else { return nil }
                return personName(piece)
            }
    }

    private static let orgWords: Set<String> = ["city", "county", "state", "department", "dept", "inc", "llc", "corp", "corporation", "company", "co", "university",
        "board", "authority", "district", "united", "america", "office", "bureau", "agency", "sheriff's", "sheriffs", "police", "town", "village", "commission",
        "school", "hospital", "ltd", "lp", "association", "trust", "of", "the",
        "lab", "laboratory", "criminal", "crime", "forensic", "institute", "center", "services", "division", "unit", "fnu", "lnu"]
    private static let titles: Set<String> = ["officer", "off", "det", "detective", "sgt", "sergeant", "chief", "deputy", "lt", "lieutenant", "capt", "captain", "trooper", "dr", "mr", "mrs", "ms"]
    private static let suffixes: Set<String> = ["jr", "sr", "ii", "iii", "iv"]

    /// A cleaned "First [M.] Last", or nil when the text is an organisation, a lone surname or a placeholder ("John Doe").
    static func personName(_ raw: String) -> String? {
        var s = raw.replacingOccurrences(of: "\\(.*?\\)", with: "", options: .regularExpression)
        // "John Smith, et al." is not a person called "et al. John Smith". Strip the party-list suffix before
        // reordering "Last, First"; a real name beginning "Al" is untouched because the "et" word is required.
        s = s.replacingOccurrences(of: "\\bet\\.?\\s+als?\\.?", with: "", options: [.regularExpression, .caseInsensitive])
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

    private static let govWords: Set<String> = ["city", "county", "state", "town", "village", "borough", "township", "municipality", "commonwealth",
        "department", "dept", "sheriff's", "sheriffs", "sheriff", "police", "authority", "district", "board", "commission", "bureau", "agency"]
    private static let privateWords: Set<String> = ["llc", "inc", "corp", "corporation", "company", "co", "ltd", "lp", "llp", "pllc"]

    /// Defendants that are government bodies (a city, county, department, sheriff's office…), as the court prints them. They are
    /// recorded as agencies on the case and are the evidence that a co-defendant individual was sued in a public capacity.
    public static func governmentDefendants(_ parties: [CaseParty]) -> [String] {
        parties.compactMap { party in
            guard party.role.lowercased().contains("defendant") else { return nil }
            if party.name.lowercased().contains(" doe") || party.name.lowercased().hasPrefix("doe ") { return nil }   // placeholder defendants
            let lower = party.name.lowercased().replacingOccurrences(of: "'", with: "")
            let words = lower.split { !$0.isLetter }.map(String.init)
            let set = Set(words)
            guard set.isDisjoint(with: privateWords), !set.isDisjoint(with: govWords) else { return nil }
            // One government word anywhere is not enough: "County Line Towing" and "State Farm Insurance" are businesses,
            // and recording them as agencies would auto-start files for their private co-defendants. Require structure.
            let hits = words.filter(govWords.contains).count
            let last = words.last.map { govWords.contains($0) } ?? false
            guard lower.contains(" of ") || last || hits >= 2 else { return nil }
            return party.name
        }
    }

    private static let states: [(String, String)] = [("alabama","AL"),("alaska","AK"),("arizona","AZ"),("arkansas","AR"),("california","CA"),("colorado","CO"),
        ("connecticut","CT"),("delaware","DE"),("florida","FL"),("georgia","GA"),("hawaii","HI"),("idaho","ID"),("illinois","IL"),("indiana","IN"),("iowa","IA"),
        ("kansas","KS"),("kentucky","KY"),("louisiana","LA"),("maine","ME"),("maryland","MD"),("massachusetts","MA"),("michigan","MI"),("minnesota","MN"),
        ("mississippi","MS"),("missouri","MO"),("montana","MT"),("nebraska","NE"),("nevada","NV"),("new hampshire","NH"),("new jersey","NJ"),("new mexico","NM"),
        ("new york","NY"),("north carolina","NC"),("north dakota","ND"),("ohio","OH"),("oklahoma","OK"),("oregon","OR"),("pennsylvania","PA"),("rhode island","RI"),
        ("south carolina","SC"),("south dakota","SD"),("tennessee","TN"),("texas","TX"),("utah","UT"),("vermont","VT"),("virginia","VA"),("west virginia","WV"),
        ("washington","WA"),("wisconsin","WI"),("wyoming","WY")]

    /// Abbreviated forms as the federal reporters and CourtListener print them ("D. Mass.", "S.D.N.Y.", "W.D. Tex.",
    /// "D.N.J."). CourtListener's search results carry the abbreviation, not a full state name, so these are what make
    /// roster-state scoping work on real dockets.
    private static let stateSuffixes: [(String, String)] = [
        ("ala","AL"),("alaska","AK"),("ariz","AZ"),("ark","AR"),("cal","CA"),("colo","CO"),("conn","CT"),("del","DE"),
        ("fla","FL"),("ga","GA"),("haw","HI"),("ida","ID"),("ill","IL"),("ind","IN"),("iowa","IA"),("kan","KS"),
        ("ky","KY"),("la","LA"),("me","ME"),("md","MD"),("mass","MA"),("mich","MI"),("minn","MN"),("miss","MS"),
        ("mo","MO"),("mont","MT"),("neb","NE"),("nev","NV"),("nh","NH"),("nj","NJ"),("nm","NM"),("ny","NY"),
        ("nc","NC"),("nd","ND"),("ohio","OH"),("okla","OK"),("or","OR"),("pa","PA"),("ri","RI"),("sc","SC"),
        ("sd","SD"),("tenn","TN"),("tex","TX"),("utah","UT"),("vt","VT"),("va","VA"),("wash","WA"),("wva","WV"),
        ("wis","WI"),("wyo","WY")
    ]

    /// The state a court sits in, when its name says so ("District Court, W.D. Texas" → TX, "D. Mass." → MA). Circuit
    /// courts and federal bodies name none.
    public static func state(inCourt court: String) -> String? {
        let text = court.lowercased()
        // Longest names first so "west virginia" wins over "virginia".
        if let full = states.sorted(by: { $0.0.count > $1.0.count }).first(where: { text.contains($0.0) }) { return full.1 }
        // Abbreviations put the state last, so match only the end. "Court of Federal Claims" ends in "ms" but is not
        // Mississippi; a two-letter code counts only after a district direction ("sd"+"ny" for S.D.N.Y.).
        let compact = String(text.map { $0.isLetter ? $0 : " " }).split(separator: " ").joined()
        let byLength = stateSuffixes.sorted { $0.0.count > $1.0.count }
        if let hit = byLength.first(where: { $0.0.count >= 3 && compact.hasSuffix($0.0) }) { return hit.1 }
        for direction in ["ed", "md", "nd", "sd", "wd", "cd", "d"] {
            if let hit = stateSuffixes.first(where: { $0.0.count == 2 && compact.hasSuffix(direction + $0.0) }) { return hit.1 }
        }
        return nil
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
        /// Two-letter state of the roster's agency. A roster entry only counts as evidence in a court of the same state.
        public var state: String?
        public init(name: String, role: String, citation: SourceCitation, state: String? = nil) {
            self.name = name; self.role = role; self.citation = citation; self.state = state
        }
    }
    private let byKey: [String: [Entry]]
    public init(entries: [Entry]) {
        byKey = Dictionary(grouping: entries.filter { !CaseOfficerFinder.key($0.name).isEmpty }, by: { CaseOfficerFinder.key($0.name) })
    }
    /// The roster entry for this name, if there is exactly one **in the court's state**. Without a known state nothing matches:
    /// the same name on a police roster elsewhere says nothing about a defendant.
    public func uniqueMatch(for name: String, state: String?) -> Entry? {
        guard let state else { return nil }
        let hits = (byKey[CaseOfficerFinder.key(name)] ?? []).filter { $0.state == state }
        return hits.count == 1 ? hits[0] : nil
    }
}

public struct OfficerProposal: Sendable, Identifiable, Hashable, Codable {
    public enum Status: String, Sendable, Codable { case pending, started, dismissed }
    public let id: UUID
    public var name: String
    public var partyRole: String
    /// The case, by `incidentID` (watched) or candidate key (pending in the Inbox), as the court names it.
    public var caseKey: String
    public var caseReference: String
    public var citation: SourceCitation
    public var incidentID: IncidentRecord.ID?
    public var evidence: String
    public var status: Status
    public var profileID: OfficialProfile.ID?
    public var at: Date
    public init(id: UUID = UUID(), name: String, partyRole: String, caseKey: String, caseReference: String, citation: SourceCitation,
                incidentID: IncidentRecord.ID? = nil, evidence: String, status: Status = .pending, profileID: OfficialProfile.ID? = nil, at: Date) {
        self.id = id; self.name = name; self.partyRole = partyRole; self.caseKey = caseKey; self.caseReference = caseReference; self.citation = citation
        self.incidentID = incidentID; self.evidence = evidence; self.status = status; self.profileID = profileID; self.at = at
    }
}

/// A government body named as a defendant in a case (a city, a department…), recorded automatically from the case.
public struct CaseEntity: Sendable, Identifiable, Hashable, Codable {
    public let id: UUID
    public var caseKey: String
    public var caseReference: String
    public var name: String
    public var citation: SourceCitation
    public var at: Date
    public init(id: UUID = UUID(), caseKey: String, caseReference: String, name: String, citation: SourceCitation, at: Date) {
        self.id = id; self.caseKey = caseKey; self.caseReference = caseReference; self.name = name; self.citation = citation; self.at = at
    }
}

public struct CaseOfficerReport: Sendable, Equatable { public var filesStarted = 0, proposed = 0, attached = 0, agenciesRecorded = 0; public init() {} }

public extension RecordsLedger {
    /// Identifies the officers in a watched (accepted) case, attaching the case to files it creates or finds.
    @discardableResult
    mutating func identifyOfficers(in incident: IncidentRecord, parties: [CaseParty], roster: RosterNameIndex, now: Date = Date()) -> CaseOfficerReport {
        guard let citation = incident.citations.first(where: { $0.sourceType == .courtDocket }) ?? incident.citations.first else { return CaseOfficerReport() }
        return identify(caseKey: incident.id.uuidString, reference: incident.reference, citation: citation, incidentID: incident.id,
                        parties: parties, roster: roster, linkedOfficer: incident.subjectID, now: now)
    }

    /// Identifies the officers in a **pending** case (an Inbox candidate) without accepting it. Used for cases that research linked to a
    /// watched officer, so their co-defendants are found too.
    @discardableResult
    mutating func identifyOfficers(inCandidate candidate: RecordCandidate, parties: [CaseParty], roster: RosterNameIndex,
                                   linkedOfficer: OfficialProfile.ID?, now: Date = Date()) -> CaseOfficerReport {
        // A lead from a shared surname proves nothing about the case. The case counts as "involving a watched officer" only when that
        // officer is himself named as an individual defendant.
        let confirmed = linkedOfficer.flatMap { id -> OfficialProfile.ID? in
            guard let name = profiles.first(where: { $0.id == id })?.name else { return nil }
            let key = CaseOfficerFinder.key(name)
            return CaseOfficerFinder.individualDefendants(parties).contains { CaseOfficerFinder.key($0.name) == key } ? id : nil
        }
        return identify(caseKey: Self.key(candidate), reference: candidate.reference, citation: candidate.citation, incidentID: nil,
                        parties: parties, roster: roster, linkedOfficer: confirmed, now: now)
    }

    /// The rule, in one place. For each **individual defendant** (never a plaintiff, an organisation or a lone surname):
    /// - an existing official with the same name: the case is attached to that file;
    /// - exactly one roster entry with that name: a cited file is started;
    /// - public capacity evident from the case itself — the case is linked to a watched officer, or a government body is a
    ///   co-defendant: a cited file is started, marked as inferred;
    /// - otherwise: filed as a proposal for a person to decide.
    /// Government defendants are recorded on the case as agencies.
    private mutating func identify(caseKey: String, reference: String, citation: SourceCitation, incidentID: UUID?, parties: [CaseParty],
                                   roster: RosterNameIndex, linkedOfficer: OfficialProfile.ID?, now: Date) -> CaseOfficerReport {
        var report = CaseOfficerReport()
        let courtState = CaseOfficerFinder.state(inCourt: reference)
        let governments = CaseOfficerFinder.governmentDefendants(parties)
        for g in governments where !caseEntities.contains(where: { $0.caseKey == caseKey && $0.name == g }) {
            caseEntities.append(CaseEntity(caseKey: caseKey, caseReference: reference, name: g, citation: citation, at: now)); report.agenciesRecorded += 1
        }
        let incidentIndex = incidentID.flatMap { id in incidents.firstIndex { $0.id == id } }
        func proposal(_ person: CaseParty, _ evidence: String, _ status: OfficerProposal.Status, _ profile: UUID?) -> OfficerProposal {
            OfficerProposal(name: person.name, partyRole: person.role, caseKey: caseKey, caseReference: reference, citation: citation,
                            incidentID: incidentID, evidence: evidence, status: status, profileID: profile, at: now)
        }
        for person in CaseOfficerFinder.individualDefendants(parties) {
            let key = CaseOfficerFinder.key(person.name)
            guard !key.isEmpty else { continue }
            if let existing = profiles.first(where: { CaseOfficerFinder.key($0.name) == key }) {
                if let i = incidentIndex, incidents[i].subjectID == nil { incidents[i].subjectID = existing.id; report.attached += 1 }
                continue
            }
            if officerProposals.contains(where: { $0.caseKey == caseKey && CaseOfficerFinder.key($0.name) == key }) { continue }
            let evidence: (text: String, role: String, cite: SourceCitation?)?
            if let match = roster.uniqueMatch(for: person.name, state: courtState) {
                evidence = ("File started automatically: named \(person.role.lowercased()) in the case and the only roster entry with this name in that state (name match only; confirm identity)", match.role, match.citation)
            } else if linkedOfficer != nil {
                evidence = ("File started automatically: co-defendant in a case involving a watched officer (public capacity inferred from the case; confirm identity)", "", nil)
            } else if let g = governments.first {
                evidence = ("File started automatically: co-defendant with a government body (\(g)) (public capacity inferred from the case; confirm identity)", "", nil)
            } else { evidence = nil }
            if let e = evidence, let profile = try? addProfile(name: person.name, role: e.role, citation: e.cite ?? citation) {
                if e.cite != nil, let i = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[i].citations.append(citation) }
                if let i = incidentIndex, incidents[i].subjectID == nil { incidents[i].subjectID = profile.id }
                officerProposals.append(proposal(person, e.text, .started, profile.id)); report.filesStarted += 1
            } else {
                officerProposals.append(proposal(person, "Named \(person.role.lowercased()) in the case; no roster match and no government co-defendant, so a person decides whether this is a public official", .pending, nil))
                report.proposed += 1
            }
        }
        return report
    }

    /// A person decides the proposed defendant is a public official: start a cited file (citing the docket) and attach the case.
    mutating func startFile(from proposalID: OfficerProposal.ID) throws {
        guard let p = officerProposals.firstIndex(where: { $0.id == proposalID }), officerProposals[p].status == .pending else { throw PeopleError.unknownProfile }
        let key = CaseOfficerFinder.key(officerProposals[p].name)
        // The same person may already have a file (from another case, a roster or an earlier proposal): reuse it, never duplicate.
        let profile = try profiles.first(where: { CaseOfficerFinder.key($0.name) == key })
            ?? addProfile(name: officerProposals[p].name, role: "", citation: officerProposals[p].citation)
        if let id = officerProposals[p].incidentID, let i = incidents.firstIndex(where: { $0.id == id }), incidents[i].subjectID == nil { incidents[i].subjectID = profile.id }
        officerProposals[p].status = .started; officerProposals[p].profileID = profile.id
    }

    /// Resolves pending proposals whose person has since received a file (and attaches the case to it).
    mutating func reconcileOfficerProposals() {
        for p in officerProposals.indices where officerProposals[p].status == .pending {
            let key = CaseOfficerFinder.key(officerProposals[p].name)
            guard let existing = profiles.first(where: { CaseOfficerFinder.key($0.name) == key }) else { continue }
            officerProposals[p].status = .started; officerProposals[p].profileID = existing.id
            if let id = officerProposals[p].incidentID, let i = incidents.firstIndex(where: { $0.id == id }), incidents[i].subjectID == nil { incidents[i].subjectID = existing.id }
        }
    }

    /// Merges files for the same person (same first and last name): the oldest file is kept, citations/photos/role are combined, and every
    /// reference (cases, links, leads, findings, artifacts, proposals) is repointed. Returns how many duplicates were removed.
    @discardableResult
    mutating func mergeDuplicateProfiles() -> Int {
        var removed = 0
        var seen: [String: OfficialProfile.ID] = [:]
        for profile in profiles {
            let key = CaseOfficerFinder.key(profile.name)
            guard !key.isEmpty else { continue }
            guard let keepID = seen[key] else { seen[key] = profile.id; continue }
            guard let k = profiles.firstIndex(where: { $0.id == keepID }) else { continue }
            for c in profile.citations where !profiles[k].citations.contains(where: { $0.url == c.url && $0.sourceType == c.sourceType }) { profiles[k].citations.append(c) }
            for ph in profile.photos where !profiles[k].photos.contains(where: { $0.url == ph.url }) { profiles[k].photos.append(ph) }
            if profiles[k].role.isEmpty { profiles[k].role = profile.role }
            if profiles[k].compensation == nil { profiles[k].compensation = profile.compensation; profiles[k].compensationAsOf = profile.compensationAsOf }
            for i in incidents.indices where incidents[i].subjectID == profile.id { incidents[i].subjectID = keepID }
            for i in links.indices where links[i].officialID == profile.id { links[i].officialID = keepID }
            for i in leads.indices where leads[i].profileID == profile.id { leads[i].profileID = keepID }
            for i in findings.indices where findings[i].profileID == profile.id { findings[i].profileID = keepID }
            for i in artifacts.indices where artifacts[i].profileID == profile.id { artifacts[i].profileID = keepID }
            for i in officerProposals.indices where officerProposals[i].profileID == profile.id { officerProposals[i].profileID = keepID }
            for (k2, v) in researchedAt where k2 == profile.id.uuidString { researchedAt[keepID.uuidString] = max(researchedAt[keepID.uuidString] ?? .distantPast, v) }
            profiles.removeAll { $0.id == profile.id }
            removed += 1
        }
        return removed
    }

    mutating func dismissOfficerProposal(id: OfficerProposal.ID) throws {
        guard let p = officerProposals.firstIndex(where: { $0.id == id }) else { throw PeopleError.unknownProfile }
        officerProposals[p].status = .dismissed
    }

    var pendingOfficerProposals: [OfficerProposal] { officerProposals.filter { $0.status == .pending } }

    func wasIdentified(caseKey: String) -> Bool { identifiedCases[caseKey] != nil }
    mutating func markIdentified(caseKey: String, now: Date = Date()) { identifiedCases[caseKey] = now }
}
