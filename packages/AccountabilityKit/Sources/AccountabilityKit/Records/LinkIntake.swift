import Foundation
import PlateKit

/// A unit↔official claim found by research or automation (an agent, an importer), **before** anyone has reviewed it.
/// It can only ever become a *pending* `PersonLink`: intake never confirms, never publishes, and never raises a claim
/// above `confidenceCeiling`. Every proposal carries the citation it was found in.
public struct ResearchLinkProposal: Sendable, Hashable {
    /// Automation cannot claim more than this; confidence above it needs a person and an external citation.
    public static let confidenceCeiling = 0.6

    public var profileID: OfficialProfile.ID
    public var unitNumber: String
    public var agencyKey: String
    public var citation: SourceCitation
    public var confidence: Double

    public init(profileID: OfficialProfile.ID, unitNumber: String, agencyKey: String,
                citation: SourceCitation, confidence: Double = 0.4) {
        self.profileID = profileID; self.unitNumber = unitNumber; self.agencyKey = agencyKey
        self.citation = citation; self.confidence = confidence
    }
}

public struct LinkIntakeReport: Sendable, Equatable {
    /// New pending links created.
    public var proposed = 0
    /// Proposals folded into an existing link as extra corroboration (or already known).
    public var merged = 0
    /// Proposals for a claim a reviewer already rejected; left alone.
    public var skippedRejected = 0
    /// Unknown official, missing unit/agency, or a community-only citation.
    public var invalid = 0
}

public extension RecordsLedger {
    /// Feeds research findings into the review queue. Deduplicates against existing links and within the batch, honours
    /// earlier rejections, and is idempotent. Returns what happened so the caller can show it.
    @discardableResult
    mutating func ingest(_ proposals: [ResearchLinkProposal]) -> LinkIntakeReport {
        var report = LinkIntakeReport()
        for p in proposals {
            guard p.citation.sourceType != .communityVerified else { report.invalid += 1; continue }
            let before = links.count
            do {
                try proposeLink(profileID: p.profileID, unitNumber: p.unitNumber, agencyKey: p.agencyKey,
                                confidence: min(p.confidence, ResearchLinkProposal.confidenceCeiling), citation: p.citation)
                if links.count > before { report.proposed += 1 } else { report.merged += 1 }
            } catch PeopleError.linkRejected {
                report.skippedRejected += 1
            } catch {
                report.invalid += 1
            }
        }
        return report
    }
}
