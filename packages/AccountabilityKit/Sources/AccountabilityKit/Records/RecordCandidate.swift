import Foundation
import PlateKit

/// A public record an adapter extracted, **before** anyone has looked at it. Candidates are the only thing importers
/// produce: nothing becomes an `IncidentRecord` (and nothing is linked to a person) until the operator accepts it.
/// Text fields are verbatim from the source — allegation ≠ fact, so there is no summarising field at all.
public struct RecordCandidate: Sendable, Identifiable, Hashable, Codable {
    public let id: UUID
    public var kind: IncidentRecord.Kind
    /// The publisher's own reference (docket number, register row, list entry).
    public var reference: String
    /// Status exactly as the source words it; empty when the source gives none.
    public var status: String
    /// The name as the source prints it. Never normalised, never matched on its own.
    public var subjectName: String?
    public var agencyName: String?
    /// The office that released/published the record (a prosecutor's office, a POST board, a court).
    public var releasedBy: String
    public var filedOn: Date?
    /// The source row/entry text, truncated to `maxExcerpt`; the citation hashes the same text.
    public var excerpt: String
    public var citation: SourceCitation
    public var review: Review

    public enum Review: String, Sendable, Codable { case pending, accepted, rejected }

    public static let maxExcerpt = 600

    public init(id: UUID = UUID(), kind: IncidentRecord.Kind, reference: String, status: String = "",
                subjectName: String? = nil, agencyName: String? = nil, releasedBy: String, filedOn: Date? = nil,
                excerpt: String, citation: SourceCitation, review: Review = .pending) {
        self.id = id
        self.kind = kind
        self.reference = reference
        self.status = status
        self.subjectName = subjectName
        self.agencyName = agencyName
        self.releasedBy = releasedBy
        self.filedOn = filedOn
        self.excerpt = String(excerpt.prefix(Self.maxExcerpt))
        self.citation = citation
        self.review = review
    }

    public enum AcceptError: Error, Equatable { case alreadyReviewed, communityCitationOnly }

    /// Accepts the candidate as a cited record. `subject` is an explicit human choice; this never infers it.
    public mutating func accept(subject: OfficialProfile.ID?, agencyID: UUID?, agencyKey: String? = nil) throws -> IncidentRecord {
        guard review == .pending else { throw AcceptError.alreadyReviewed }
        guard citation.sourceType != .communityVerified else { throw AcceptError.communityCitationOnly }
        let record = try IncidentRecord(kind: kind, reference: reference, status: status, subjectID: subject,
                                        agencyID: agencyID, agencyKey: agencyKey, citations: [citation])
        review = .accepted
        return record
    }

    public mutating func reject() { if review == .pending { review = .rejected } }
}

/// Suggests which profile a candidate might be about. **A name alone never confirms identity**: every suggestion has a
/// confidence below 1 and says why; the operator picks (or doesn't).
public enum PersonMatcher {
    public struct Suggestion: Sendable, Hashable {
        public var profile: OfficialProfile
        public var confidence: Double
        public var reasons: [String]
    }

    public static func suggest(for candidate: RecordCandidate, among profiles: [OfficialProfile],
                               agencyID: UUID? = nil, limit: Int = 5) -> [Suggestion] {
        guard let name = candidate.subjectName.map(normalise), !name.isEmpty else { return [] }
        let nameTokens = Set(name.split(separator: " ").map(String.init))
        var out: [Suggestion] = []
        for profile in profiles {
            let other = normalise(profile.name)
            let tokens = Set(other.split(separator: " ").map(String.init))
            var confidence = 0.0
            var reasons: [String] = []
            if other == name { confidence = 0.5; reasons.append("same name as published") }
            else if let last = name.split(separator: " ").last, let otherLast = other.split(separator: " ").last,
                    last == otherLast, !nameTokens.isDisjoint(with: tokens.subtracting([String(last)])) {
                confidence = 0.3; reasons.append("same surname and a shared given name")
            } else { continue }
            if let agencyID, profile.agencyID == agencyID { confidence += 0.2; reasons.append("same agency") }
            else if let a = candidate.agencyName?.lowercased(), !a.isEmpty, profile.agencyID != nil {
                // Agency names are not compared as strings: a name match without an agency link stays weak.
                reasons.append("agency not confirmed")
            }
            out.append(.init(profile: profile, confidence: min(confidence, 0.85), reasons: reasons))
        }
        return Array(out.sorted { $0.confidence > $1.confidence }.prefix(limit))
    }

    static func normalise(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let cleaned = folded.unicodeScalars.map { CharacterSet.letters.contains($0) || $0 == " " ? Character($0) : " " }
        return String(cleaned).split(separator: " ").joined(separator: " ")
    }
}

/// Everything the local records workspace persists. Candidates keep their verbatim excerpt after acceptance.
public struct RecordsLedger: Sendable, Codable, Equatable {
    public var candidates: [RecordCandidate]
    public var incidents: [IncidentRecord]
    public var profiles: [OfficialProfile]
    public var links: [PersonLink]
    public var rosterCandidates: [RosterCandidate]
    /// Append-only history of decisions on unit links (who/what/why/source). Local only; holds no names or locations.
    public var audit: [LinkAuditEntry]
    /// Suggestions from automated research (never links). See `OfficialResearcher`.
    public var leads: [OfficialLead] = []
    /// Websites and photos found automatically for officials; unverified until a person confirms them.
    public var findings: [OfficialFinding] = []
    /// Officers named in watched cases: files started from roster evidence, and individuals awaiting a person's decision.
    public var officerProposals: [OfficerProposal] = []
    /// Government bodies named as defendants in cases (cities, departments…), recorded automatically.
    public var caseEntities: [CaseEntity] = []
    /// Cases whose parties have already been read (by incident id or candidate key), so they are not fetched again.
    public var identifiedCases: [String: Date] = [:]
    /// Case documents and exhibits attached to officials' files (links, with optional local copies).
    public var artifacts: [OfficialArtifact] = []
    /// When each official (by profile id) was last researched successfully.
    public var researchedAt: [String: Date] = [:]
    /// Saved open-data searches (query + target + schedule).
    public var openDataSavedSearches: [SavedOpenDataQuery] = []

    public static let maxAuditEntries = 5000

    public init(candidates: [RecordCandidate] = [], incidents: [IncidentRecord] = [],
                profiles: [OfficialProfile] = [], links: [PersonLink] = [], rosterCandidates: [RosterCandidate] = [],
                audit: [LinkAuditEntry] = []) {
        self.candidates = candidates; self.incidents = incidents; self.profiles = profiles; self.links = links
        self.rosterCandidates = rosterCandidates; self.audit = audit
    }

    /// Tolerates ledgers saved before a field existed (they decode with the missing arrays empty).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        candidates = try c.decodeIfPresent([RecordCandidate].self, forKey: .candidates) ?? []
        incidents = try c.decodeIfPresent([IncidentRecord].self, forKey: .incidents) ?? []
        profiles = try c.decodeIfPresent([OfficialProfile].self, forKey: .profiles) ?? []
        links = try c.decodeIfPresent([PersonLink].self, forKey: .links) ?? []
        rosterCandidates = try c.decodeIfPresent([RosterCandidate].self, forKey: .rosterCandidates) ?? []
        audit = try c.decodeIfPresent([LinkAuditEntry].self, forKey: .audit) ?? []
        leads = try c.decodeIfPresent([OfficialLead].self, forKey: .leads) ?? []
        findings = try c.decodeIfPresent([OfficialFinding].self, forKey: .findings) ?? []
        officerProposals = try c.decodeIfPresent([OfficerProposal].self, forKey: .officerProposals) ?? []
        caseEntities = try c.decodeIfPresent([CaseEntity].self, forKey: .caseEntities) ?? []
        identifiedCases = try c.decodeIfPresent([String: Date].self, forKey: .identifiedCases) ?? [:]
        artifacts = try c.decodeIfPresent([OfficialArtifact].self, forKey: .artifacts) ?? []
        researchedAt = try c.decodeIfPresent([String: Date].self, forKey: .researchedAt) ?? [:]
        openDataSavedSearches = try c.decodeIfPresent([SavedOpenDataQuery].self, forKey: .openDataSavedSearches) ?? []
    }

    mutating func record(_ action: LinkAuditEntry.Action, link: PersonLink, reason: String? = nil, source: SourceCitation? = nil) {
        audit.append(LinkAuditEntry(action: action, link: link, reason: reason, source: source))
        if audit.count > Self.maxAuditEntries { audit.removeFirst(audit.count - Self.maxAuditEntries) }
    }

    /// Decisions on one link, oldest first.
    public func history(for linkID: PersonLink.ID) -> [LinkAuditEntry] { audit.filter { $0.linkID == linkID } }

    /// Adds new candidates, skipping any whose (kind, reference, citation hash) is already present.
    @discardableResult
    public mutating func add(_ new: [RecordCandidate]) -> Int {
        var seen = Set(candidates.map { Self.key($0) })
        var added = 0
        for c in new where seen.insert(Self.key(c)).inserted { candidates.append(c); added += 1 }
        return added
    }

    public static func key(_ c: RecordCandidate) -> String { "\(c.kind.rawValue)|\(c.reference)|\(c.citation.excerptHashSHA256 ?? "")" }

    public var pending: [RecordCandidate] { candidates.filter { $0.review == .pending } }

    public mutating func accept(candidateID: RecordCandidate.ID, subject: OfficialProfile.ID?, agencyID: UUID?, agencyKey: String? = nil) throws {
        guard let i = candidates.firstIndex(where: { $0.id == candidateID }) else { return }
        incidents.append(try candidates[i].accept(subject: subject, agencyID: agencyID, agencyKey: agencyKey))
    }
}

// MARK: - People: profiles, unit links, record attachment (all explicit human steps, all cited)

public extension RecordsLedger {
    enum PeopleError: Error, Equatable {
        case unknownProfile, unknownLink, unknownIncident, communityCitationOnly
        case linkRejected, invalidLink, reasonRequired
    }

    /// Adds an official **in their public capacity**; the citation (e.g. the agency's published roster page) is mandatory.
    @discardableResult
    mutating func addProfile(name: String, role: String, citation: SourceCitation) throws -> OfficialProfile {
        guard citation.sourceType != .communityVerified else { throw PeopleError.communityCitationOnly }
        let profile = try OfficialProfile(name: name, role: role, citations: [citation])
        profiles.append(profile)
        return profile
    }

    /// Records a *suggested* unit↔person link: confidence below 1, never shown until confirmed. The same claim (official,
    /// unit and agency, compared ignoring case and punctuation) is never stored twice: a new source is added to the
    /// existing link as corroboration. A claim a reviewer rejected throws `linkRejected` until it is reopened.
    @discardableResult
    mutating func proposeLink(profileID: OfficialProfile.ID, unitNumber: String, agencyKey: String,
                              confidence: Double = 0.5, citation: SourceCitation) throws -> PersonLink {
        guard profiles.contains(where: { $0.id == profileID }) else { throw PeopleError.unknownProfile }
        let unit = UnitRecordsIndex.normalise(unitNumber), agency = UnitRecordsIndex.normalise(agencyKey)
        guard !unit.isEmpty, !agency.isEmpty else { throw PeopleError.invalidLink }
        let capped = min(confidence, 0.95)
        if let i = links.firstIndex(where: { Self.sameClaim($0, profileID, unit, agency) }) {
            guard links[i].rejection == nil else { throw PeopleError.linkRejected }
            if !links[i].citations.contains(where: { Self.sameSource($0, citation) }) {
                links[i].citations.append(citation)
                record(.sourceAdded, link: links[i], source: citation)
            }
            if !links[i].isModeratorConfirmed { links[i].confidence = max(links[i].confidence, capped) }
            return links[i]
        }
        let link = try PersonLink(officialID: profileID, unitNumber: unitNumber, agencyKey: agencyKey,
                                  confidence: capped, citations: [citation])
        links.append(link)
        record(.proposed, link: link, source: citation)
        return link
    }

    private static func sameClaim(_ l: PersonLink, _ profile: OfficialProfile.ID, _ unit: String, _ agency: String) -> Bool {
        l.officialID == profile && UnitRecordsIndex.normalise(l.unitNumber) == unit
            && UnitRecordsIndex.normalise(l.agencyKey ?? "") == agency
    }

    private static func sameSource(_ a: SourceCitation, _ b: SourceCitation) -> Bool {
        a.sourceType == b.sourceType && a.url == b.url && a.excerptHashSHA256 == b.excerptHashSHA256
    }

    /// Confirms a link with an additional **external** citation (a roster, a FOIA release…). A community claim cannot,
    /// and neither can a link a reviewer rejected (reopen it first).
    mutating func confirmLink(id: PersonLink.ID, citation: SourceCitation) throws {
        guard let i = links.firstIndex(where: { $0.id == id }) else { throw PeopleError.unknownLink }
        guard links[i].rejection == nil else { throw PeopleError.linkRejected }
        try links[i].moderatorConfirm(additionalCitation: citation)
        record(.confirmed, link: links[i], source: citation)
    }

    /// Rejects a proposed or confirmed link. The link and its citations are retained so the claim is not proposed again.
    mutating func rejectLink(id: PersonLink.ID, reason: String, at date: Date = Date()) throws {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty else { throw PeopleError.reasonRequired }
        guard let i = links.firstIndex(where: { $0.id == id }) else { throw PeopleError.unknownLink }
        links[i].reject(reason: reason, at: date)
        record(.rejected, link: links[i], reason: reason)
    }

    /// Puts a rejected link back in review (it is not confirmed).
    mutating func reopenLink(id: PersonLink.ID) throws {
        guard let i = links.firstIndex(where: { $0.id == id }) else { throw PeopleError.unknownLink }
        links[i].reopen()
        record(.reopened, link: links[i])
    }

    /// Withdraws a confirmed link from every surface and returns it to review, keeping its citations.
    mutating func revokeLink(id: PersonLink.ID, reason: String) throws {
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw PeopleError.reasonRequired }
        guard let i = links.firstIndex(where: { $0.id == id }) else { throw PeopleError.unknownLink }
        links[i].revokeConfirmation()
        record(.revoked, link: links[i], reason: reason.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Links awaiting a human decision.
    var pendingLinks: [PersonLink] { links.filter(\.isPending) }

    /// Other live (not rejected) claims on the same unit and agency by a *different* official. Units are sometimes shared,
    /// so this flags rather than resolves: a reviewer decides.
    func linkConflicts(for id: PersonLink.ID) -> [PersonLink] {
        guard let l = links.first(where: { $0.id == id }) else { return [] }
        let unit = UnitRecordsIndex.normalise(l.unitNumber), agency = UnitRecordsIndex.normalise(l.agencyKey ?? "")
        return links.filter {
            $0.id != l.id && $0.officialID != l.officialID && $0.rejection == nil
                && UnitRecordsIndex.normalise($0.unitNumber) == unit && UnitRecordsIndex.normalise($0.agencyKey ?? "") == agency
        }
    }

    /// Attaches an accepted record to a profile. The human chose the profile; nothing infers it.
    mutating func attach(incidentID: IncidentRecord.ID, to profileID: OfficialProfile.ID) throws {
        guard profiles.contains(where: { $0.id == profileID }) else { throw PeopleError.unknownProfile }
        guard let i = incidents.firstIndex(where: { $0.id == incidentID }) else { throw PeopleError.unknownIncident }
        incidents[i].subjectID = profileID
    }

    /// Removes a profile and everything that points at it (takedown / correction). Records detach, they are not deleted.
    mutating func removeProfile(id: OfficialProfile.ID) {
        for l in links where l.officialID == id { record(.removed, link: l, reason: "official removed") }
        profiles.removeAll { $0.id == id }
        findings.removeAll { $0.profileID == id }
        artifacts.removeAll { $0.profileID == id }
        leads.removeAll { $0.profileID == id }
        links.removeAll { $0.officialID == id }
        for i in incidents.indices where incidents[i].subjectID == id { incidents[i].subjectID = nil }
    }
}


// MARK: - Working with accepted records

public extension RecordsLedger {
    /// Sets (or clears) the agency an accepted record is about. Agency-level records — a lawsuit against a city or sheriff's
    /// office, an audit — show next to that agency's recognised units in Review; the key is `VehicleIdentity.agencyKey`.
    mutating func setAgency(incidentID: IncidentRecord.ID, agencyKey: String?) throws {
        guard let i = incidents.firstIndex(where: { $0.id == incidentID }) else { throw PeopleError.unknownIncident }
        let key = agencyKey?.trimmingCharacters(in: .whitespaces)
        incidents[i].agencyKey = (key?.isEmpty ?? true) ? nil : key
    }

    /// Takes an accepted record out of the ledger and puts its source candidate back to pending, so a mistaken acceptance
    /// is undone rather than lost.
    mutating func unaccept(incidentID: IncidentRecord.ID) {
        guard let i = incidents.firstIndex(where: { $0.id == incidentID }) else { return }
        let record = incidents.remove(at: i)
        if let c = candidates.firstIndex(where: {
            $0.review == .accepted && $0.kind == record.kind && $0.reference == record.reference
                && $0.citation.excerptHashSHA256 == record.citations.first?.excerptHashSHA256 }) {
            candidates[c].review = .pending
        }
    }
}
