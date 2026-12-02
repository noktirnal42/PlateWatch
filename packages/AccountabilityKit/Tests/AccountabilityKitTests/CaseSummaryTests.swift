import XCTest
@testable import AccountabilityKit
import PlateKit

final class CaseSummaryTests: XCTestCase {
    private let cite = SourceCitation(sourceType: .courtDocket, url: URL(string: "https://www.courtlistener.com/docket/1/x/"), excerptHashSHA256: "h")

    private func candidate(_ caption: String, ref: String = "5:20-cv-01168 (District Court, W.D. Texas)", status: String = "terminated 2021-07-15") -> RecordCandidate {
        RecordCandidate(kind: .lawsuit, reference: ref, status: status, releasedBy: "District Court, W.D. Texas",
                        filedOn: Date(timeIntervalSince1970: 1_580_000_000), excerpt: "\(caption) — 5:20-cv-01168 — District Court, W.D. Texas", citation: cite)
    }

    func testSplitsTheCaptionIntoWhoSuedWhomAndNamesTheGovernmentBodies() {
        let s = CaseSummary(candidate: candidate("Miller v. City of Leon Valley, Texas and Joseph Salvaggio"))
        XCTAssertEqual(s.caption, "Miller v. City of Leon Valley, Texas and Joseph Salvaggio")
        XCTAssertEqual(s.plaintiffs, "Miller")
        XCTAssertEqual(s.defendants, ["City of Leon Valley, Texas", "Joseph Salvaggio"])
        XCTAssertEqual(s.governmentBodies, ["City of Leon Valley, Texas"])
        XCTAssertEqual(s.court, "District Court, W.D. Texas"); XCTAssertEqual(s.docketNumber, "5:20-cv-01168")
        XCTAssertTrue(s.headline.contains("Miller v."))
    }

    func testCaptionsWithoutAVersusStillGiveACourtAndReference() {
        let s = CaseSummary(candidate: candidate("In re Police Practices Investigation"))
        XCTAssertEqual(s.defendants, []); XCTAssertEqual(s.plaintiffs, "")
        XCTAssertEqual(s.headline, "In re Police Practices Investigation")
        let bare = CaseSummary(candidate: RecordCandidate(kind: .lawsuit, reference: "23-1 (Fifth Circuit)", releasedBy: "Fifth Circuit", excerpt: "no separators here", citation: cite))
        XCTAssertEqual(bare.headline, "23-1 (Fifth Circuit)")
    }

    func testInboxRecordRowsDescribeTheCase() throws {
        var ledger = RecordsLedger()
        let jo = try ledger.addProfile(name: "Joseph Salvaggio", role: "Chief", citation: SourceCitation(sourceType: .agencyRoster, url: URL(string: "https://pd.example.gov/s")))
        ledger.add([candidate("Miller v. City of Leon Valley, Texas and Joseph Salvaggio")])
        ledger.leads.append(OfficialLead(profileID: jo.id, candidateKey: RecordsLedger.key(ledger.candidates[0]), strength: 0.4, reason: "the case name contains the full name", at: Date()))
        let item = try XCTUnwrap(ReviewInbox.build(ledger: ledger, watch: SourceWatchLog()).items.first { $0.kind == .record })
        XCTAssertEqual(item.title, "Miller v. City of Leon Valley, Texas and Joseph Salvaggio")
        XCTAssertTrue(item.detail.contains("City of Leon Valley, Texas"), item.detail)
        XCTAssertTrue(item.detail.contains("W.D. Texas"), item.detail)
        let all = item.lines.joined(separator: "\n")
        for needle in ["Plaintiff", "Defendants", "Government bodies", "Court", "Joseph Salvaggio"] { XCTAssertTrue(all.contains(needle), "\(needle) in \(all)") }
        XCTAssertTrue(item.lines.contains { $0.hasPrefix("Research lead") })
    }
}
