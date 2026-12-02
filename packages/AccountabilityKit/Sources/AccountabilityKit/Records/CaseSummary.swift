import Foundation
import PlateKit

/// A plain-language description of a case for review lists: who sued whom, which government bodies are named, and where. Built only
/// from what the court service printed (the caption, court and docket number); nothing is inferred beyond splitting the caption.
public struct CaseSummary: Sendable, Equatable {
    public var caption: String
    public var plaintiffs: String
    public var defendants: [String]
    public var governmentBodies: [String]
    public var court: String
    public var docketNumber: String
    public var reference: String
    public var status: String

    public var headline: String { caption.isEmpty ? reference : caption }

    public init(candidate c: RecordCandidate) {
        let parts = c.excerpt.components(separatedBy: " — ")
        // Candidates built from dockets have "<caption> — <docket number> — <court>"; anything else has no separable caption.
        let hasShape = parts.count >= 3
        caption = hasShape ? parts[0].trimmingCharacters(in: .whitespaces) : ""
        docketNumber = hasShape ? parts[1] : c.reference
        court = hasShape ? parts[2] : c.releasedBy
        reference = c.reference
        status = c.status
        (plaintiffs, defendants, governmentBodies) = Self.split(caption)
    }

    public init(incident i: IncidentRecord, candidates: [RecordCandidate]) {
        if let c = candidates.first(where: { $0.kind == i.kind && $0.reference == i.reference }) { self.init(candidate: c) }
        else { self.init(candidate: RecordCandidate(kind: i.kind, reference: i.reference, status: i.status, releasedBy: "", excerpt: "", citation: i.citations[0])) }
    }

    static func split(_ caption: String) -> (String, [String], [String]) {
        let lower = caption.lowercased()
        guard let r = [" v. ", " vs. ", " v "].compactMap({ lower.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) else { return ("", [], []) }
        let left = String(caption[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
        let right = String(caption[r.upperBound...]).replacingOccurrences(of: ", et al.", with: "").replacingOccurrences(of: " et al.", with: "")
        let defendants = right.components(separatedBy: " and ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let government = CaseOfficerFinder.governmentDefendants(defendants.map { CaseParty(name: $0, role: "Defendant") })
        return (left, defendants, government)
    }

    /// Human-readable lines for a detail panel.
    public func lines() -> [String] {
        var out: [String] = []
        if !plaintiffs.isEmpty { out.append("Plaintiff: \(plaintiffs)") }
        if !defendants.isEmpty { out.append("Defendants: \(defendants.joined(separator: "; "))") }
        if !governmentBodies.isEmpty { out.append("Government bodies named: \(governmentBodies.joined(separator: "; "))") }
        if !court.isEmpty { out.append("Court: \(court)") }
        out.append("Docket: \(docketNumber)" + (status.isEmpty ? "" : " · \(status)"))
        return out
    }
}
