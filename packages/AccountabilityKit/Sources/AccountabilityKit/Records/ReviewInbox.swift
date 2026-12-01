import Foundation
import PlateKit

/// One place for everything that waits on a human decision in the records workspace: proposed unit links, cited pages that
/// changed or vanished, pending record candidates and pending roster rows. It is a *view* over the ledger and the source
/// watch log — nothing is stored here, so it can never disagree with them.
///
/// Decisions go through the same cited, audited paths as the individual tabs. The inbox deliberately cannot confirm a link
/// (that needs an external citation chosen by a person) or choose which official a record belongs to.
public struct ReviewInbox: Sendable, Equatable {
    public enum Kind: String, Sendable, CaseIterable { case link, source, record, roster, officer }

    public struct Item: Sendable, Identifiable, Hashable {
        public var id: String
        public var kind: Kind
        public var title: String
        public var detail: String
        /// Host of the source the item rests on, for a quick provenance glance.
        public var sourceHost: String?
        /// Conflicting claims, or a source that is gone: look at these first.
        public var flagged: Bool
        public var url: URL?
        /// For links: the official, so the UI can open them.
        public var officialID: OfficialProfile.ID?
        /// Plain-language facts for the detail panel (who, where, what), one per line.
        public var lines: [String] = []
    }

    public enum Action: Sendable, Equatable {
        case accept
        case reject(reason: String)
    }

    public enum InboxError: Error, Equatable { case needsExternalCitation, reasonRequired, alreadyHandled, unknownItem }

    public var items: [Item]
    public var total: Int { items.count }
    public func count(_ kind: Kind) -> Int { items.filter { $0.kind == kind }.count }

    public static func build(ledger: RecordsLedger, watch: SourceWatchLog) -> ReviewInbox {
        var out: [Item] = []

        let links = ledger.pendingLinks.map { link -> (PersonLink, Bool) in (link, !ledger.linkConflicts(for: link.id).isEmpty) }
            .sorted { ($0.1 ? 1 : 0, $0.0.confidence) > ($1.1 ? 1 : 0, $1.0.confidence) }
        for (link, clash) in links {
            let who = ledger.profiles.first { $0.id == link.officialID }?.name ?? "Unknown official"
            out.append(Item(id: "link:\(link.id)", kind: .link, title: "\(who) → unit \(link.unitNumber)",
                            detail: "\(link.agencyKey ?? "?") · \(Int(link.confidence * 100))% · \(link.citations.count) source(s)"
                                + (clash ? " · another official is claimed for this unit" : ""),
                            sourceHost: link.citations.first?.url?.host, flagged: clash, url: link.citations.first?.url,
                            officialID: link.officialID))
        }

        let order: [WatchedSource.State: Int] = [.gone: 0, .changed: 1, .unreachable: 2]
        for s in watch.flagged.sorted(by: { (order[$0.state] ?? 9, $0.url.absoluteString) < (order[$1.state] ?? 9, $1.url.absoluteString) }) {
            out.append(Item(id: "source:\(s.id)", kind: .source, title: s.url.host ?? s.url.absoluteString,
                            detail: "cited page \(s.state.rawValue)" + (s.lastCheckedAt.map { " · checked \(Self.day($0))" } ?? ""),
                            sourceHost: s.url.host, flagged: s.state == .gone, url: s.url, officialID: nil))
        }

        for c in ledger.pending {
            let summary = CaseSummary(candidate: c)
            var lines = summary.lines()
            if let lead = ledger.lead(for: c), let who = ledger.profiles.first(where: { $0.id == lead.profileID })?.name {
                lines.append("Research lead: \(who) — \(lead.reason) (a suggestion, not evidence)")
            }
            let who = summary.governmentBodies.first.map { "against \($0)" } ?? (summary.defendants.first.map { "against \($0)" } ?? "")
            let detail = [who, summary.court, c.filedOn.map { "filed \(Self.day($0))" } ?? summary.status].filter { !$0.isEmpty }.joined(separator: " · ")
            out.append(Item(id: "record:\(c.id)", kind: .record, title: summary.headline,
                            detail: detail.isEmpty ? [c.subjectName, c.status.isEmpty ? nil : c.status, c.releasedBy].compactMap { $0 }.joined(separator: " · ") : detail,
                            sourceHost: c.citation.url?.host, flagged: false, url: c.citation.url, officialID: nil, lines: lines))
        }
        for r in ledger.pendingRoster {
            out.append(Item(id: "roster:\(r.id)", kind: .roster, title: "\(r.name) · \(r.role)",
                            detail: r.agencyName + (r.unitNumber.map { " · unit \($0)" } ?? ""),
                            sourceHost: r.citation.url?.host, flagged: false, url: r.citation.url, officialID: nil))
        }
        for o in ledger.pendingOfficerProposals {
            out.append(Item(id: "officer:\(o.id)", kind: .officer, title: "Possible officer: \(o.name)",
                            detail: "\(o.partyRole) in \(o.caseReference)" + (o.evidence.isEmpty ? "" : " · \(o.evidence)"),
                            sourceHost: o.citation.url?.host, flagged: false, url: o.citation.url, officialID: nil))
        }
        return ReviewInbox(items: out)
    }

    /// Applies a decision through the ledger's own cited/audited operations.
    public static func perform(_ action: Action, on item: Item, ledger: inout RecordsLedger, watch: inout SourceWatchLog) throws {
        let raw = String(item.id.drop { $0 != ":" }.dropFirst())
        switch item.kind {
        case .link:
            guard let id = UUID(uuidString: raw), let link = ledger.links.first(where: { $0.id == id }) else { throw InboxError.unknownItem }
            guard link.isPending else { throw InboxError.alreadyHandled }
            switch action {
            case .accept: throw InboxError.needsExternalCitation
            case .reject(let reason):
                guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw InboxError.reasonRequired }
                try ledger.rejectLink(id: id, reason: reason)
            }
        case .source:
            guard let url = URL(string: raw), watch.flagged.contains(where: { $0.url == url }) else { throw InboxError.alreadyHandled }
            // Both choices mean "I looked": a rejected citation stays visible in its record's history instead.
            watch.acknowledge(url: url)
        case .record:
            guard let id = UUID(uuidString: raw), ledger.pending.contains(where: { $0.id == id }) else { throw InboxError.alreadyHandled }
            switch action {
            case .accept: try ledger.accept(candidateID: id, subject: nil, agencyID: nil)
            case .reject:
                if let i = ledger.candidates.firstIndex(where: { $0.id == id }) { ledger.candidates[i].reject() }
            }
        case .officer:
            guard let id = UUID(uuidString: raw), ledger.pendingOfficerProposals.contains(where: { $0.id == id }) else { throw InboxError.alreadyHandled }
            switch action {
            case .accept: try ledger.startFile(from: id)
            case .reject: try ledger.dismissOfficerProposal(id: id)
            }
        case .roster:
            guard let id = UUID(uuidString: raw), ledger.pendingRoster.contains(where: { $0.id == id }) else { throw InboxError.alreadyHandled }
            switch action {
            case .accept: try ledger.acceptRoster(candidateID: id)
            case .reject: ledger.rejectRoster(candidateID: id)
            }
        }
    }

    private static func day(_ d: Date) -> String { ISO8601DateFormatter().string(from: d).prefix(10).description }
}
