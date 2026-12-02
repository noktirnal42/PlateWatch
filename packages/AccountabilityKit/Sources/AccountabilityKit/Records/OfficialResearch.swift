import Foundation
import PlateKit

/// A suggestion that a pending record might be about a particular official. It is a *lead*, not a link: it carries a low
/// strength, says why, and never attaches anything. Only a person's explicit "accept and attach" turns it into a subject.
public struct OfficialLead: Sendable, Identifiable, Hashable, Codable {
    /// Leads are suggestions from a text search; nothing here may look like certainty.
    public static let ceiling = 0.4
    public let id: UUID
    public var profileID: OfficialProfile.ID
    /// `RecordsLedger.key` of the candidate this lead is about.
    public var candidateKey: String
    public var strength: Double
    public var reason: String
    public var at: Date
    public init(id: UUID = UUID(), profileID: OfficialProfile.ID, candidateKey: String, strength: Double, reason: String, at: Date) {
        self.id = id; self.profileID = profileID; self.candidateKey = candidateKey
        self.strength = min(max(strength, 0), Self.ceiling); self.reason = reason; self.at = at
    }
}

public struct OfficialResearchReport: Sendable, Equatable {
    public var query = ""
    public var found = 0
    public var newCandidates = 0
    public var leadsAdded = 0
    public var skippedKnown = 0
}

/// Automated, read-only research on an official already in the ledger: searches CourtListener for their full name and files
/// what it finds as **pending candidates with leads**. It never accepts a record, never attaches one to a person, never creates
/// a link, and only ever sends the name the operator already entered — as a quoted phrase — to the court service.
public struct OfficialResearcher: Sendable {
    public static let maxCandidates = 20
    public static let interval: TimeInterval = 7 * 86_400
    private let court: CourtListenerClient

    public init(court: CourtListenerClient = CourtListenerClient()) { self.court = court }

    /// Officials not researched in the last week whose names are specific enough to search (given and family name).
    public static func due(in ledger: RecordsLedger, now: Date = Date()) -> [OfficialProfile] {
        ledger.profiles.filter { p in
            guard searchable(p.name) else { return false }
            guard let last = ledger.researchedAt[p.id.uuidString] else { return true }
            return now.timeIntervalSince(last) >= interval
        }
    }

    static func searchable(_ name: String) -> Bool {
        PersonMatcher.normalise(name).split(separator: " ").filter { $0.count >= 2 }.count >= 2
    }

    @discardableResult
    public func research(_ profile: OfficialProfile, ledger: inout RecordsLedger, now: Date = Date()) async throws -> OfficialResearchReport {
        var report = OfficialResearchReport()
        report.query = "\"\(profile.name.trimmingCharacters(in: .whitespacesAndNewlines))\""
        let dockets = try await court.search(query: report.query)
        report.found = dockets.count

        let tokens = PersonMatcher.normalise(profile.name).split(separator: " ").map(String.init).filter { $0.count >= 2 }
        guard let surname = tokens.last else { return report }
        func graded(_ d: CourtDocket) -> (Double, String) {
            let caption = Set(PersonMatcher.normalise(d.caseName).split(separator: " ").map(String.init))
            if tokens.allSatisfy(caption.contains) { return (0.4, "the case name contains the full name") }
            if caption.contains(surname) { return (0.25, "the case name contains the surname") }
            return (0.1, "the name appears in the docket text, not the case name")
        }
        var added = 0
        for (docket, grade) in dockets.map({ ($0, graded($0)) }).sorted(by: { $0.1.0 > $1.1.0 }) {
            let candidate = docket.candidate(retrievedAt: now)
            let key = RecordsLedger.key(candidate)
            if ledger.candidates.contains(where: { RecordsLedger.key($0) == key }) { report.skippedKnown += 1 }
            else if added < Self.maxCandidates { added += ledger.add([candidate]); report.newCandidates += 1 }
            else { continue }
            if !ledger.leads.contains(where: { $0.profileID == profile.id && $0.candidateKey == key }) {
                ledger.leads.append(OfficialLead(profileID: profile.id, candidateKey: key, strength: grade.0, reason: grade.1, at: now))
                report.leadsAdded += 1
            }
        }
        ledger.researchedAt[profile.id.uuidString] = now
        return report
    }
}

public extension RecordsLedger {
    /// The strongest lead for a candidate, if automated research suggested one.
    func lead(for candidate: RecordCandidate) -> OfficialLead? {
        let key = Self.key(candidate)
        return leads.filter { $0.candidateKey == key }.max { $0.strength < $1.strength }
    }

    /// Accepts a pending record and attaches it to an official in one *human* step (the same as Accept, then Attach in People).
    mutating func acceptAndAttach(candidateID: RecordCandidate.ID, to profileID: OfficialProfile.ID) throws {
        guard profiles.contains(where: { $0.id == profileID }) else { throw PeopleError.unknownProfile }
        guard let c = candidates.first(where: { $0.id == candidateID }) else { throw PeopleError.unknownIncident }
        try accept(candidateID: candidateID, subject: profileID, agencyID: nil)
        let key = Self.key(c)
        leads.removeAll { $0.candidateKey == key }
    }
}
