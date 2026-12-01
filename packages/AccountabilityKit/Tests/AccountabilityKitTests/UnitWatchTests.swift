import XCTest
import PlateKit
@testable import AccountabilityKit

final class UnitWatchTests: XCTestCase {
    private let roster = SourceCitation(sourceType: .agencyRoster, url: URL(string: "https://pd.example.gov/roster"), retrievedAt: Date(timeIntervalSince1970: 1_700_000_000))

    private func sighting(_ unit: String, agency: String?, bucket: String = "dqcjq", at: TimeInterval = 1_700_000_100,
                          personIDs: [OfficialProfile.ID] = []) -> UnitSighting {
        UnitSighting(unitNumber: unit, agencyKey: agency, geohash6: bucket, capturedAt: Date(timeIntervalSince1970: at), linkedPersonIDs: personIDs)
    }

    // MARK: Types

    func testUnitSightingCodableRoundTripAndNormalisation() throws {
        let s = sighting(" d-756 ", agency: "US-MA/boston/police")
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(UnitSighting.self, from: data)
        XCTAssertEqual(back, s)
        XCTAssertEqual(s.normalisedUnit, "D756")
        XCTAssertEqual(s.normalisedAgency, "USMABOSTONPOLICE")
    }

    func testUnitSightingFromPublicDTO() throws {
        let dto = SightingSubmissionDTO(capturedAt: Date(timeIntervalSince1970: 1_700_000_100), geohash6: "dqcjq", deviceIDHash: "x",
                                        fleetConfidence: 0.9, vehicle: VehicleObservationDTO(vehicleClass: "patrol", classConfidence: 0.9),
                                        markings: FleetMarkingsDTO(agencyText: "Boston PD", unitNumber: "4421"),
                                        identity: VehicleIdentity(agency: AgencyIdentity(name: "Boston Police", service: nil, vehicleClass: .patrol, place: "Boston", agencyKey: "US-MA/boston/police", confidence: 0.9, isInferred: false, needsReview: false), unitNumbers: ["4421"]))
        let s = UnitSighting(dto: dto)
        XCTAssertEqual(s.unitNumber, "4421")
        XCTAssertEqual(s.agencyKey, "US-MA/boston/police")
        XCTAssertEqual(s.geohash6, "dqcjq")
        XCTAssertEqual(s.capturedAt, Date(timeIntervalSince1970: 1_700_000_100))
    }

    /// The person record itself still has no location field; location lives on `PersonSighting`, not on `OfficialProfile`.
    func testPersonRecordHasNoLocationField() throws {
        let officer = try OfficialProfile(name: "Jane Doe", role: "Patrol Officer", citations: [roster])
        let encoded = String(data: try JSONEncoder().encode(officer), encoding: .utf8)!
        for bad in ["geohash", "latitude", "longitude", "geohash6", "capturedAt", "unitNumber"] { XCTAssertFalse(encoded.contains(bad), bad) }
    }

    // MARK: Watch matching + local alerts

    func testUnitPlusAgencyWatchMatchesCaseAndPunctuationInsensitively() {
        let w = UnitWatch(unitNumber: "d-756", agencyKey: "US-MA/Boston/Police", notifyOnMatch: true)
        XCTAssertTrue(w.matches(sighting("D756", agency: "us-ma boston police")))
        XCTAssertFalse(w.matches(sighting("D756", agency: "other-pd")), "same unit number, different agency")
        XCTAssertFalse(w.matches(sighting("D756", agency: nil)), "no recognised agency ⇒ no match (fails closed)")
        XCTAssertFalse(w.matches(sighting("D999", agency: "US-MA/boston/police")))
        XCTAssertFalse(UnitWatch(unitNumber: "", agencyKey: "a", notifyOnMatch: true).matches(sighting("", agency: "a")))
    }

    func testLocalAlertOnlyWhenNotifyOnMatchAndOptionalPersonFilter() throws {
        let officer = try OfficialProfile(name: "Jane Doe", citations: [roster])
        let s = sighting("D756", agency: "example-pd")
        let on = UnitWatch(unitNumber: "D756", agencyKey: "example-pd", notifyOnMatch: true)
        let off = UnitWatch(unitNumber: "D756", agencyKey: "example-pd", notifyOnMatch: false)
        XCTAssertEqual(UnitWatchEvaluator.alerts(for: s, watches: [off]).count, 0, "alert is optional")
        XCTAssertEqual(UnitWatchEvaluator.alerts(for: s, watches: [on]).count, 1)
        let personWatch = UnitWatch(unitNumber: "D756", agencyKey: "example-pd", notifyOnMatch: true, personID: officer.id)
        XCTAssertEqual(UnitWatchEvaluator.alerts(for: s, watches: [personWatch]).count, 0, "person filter without a joined person")
        XCTAssertEqual(UnitWatchEvaluator.alerts(for: s, watches: [personWatch], personIDs: [officer.id]).count, 1)
        let direct = sighting("D756", agency: "example-pd", personIDs: [officer.id])
        XCTAssertEqual(UnitWatchEvaluator.alerts(for: direct, watches: [personWatch]).count, 1, "direct sighting→person join")
    }

    // MARK: Queries

    func testVehicleAndAgencyLevelHistory() {
        let sightings = [
            sighting("D756", agency: "example-pd", bucket: "dqcjq", at: 1_700_000_100),
            sighting("d756", agency: "Example-PD", bucket: "dqcjr", at: 1_700_000_300),
            sighting("D999", agency: "example-pd", bucket: "dqcjs", at: 1_700_000_200),
            sighting("D756", agency: "other-pd", bucket: "dqcjt", at: 1_700_000_400),
            sighting("D756", agency: nil, bucket: "dqcju", at: 1_700_000_500),
        ]
        let index = UnitRecordsIndex(ledger: RecordsLedger(), sightings: sightings)
        let vehicle = index.sightings(forUnit: "d-756", agencyKey: "EXAMPLE-PD")
        XCTAssertEqual(vehicle.map(\.geohash6), ["dqcjr", "dqcjq"], "vehicle-level history, newest first")
        let agency = index.sightings(forAgencyKey: "example-pd")
        XCTAssertEqual(agency.map(\.geohash6), ["dqcjr", "dqcjs", "dqcjq"], "agency-level history across units, newest first")
        XCTAssertTrue(index.sightings(forUnit: "D756", agencyKey: nil).isEmpty, "fails closed without agency")
        XCTAssertTrue(index.sightings(forAgencyKey: nil).isEmpty)
        XCTAssertTrue(index.sightings(forUnit: "D756", agencyKey: "nope").isEmpty)
    }

    // MARK: Person↔location join (the removed location firewall)

    func testPersonToLocationJoinExistsQueries() throws {
        let officer = try OfficialProfile(name: "Jane Doe", role: "Patrol Officer", citations: [roster])
        var link = try PersonLink(officialID: officer.id, unitNumber: "D-756", agencyKey: "example-pd", confidence: 0.6, citations: [roster])
        try link.moderatorConfirm(additionalCitation: SourceCitation(sourceType: .foiaRelease, retrievedAt: Date()))
        let ledger = RecordsLedger(profiles: [officer], links: [link])
        let sightings = [
            sighting("D756", agency: "example-pd", bucket: "dqcjq", at: 1_700_000_100),
            sighting("d756", agency: "Example-PD", bucket: "dqcjr", at: 1_700_000_300),
            sighting("D756", agency: "other-pd", bucket: "dqcjs", at: 1_700_000_400),   // same unit, other agency — not this person
            sighting("D999", agency: "example-pd", bucket: "dqcjt", at: 1_700_000_500), // other unit
        ]
        let index = UnitRecordsIndex(ledger: ledger, sightings: sightings)

        // Query: all sightings joined to any recorded person.
        let all = index.personSightings()
        XCTAssertEqual(all.count, 2, "person↔location join exists")
        XCTAssertEqual(all.first?.person.id, officer.id)
        XCTAssertEqual(all.first?.person.name, "Jane Doe")
        // Person-linked rows carry sighting location: unit, agency, ~1 km bucket, time.
        XCTAssertEqual(all.first?.unitNumber, "d756")
        XCTAssertEqual(all.first?.agencyKey, "Example-PD")
        XCTAssertEqual(all.first?.geohash6, "dqcjr")
        XCTAssertEqual(all.first?.capturedAt, Date(timeIntervalSince1970: 1_700_000_300))
        XCTAssertEqual(all.first?.sighting.geohash6, "dqcjr")
        // The join carries its provenance.
        XCTAssertEqual(all.first?.link?.officialID, officer.id)
        XCTAssertFalse(all.first?.link?.citations.isEmpty ?? true)
        XCTAssertTrue(all.first?.link?.isModeratorConfirmed ?? false)
        XCTAssertEqual(all.first?.join, .unitLink)

        // Query: per-person history.
        let mine = index.personSightings(forPerson: officer.id)
        XCTAssertEqual(mine.count, 2)
        XCTAssertEqual(index.personSightings(forPerson: UUID()).count, 0)

        // Query: per-person history of one unit.
        XCTAssertEqual(index.personSightings(forUnit: "D756", agencyKey: "example-pd").count, 2)
        XCTAssertEqual(index.personSightings(forUnit: "D756", agencyKey: "other-pd").count, 0)

        // Query: person ids for local alert filtering.
        XCTAssertEqual(index.personIDs(forSighting: sightings[0]), [officer.id])
        XCTAssertTrue(index.personIDs(forSighting: sightings[2]).isEmpty)
    }

    func testPersonJoinWorksForAnyRecordedPersonNotOnlyOfficers() throws {
        // A person with no officer role still receives a per-person history.
        let person = try OfficialProfile(name: "Alex Roe", role: "City employee", citations: [roster])
        var link = try PersonLink(officialID: person.id, unitNumber: "D1", agencyKey: "example-pd", confidence: 0.6, citations: [roster])
        try link.moderatorConfirm(additionalCitation: SourceCitation(sourceType: .foiaRelease, retrievedAt: Date()))
        let index = UnitRecordsIndex(ledger: RecordsLedger(profiles: [person], links: [link]),
                                     sightings: [sighting("D1", agency: "example-pd")])
        XCTAssertEqual(index.personSightings(forPerson: person.id).count, 1)
    }

    func testInferredLinksAreLabelledAndRejectedLinksNeverAppear() throws {
        let officer = try OfficialProfile(name: "Jane Doe", citations: [roster])
        let inferred = try PersonLink(officialID: officer.id, unitNumber: "D1", agencyKey: "example-pd", confidence: 0.7, citations: [roster])
        var rejected = try PersonLink(officialID: officer.id, unitNumber: "D2", agencyKey: "example-pd", confidence: 0.7, citations: [roster])
        rejected.reject(reason: "wrong person")
        let s = sighting("D1", agency: "example-pd")
        let s2 = sighting("D2", agency: "example-pd")
        let index = UnitRecordsIndex(ledger: RecordsLedger(profiles: [officer], links: [inferred, rejected]), sightings: [s, s2])
        let rows = index.personSightings()
        XCTAssertEqual(rows.count, 1, "rejected link never appears; inferred labelled")
        XCTAssertEqual(rows.first?.link?.isModeratorConfirmed, false, "inference is labelled, not asserted")
        // …but the cited records view still requires confirmation.
        XCTAssertTrue(index.records(forUnit: "D1", agencyKey: "example-pd").officials.isEmpty, "cited-records view still confirmation-gated")
    }

    func testDirectSightingToPersonJoin() throws {
        let officer = try OfficialProfile(name: "Jane Doe", citations: [roster])
        let s = sighting("D1", agency: "example-pd", personIDs: [officer.id])
        let index = UnitRecordsIndex(ledger: RecordsLedger(profiles: [officer]), sightings: [s])
        let rows = index.personSightings()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.join, .direct)
        XCTAssertNil(rows.first?.link)
        XCTAssertEqual(rows.first?.person.id, officer.id)
        XCTAssertEqual(rows.first?.geohash6, s.geohash6)
    }

    func testDirectJoinIgnoresUnknownPersonIDs() {
        let s = sighting("D1", agency: "example-pd", personIDs: [UUID()])
        let index = UnitRecordsIndex(ledger: RecordsLedger(), sightings: [s])
        XCTAssertTrue(index.personSightings().isEmpty)
    }

    func testPersonJoinFailsClosedWithoutAgencyOrUnit() throws {
        let officer = try OfficialProfile(name: "Jane Doe", citations: [roster])
        var link = try PersonLink(officialID: officer.id, unitNumber: "D1", agencyKey: "example-pd", confidence: 0.6, citations: [roster])
        try link.moderatorConfirm(additionalCitation: SourceCitation(sourceType: .foiaRelease, retrievedAt: Date()))
        let ledger = RecordsLedger(profiles: [officer], links: [link])
        let noAgency = UnitRecordsIndex(ledger: ledger, sightings: [sighting("D1", agency: nil)])
        XCTAssertTrue(noAgency.personSightings().isEmpty, "no recognised agency ⇒ no unit→person join")
        let noUnit = UnitRecordsIndex(ledger: ledger, sightings: [sighting("", agency: "example-pd")])
        XCTAssertTrue(noUnit.personSightings().isEmpty)
    }
}


final class UnitSafetyHoldTests: XCTestCase {
    private let roster = SourceCitation(sourceType: .agencyRoster, retrievedAt: Date(timeIntervalSince1970: 1_700_000_000))

    func testHeldUnitExcludedFromHistoryJoinsAndAlerts() throws {
        let officer = try OfficialProfile(name: "Jane Doe", citations: [roster])
        var link = try PersonLink(officialID: officer.id, unitNumber: "D756", agencyKey: "example-pd", confidence: 0.6, citations: [roster])
        try link.moderatorConfirm(additionalCitation: SourceCitation(sourceType: .foiaRelease, retrievedAt: Date()))
        let s = UnitSighting(unitNumber: "D756", agencyKey: "example-pd", geohash6: "dqcjq", capturedAt: Date())
        let hold = UnitSafetyHold(unitNumber: "d756", agencyKey: "EXAMPLE-PD", reason: "domestic-violence response unit")
        let watch = UnitWatch(unitNumber: "D756", agencyKey: "example-pd", notifyOnMatch: true)
        // Without hold…
        XCTAssertEqual(UnitWatchEvaluator.alerts(for: s, watches: [watch]).count, 1)
        // …with hold: no alert…
        XCTAssertTrue(UnitWatchEvaluator.alerts(for: s, watches: [watch], safetyHolds: [hold]).isEmpty)
        // …and no history or person join.
        let ledger = RecordsLedger(profiles: [officer], links: [link])
        XCTAssertEqual(UnitRecordsIndex(ledger: ledger, sightings: [s]).personSightings().count, 1)
        let held = UnitRecordsIndex(ledger: ledger, sightings: [s], safetyHolds: [hold])
        XCTAssertTrue(held.personSightings().isEmpty, "Rule 4: held units excluded from person joins")
        XCTAssertTrue(held.sightings(forUnit: "D756", agencyKey: "example-pd").isEmpty, "Rule 4: held units excluded from history")
    }
}
