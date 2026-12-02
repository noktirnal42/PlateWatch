import XCTest
@testable import AccountabilityKit
import PlateKit

private final class DocFetcher: HTTPFetching, @unchecked Sendable {
    var body: String; var requests: [URLRequest] = []; var status = 200
    init(_ body: String) { self.body = body }
    func fetch(_ request: URLRequest) async throws -> (data: Data, status: Int) { requests.append(request); return (Data(body.utf8), status) }
}

final class OfficialArtifactTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let docketURL = URL(string: "https://www.courtlistener.com/docket/68132742/miller-v-salvaggio/")!
    private let body = #"{"results":[{"description":"Complaint","document_number":"1","attachment_number":null,"page_count":24,"filepath_local":"recap/gov.uscourts.txwd.1/gov.uscourts.txwd.1.1.0.pdf","absolute_url":"/docket/68132742/1/miller-v-salvaggio/","is_available":true},{"description":"Exhibit A - body camera transcript","document_number":"1","attachment_number":2,"page_count":9,"filepath_local":"recap/x/1.2.pdf","absolute_url":"/docket/68132742/1/2/miller-v-salvaggio/","is_available":true},{"description":"Order","document_number":"14","attachment_number":null,"page_count":3,"filepath_local":null,"absolute_url":"/docket/68132742/14/miller-v-salvaggio/","is_available":false}]}"#

    private func ledger() throws -> (RecordsLedger, OfficialProfile, IncidentRecord) {
        var l = RecordsLedger()
        let p = try l.addProfile(name: "Joseph Salvaggio", role: "Chief", citation: SourceCitation(sourceType: .agencyRoster, url: URL(string: "https://pd.example.gov/s")))
        let rec = try IncidentRecord(kind: .lawsuit, reference: "23-50894", subjectID: p.id,
                                     citations: [SourceCitation(sourceType: .courtDocket, url: docketURL, excerptHashSHA256: "h")])
        l.incidents.append(rec)
        return (l, p, rec)
    }

    func testRecapDocumentsBecomeArtifactsOnTheAttachedOfficersFile() async throws {
        var (l, p, rec) = try ledger()
        let f = DocFetcher(body)
        let r = try await CaseArtifactCollector(court: CourtListenerClient(fetcher: f)).collect(for: rec, into: &l, now: now)
        XCTAssertEqual(r.added, 3)
        let arts = l.artifacts(for: p.id)
        XCTAssertEqual(Set(arts.map(\.kind)), [.document, .exhibit])
        let complaint = try XCTUnwrap(arts.first { $0.title.hasPrefix("Complaint") })
        XCTAssertEqual(complaint.url.absoluteString, "https://storage.courtlistener.com/recap/gov.uscourts.txwd.1/gov.uscourts.txwd.1.1.0.pdf", "an archived PDF opens directly")
        XCTAssertEqual(complaint.pageCount, 24); XCTAssertEqual(complaint.incidentID, rec.id)
        let order = try XCTUnwrap(arts.first { $0.title.hasPrefix("Order") })
        XCTAssertEqual(order.url.host, "www.courtlistener.com", "a document that is not archived links to its docket page")
        XCTAssertTrue(arts.allSatisfy { $0.citation.sourceType == .courtDocket && !$0.hasLocalCopy })
        XCTAssertTrue(f.requests[0].url!.absoluteString.contains("type=rd") && f.requests[0].url!.absoluteString.contains("docket_id"))
    }

    func testCollectingAgainAddsNothingAndCasesWithoutAnOfficerCollectNothing() async throws {
        var (l, p, rec) = try ledger()
        let c = CaseArtifactCollector(court: CourtListenerClient(fetcher: DocFetcher(body)))
        _ = try await c.collect(for: rec, into: &l, now: now)
        let again = try await c.collect(for: rec, into: &l, now: now)
        XCTAssertEqual(again.added, 0); XCTAssertEqual(l.artifacts(for: p.id).count, 3)

        var orphan = RecordsLedger()
        var r2 = rec; r2.subjectID = nil; orphan.incidents.append(r2)
        let none = try await c.collect(for: r2, into: &orphan, now: now)
        XCTAssertEqual(none.added, 0); XCTAssertTrue(orphan.artifacts.isEmpty, "artifacts attach to an officer, so an unattached case collects none")
    }

    func testViewListIncludesConfirmedPhotosPagesAndLocalCopiesAndStaysBounded() throws {
        var (l, p, _) = try ledger()
        l.profiles[0].photos.append(.init(url: URL(string: "https://upload.wikimedia.org/a.jpg")!, citation: SourceCitation(sourceType: .newsReport, url: URL(string: "https://commons.wikimedia.org/wiki/File:a.jpg"))))
        l.findings.append(OfficialFinding(profileID: p.id, kind: .website, title: "Article", url: URL(string: "https://news.example.com/a")!, reason: "r", strength: 0.3,
                                          citation: SourceCitation(sourceType: .newsReport, url: URL(string: "https://news.example.com/a")), status: .confirmed, at: now))
        l.findings.append(OfficialFinding(profileID: p.id, kind: .website, title: "Unverified", url: URL(string: "https://news.example.com/b")!, reason: "r", strength: 0.3,
                                          citation: SourceCitation(sourceType: .newsReport, url: URL(string: "https://news.example.com/b")), at: now))
        let view = l.fileContents(for: p.id)
        XCTAssertEqual(view.photos.count, 1); XCTAssertEqual(view.pages.map(\.title), ["Article"], "unverified findings are not part of the file")
        for i in 0..<(RecordsLedger.maxArtifactsPerOfficial + 10) {
            l.artifacts.append(OfficialArtifact(profileID: p.id, kind: .document, title: "d\(i)", url: URL(string: "https://storage.courtlistener.com/d\(i).pdf")!,
                                                citation: SourceCitation(sourceType: .courtDocket), at: now))
        }
        l.trimArtifacts(for: p.id)
        XCTAssertEqual(l.artifacts(for: p.id).count, RecordsLedger.maxArtifactsPerOfficial)
    }

    func testRemovingTheOfficialRemovesTheirArtifactRecordsAndOldLedgersDecode() throws {
        var (l, p, _) = try ledger()
        l.artifacts.append(OfficialArtifact(profileID: p.id, kind: .document, title: "x", url: URL(string: "https://storage.courtlistener.com/x.pdf")!,
                                            citation: SourceCitation(sourceType: .courtDocket), at: now))
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(l)) as! [String: Any]
        obj.removeValue(forKey: "artifacts")
        XCTAssertTrue(try JSONDecoder().decode(RecordsLedger.self, from: JSONSerialization.data(withJSONObject: obj)).artifacts.isEmpty)
        l.removeProfile(id: p.id)
        XCTAssertTrue(l.artifacts.isEmpty)
    }

    func testCopiesAreOnlySavedFromTheCourtArchiveAndAreRecordedWithTheirHash() {
        XCTAssertTrue(OfficialArtifact.isSavable(URL(string: "https://storage.courtlistener.com/recap/a.pdf")!))
        XCTAssertFalse(OfficialArtifact.isSavable(URL(string: "https://evil.example.com/a.pdf")!))
        XCTAssertFalse(OfficialArtifact.isSavable(URL(string: "http://storage.courtlistener.com/a.pdf")!))
        XCTAssertFalse(OfficialArtifact.isSavable(URL(string: "https://www.courtlistener.com/docket/1/")!), "docket pages are links, not files")
        var a = OfficialArtifact(profileID: UUID(), kind: .document, title: "t", url: URL(string: "https://storage.courtlistener.com/a.pdf")!,
                                 citation: SourceCitation(sourceType: .courtDocket), at: now)
        XCTAssertFalse(a.hasLocalCopy)
        a.recordCopy(fileName: "abc.pdf", sha256: "deadbeef", bytes: 1234)
        XCTAssertTrue(a.hasLocalCopy); XCTAssertEqual(a.localSHA256, "deadbeef")
    }
}
