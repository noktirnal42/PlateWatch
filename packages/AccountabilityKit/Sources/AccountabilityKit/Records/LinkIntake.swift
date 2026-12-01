import Foundation
import PlateKit

/// A unit↔official claim found by research or automation (an agent, an importer), **before** anyone has reviewed it.
/// It can only ever become a *pending* `PersonLink`: intake never confirms, never publishes, and never raises a claim
/// above `confidenceCeiling`. Every proposal carries the citation it was found in.
public struct ResearchLinkProposal: Sendable, Hashable {
    /// Automation cannot claim more than this; confidence above it needs a person and an external citation.
    public static let confidenceCeiling = 0.6
    /// Without a quoted excerpt that can be checked, a proposal is only a lead.
    public static let unverifiedCeiling = 0.3

    public var profileID: OfficialProfile.ID
    public var unitNumber: String
    public var agencyKey: String
    public var citation: SourceCitation
    public var confidence: Double
    /// Text quoted from the cited page. When present it is checked against the claim (`AttributionCheck`).
    public var excerpt: String?

    public static let maxExcerpt = 600

    public init(profileID: OfficialProfile.ID, unitNumber: String, agencyKey: String,
                citation: SourceCitation, confidence: Double = 0.4, excerpt: String? = nil) {
        self.profileID = profileID; self.unitNumber = unitNumber; self.agencyKey = agencyKey
        self.citation = citation; self.confidence = confidence
        self.excerpt = excerpt.map { String($0.prefix(Self.maxExcerpt)) }
    }
}

public extension ResearchLinkProposal {
    enum MakeError: Error, Equatable { case badProfileID, badSourceURL, badSourceType, missingUnitOrAgency }

    /// Source types an automated finding may cite. `communityVerified` is excluded: "someone said so" is not a source.
    static let allowedSourceTypes: Set<SourceCitation.SourceType> =
        [.agencyRoster, .openDataPortal, .foiaRelease, .officialPost, .courtDocket, .newsReport, .bradyList, .decertificationRegister]

    /// Builds a proposal from untrusted strings (an agent or tool call). The source must be an https URL and a permitted
    /// type, and confidence is clamped to `confidenceCeiling`.
    static func make(profileID: String, unit: String, agencyKey: String, sourceURL: String, sourceType: String,
                     confidence: Double = 0.4, excerpt: String? = nil, retrievedAt: Date = Date()) throws -> ResearchLinkProposal {
        guard let id = UUID(uuidString: profileID) else { throw MakeError.badProfileID }
        guard let url = URL(string: sourceURL), url.scheme == "https", url.host?.isEmpty == false else { throw MakeError.badSourceURL }
        guard let type = SourceCitation.SourceType(rawValue: sourceType), allowedSourceTypes.contains(type) else { throw MakeError.badSourceType }
        guard !UnitRecordsIndex.normalise(unit).isEmpty, !UnitRecordsIndex.normalise(agencyKey).isEmpty else { throw MakeError.missingUnitOrAgency }
        return ResearchLinkProposal(profileID: id, unitNumber: unit, agencyKey: agencyKey,
                                    citation: SourceCitation(sourceType: type, url: url, retrievedAt: retrievedAt),
                                    confidence: min(max(confidence, 0), confidenceCeiling), excerpt: excerpt)
    }
}

/// Does the quoted text actually support "this official is assigned to this unit"? Deterministic and conservative: the unit
/// must appear as a whole token and the official's surname must appear. It cannot prove the page says it, only catch a
/// quote that does not even mention them.
public enum AttributionCheck {
    public enum Reason: Sendable, Equatable { case unitMissing, nameMissing }
    public enum Verdict: Sendable, Equatable { case supported, unsupported(Reason), noExcerpt }

    public static func evaluate(excerpt: String?, unit: String, official: OfficialProfile) -> Verdict {
        guard let excerpt, !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .noExcerpt }
        let wantedUnit = UnitRecordsIndex.normalise(unit)
        let tokens = excerpt.uppercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "/" })
        // Compare normalised tokens, and also adjacent pairs ("D 756" ⇒ D756), so formatting does not hide a real match.
        var candidates = tokens.map { UnitRecordsIndex.normalise(String($0)) }
        for (a, b) in zip(tokens, tokens.dropFirst()) { candidates.append(UnitRecordsIndex.normalise(String(a) + String(b))) }
        guard !wantedUnit.isEmpty, candidates.contains(wantedUnit) else { return .unsupported(.unitMissing) }
        let surname = PersonMatcher.normalise(official.name).split(separator: " ").last.map(String.init) ?? ""
        let words = Set(PersonMatcher.normalise(excerpt).split(separator: " ").map(String.init))
        guard !surname.isEmpty, words.contains(surname) else { return .unsupported(.nameMissing) }
        return .supported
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
        ingest(proposals, official: { [profiles] id in profiles.first { $0.id == id } })
    }

    /// As `ingest`, checking each quoted excerpt against the official it names. A quote that does not support the claim makes the
    /// proposal invalid; a missing quote caps confidence at `unverifiedCeiling`; a supporting quote is bound to the citation by hash
    /// and kept on the audit entry.
    @discardableResult
    mutating func ingest(_ proposals: [ResearchLinkProposal], official: (OfficialProfile.ID) -> OfficialProfile?) -> LinkIntakeReport {
        var report = LinkIntakeReport()
        for p in proposals {
            guard p.citation.sourceType != .communityVerified, let profile = official(p.profileID) else { report.invalid += 1; continue }
            var confidence = min(p.confidence, ResearchLinkProposal.confidenceCeiling)
            var citation = p.citation
            var evidence: String?
            switch AttributionCheck.evaluate(excerpt: p.excerpt, unit: p.unitNumber, official: profile) {
            case .unsupported: report.invalid += 1; continue
            case .noExcerpt: confidence = min(confidence, ResearchLinkProposal.unverifiedCeiling)
            case .supported:
                evidence = p.excerpt.map { String($0.prefix(300)) }
                citation.excerptHashSHA256 = Hashing.sha256Hex(p.excerpt ?? "")
            }
            let before = links.count, auditBefore = audit.count
            do {
                try proposeLink(profileID: p.profileID, unitNumber: p.unitNumber, agencyKey: p.agencyKey, confidence: confidence, citation: citation)
                if let evidence, audit.count > auditBefore, let i = audit.indices.last { audit[i].evidence = evidence }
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
