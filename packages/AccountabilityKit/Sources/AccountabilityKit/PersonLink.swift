import Foundation
import PlateKit

/// Link between a public official and a fleet unit/vehicle. Auto-suggested
/// links are **inference** — labeled, confidence-carrying, and never
/// publishable until a moderator confirms them with their own citation
/// (docs/ACCOUNTABILITY-DATA.md).
public struct PersonLink: Sendable, Identifiable, Hashable, Codable {
    public let id: UUID
    public var officialID: OfficialProfile.ID
    public var unitNumber: String
    /// The agency the unit number belongs to, as `VehicleIdentity.agencyKey` spells it. Unit numbers repeat across
    /// agencies, so a link without a key is never shown against a recognised vehicle.
    public var agencyKey: String?
    public var vehicleID: Vehicle.ID?
    /// 0…1. Inferred links must stay below `1` — only a moderator-confirmed,
    /// cited link may claim 1.
    public var confidence: Double
    public private(set) var isModeratorConfirmed: Bool
    public var citations: [SourceCitation]
    /// Set when a reviewer rejected the link. The link and its citations are kept so the same claim is not proposed
    /// again; a rejected link is never publishable.
    public private(set) var rejection: Rejection?

    public struct Rejection: Sendable, Hashable, Codable {
        public var reason: String
        public var at: Date
        public init(reason: String, at: Date = Date()) { self.reason = reason; self.at = at }
    }

    public enum ValidationError: Error, Equatable {
        case missingCitation
        case confirmedLinkRequiresCitation
        case fullConfidenceRequiresConfirmation
    }

    public init(id: UUID = UUID(),
                officialID: OfficialProfile.ID,
                unitNumber: String,
                agencyKey: String? = nil,
                vehicleID: Vehicle.ID? = nil,
                confidence: Double,
                isModeratorConfirmed: Bool = false,
                citations: [SourceCitation]) throws {
        guard !citations.isEmpty else {
            throw ValidationError.missingCitation
        }
        if isModeratorConfirmed, citations.allSatisfy({ $0.sourceType == .communityVerified }) {
            // A confirmation that only cites "someone said so" is not a
            // confirmation of record — require an external source too.
            throw ValidationError.confirmedLinkRequiresCitation
        }
        // Certainty is earned by confirmation, not asserted by input: a
        // link claiming ≥ 1 without moderator confirmation is rejected
        // outright rather than silently clamped.
        if confidence >= 1, !isModeratorConfirmed {
            throw ValidationError.fullConfidenceRequiresConfirmation
        }
        let clamped = min(max(confidence, 0), 1)
        self.id = id
        self.officialID = officialID
        self.unitNumber = unitNumber
        self.agencyKey = agencyKey
        self.vehicleID = vehicleID
        self.confidence = clamped
        self.isModeratorConfirmed = isModeratorConfirmed
        self.citations = citations
    }

    /// Moderator confirmation, which requires a citation to an external
    /// record (not merely a community claim). The only path to publishable.
    public mutating func moderatorConfirm(additionalCitation citation: SourceCitation) throws {
        guard citation.sourceType != .communityVerified else {
            throw ValidationError.confirmedLinkRequiresCitation
        }
        citations.append(citation)
        isModeratorConfirmed = true
        confidence = max(confidence, 1)
    }

    /// May this link appear in any published surface? Inferred links never
    /// auto-publish, regardless of confidence.
    public var canPublish: Bool { isModeratorConfirmed && rejection == nil }

    /// Awaiting a human decision: neither confirmed nor rejected.
    public var isPending: Bool { !isModeratorConfirmed && rejection == nil }

    /// Rejects the link (also withdrawing any confirmation). The reason is mandatory.
    public mutating func reject(reason: String, at date: Date = Date()) {
        rejection = Rejection(reason: reason, at: date)
        revokeConfirmation()
    }

    /// Puts a rejected link back in review. It stays unconfirmed.
    public mutating func reopen() { rejection = nil }

    /// Withdraws a confirmation (a correction). Citations stay as history; certainty is no longer claimed.
    public mutating func revokeConfirmation() {
        isModeratorConfirmed = false
        if confidence >= 1 { confidence = 0.95 }
    }
}
