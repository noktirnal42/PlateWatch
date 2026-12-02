import AccountabilityKit
import Foundation
import Observation
import PlateKit

/// Local unit watching (item 4, 2026-12-01): watches on fleet units, vehicle/agency/person-level histories, and an
/// optional local alert. On-device only — nothing syncs or publishes; sightings remain fleet-only.
@MainActor @Observable
final class UnitWatchStore {
    private(set) var watches: [UnitWatch] = []
    /// Local alerts produced this session, newest first. Not published anywhere.
    private(set) var recentAlerts: [UnitWatchAlert] = []
    var lastError = ""

    /// Send a macOS local notification for new alerts. Off unless a watch enables `notifyOnMatch`.
    var postSystemNotifications = true

    private let storeURL: URL
    private var alertedSightingIDs: Set<UUID> = []
    /// Local notification posting, injectable for tests. No telemetry; nothing leaves the Mac.
    var notificationSink: @MainActor (UnitWatchAlert) async -> Void = { _ in }

    /// Moderator-owned do-no-harm exclusions (LEGAL-ETHICS Rule 4), persisted separately; held units never show, join or alert.
    private(set) var safetyHolds: [UnitSafetyHold] = []
    private let holdsURL: URL

    static let capacity = 100

    init(directory: URL, fileName: String = "unit-watches.json", holdsFileName: String = "unit-safety-holds.json") {
        self.storeURL = directory.appendingPathComponent(fileName)
        self.holdsURL = directory.appendingPathComponent(holdsFileName)
        if let data = try? Data(contentsOf: storeURL),
           let saved = try? JSONDecoder().decode([UnitWatch].self, from: data) { watches = saved }
        if let data = try? Data(contentsOf: holdsURL),
           let saved = try? JSONDecoder().decode([UnitSafetyHold].self, from: data) { safetyHolds = saved }
    }

    @discardableResult
    func addSafetyHold(unitNumber: String, agencyKey: String, reason: String) -> UnitSafetyHold {
        let h = UnitSafetyHold(unitNumber: unitNumber, agencyKey: agencyKey, reason: reason)
        safetyHolds.append(h); persistHolds(); return h
    }
    func removeSafetyHold(id: UUID) { safetyHolds.removeAll { $0.id == id }; persistHolds() }

    private func persistHolds() {
        do {
            try FileManager.default.createDirectory(at: holdsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(safetyHolds).write(to: holdsURL, options: .atomic)
        } catch { lastError = "Could not save safety holds: \(error.localizedDescription)" }
    }

    // MARK: Watches

    @discardableResult
    func addWatch(unitNumber: String, agencyKey: String, notifyOnMatch: Bool = false, personID: OfficialProfile.ID? = nil) -> UnitWatch? {
        let unit = unitNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let agency = agencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !unit.isEmpty, !agency.isEmpty else { lastError = "A watch needs a unit number and an agency key."; return nil }
        if safetyHolds.contains(where: { $0.blocks(watch: unit, agencyKey: agency) }) { lastError = "That unit is on the do-no-harm hold list."; return nil }
        // Never watch the same unit+agency twice.
        if watches.contains(where: { UnitRecordsIndex.normalise($0.unitNumber) == UnitRecordsIndex.normalise(unit)
                                     && UnitRecordsIndex.normalise($0.agencyKey) == UnitRecordsIndex.normalise(agency)
                                     && $0.personID == personID }) { lastError = "That unit is already watched."; return nil }
        let w = UnitWatch(unitNumber: unit, agencyKey: agency, notifyOnMatch: notifyOnMatch, personID: personID)
        watches.append(w); persist(); lastError = ""; return w
    }

    func removeWatch(id: UUID) { watches.removeAll { $0.id == id }; persist() }

    func setNotifyOnMatch(_ on: Bool, id: UUID) {
        guard let i = watches.firstIndex(where: { $0.id == id }) else { return }
        watches[i].notifyOnMatch = on; persist()
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(watches)
            try data.write(to: storeURL, options: .atomic)
        } catch { lastError = "Could not save watches: \(error.localizedDescription)" }
    }

    // MARK: Data shown in the UI

    func index(sightings: [UnitSighting], ledger: RecordsLedger) -> UnitRecordsIndex {
        UnitRecordsIndex(ledger: ledger, sightings: sightings, safetyHolds: safetyHolds)
    }

    /// Vehicle-level history for one watch, newest first.
    func vehicleHistory(for watch: UnitWatch, sightings: [UnitSighting]) -> [UnitSighting] {
        index(sightings: sightings, ledger: RecordsLedger()).sightings(forUnit: watch.unitNumber, agencyKey: watch.agencyKey)
    }

    /// Agency-level history for one watch, newest first.
    func agencyHistory(for watch: UnitWatch, sightings: [UnitSighting]) -> [UnitSighting] {
        index(sightings: sightings, ledger: RecordsLedger()).sightings(forAgencyKey: watch.agencyKey)
    }

    /// Per-person history across all sightings, newest first. Person rows carry sighting location.
    func personHistory(sightings: [UnitSighting], ledger: RecordsLedger) -> [PersonSighting] {
        index(sightings: sightings, ledger: ledger).personSightings()
    }

    /// Per-person history for one person, newest first.
    func personHistory(forPerson personID: OfficialProfile.ID, sightings: [UnitSighting], ledger: RecordsLedger) -> [PersonSighting] {
        index(sightings: sightings, ledger: ledger).personSightings(forPerson: personID)
    }

    // MARK: Local alerts

    /// Evaluate newly arrived sightings against watches; append local alerts and post local notifications.
    /// A sighting already alerted on is not re-alerted.
    func process(sightings: [UnitSighting], ledger: RecordsLedger) async {
        let index = index(sightings: sightings, ledger: ledger)
        for sighting in sightings where !alertedSightingIDs.contains(sighting.id) {
            let personIDs = index.personIDs(forSighting: sighting)
            let alerts = UnitWatchEvaluator.alerts(for: sighting, watches: watches, personIDs: personIDs, safetyHolds: safetyHolds)
            for alert in alerts {
                alertedSightingIDs.insert(sighting.id)
                recentAlerts.insert(alert, at: 0)
                if recentAlerts.count > Self.capacity { recentAlerts.removeLast(recentAlerts.count - Self.capacity) }
                if postSystemNotifications { await notificationSink(alert) }
            }
        }
    }
}
