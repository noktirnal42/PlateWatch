import CloudKit
import CryptoKit
import Foundation
import PlateKit

/// The default backend: CloudKit **public database**, free tier.
///
/// The public database has only the default zone, and anything readable is
/// readable by everyone — so moderation state cannot live "next to" public
/// data. Two record families, separated by security role (see
/// `cloudkit/schema.ckdb`):
///   - `SightingSubmission`: what devices upload. Creator-only read; the world
///     cannot see it. A moderator (dashboard or server-to-server key) reviews
///     these and publishes accepted ones as…
///   - `Sighting` / `Vehicle` / `Agency`: world-readable, written only by the
///     moderator tooling, never by an app client.
/// Requires the CloudKit capability + container.
public struct CloudKitBackend: SyncBackend {

    /// A creator-owned submission reconstructed for an explicit operator
    /// handoff to the reference moderation queue. This type is intentionally
    /// not exposed through the normal sync protocol.
    public struct OwnedSubmission: Sendable {
        public let dto: SightingSubmissionDTO
        public let idempotencyKey: String
        public let receivedAt: Date

        public init(dto: SightingSubmissionDTO, idempotencyKey: String, receivedAt: Date) {
            self.dto = dto
            self.idempotencyKey = idempotencyKey
            self.receivedAt = receivedAt
        }
    }

    public let container: CKContainer

    public init(containerIdentifier: String = "iCloud.org.platewatch.platewatch") {
        self.container = CKContainer(identifier: containerIdentifier)
    }

    private var publicDB: CKDatabase { container.publicCloudDatabase }

    /// Record names embed the canonical sighting/vehicle UUID where possible;
    /// otherwise we derive a *stable* UUID from the name so deltas are
    /// meaningful across pulls.
    static func uuid(fromRecordName name: String) -> UUID {
        if let direct = UUID(uuidString: name) { return direct }
        // Swift's Hasher is deliberately re-seeded for every process. Using
        // it here made a CloudKit record appear as a different sighting after
        // every relaunch, breaking receipt reconciliation and delta identity.
        // SHA-256 gives us a stable, cross-process mapping without exposing
        // the record name as a public identifier.
        let digest = SHA256.hash(data: Data(name.utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50  // version 5-ish marker
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// CloudKit submission records use a stable `sighting-<idempotency key>`
    /// name. Idempotency keys are content-derived and may contain hyphens, so
    /// remove only the known prefix; splitting on every hyphen would silently
    /// change the public ID used to reconcile receipts and deltas.
    static func idempotencyKey(fromRecordName name: String) -> String {
        if name.hasPrefix("submission-") {
            // New creator-owned records are scoped by a one-way device hash so
            // equal content from two accounts cannot collide in the public DB.
            // The content key remains the suffix and therefore stays stable
            // for local retries on the same device.
            let parts = name.split(separator: "-", maxSplits: 2, omittingEmptySubsequences: true)
            if parts.count == 3 { return String(parts[2]) }
        }
        return name.hasPrefix("sighting-") ? String(name.dropFirst("sighting-".count)) : name
    }

    /// Creator-owned CloudKit records need an owner scope even in the public
    /// database. CloudKit creator ACLs control reads, but record IDs are still
    /// global; without this prefix two accounts submitting the same content
    /// hash would race on one record.
    static func submissionRecordName(deviceIDHash: String, idempotencyKey: String) -> String {
        let scope = SHA256.hash(data: Data(deviceIDHash.utf8)).prefix(8)
            .map { String(format: "%02x", $0) }.joined()
        return "submission-\(scope)-\(idempotencyKey)"
    }

    // MARK: - Schema mapping (mirrors docs/DATA-MODEL.md)

    enum RecordType {
        /// Device uploads. Creator-readable only.
        static let submission = "SightingSubmission"
        /// Moderated, world-readable.
        static let sighting = "Sighting"
        static let vehicle = "Vehicle"
        static let agency = "Agency"
    }

    /// Plate text is attached to an upload only when the same rule the REST
    /// server applies would make it public (fleet-confirmed: ≥ 0.8 with
    /// markings). Below that, the plate stays on the device.
    static func mayUploadPlate(_ sighting: SightingSubmissionDTO) -> Bool {
        let hasMarkings = sighting.markings?.agencyText != nil || sighting.markings?.unitNumber != nil
        // New Hub queues explicitly write false until local Review confirms the
        // evidence. Omitted remains compatible with legacy clients.
        let operatorConfirmed = sighting.userConfirmed ?? true
        return operatorConfirmed && sighting.fleetConfidence >= 0.8 && hasMarkings
    }

    /// Builds the moderator-only public record without carrying creator-only
    /// identity or review fields across the publication boundary. The caller
    /// must still save this record with a moderator credential; app clients
    /// never have a CloudKit create grant for `Sighting`.
    public static func publishedRecord(from submission: OwnedSubmission) -> CKRecord? {
        let dto = submission.dto
        guard dto.userConfirmed != false,
              dto.fleetConfidence >= 0.8,
              dto.markings?.agencyText != nil || dto.markings?.unitNumber != nil else { return nil }
        let record = CKRecord(recordType: RecordType.sighting,
                              recordID: CKRecord.ID(recordName: "sighting-\(submission.idempotencyKey)"))
        record["capturedAt"] = dto.capturedAt as NSDate
        record["geohash6"] = dto.geohash6
        record["fleetConfidence"] = dto.fleetConfidence as NSNumber
        record["vehicleClass"] = dto.vehicle.vehicleClass
        record["unitNumber"] = dto.markings?.unitNumber
        record["agencyKey"] = dto.identity?.agency?.agencyKey
        record["agencyName"] = dto.identity?.agency?.name ?? dto.markings?.agencyText
        record["moderationState"] = Sighting.ModerationState.fleetConfirmed.rawValue
        if mayUploadPlate(dto) {
            record["plateText"] = dto.plate?.text
        }
        return record
    }

    /// Publishes one already-reviewed creator submission through the public
    /// CloudKit boundary. This operation is deliberately separate from
    /// `submit`: ordinary clients can create only `SightingSubmission`, while
    /// CloudKit's record ACL must grant `Sighting` writes only to the
    /// moderator account/tool. A caller without that role receives a clear
    /// permission error and the private submission is left untouched.
    @discardableResult
    public func publish(_ submission: OwnedSubmission) async throws -> SubmissionReceipt {
        guard let record = Self.publishedRecord(from: submission) else {
            throw SyncError.serverRejected(reason: "submission is not confirmed fleet evidence")
        }
        do {
            let saved = try await publicDB.save(record)
            return SubmissionReceipt(
                sightingID: Self.uuid(fromRecordName: submission.idempotencyKey),
                moderationState: .fleetConfirmed,
                serverReceivedAt: saved.modificationDate ?? Date(),
                idempotencyKey: submission.idempotencyKey,
                operatorConfirmed: true)
        } catch let error as CKError {
            switch error.code {
            case .permissionFailure, .notAuthenticated:
                throw SyncError.serverRejected(reason: "CloudKit moderator permission is required to publish Sighting records")
            case .quotaExceeded, .requestRateLimited:
                throw SyncError.quotaExceeded
            case .serverRecordChanged:
                // A retry after an accepted write is idempotent by record name.
                return SubmissionReceipt(
                    sightingID: Self.uuid(fromRecordName: submission.idempotencyKey),
                    moderationState: .fleetConfirmed,
                    serverReceivedAt: Date(),
                    idempotencyKey: submission.idempotencyKey,
                    operatorConfirmed: true)
            default:
                throw SyncError.serverRejected(reason: error.localizedDescription)
            }
        }
    }

    // MARK: - SyncBackend

    public func withdrawalHandle(for sighting: SightingSubmissionDTO, idempotencyKey: String) -> String? {
        Self.submissionRecordName(deviceIDHash: sighting.deviceIDHash, idempotencyKey: idempotencyKey)
    }

    /// Deletes the creator-owned `SightingSubmission` (the schema grants the creator WRITE). A published `Sighting` record
    /// is owned by the moderator's account and cannot be removed from here, so the outcome flags that it may remain.
    public func withdraw(handle: String?, sightingID: UUID, moderationState: Sighting.ModerationState) async throws -> WithdrawalOutcome {
        guard let handle, !handle.isEmpty else { throw SyncError.unsupported }
        do {
            _ = try await publicDB.deleteRecord(withID: CKRecord.ID(recordName: handle))
        } catch let error as CKError where error.code == .unknownItem {
            // Already gone: the goal state.
        } catch let error as CKError where error.code == .notAuthenticated {
            throw SyncError.notAuthenticated
        } catch let error as CKError where [.networkUnavailable, .networkFailure].contains(error.code) {
            throw SyncError.offline
        }
        return WithdrawalOutcome(kind: .recordDeleted, publicRecordMayRemain: moderationState == .fleetConfirmed)
    }

    public func submit(_ sighting: SightingSubmissionDTO,
                       idempotencyKey: String) async throws -> SubmissionReceipt {
        // Default zone: the public database supports no custom zones.
        let recordID = CKRecord.ID(recordName: Self.submissionRecordName(
            deviceIDHash: sighting.deviceIDHash, idempotencyKey: idempotencyKey))
        // Same stable derivation pullSightings uses, so the receipt ID
        // matches the record even on idempotent replays.
        let stableID = Self.uuid(fromRecordName: idempotencyKey)
        let record = CKRecord(recordType: RecordType.submission, recordID: recordID)
        record["capturedAt"] = sighting.capturedAt as NSDate
        record["geohash6"] = sighting.geohash6
        record["deviceIDHash"] = sighting.deviceIDHash
        record["fleetConfidence"] = sighting.fleetConfidence
        record["userConfirmed"] = sighting.userConfirmed as NSNumber?
        if Self.mayUploadPlate(sighting) {
            record["plateText"] = sighting.plate?.text
            record["plateRegion"] = sighting.plate?.issuingRegion
        }
        record["unitNumber"] = sighting.markings?.unitNumber
        record["vehicleClass"] = sighting.vehicle.vehicleClass
        // Identity metadata describes the organisation and the plate's jurisdiction — never a person.
        // (The registration itself stays governed by `mayUploadPlate` above.)
        record["agencyKey"] = sighting.identity?.agency?.agencyKey
        record["agencyName"] = sighting.identity?.agency?.name
        record["agencyNeedsReview"] = sighting.identity?.agency.map { $0.needsReview ? 1 : 0 } as NSNumber?
        record["plateState"] = sighting.identity?.plate?.state
        record["sourceID"] = sighting.captureSource?.id?.uuidString
        record["sourceName"] = sighting.captureSource?.name
        record["sourceURL"] = sighting.captureSource?.url?.absoluteString
        record["sourceKind"] = sighting.captureSource?.kind
        record["sourceState"] = sighting.captureSource?.state
        record["sourceCitationURL"] = sighting.captureSource?.citation?.url?.absoluteString
        record["moderationState"] = Sighting.ModerationState.pending.rawValue
        // Exact geo is deliberately withheld until fleet-confirmed server-side.

        do {
            let saved = try await publicDB.save(record)
            return SubmissionReceipt(sightingID: stableID,
                                     moderationState: .pending,
                                     serverReceivedAt: saved.modificationDate ?? Date(),
                                     idempotencyKey: idempotencyKey,
                                     operatorConfirmed: sighting.userConfirmed)
        } catch let error as CKError {
            switch error.code {
            case .quotaExceeded, .requestRateLimited: throw SyncError.quotaExceeded
            case .serverRecordChanged, .unknownItem:
                // Retry loop hit an existing idempotent write → treat published.
                return SubmissionReceipt(sightingID: stableID, moderationState: .pending,
                                         serverReceivedAt: Date(), idempotencyKey: idempotencyKey,
                                         operatorConfirmed: sighting.userConfirmed)
            case .notAuthenticated: throw SyncError.notAuthenticated
            default: throw SyncError.serverRejected(reason: error.localizedDescription)
            }
        }
    }

    /// Reconciles creator-readable submissions into a local receipt ledger.
    /// The returned values deliberately contain acknowledgement metadata only;
    /// callers must not persist the queried plate or submission fields.
    public func recoverOwnedSubmissionReceipts() async throws -> [SubmissionReceipt] {
        let query = CKQuery(recordType: RecordType.submission, predicate: NSPredicate(value: true))
        let desiredKeys = ["moderationState", "userConfirmed"]
        var receipts: [SubmissionReceipt] = []
        var page = try await publicDB.records(matching: query, inZoneWith: nil,
                                               desiredKeys: desiredKeys, resultsLimit: 200)
        while true {
            receipts.append(contentsOf: page.0.compactMap { _, result in
                guard case .success(let record) = result else { return nil }
                let key = Self.idempotencyKey(fromRecordName: record.recordID.recordName)
                return SubmissionReceipt(
                    sightingID: Self.uuid(fromRecordName: key),
                    moderationState: Sighting.ModerationState(rawValue: record["moderationState"] as? String ?? "pending") ?? .pending,
                    serverReceivedAt: record.modificationDate ?? record.creationDate ?? Date(),
                    idempotencyKey: key,
                    operatorConfirmed: (record["userConfirmed"] as? NSNumber)?.boolValue)
            })
            guard let cursor = page.1 else { break }
            page = try await publicDB.records(continuingMatchFrom: cursor,
                                              desiredKeys: desiredKeys, resultsLimit: 200)
        }
        return receipts
    }

    /// Reconstructs only the wire fields needed to hand creator-owned rows to
    /// the reference server. No crop or exact location exists in CloudKit.
    /// RESTBackend reapplies its redaction gate before persistence.
    public func recoverOwnedSubmissions() async throws -> [OwnedSubmission] {
        let query = CKQuery(recordType: RecordType.submission, predicate: NSPredicate(value: true))
        let desiredKeys = ["capturedAt", "geohash6", "deviceIDHash", "fleetConfidence",
                           "plateText", "plateRegion", "unitNumber", "vehicleClass",
                           "agencyKey", "agencyName", "agencyNeedsReview", "moderationState", "userConfirmed",
                           "sourceID", "sourceName", "sourceURL", "sourceKind", "sourceState", "sourceCitationURL"]
        var submissions: [OwnedSubmission] = []
        var page = try await publicDB.records(matching: query, inZoneWith: nil,
                                               desiredKeys: desiredKeys, resultsLimit: 200)
        while true {
            submissions.append(contentsOf: page.0.compactMap { _, result in
                guard case .success(let record) = result else { return nil }
                return Self.ownedSubmission(from: record)
            })
            guard let cursor = page.1 else { break }
            page = try await publicDB.records(continuingMatchFrom: cursor,
                                              desiredKeys: desiredKeys, resultsLimit: 200)
        }
        return submissions
    }

    /// Pure record-to-wire conversion kept separate so the privacy boundary is
    /// testable without a live CloudKit account.
    static func ownedSubmission(from record: CKRecord) -> OwnedSubmission? {
        guard let capturedAt = record["capturedAt"] as? Date else { return nil }
        let key = Self.idempotencyKey(fromRecordName: record.recordID.recordName)
        let confidence = (record["fleetConfidence"] as? NSNumber)?.doubleValue ?? 0
        let vehicleClass = record["vehicleClass"] as? String ?? "vehicle"
        let dto = SightingSubmissionDTO(
            capturedAt: capturedAt,
            geohash6: record["geohash6"] as? String ?? "",
            deviceIDHash: record["deviceIDHash"] as? String ?? "cloudkit-owner",
            fleetConfidence: confidence,
            plate: (record["plateText"] as? String).map {
                PlateDTO(text: $0, issuingRegion: record["plateRegion"] as? String,
                         confidence: confidence)
            },
            vehicle: VehicleObservationDTO(vehicleClass: vehicleClass,
                                           classConfidence: confidence),
            markings: ((record["agencyName"] as? String) != nil || (record["unitNumber"] as? String) != nil)
                ? FleetMarkingsDTO(agencyText: record["agencyName"] as? String,
                                   unitNumber: record["unitNumber"] as? String)
                : nil,
            userConfirmed: (record["userConfirmed"] as? NSNumber)?.boolValue,
            identity: ownedIdentity(from: record),
            captureSource: captureSource(from: record))
        return OwnedSubmission(dto: dto, idempotencyKey: key,
                               receivedAt: record.modificationDate ?? record.creationDate ?? Date())
    }

    /// The organisation identity the device uploaded (agency key/name and whether it needed review), so moderators see
    /// the agency. Carries no plate and no person. A record without a review flag is treated as needing review.
    static func ownedIdentity(from record: CKRecord) -> VehicleIdentity? {
        guard let key = record["agencyKey"] as? String, !key.isEmpty else { return nil }
        let needsReview = (record["agencyNeedsReview"] as? NSNumber)?.boolValue ?? true
        let agency = AgencyIdentity(name: record["agencyName"] as? String ?? key, service: nil, vehicleClass: .unknown,
                                    agencyKey: key, confidence: 0, isInferred: false, needsReview: needsReview)
        return VehicleIdentity(agency: agency)
    }

    private static func captureSource(from record: CKRecord) -> CaptureSourceDTO? {
        guard let name = record["sourceName"] as? String, !name.isEmpty else { return nil }
        let id = (record["sourceID"] as? String).flatMap(UUID.init(uuidString:))
        let url = (record["sourceURL"] as? String).flatMap(URL.init(string:))
        let citationURL = (record["sourceCitationURL"] as? String).flatMap(URL.init(string:))
        let citation = citationURL.map { SourceCitation(sourceType: .openDataPortal, url: $0) }
        return CaptureSourceDTO(id: id, name: name, url: url,
                                kind: record["sourceKind"] as? String ?? "snapshotJPEG",
                                state: record["sourceState"] as? String,
                                citation: citation)
    }

    /// CKQueryOperation.Cursor only round-trips through keyed archiving;
    /// a `String(describing:)` token cannot be unarchived and would force
    /// every pull back to page one.
    static func encodeCursor(_ cursor: CKQueryOperation.Cursor) -> String {
        let data = (try? NSKeyedArchiver.archivedData(withRootObject: cursor,
                                                      requiringSecureCoding: true)) ?? Data()
        return data.base64EncodedString()
    }

    static func decodeCursor(_ token: String) -> CKQueryOperation.Cursor? {
        guard let data = Data(base64Encoded: token) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKQueryOperation.Cursor.self,
                                                       from: data)
    }

    public func pullSightings(since cursor: SyncCursor?) async throws -> SightingDelta {
        let desiredKeys = ["capturedAt", "geohash6", "plateText", "unitNumber", "fleetConfidence",
                           "agencyKey", "agencyName"]
        let resultsLimit = 200
        let results: [(CKRecord.ID, Result<CKRecord, Error>)]
        let nextCursor: CKQueryOperation.Cursor?
        if let cursorObj = cursor.flatMap({ Self.decodeCursor($0.token) }) {
            (results, nextCursor) = try await publicDB.records(
                continuingMatchFrom: cursorObj,
                desiredKeys: desiredKeys,
                resultsLimit: resultsLimit)
        } else {
            // Fresh pull: newest first, so deltas read as "newest since the
            // last page" and the nightly export does the heavy lifting.
            // Only moderated records are ever read back — defence in depth on
            // top of the schema (clients cannot read SightingSubmission anyway).
            let query = CKQuery(recordType: RecordType.sighting,
                                predicate: NSPredicate(format: "moderationState == %@", "fleetConfirmed"))
            query.sortDescriptors = [NSSortDescriptor(key: "capturedAt", ascending: false)]
            (results, nextCursor) = try await publicDB.records(
                matching: query, inZoneWith: nil,
                desiredKeys: desiredKeys,
                resultsLimit: resultsLimit)
        }

        var items: [PublicSightingDTO] = []
        for (_, result) in results {
            guard case .success(let record) = result,
                  let capturedAt = record["capturedAt"] as? Date else { continue }
            let key = Self.idempotencyKey(fromRecordName: record.recordID.recordName)
            let stableID = Self.uuid(fromRecordName: key)
            items.append(PublicSightingDTO(
                id: stableID,
                capturedAt: capturedAt,
                geohash6: record["geohash6"] as? String ?? "",
                plateText: record["plateText"] as? String,
                unitNumber: record["unitNumber"] as? String,
                fleetConfidence: (record["fleetConfidence"] as? Double) ?? 0,
                agencyKey: record["agencyKey"] as? String,
                agencyName: record["agencyName"] as? String))
        }
        return SightingDelta(sightings: items,
                             newCursor: nextCursor.map { SyncCursor(token: Self.encodeCursor($0)) })
    }

    public func vehicles(matchingPlate plateText: String) async throws -> [PublicVehicleDTO] {
        let normalized = Plate.normalize(plateText)
        let predicate = NSPredicate(format: "plateText == %@", normalized)
        let query = CKQuery(recordType: RecordType.vehicle, predicate: predicate)
        let (results, _) = try await publicDB.records(
            matching: query, inZoneWith: nil,
            desiredKeys: ["plateText", "unitNumber", "agencyName", "vehicleClass",
                          "make", "model", "status", "sightingsCount"],
            resultsLimit: 50)
        return results.compactMap { _, result -> PublicVehicleDTO? in
            guard case .success(let r) = result else { return nil }
            return PublicVehicleDTO(
                id: Self.uuid(fromRecordName: r.recordID.recordName),
                plateText: r["plateText"] as? String,
                unitNumber: r["unitNumber"] as? String,
                agencyName: r["agencyName"] as? String,
                kind: r["vehicleClass"] as? String ?? "unknown",
                make: r["make"] as? String,
                model: r["model"] as? String,
                status: r["status"] as? String ?? "unknown",
                sightingsCount: (r["sightingsCount"] as? Int) ?? 0)
        }
    }

    public func agencies() async throws -> [PublicAgencyDTO] {
        let query = CKQuery(recordType: RecordType.agency, predicate: NSPredicate(value: true))
        let (results, _) = try await publicDB.records(matching: query, inZoneWith: nil,
                                                      desiredKeys: ["agencyKey", "name", "shortName", "level", "parentAgencyID", "publicContactURL", "budgetURL"],
                                                      resultsLimit: 200)
        return results.compactMap { _, result in
            guard case .success(let record) = result else { return nil }
            return PublicAgencyDTO(id: Self.uuid(fromRecordName: record.recordID.recordName),
                                   name: record["name"] as? String ?? "Unknown agency",
                                   shortName: record["shortName"] as? String,
                                   level: record["level"] as? String ?? "unknown",
                                   parentAgencyID: (record["parentAgencyID"] as? String).flatMap(UUID.init),
                                   publicContactURL: record["publicContactURL"] as? String,
                                   budgetURL: record["budgetURL"] as? String)
        }
    }

    public func agencyReport(id: UUID) async throws -> AgencyReportDTO {
        let agencyQuery = CKQuery(recordType: RecordType.agency,
                                  predicate: NSPredicate(format: "agencyKey == %@", id.uuidString))
        let (agencyRows, _) = try await publicDB.records(
            matching: agencyQuery, inZoneWith: nil,
            desiredKeys: ["agencyKey", "name", "shortName", "level", "parentAgencyID", "publicContactURL", "budgetURL"],
            resultsLimit: 1)
        guard let agencyRecord = agencyRows.compactMap({ result -> CKRecord? in
            guard case .success(let record) = result.1 else { return nil }
            return record
        }).first else { throw SyncError.unsupported }

        let agencyKey = (agencyRecord["agencyKey"] as? String) ?? id.uuidString
        let vehicleQuery = CKQuery(recordType: RecordType.vehicle,
                                   predicate: NSPredicate(format: "agencyKey == %@", agencyKey))
        let vehicleRecords = try await allRecords(matching: vehicleQuery, desiredKeys: ["unitNumber"])
        let unitNumbers: Set<String> = Set(vehicleRecords.compactMap { $0["unitNumber"] as? String })

        let since = Date().addingTimeInterval(-30 * 86_400)
        let sightingQuery = CKQuery(recordType: RecordType.sighting,
            predicate: NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "agencyKey == %@", agencyKey),
                NSPredicate(format: "capturedAt >= %@", since as NSDate),
                NSPredicate(format: "moderationState == %@", Sighting.ModerationState.fleetConfirmed.rawValue)
            ]))
        let sightingRecords = try await allRecords(matching: sightingQuery, desiredKeys: [])
        let agency = PublicAgencyDTO(
            id: id,
            name: agencyRecord["name"] as? String ?? "Unknown agency",
            shortName: agencyRecord["shortName"] as? String,
            level: agencyRecord["level"] as? String ?? "unknown",
            parentAgencyID: (agencyRecord["parentAgencyID"] as? String).flatMap(UUID.init),
            publicContactURL: agencyRecord["publicContactURL"] as? String,
            budgetURL: agencyRecord["budgetURL"] as? String)
        return AgencyReportDTO(agency: agency, fleetSize: vehicleRecords.count,
                               sightings30d: sightingRecords.count, activeUnits: unitNumbers.count,
                               publicContactURL: agency.publicContactURL,
                               budgetURL: agency.budgetURL, generatedAt: Date())
    }

    /// CloudKit caps each query page. Report cards must count the complete
    /// public set, so follow cursors instead of silently undercounting at 200.
    private func allRecords(matching query: CKQuery, desiredKeys: [CKRecord.FieldKey]) async throws -> [CKRecord] {
        var records: [CKRecord] = []
        var cursor: CKQueryOperation.Cursor?
        repeat {
            let page: ([(CKRecord.ID, Result<CKRecord, Error>)], CKQueryOperation.Cursor?)
            if let cursor {
                page = try await publicDB.records(continuingMatchFrom: cursor,
                                                  desiredKeys: desiredKeys, resultsLimit: 200)
            } else {
                page = try await publicDB.records(matching: query, inZoneWith: nil,
                                                  desiredKeys: desiredKeys, resultsLimit: 200)
            }
            records.append(contentsOf: page.0.compactMap { result in
                guard case .success(let record) = result.1 else { return nil }
                return record
            })
            cursor = page.1
        } while cursor != nil
        return records
    }

    public func ensureWatchlistSubscription() async throws {
        let subscriptionID = "watchlist-fleet-hits"
        // Idempotent: existing subscription with our token is fine.
        let predicate = NSPredicate(format: "moderationState == %@", "fleetConfirmed")
        let sub = CKQuerySubscription(recordType: RecordType.sighting,
                                      predicate: predicate,
                                      subscriptionID: subscriptionID,
                                      options: [.firesOnRecordCreation])
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true  // silent — app/watch wake
        info.alertBody = nil
        sub.notificationInfo = info
        _ = try await publicDB.save(sub)
    }
}
