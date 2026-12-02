import AccountabilityKit
import PlateKit
import XCTest

/// UI data for unit watching (item 4, 2026-12-01): the store exposes vehicle-level, agency-level and per-person
/// histories, local alerts, and person↔location joins. On-device only.
@MainActor
final class UnitWatchStoreTests: XCTestCase {
    private let roster = SourceCitation(sourceType: .agencyRoster, url: URL(string: "https://pd.example.gov/roster"), retrievedAt: Date())

    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("unitwatch-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func sighting(_ unit: String, agency: String, bucket: String, at: TimeInterval) -> UnitSighting {
        UnitSighting(unitNumber: unit, agencyKey: agency, geohash6: bucket, capturedAt: Date(timeIntervalSince1970: at))
    }

    func testWatchCRUDAndPersistence() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = UnitWatchStore(directory: dir)
        XCTAssertNil(store.addWatch(unitNumber: " ", agencyKey: "example-pd"), "unit required")
        XCTAssertNil(store.addWatch(unitNumber: "D756", agencyKey: ""), "agency required")
        let w = try XCTUnwrap(store.addWatch(unitNumber: "D756", agencyKey: "example-pd", notifyOnMatch: true))
        XCTAssertEqual(store.watches.count, 1)
        XCTAssertNil(store.addWatch(unitNumber: "d756", agencyKey: "EXAMPLE-PD"), "no duplicate unit+agency watch")
        store.setNotifyOnMatch(false, id: w.id); XCTAssertFalse(store.watches[0].notifyOnMatch)
        // Persisted.
        let reloaded = UnitWatchStore(directory: dir)
        XCTAssertEqual(reloaded.watches.count, 1); XCTAssertEqual(reloaded.watches[0].unitNumber, "D756")
        store.removeWatch(id: w.id); XCTAssertTrue(store.watches.isEmpty)
    }

    func testUIVehicleAgencyAndPersonData() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = UnitWatchStore(directory: dir)
        let w = try XCTUnwrap(store.addWatch(unitNumber: "D756", agencyKey: "example-pd"))
        let officer = try OfficialProfile(name: "Jane Doe", role: "Patrol Officer", citations: [roster])
        var link = try PersonLink(officialID: officer.id, unitNumber: "D756", agencyKey: "example-pd", confidence: 0.6, citations: [roster])
        try link.moderatorConfirm(additionalCitation: SourceCitation(sourceType: .foiaRelease, retrievedAt: Date()))
        let ledger = RecordsLedger(profiles: [officer], links: [link])
        let sightings = [
            sighting("D756", agency: "example-pd", bucket: "dqcjq", at: 100),
            sighting("d756", agency: "Example-PD", bucket: "dqcjr", at: 300),
            sighting("D999", agency: "example-pd", bucket: "dqcjs", at: 200),
            sighting("D756", agency: "other-pd", bucket: "dqcjt", at: 400),
        ]
        // Vehicle-level data.
        let vehicle = store.vehicleHistory(for: w, sightings: sightings)
        XCTAssertEqual(vehicle.map(\.geohash6), ["dqcjr", "dqcjq"])
        // Agency-level data.
        let agency = store.agencyHistory(for: w, sightings: sightings)
        XCTAssertEqual(agency.map(\.geohash6), ["dqcjr", "dqcjs", "dqcjq"])
        // Per-person data (person↔location join in UI data).
        let people = store.personHistory(sightings: sightings, ledger: ledger)
        XCTAssertEqual(people.count, 2, "both D756 sightings at this agency join Jane Doe")
        XCTAssertEqual(people.first?.person.name, "Jane Doe")
        XCTAssertEqual(people.first?.geohash6, "dqcjr")
        XCTAssertEqual(people.first?.unitNumber, "d756")
        XCTAssertEqual(people.first?.agencyKey, "Example-PD")
        XCTAssertEqual(people.first?.capturedAt, Date(timeIntervalSince1970: 300))
        let mine = store.personHistory(forPerson: officer.id, sightings: sightings, ledger: ledger)
        XCTAssertEqual(mine.count, 2)
    }

    func testLocalAlertPostsOncePerSighting() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = UnitWatchStore(directory: dir)
        let w = try XCTUnwrap(store.addWatch(unitNumber: "D756", agencyKey: "example-pd", notifyOnMatch: true))
        _ = w
        var posted: [UnitWatchAlert] = []
        store.notificationSink = { alert in posted.append(alert) }
        let s = sighting("D756", agency: "example-pd", bucket: "dqcjq", at: 100)
        let ledger = RecordsLedger()
        await store.process(sightings: [s], ledger: ledger)
        await store.process(sightings: [s], ledger: ledger)   // same sighting again
        XCTAssertEqual(store.recentAlerts.count, 1, "a sighting already alerted on is not re-alerted")
        XCTAssertEqual(posted.count, 1)
        XCTAssertEqual(store.recentAlerts.first?.sighting.geohash6, "dqcjq")
        // Non-matching sighting: no alert.
        await store.process(sightings: [sighting("D999", agency: "example-pd", bucket: "x", at: 200)], ledger: ledger)
        XCTAssertEqual(store.recentAlerts.count, 1)
    }

    func testLocalAlertsDisabledByDefault() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = UnitWatchStore(directory: dir)
        _ = try XCTUnwrap(store.addWatch(unitNumber: "D756", agencyKey: "example-pd"))  // notifyOnMatch false
        var posted = 0
        store.notificationSink = { _ in posted += 1 }
        await store.process(sightings: [sighting("D756", agency: "example-pd", bucket: "x", at: 1)], ledger: RecordsLedger())
        XCTAssertTrue(store.recentAlerts.isEmpty); XCTAssertEqual(posted, 0)
    }
}
