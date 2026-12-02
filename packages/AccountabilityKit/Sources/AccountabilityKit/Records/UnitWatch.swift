import Foundation
import PlateKit

/// One observation of a fleet unit, reduced to the facts vehicle-level watching needs: which unit, which agency, which
/// ~1 km geohash-6 bucket, and when. Sightings are fleet-only (LEGAL-ETHICS Rule 1: private vehicles are never tracked)
/// and on-device only; nothing here syncs or publishes.
public struct UnitSighting: Sendable, Codable, Hashable, Identifiable {
    public let id: UUID
    /// Fleet/unit number as painted on the vehicle. Unit numbers repeat across agencies — always read with `agencyKey`.
    public var unitNumber: String
    /// `VehicleIdentity.agencyKey` ("US-MA/boston/police"); nil means the agency was not recognised.
    public var agencyKey: String?
    /// ~1 km bucket (geohash-6). Exact coordinates are not carried here.
    public var geohash6: String
    public var capturedAt: Date
    /// Fleet-confirmed plate only; never a private plate.
    public var plateText: String?
    public var vehicleID: Vehicle.ID?
    /// People recorded on this sighting directly (e.g. a confirmed on-device identification). Most sightings carry
    /// none; person links usually live in `PersonLink` and are joined by `UnitRecordsIndex`.
    public var linkedPersonIDs: [OfficialProfile.ID]

    public init(id: UUID = UUID(), unitNumber: String, agencyKey: String? = nil, geohash6: String, capturedAt: Date,
                plateText: String? = nil, vehicleID: Vehicle.ID? = nil, linkedPersonIDs: [OfficialProfile.ID] = []) {
        self.id = id; self.unitNumber = unitNumber; self.agencyKey = agencyKey; self.geohash6 = geohash6
        self.capturedAt = capturedAt; self.plateText = plateText; self.vehicleID = vehicleID; self.linkedPersonIDs = linkedPersonIDs
    }

    /// Unit number reduced to letters+digits, uppercased — the same normalisation `UnitRecordsIndex` uses.
    public var normalisedUnit: String { UnitRecordsIndex.normalise(unitNumber) }
    /// Agency key reduced to letters+digits, uppercased.
    public var normalisedAgency: String { UnitRecordsIndex.normalise(agencyKey ?? "") }
}

public extension UnitSighting {
    /// Build from a Hub submission DTO. Unit number comes from fleet markings, then structured identity; agency key from
    /// structured identity. Sightings without a recognised agency key keep `agencyKey == nil` and never match a watch
    /// or a person link (unit numbers repeat across agencies — matching fails closed).
    init(dto: SightingSubmissionDTO, id: UUID = UUID()) {
        let unit = dto.markings?.unitNumber ?? dto.identity?.unitNumbers.first ?? ""
        self.init(id: id, unitNumber: unit, agencyKey: dto.identity?.agency?.agencyKey, geohash6: dto.geohash6,
                  capturedAt: dto.capturedAt, plateText: dto.plate?.text ?? dto.identity?.plate?.registration,
                  linkedPersonIDs: [])
    }

    /// Build from a PlateKit sighting. Unit number and agency key come from the vehicle when the caller has it.
    init(sighting: Sighting, vehicle: Vehicle? = nil, agencyKey: String? = nil) {
        self.init(id: sighting.id, unitNumber: vehicle?.unitNumber ?? "",
                  agencyKey: agencyKey, geohash6: sighting.geoBucket.geohash6, capturedAt: sighting.capturedAt,
                  plateText: sighting.plateText ?? vehicle?.primaryPlate?.text, vehicleID: sighting.vehicleID ?? vehicle?.id)
    }
}

/// A user-scoped watch on one fleet unit. Local only — never synced, never published. A unit number alone is not
/// enough: unit numbers repeat across agencies, so a watch needs the agency key too (matching fails closed without it).
public struct UnitWatch: Sendable, Codable, Hashable, Identifiable {
    public let id: UUID
    public var unitNumber: String
    /// `VehicleIdentity.agencyKey`; required.
    public var agencyKey: String
    /// Optional local alert in the Hub when a new matching sighting arrives. Not a published presence alert.
    public var notifyOnMatch: Bool
    /// Optional person filter: when set, local alerts only fire for sightings joined to this person. The unit watch
    /// itself is unchanged; per-person history stays available regardless.
    public var personID: OfficialProfile.ID?
    public var createdAt: Date

    public init(id: UUID = UUID(), unitNumber: String, agencyKey: String, notifyOnMatch: Bool = false,
                personID: OfficialProfile.ID? = nil, createdAt: Date = Date()) {
        self.id = id; self.unitNumber = unitNumber; self.agencyKey = agencyKey
        self.notifyOnMatch = notifyOnMatch; self.personID = personID; self.createdAt = createdAt
    }

    public func matches(_ sighting: UnitSighting) -> Bool {
        guard !UnitRecordsIndex.normalise(unitNumber).isEmpty,
              UnitRecordsIndex.normalise(unitNumber) == sighting.normalisedUnit else { return false }
        guard !UnitRecordsIndex.normalise(agencyKey).isEmpty,
              UnitRecordsIndex.normalise(agencyKey) == sighting.normalisedAgency else { return false }
        return true
    }
}

/// A local alert produced when a watched unit is seen again. Carries only what the watch shows; never published.
public struct UnitWatchAlert: Sendable, Codable, Hashable, Identifiable {
    public let id: UUID
    public var watchID: UUID
    public var sighting: UnitSighting
    /// People joined to this sighting through confirmed links or direct sighting links (empty when nobody is linked).
    public var personIDs: [OfficialProfile.ID]
    public var at: Date

    public init(id: UUID = UUID(), watchID: UUID, sighting: UnitSighting, personIDs: [OfficialProfile.ID] = [], at: Date = Date()) {
        self.id = id; self.watchID = watchID; self.sighting = sighting; self.personIDs = personIDs; self.at = at
    }
}

/// A moderator-owned do-no-harm exclusion (LEGAL-ETHICS Rule 4: domestic-violence response units, victim services,
/// child-protective services, undercover-adjacent units…). A held unit is excluded from watching, person joins and alerts.
public struct UnitSafetyHold: Sendable, Codable, Hashable, Identifiable {
    public let id: UUID
    public var unitNumber: String
    public var agencyKey: String
    public var reason: String
    public init(id: UUID = UUID(), unitNumber: String, agencyKey: String, reason: String) {
        self.id = id; self.unitNumber = unitNumber; self.agencyKey = agencyKey; self.reason = reason
    }
    public func matches(_ sighting: UnitSighting) -> Bool {
        !UnitRecordsIndex.normalise(unitNumber).isEmpty
            && UnitRecordsIndex.normalise(unitNumber) == sighting.normalisedUnit
            && UnitRecordsIndex.normalise(agencyKey) == sighting.normalisedAgency
    }
    /// Watch matching for a held unit is always false.
    public func blocks(watch unitNumber: String, agencyKey: String) -> Bool {
        UnitRecordsIndex.normalise(self.unitNumber) == UnitRecordsIndex.normalise(unitNumber)
            && UnitRecordsIndex.normalise(self.agencyKey) == UnitRecordsIndex.normalise(agencyKey)
    }
}

/// Deterministic local matching. Alerts only for watches with `notifyOnMatch`; nothing is sent anywhere.
public enum UnitWatchEvaluator {
    /// Alerts for one new sighting against all watches. Sightings matching a `UnitSafetyHold`, and watches on a held
    /// unit, never alert (LEGAL-ETHICS Rule 4).
    public static func alerts(for sighting: UnitSighting, watches: [UnitWatch],
                              personIDs: [OfficialProfile.ID] = [], safetyHolds: [UnitSafetyHold] = [], at: Date = Date()) -> [UnitWatchAlert] {
        guard !safetyHolds.contains(where: { $0.matches(sighting) }) else { return [] }
        return watches.filter { $0.notifyOnMatch && $0.matches(sighting) }
            .filter { w in !safetyHolds.contains { $0.blocks(watch: w.unitNumber, agencyKey: w.agencyKey) } }
            .filter { w in
                guard let p = w.personID else { return true }
                return personIDs.contains(p) || sighting.linkedPersonIDs.contains(p)
            }
            .map { UnitWatchAlert(watchID: $0.id, sighting: sighting, personIDs: personIDs, at: at) }
    }
}

/// One sighting of a watched unit joined to a recorded person. Produced by `UnitRecordsIndex`.
/// Person-linked rows carry sighting location (unit, agency, ~1 km bucket, time); the person record itself still has
/// no location field. Inferred links are labelled via `link?.isModeratorConfirmed == false`; rejected links never appear.
public struct PersonSighting: Sendable, Hashable, Identifiable {
    /// The sighting this row is built from.
    public var sighting: UnitSighting
    /// The recorded person (officer or any other recorded person) this sighting is joined to.
    public var person: OfficialProfile
    /// The link that joins the sighting's unit to the person, with its citations. `nil` for a direct sighting→person
    /// link. Inferred links are labelled via `link?.isModeratorConfirmed == false`; rejected links never appear.
    public var link: PersonLink?
    /// How the sighting was joined: `.unitLink` (sighting unit + agency → `PersonLink`) or `.direct` (sighting names the person).
    public var join: Join

    public enum Join: String, Sendable, Codable { case unitLink, direct }

    public var id: UUID { sighting.id }
    public var unitNumber: String { sighting.unitNumber }
    public var agencyKey: String? { sighting.agencyKey }
    public var geohash6: String { sighting.geohash6 }
    public var capturedAt: Date { sighting.capturedAt }

    public init(sighting: UnitSighting, person: OfficialProfile, link: PersonLink?, join: Join = .unitLink) {
        self.sighting = sighting; self.person = person; self.link = link; self.join = join
    }
}
