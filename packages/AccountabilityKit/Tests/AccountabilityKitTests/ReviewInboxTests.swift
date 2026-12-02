import XCTest
@testable import AccountabilityKit
import PlateKit

final class ReviewInboxTests: XCTestCase {
    private let roster = SourceCitation(sourceType: .agencyRoster, url: URL(string: "https://pd.example.gov/roster"), excerptHashSHA256: "aaa")
    private let docket = SourceCitation(sourceType: .courtDocket, url: URL(string: "https://courts.example.gov/d/1"), excerptHashSHA256: "ddd")

    private func fixture() throws -> (RecordsLedger, SourceWatchLog) {
        var ledger = RecordsLedger()
        let jane = try ledger.addProfile(name: "Jane Doe", role: "Officer", citation: roster)
        let john = try ledger.addProfile(name: "John Roe", role: "Officer", citation: roster)
        _ = try ledger.proposeLink(profileID: jane.id, unitNumber: "D1", agencyKey: "pd", confidence: 0.5, citation: roster)
        _ = try ledger.proposeLink(profileID: john.id, unitNumber: "D1", agencyKey: "pd", confidence: 0.4, citation: roster)   // conflicts with Jane's
        _ = try ledger.proposeLink(profileID: jane.id, unitNumber: "D9", agencyKey: "pd", confidence: 0.6, citation: roster)
        ledger.add([RecordCandidate(kind: .lawsuit, reference: "1:26-cv-1", releasedBy: "Court", excerpt: "x", citation: docket)])
        ledger.addRoster([RosterCandidate(name: "Al Poe", role: "Officer", unitNumber: nil, agencyName: "PD", agencyKey: "pd",
                                          releasedBy: "PD", excerpt: "Name: Al Poe", citation: roster)])
        var watch = SourceWatchLog(); watch.sync(urls: [URL(string: "https://pd.example.gov/roster")!, URL(string: "https://courts.example.gov/d/1")!])
        watch.sources[0].state = .changed; watch.sources[1].state = .gone
        return (ledger, watch)
    }

    func testBuildOrdersByUrgencyAndCounts() throws {
        let (ledger, watch) = try fixture()
        let inbox = ReviewInbox.build(ledger: ledger, watch: watch)
        XCTAssertEqual(inbox.total, 7)
        XCTAssertEqual(inbox.count(.link), 3); XCTAssertEqual(inbox.count(.source), 2)
        XCTAssertEqual(inbox.count(.record), 1); XCTAssertEqual(inbox.count(.roster), 1)
        let kinds = inbox.items.map(\.kind)
        XCTAssertEqual(kinds, [.link, .link, .link, .source, .source, .record, .roster])
        XCTAssertTrue(inbox.items[0].flagged && inbox.items[1].flagged, "conflicting claims come first")
        XCTAssertFalse(inbox.items[2].flagged)
        XCTAssertEqual(inbox.items[3].detail.contains("gone") || inbox.items[4].detail.contains("gone"), true)
        XCTAssertEqual(Set(inbox.items.map(\.id)).count, inbox.items.count, "ids are unique")
    }

    func testEmptyWhenNothingNeedsADecision() {
        let inbox = ReviewInbox.build(ledger: RecordsLedger(), watch: SourceWatchLog())
        XCTAssertEqual(inbox.total, 0); XCTAssertTrue(inbox.items.isEmpty)
    }

    func testActionsUseTheNormalCitedPathsAndNeverConfirmLinks() throws {
        var (ledger, watch) = try fixture()
        var inbox = ReviewInbox.build(ledger: ledger, watch: watch)
        let link = inbox.items[0], source = inbox.items[3], record = inbox.items.first { $0.kind == .record }!, rosterRow = inbox.items.first { $0.kind == .roster }!

        XCTAssertThrowsError(try ReviewInbox.perform(.accept, on: link, ledger: &ledger, watch: &watch)) {
            XCTAssertEqual($0 as? ReviewInbox.InboxError, .needsExternalCitation)
        }
        XCTAssertThrowsError(try ReviewInbox.perform(.reject(reason: " "), on: link, ledger: &ledger, watch: &watch))
        try ReviewInbox.perform(.reject(reason: "wrong unit"), on: link, ledger: &ledger, watch: &watch)
        XCTAssertEqual(ledger.pendingLinks.count, 2)
        XCTAssertEqual(ledger.audit.last?.action, .rejected)

        try ReviewInbox.perform(.accept, on: source, ledger: &ledger, watch: &watch)
        XCTAssertEqual(watch.flagged.count, 1)

        try ReviewInbox.perform(.accept, on: record, ledger: &ledger, watch: &watch)
        XCTAssertEqual(ledger.incidents.count, 1); XCTAssertNil(ledger.incidents[0].subjectID, "accepting never picks a person")
        try ReviewInbox.perform(.reject(reason: ""), on: rosterRow, ledger: &ledger, watch: &watch)
        XCTAssertTrue(ledger.pendingRoster.isEmpty)

        inbox = ReviewInbox.build(ledger: ledger, watch: watch)
        XCTAssertEqual(inbox.count(.link), 2); XCTAssertEqual(inbox.count(.record), 0)
        XCTAssertThrowsError(try ReviewInbox.perform(.accept, on: record, ledger: &ledger, watch: &watch), "already handled")
    }
}
