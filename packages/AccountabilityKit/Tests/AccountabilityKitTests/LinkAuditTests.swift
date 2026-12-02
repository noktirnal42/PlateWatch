import XCTest
@testable import AccountabilityKit
import PlateKit

final class LinkAuditTests: XCTestCase {
    private let roster = SourceCitation(sourceType: .agencyRoster, url: URL(string: "https://pd.example.gov/roster"), excerptHashSHA256: "aaa")
    private let other = SourceCitation(sourceType: .openDataPortal, url: URL(string: "https://data.example.gov/fleet"), excerptHashSHA256: "bbb")
    private let foia = SourceCitation(sourceType: .foiaRelease, url: URL(string: "https://pd.example.gov/foia/12"))

    func testEveryDecisionIsRecordedInOrderWithReasonAndSource() throws {
        var ledger = RecordsLedger()
        let jane = try ledger.addProfile(name: "Jane Doe", role: "Officer", citation: roster)
        let link = try ledger.proposeLink(profileID: jane.id, unitNumber: "D756", agencyKey: "example-pd", citation: roster)
        try ledger.proposeLink(profileID: jane.id, unitNumber: "D756", agencyKey: "example-pd", citation: other)   // new source
        try ledger.proposeLink(profileID: jane.id, unitNumber: "D756", agencyKey: "example-pd", citation: other)   // nothing new
        try ledger.confirmLink(id: link.id, citation: foia)
        try ledger.revokeLink(id: link.id, reason: "FOIA misread")
        try ledger.rejectLink(id: link.id, reason: "wrong person")
        try ledger.reopenLink(id: link.id)
        XCTAssertEqual(ledger.audit.map(\.action), [.proposed, .sourceAdded, .confirmed, .revoked, .rejected, .reopened])
        XCTAssertTrue(ledger.audit.allSatisfy { $0.linkID == link.id && $0.officialID == jane.id })
        XCTAssertEqual(ledger.audit[2].source, "https://pd.example.gov/foia/12")
        XCTAssertEqual(ledger.audit[3].reason, "FOIA misread")
        XCTAssertEqual(ledger.audit[4].reason, "wrong person")
        XCTAssertEqual(ledger.audit[0].unit, "D756")
        XCTAssertEqual(ledger.audit[0].agencyKey, "example-pd")
        XCTAssertEqual(ledger.history(for: link.id).count, 6)
        XCTAssertEqual(ledger.history(for: UUID()).count, 0)
    }

    func testFailedActionsAndAutomatedRejectedSkipsLeaveNoEntry() throws {
        var ledger = RecordsLedger()
        let jane = try ledger.addProfile(name: "Jane Doe", role: "Officer", citation: roster)
        let link = try ledger.proposeLink(profileID: jane.id, unitNumber: "D756", agencyKey: "example-pd", citation: roster)
        XCTAssertThrowsError(try ledger.confirmLink(id: link.id, citation: SourceCitation(sourceType: .communityVerified)))
        XCTAssertThrowsError(try ledger.rejectLink(id: link.id, reason: " "))
        XCTAssertEqual(ledger.audit.count, 1, "only the proposal")
    }

    func testAuditSurvivesProfileRemovalIsBoundedAndOldLedgersDecode() throws {
        var ledger = RecordsLedger()
        let jane = try ledger.addProfile(name: "Jane Doe", role: "Officer", citation: roster)
        _ = try ledger.proposeLink(profileID: jane.id, unitNumber: "D756", agencyKey: "example-pd", citation: roster)
        ledger.removeProfile(id: jane.id)
        XCTAssertTrue(ledger.links.isEmpty)
        XCTAssertEqual(ledger.audit.last?.action, .removed, "a takedown is itself recorded")
        XCTAssertEqual(ledger.audit.first?.action, .proposed, "history is retained after takedown")

        var big = RecordsLedger()
        let p = try big.addProfile(name: "A B", role: "", citation: roster)
        for i in 0..<(RecordsLedger.maxAuditEntries + 50) { _ = try big.proposeLink(profileID: p.id, unitNumber: "U\(i)", agencyKey: "k", citation: roster) }
        XCTAssertEqual(big.audit.count, RecordsLedger.maxAuditEntries)
        XCTAssertEqual(big.audit.last?.unit, "U\(RecordsLedger.maxAuditEntries + 49)", "the newest entries are kept")

        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ledger)) as! [String: Any]
        object.removeValue(forKey: "audit")
        let old = try JSONDecoder().decode(RecordsLedger.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertTrue(old.audit.isEmpty)
    }
}
