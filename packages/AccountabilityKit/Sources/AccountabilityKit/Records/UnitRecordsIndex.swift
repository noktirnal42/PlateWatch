import Foundation
import PlateKit

/// What the operator's own device may show next to a fleet unit it has just recognised. Unit numbers repeat across
/// agencies, so a lookup needs the recognised agency's key and **fails closed without one**.
///
/// **Person↔location join (owner reversal 2026-12-01; docs/ACCOUNTABILITY-DATA.md):** sightings are joined to recorded
/// people. `records(forUnit:agencyKey:)` still returns only moderator-confirmed, cited records; the sighting queries
/// (`sightings(forUnit:agencyKey:)`, `sightings(forAgencyKey:)`, `personSightings`) additionally expose vehicle-level,
/// agency-level and per-person histories of fleet-unit sightings (unit, agency, ~1 km geohash-6 bucket, time).
/// Sightings are fleet-only (LEGAL-ETHICS Rule 1); person records carry no location field; nothing here syncs or
/// publishes; person links are cited, inferred links are labelled, and rejected links never appear.
public struct UnitRecordsIndex: Sendable {
    public struct Result: Sendable, Equatable {
        public var agencyRecords: [IncidentRecord]
        public var officials: [Official]
        public var isEmpty: Bool { agencyRecords.isEmpty && officials.isEmpty }
    }
    public struct Official: Sendable, Equatable {
        public var profile: OfficialProfile
        public var link: PersonLink
        public var records: [IncidentRecord]
    }

    private let links: [PersonLink]
    private let profiles: [OfficialProfile.ID: OfficialProfile]
    private let incidents: [IncidentRecord]
    /// Fleet-unit sightings known on this device (on-device only; never synced).
    public let sightings: [UnitSighting]

    public init(ledger: RecordsLedger, sightings: [UnitSighting] = [], safetyHolds: [UnitSafetyHold] = []) {
        self.links = ledger.links.filter { $0.rejection == nil }
        self.profiles = Dictionary(ledger.profiles.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.incidents = ledger.incidents
        // LEGAL-ETHICS Rule 4 do-no-harm: held units are excluded from history and person joins.
        self.sightings = sightings.filter { s in !safetyHolds.contains { $0.matches(s) } }
    }

    public func records(forUnit unit: String, agencyKey: String?) -> Result {
        let wanted = Self.normalise(unit), agency = Self.normalise(agencyKey ?? "")
        guard !agency.isEmpty else { return Result(agencyRecords: [], officials: []) }
        let officials: [Official] = wanted.isEmpty ? [] : links.filter { $0.canPublish }.compactMap { link in
            guard Self.normalise(link.unitNumber) == wanted, Self.normalise(link.agencyKey ?? "") == agency,
                  let profile = profiles[link.officialID] else { return nil }
            return Official(profile: profile, link: link, records: incidents.filter { $0.subjectID == profile.id })
        }
        let agencyRecords = incidents.filter { $0.subjectID == nil && Self.normalise($0.agencyKey ?? "") == agency }
        return Result(agencyRecords: agencyRecords, officials: officials)
    }

    // MARK: Unit-level watching

    /// Vehicle-level history for one unit, newest first. Requires the agency key (unit numbers repeat across agencies).
    public func sightings(forUnit unit: String, agencyKey: String?) -> [UnitSighting] {
        let wanted = Self.normalise(unit), agency = Self.normalise(agencyKey ?? "")
        guard !wanted.isEmpty, !agency.isEmpty else { return [] }
        return sightings.filter { $0.normalisedUnit == wanted && $0.normalisedAgency == agency }.sorted { $0.capturedAt > $1.capturedAt }
    }

    /// Agency-level history across all units of one agency, newest first. Fails closed without an agency key.
    public func sightings(forAgencyKey agencyKey: String?) -> [UnitSighting] {
        let agency = Self.normalise(agencyKey ?? "")
        guard !agency.isEmpty else { return [] }
        return sightings.filter { $0.normalisedAgency == agency }.sorted { $0.capturedAt > $1.capturedAt }
    }

    // MARK: Person↔location join

    /// Every sighting joined to any recorded person (officer or any other recorded person), newest first.
    /// A sighting joins when it names the person directly or when a non-rejected `PersonLink` ties the sighting's
    /// unit+agency to the person. Rejected links never appear; inferred links appear labelled (`isModeratorConfirmed`).
    public func personSightings() -> [PersonSighting] {
        sightings.flatMap { personSightings(forSighting: $0) }.sorted { $0.capturedAt > $1.capturedAt }
    }

    /// Per-person history for one recorded person, newest first.
    public func personSightings(forPerson personID: OfficialProfile.ID) -> [PersonSighting] {
        personSightings().filter { $0.person.id == personID }
    }

    /// Per-person history of one watched unit, newest first.
    public func personSightings(forUnit unit: String, agencyKey: String?) -> [PersonSighting] {
        let wanted = Self.normalise(unit), agency = Self.normalise(agencyKey ?? "")
        guard !wanted.isEmpty, !agency.isEmpty else { return [] }
        return personSightings().filter { $0.sighting.normalisedUnit == wanted && $0.sighting.normalisedAgency == agency }
    }

    /// Person ids joined to one sighting (for local alert filtering).
    public func personIDs(forSighting sighting: UnitSighting) -> [OfficialProfile.ID] {
        personSightings(forSighting: sighting).map(\.person.id)
    }

    private func personSightings(forSighting sighting: UnitSighting) -> [PersonSighting] {
        var out: [PersonSighting] = []
        // Direct sighting→person links (a confirmed identification recorded on the sighting itself).
        for id in sighting.linkedPersonIDs {
            if let profile = profiles[id] { out.append(PersonSighting(sighting: sighting, person: profile, link: nil, join: .direct)) }
        }
        // Unit+agency → PersonLink → person. Fails closed without an agency key; unit numbers repeat across agencies.
        let wanted = sighting.normalisedUnit, agency = sighting.normalisedAgency
        if !wanted.isEmpty, !agency.isEmpty {
            for link in links {
                guard Self.normalise(link.unitNumber) == wanted, Self.normalise(link.agencyKey ?? "") == agency,
                      let profile = profiles[link.officialID] else { continue }
                if out.contains(where: { $0.person.id == profile.id && $0.join == .unitLink }) { continue }
                out.append(PersonSighting(sighting: sighting, person: profile, link: link, join: .unitLink))
            }
        }
        return out
    }

    public static func normalise(_ unit: String) -> String {
        unit.uppercased().filter { $0.isLetter || $0.isNumber }
    }
}
