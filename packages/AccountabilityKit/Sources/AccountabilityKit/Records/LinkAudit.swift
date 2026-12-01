import Foundation
import PlateKit

/// One decision on a unit↔official link. It records *what happened, why and on what source* — never a name, location,
/// time of sighting or any image — so it can sit beside the ledger without widening what the ledger knows.
public struct LinkAuditEntry: Sendable, Identifiable, Hashable, Codable {
    public enum Action: String, Sendable, Codable {
        case proposed, sourceAdded, confirmed, rejected, reopened, revoked, removed
    }
    public let id: UUID
    public var at: Date
    public var action: Action
    public var linkID: PersonLink.ID
    public var officialID: OfficialProfile.ID
    public var unit: String
    public var agencyKey: String?
    public var reason: String?
    /// The cited URL (or the source type when the citation has no URL) that the decision rests on.
    public var source: String?
    /// For machine-proposed links: the text quoted from the source that supported the claim (≤300 characters).
    public var evidence: String?

    public init(id: UUID = UUID(), at: Date = Date(), action: Action, link: PersonLink, reason: String? = nil, source: SourceCitation? = nil) {
        self.id = id; self.at = at; self.action = action; self.linkID = link.id; self.officialID = link.officialID
        self.unit = link.unitNumber; self.agencyKey = link.agencyKey; self.reason = reason
        self.source = source.map { $0.url?.absoluteString ?? $0.sourceType.rawValue }
    }
}
