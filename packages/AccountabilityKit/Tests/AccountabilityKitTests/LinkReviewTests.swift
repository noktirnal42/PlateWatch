import XCTest
@testable import AccountabilityKit
import PlateKit

/// Intake → deduplication → proposed link → human review. Nothing here may auto-confirm or publish.
final class LinkReviewTests: XCTestCase {
    private let roster = SourceCitation(sourceType: .agencyRoster, url: URL(string: "https://pd.example.gov/roster"),
                                        retrievedAt: Date(), excerptHashSHA256: "aaa")
    private let rosterB = SourceCitation(sourceType: .openDataPortal, url: URL(string: "https://data.example.gov/fleet"),
                                         retrievedAt: Date(), excerptHashSHA256: "bbb")
    private let foia = SourceCitation(sourceType: .foiaRelease, retrievedAt: Date())

    private func ledgerWithJane() throws -> (RecordsLedger, OfficialProfile) {
        var ledger = RecordsLedger()
        let jane = try ledger.addProfile(name: "Jane Doe", role: "Officer", citation: roster)
        return (ledger, jane)
    }

    func testProposingTheSameLinkTwiceMergesCitationsInsteadOfDuplicating() throws {
        var (ledger, jane) = try ledgerWithJane()
        let first = try ledger.proposeLink(profileID: jane.id, unitNumber: "D-756", agencyKey: "example-pd", confidence: 0.4, citation: roster)
        let second = try ledger.proposeLink(profileID: jane.id, unitNumber: "d756", agencyKey: "EXAMPLE-PD", confidence: 0.5, citation: rosterB)
        XCTAssertEqual(ledger.links.count, 1)
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(ledger.links[0].citations.count, 2, "the second source is kept as corroboration")
        XCTAssertEqual(ledger.links[0].confidence, 0.5, accuracy: 0.0001)
        // Re-proposing from a source already cited adds nothing.
        _ = try ledger.proposeLink(profileID: jane.id, unitNumber: "D756", agencyKey: "example-pd", citation: roster)
        XCTAssertEqual(ledger.links[0].citations.count, 2)
        XCTAssertFalse(ledger.links[0].canPublish)
    }

    func testRejectionIsRetainedAndBlocksReproposalAndConfirmation() throws {
        var (ledger, jane) = try ledgerWithJane()
        let link = try ledger.proposeLink(profileID: jane.id, unitNumber: "D756", agencyKey: "example-pd", citation: roster)
        try ledger.rejectLink(id: link.id, reason: "Roster is from 2019; officer had transferred")
        XCTAssertEqual(ledger.links.count, 1, "rejected links are kept, with their citations, not deleted")
        XCTAssertEqual(ledger.links[0].rejection?.reason, "Roster is from 2019; officer had transferred")
        XCTAssertEqual(ledger.links[0].citations.count, 1)
        XCTAssertTrue(ledger.pendingLinks.isEmpty)
        XCTAssertThrowsError(try ledger.proposeLink(profileID: jane.id, unitNumber: "D756", agencyKey: "example-pd", citation: rosterB)) {
            XCTAssertEqual($0 as? RecordsLedger.PeopleError, .linkRejected)
        }
        XCTAssertThrowsError(try ledger.confirmLink(id: link.id, citation: foia)) {
            XCTAssertEqual($0 as? RecordsLedger.PeopleError, .linkRejected)
        }
        XCTAssertThrowsError(try ledger.rejectLink(id: link.id, reason: "  "), "a reason is required")
        try ledger.reopenLink(id: link.id)
        XCTAssertEqual(ledger.pendingLinks.count, 1)
        try ledger.confirmLink(id: link.id, citation: foia)
        XCTAssertTrue(ledger.links[0].canPublish)
    }

    func testRejectingOrRevokingAConfirmedLinkWithdrawsItFromTheIndex() throws {
        var (ledger, jane) = try ledgerWithJane()
        let link = try ledger.proposeLink(profileID: jane.id, unitNumber: "D756", agencyKey: "example-pd", citation: roster)
        try ledger.confirmLink(id: link.id, citation: foia)
        XCTAssertEqual(UnitRecordsIndex(ledger: ledger).records(forUnit: "D756", agencyKey: "example-pd").officials.count, 1)

        try ledger.revokeLink(id: link.id, reason: "FOIA release misread")
        XCTAssertTrue(UnitRecordsIndex(ledger: ledger).records(forUnit: "D756", agencyKey: "example-pd").officials.isEmpty)
        XCTAssertEqual(ledger.links[0].citations.count, 2, "history is retained")
        XCTAssertLessThan(ledger.links[0].confidence, 1)
        XCTAssertEqual(ledger.pendingLinks.count, 1, "a revoked link goes back to review")

        try ledger.confirmLink(id: link.id, citation: foia)
        try ledger.rejectLink(id: link.id, reason: "wrong person")
        XCTAssertTrue(UnitRecordsIndex(ledger: ledger).records(forUnit: "D756", agencyKey: "example-pd").officials.isEmpty)
        XCTAssertFalse(ledger.links[0].canPublish)
    }

    func testConflictingClaimsForOneUnitAreFlaggedNotResolved() throws {
        var (ledger, jane) = try ledgerWithJane()
        let john = try ledger.addProfile(name: "John Roe", role: "Officer", citation: roster)
        let a = try ledger.proposeLink(profileID: jane.id, unitNumber: "D756", agencyKey: "example-pd", citation: roster)
        let b = try ledger.proposeLink(profileID: john.id, unitNumber: "D756", agencyKey: "example-pd", citation: rosterB)
        _ = try ledger.proposeLink(profileID: john.id, unitNumber: "D756", agencyKey: "other-pd", citation: rosterB)
        XCTAssertEqual(ledger.links.count, 3)
        XCTAssertEqual(ledger.linkConflicts(for: a.id).map(\.id), [b.id], "same unit and agency, different official")
        try ledger.rejectLink(id: b.id, reason: "x")
        XCTAssertTrue(ledger.linkConflicts(for: a.id).isEmpty, "a rejected claim no longer conflicts")
    }

    func testResearchIntakeProposesOnlyAndReportsWhatItDid() throws {
        var (ledger, jane) = try ledgerWithJane()
        let rejected = try ledger.proposeLink(profileID: jane.id, unitNumber: "D1", agencyKey: "example-pd", citation: roster)
        try ledger.rejectLink(id: rejected.id, reason: "no")
        let proposals: [ResearchLinkProposal] = [
            .init(profileID: jane.id, unitNumber: "D756", agencyKey: "example-pd", citation: rosterB, confidence: 0.99),
            .init(profileID: jane.id, unitNumber: "D-756", agencyKey: "example-pd", citation: roster, confidence: 0.3), // same link, new source
            .init(profileID: jane.id, unitNumber: "D1", agencyKey: "example-pd", citation: rosterB),                    // previously rejected
            .init(profileID: UUID(), unitNumber: "D2", agencyKey: "example-pd", citation: rosterB),                     // unknown official
            .init(profileID: jane.id, unitNumber: "D3", agencyKey: "example-pd", citation: SourceCitation(sourceType: .communityVerified)),
            .init(profileID: jane.id, unitNumber: "D4", agencyKey: "  ", citation: rosterB),                            // no agency
            .init(profileID: jane.id, unitNumber: "---", agencyKey: "example-pd", citation: rosterB),                   // no unit
        ]
        let report = ledger.ingest(proposals)
        XCTAssertEqual(report.proposed, 1)
        XCTAssertEqual(report.merged, 1)
        XCTAssertEqual(report.skippedRejected, 1)
        XCTAssertEqual(report.invalid, 4)
        let d756 = try XCTUnwrap(ledger.links.first { $0.unitNumber.contains("756") })
        XCTAssertEqual(d756.citations.count, 2)
        XCTAssertLessThanOrEqual(d756.confidence, ResearchLinkProposal.confidenceCeiling, "automation cannot claim high confidence")
        XCTAssertTrue(ledger.links.allSatisfy { !$0.canPublish }, "intake never confirms")
        // Idempotent: running the same batch again changes nothing.
        let again = ledger.ingest(proposals)
        XCTAssertEqual(again.proposed, 0)
        XCTAssertEqual(ledger.links.count, 2)
    }

    func testLedgerWrittenBeforeRejectionFieldStillDecodes() throws {
        var (ledger, jane) = try ledgerWithJane()
        _ = try ledger.proposeLink(profileID: jane.id, unitNumber: "D756", agencyKey: "example-pd", citation: roster)
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ledger)) as! [String: Any]
        var links = object["links"] as! [[String: Any]]
        links[0].removeValue(forKey: "rejection")
        object["links"] = links
        let decoded = try JSONDecoder().decode(RecordsLedger.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.links[0].rejection)
    }

    func testAgentProposalFactoryRequiresHttpsExternalSourceAndKnownOfficial() throws {
        let id = UUID()
        let ok = try ResearchLinkProposal.make(profileID: id.uuidString, unit: "D756", agencyKey: "example-pd",
                                               sourceURL: "https://pd.example.gov/fleet", sourceType: "agencyRoster", confidence: 0.9)
        XCTAssertEqual(ok.profileID, id)
        XCTAssertEqual(ok.citation.sourceType, .agencyRoster)
        XCTAssertLessThanOrEqual(ok.confidence, ResearchLinkProposal.confidenceCeiling)
        func bad(_ f: () throws -> ResearchLinkProposal, line: UInt = #line) {
            XCTAssertThrowsError(try f(), line: line)
        }
        bad { try ResearchLinkProposal.make(profileID: "nope", unit: "D1", agencyKey: "a", sourceURL: "https://x.gov/a", sourceType: "agencyRoster") }
        bad { try ResearchLinkProposal.make(profileID: id.uuidString, unit: "D1", agencyKey: "a", sourceURL: "http://x.gov/a", sourceType: "agencyRoster") }
        bad { try ResearchLinkProposal.make(profileID: id.uuidString, unit: "D1", agencyKey: "a", sourceURL: "file:///etc/passwd", sourceType: "agencyRoster") }
        bad { try ResearchLinkProposal.make(profileID: id.uuidString, unit: "D1", agencyKey: "a", sourceURL: "https://x.gov/a", sourceType: "communityVerified") }
        bad { try ResearchLinkProposal.make(profileID: id.uuidString, unit: "D1", agencyKey: "a", sourceURL: "https://x.gov/a", sourceType: "bogus") }
        bad { try ResearchLinkProposal.make(profileID: id.uuidString, unit: "", agencyKey: "a", sourceURL: "https://x.gov/a", sourceType: "agencyRoster") }
    }

    func testAttributionRequiresTheExcerptToSupportTheClaim() throws {
        let jane = try OfficialProfile(name: "Jane A. Doe", role: "Officer", citations: [roster])
        let good = "Fleet assignments 2026: Officer J. Doe — Unit D-756 (Ford Explorer)"
        XCTAssertEqual(AttributionCheck.evaluate(excerpt: good, unit: "D756", official: jane), .supported)
        XCTAssertEqual(AttributionCheck.evaluate(excerpt: "Officer Doe drives unit 12", unit: "D756", official: jane),
                       .unsupported(.unitMissing))
        XCTAssertEqual(AttributionCheck.evaluate(excerpt: "Unit D756 is assigned to Officer Smith", unit: "D756", official: jane),
                       .unsupported(.nameMissing))
        XCTAssertEqual(AttributionCheck.evaluate(excerpt: nil, unit: "D756", official: jane), .noExcerpt)
        XCTAssertEqual(AttributionCheck.evaluate(excerpt: "   ", unit: "D756", official: jane), .noExcerpt)
        // The unit must be a whole token: D7561 is not D756.
        XCTAssertEqual(AttributionCheck.evaluate(excerpt: "Doe: D7561", unit: "D756", official: jane), .unsupported(.unitMissing))
    }

    func testProposalsWithoutSupportingExcerptsAreCappedOrRefused() throws {
        var ledger = RecordsLedger()
        let jane = try ledger.addProfile(name: "Jane Doe", role: "Officer", citation: roster)
        func proposal(_ unit: String, excerpt: String?, confidence: Double = 0.6) throws -> ResearchLinkProposal {
            try ResearchLinkProposal.make(profileID: jane.id.uuidString, unit: unit, agencyKey: "example-pd",
                                          sourceURL: "https://pd.example.gov/fleet", sourceType: "agencyRoster",
                                          confidence: confidence, excerpt: excerpt)
        }
        let known = ledger.profiles
        let report = ledger.ingest([
            try proposal("D1", excerpt: "Jane Doe — unit D1"),   // supported: keeps its confidence, excerpt hash cited
            try proposal("D2", excerpt: nil),                    // no excerpt: capped low
            try proposal("D3", excerpt: "Smith — unit D3"),      // does not name her: refused
        ], official: { id in known.first { $0.id == id } })
        XCTAssertEqual(report.proposed, 2); XCTAssertEqual(report.invalid, 1)
        let d1 = try XCTUnwrap(ledger.links.first { $0.unitNumber == "D1" }), d2 = try XCTUnwrap(ledger.links.first { $0.unitNumber == "D2" })
        XCTAssertEqual(d1.confidence, 0.6, accuracy: 0.001)
        XCTAssertNotNil(d1.citations.last?.excerptHashSHA256, "the quoted text is bound to the citation by hash")
        XCTAssertLessThanOrEqual(d2.confidence, ResearchLinkProposal.unverifiedCeiling)
        XCTAssertEqual(ledger.audit.first { $0.unit == "D1" }?.evidence, "Jane Doe — unit D1")
        XCTAssertNil(ledger.audit.first { $0.unit == "D2" }?.evidence)
    }
}
