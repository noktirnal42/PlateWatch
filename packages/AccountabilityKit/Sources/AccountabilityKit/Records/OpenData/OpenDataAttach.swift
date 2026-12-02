import Foundation
import PlateKit

/// A pending open-data record attachment awaiting human review in the Inbox.
/// Created by `attachOpenDataRow` / `attachOpenDataQuery`; acceptance is a person's decision.
public struct AttachedOpenDataRecord: Sendable, Identifiable, Hashable, Codable {
    public let id: UUID
    public let kind: AttachmentKind
    public let row: OpenDataRow?           // single row attachment
    public let query: SavedOpenDataQuery?  // saved-query attachment (re-run produces pending items)
    public let target: AttachmentTarget
    public let citation: SourceCitation
    public let createdAt: Date
    public let note: String?               // operator's note why this is relevant

    public enum AttachmentKind: String, Sendable, Codable { case row, savedQuery }

    public enum AttachmentTarget: Sendable, Hashable, Codable {
        case agency(UUID)              // PlateKit Agency.id
        case official(OfficialProfile.ID)
        case unit(UnitRef)
        case caseRecord(IncidentRecord.ID)

        public struct UnitRef: Sendable, Hashable, Codable {
            public let unitNumber: String
            public let agencyKey: String   // VehicleIdentity.agencyKey format
            public init(unitNumber: String, agencyKey: String) { self.unitNumber = unitNumber; self.agencyKey = agencyKey }
        }
    }

    /// The Inbox item kind for open-data attachments.
    public static let inboxKind = ReviewInbox.Kind.record

    /// Creates an Inbox item from this attachment.
    public func inboxItem() -> ReviewInbox.Item {
        let targetDesc: String
        switch target {
        case .agency(let id): targetDesc = "agency \(id.uuidString.prefix(8))"
        case .official(let id): targetDesc = "official \(id.uuidString.prefix(8))"
        case .unit(let u): targetDesc = "unit \(u.unitNumber) (\(u.agencyKey))"
        case .caseRecord(let id): targetDesc = "case \(id.uuidString.prefix(8))"
        }
        let title = row.map { "Open-data row \($0.id) from \($0.datasetRef.domain)/\($0.datasetRef.datasetID)" }
            ?? query.map { "Saved query “\($0.name)” on \($0.datasetRef.domain)/\($0.datasetRef.datasetID)" }
            ?? "Open-data attachment"
        let detail = "Attach to \(targetDesc) · \(row?.datasetRef.domain ?? query?.datasetRef.domain ?? "") · \(citation.sourceType.rawValue)"
        return ReviewInbox.Item(
            id: "opendata:\(id.uuidString)",
            kind: Self.inboxKind,
            title: title,
            detail: detail,
            sourceHost: row?.datasetRef.domain ?? query?.datasetRef.domain,
            flagged: false,
            url: row?.citation.url ?? query?.citation.url,
            officialID: nil,
            lines: [note].compactMap { $0 }
        )
    }
}

/// A saved open-data query that can be re-run on a schedule.
public struct SavedOpenDataQuery: Sendable, Identifiable, Hashable, Codable {
    public let id: UUID
    public let name: String
    public let query: SoQLQuery
    public let datasetRef: OpenDataRow.DatasetRef
    public let recordType: RecordType
    public let createdAt: Date
    public let schedule: Schedule?
    public let lastRunAt: Date?
    public let lastRowCount: Int?
    public let citation: SourceCitation

    public enum Schedule: String, Sendable, Codable, CaseIterable {
        case daily = "daily"
        case weekly = "weekly"
        case monthly = "monthly"
    }

    /// The Inbox item kind for saved-query attachments.
    public static let inboxKind = ReviewInbox.Kind.record
}

/// Result of attaching an open-data row or query.
public struct OpenDataAttachResult: Sendable, Hashable {
    public let attached: AttachedOpenDataRecord
    public let inboxItem: ReviewInbox.Item
}

/// Errors from attaching open-data records.
public enum OpenDataAttachError: Error, Equatable, CustomStringConvertible {
    case missingCitation
    case invalidTarget
    case alreadyAttached
    case ledgerError(String)

    public var description: String {
        switch self {
        case .missingCitation: return "Attachment requires a SourceCitation"
        case .invalidTarget: return "Invalid attachment target"
        case .alreadyAttached: return "This row/query is already attached to this target"
        case .ledgerError(let msg): return "Ledger error: \(msg)"
        }
    }
}

public extension RecordsLedger {
    /// Attaches a single open-data row to a target (agency, official, unit, or case).
    /// Creates a pending Inbox item; the attachment is not visible on the target until accepted.
    mutating func attachOpenDataRow(
        _ row: OpenDataRow,
        to target: AttachedOpenDataRecord.AttachmentTarget,
        note: String? = nil
    ) throws -> OpenDataAttachResult {
        guard !row.citation.sourceType.rawValue.isEmpty else { throw OpenDataAttachError.missingCitation }

        // Validate target exists
        switch target {
        case .agency(let id):
            // Agency validation would check PlateKit Agency store; for now accept any UUID
            break
        case .official(let id):
            guard profiles.contains(where: { $0.id == id }) else { throw OpenDataAttachError.invalidTarget }
        case .unit(let u):
            guard !u.unitNumber.isEmpty, !u.agencyKey.isEmpty else { throw OpenDataAttachError.invalidTarget }
        case .caseRecord(let id):
            guard incidents.contains(where: { $0.id == id }) else { throw OpenDataAttachError.invalidTarget }
        }

        let attachment = AttachedOpenDataRecord(
            id: UUID(),
            kind: .row,
            row: row,
            query: nil,
            target: target,
            citation: row.citation,
            createdAt: Date(),
            note: note
        )

        // Store as a pending candidate with a special kind
        let candidate = RecordCandidate(
            kind: .openData,
            reference: "opendata:\(row.datasetRef.domain)/\(row.datasetRef.datasetID)/\(row.id)",
            status: "pending attachment",
            subjectName: nil,
            agencyName: nil,
            releasedBy: row.datasetRef.domain,
            filedOn: row.retrievedAt,
            excerpt: row.allowlistedFields.values.joined(separator: "; ").prefix(600).description,
            citation: row.citation
        )

        // Check for duplicate (same kind, reference, citation hash)
        let key = RecordsLedger.key(candidate)
        if candidates.contains(where: { RecordsLedger.key($0) == key }) {
            throw OpenDataAttachError.alreadyAttached
        }

        candidates.append(candidate)
        // Note: the attachment itself is not stored in the ledger yet; it becomes an IncidentRecord
        // only when the Inbox item is accepted. The Inbox derives from pending candidates.

        return OpenDataAttachResult(attached: attachment, inboxItem: attachment.inboxItem())
    }

    /// Attaches a saved open-data query to a target. Re-running the query on its schedule
    /// produces new pending Inbox items for new rows.
    mutating func attachOpenDataQuery(
        _ query: SavedOpenDataQuery,
        to target: AttachedOpenDataRecord.AttachmentTarget,
        note: String? = nil
    ) throws -> OpenDataAttachResult {
        guard !query.citation.sourceType.rawValue.isEmpty else { throw OpenDataAttachError.missingCitation }

        // Validate target
        switch target {
        case .agency(let id): break
        case .official(let id):
            guard profiles.contains(where: { $0.id == id }) else { throw OpenDataAttachError.invalidTarget }
        case .unit(let u):
            guard !u.unitNumber.isEmpty, !u.agencyKey.isEmpty else { throw OpenDataAttachError.invalidTarget }
        case .caseRecord(let id):
            guard incidents.contains(where: { $0.id == id }) else { throw OpenDataAttachError.invalidTarget }
        }

        let attachment = AttachedOpenDataRecord(
            id: UUID(),
            kind: .savedQuery,
            row: nil,
            query: query,
            target: target,
            citation: query.citation,
            createdAt: Date(),
            note: note
        )

        // Store as a pending candidate
        let candidate = RecordCandidate(
            kind: .openData,
            reference: "opendata:saved:\(query.id.uuidString)",
            status: "pending scheduled attachment",
            subjectName: nil,
            agencyName: nil,
            releasedBy: query.datasetRef.domain,
            filedOn: query.createdAt,
            excerpt: "Saved query “\(query.name)” on \(query.datasetRef.domain)/\(query.datasetRef.datasetID) [\(query.query.recordType?.label ?? "unknown")]",
            citation: query.citation
        )

        let key = RecordsLedger.key(candidate)
        if candidates.contains(where: { RecordsLedger.key($0) == key }) {
            throw OpenDataAttachError.alreadyAttached
        }

        candidates.append(candidate)

        return OpenDataAttachResult(attached: attachment, inboxItem: attachment.inboxItem())
    }
}