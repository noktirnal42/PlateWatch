import XCTest
@testable import AccountabilityKit
import PlateKit

private final class FakeCourt: HTTPFetching, @unchecked Sendable {
    var body: String; var status = 200; var requests: [URLRequest] = []
    init(_ body: String) { self.body = body }
    func fetch(_ request: URLRequest) async throws -> (data: Data, status: Int) { requests.append(request); return (Data(body.utf8), status) }
}

final class OfficialResearchTests: XCTestCase {
    private let cite = SourceCitation(sourceType: .agencyRoster, url: URL(string: "https://pd.example.gov/staff"))
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func row(_ caption: String, _ number: String, court: String = "District Court, W.D. Texas", path: String? = nil) -> String {
        #"{"caseName":"\#(caption)","docketNumber":"\#(number)","court":"\#(court)","dateFiled":"2022-03-01","docket_absolute_url":"\#(path ?? "/docket/\(number.hashValue.magnitude)/x/")"}"#
    }
    private func response(_ rows: [String]) -> String { #"{"results":[\#(rows.joined(separator: ","))]}"# }

    private func fixture() throws -> (RecordsLedger, OfficialProfile) {
        var ledger = RecordsLedger()
        let p = try ledger.addProfile(name: "Joseph Salvaggio", role: "Chief of Police", citation: cite)
        return (ledger, p)
    }

    func testSearchesTheQuotedFullNameAndCreatesPendingCandidatesWithLeadsOnly() async throws {
        var (ledger, p) = try fixture()
        let court = FakeCourt(response([row("Miller v. Salvaggio", "23-50894"), row("Joseph Salvaggio v. City of X", "5:20-cv-1"),
                                         row("Acme v. Roe", "1:19-cv-9")]))
        let r = try await OfficialResearcher(court: CourtListenerClient(fetcher: court)).research(p, ledger: &ledger, now: now)

        let q = URLComponents(url: court.requests[0].url!, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(q.first { $0.name == "q" }?.value, "\"Joseph Salvaggio\"")
        XCTAssertEqual(r.found, 3); XCTAssertEqual(r.newCandidates, 3); XCTAssertEqual(r.leadsAdded, 3)
        XCTAssertEqual(ledger.pending.count, 3)
        XCTAssertTrue(ledger.incidents.isEmpty, "research never accepts a record")
        XCTAssertTrue(ledger.incidents.allSatisfy { $0.subjectID == nil })
        XCTAssertTrue(ledger.links.isEmpty)
        // Strength is graded by how the caption names the person, and never exceeds the lead ceiling.
        let byRef = Dictionary(uniqueKeysWithValues: ledger.leads.map { l in (ledger.candidates.first { RecordsLedger.key($0) == l.candidateKey }!.reference, l) })
        XCTAssertGreaterThan(byRef["5:20-cv-1 (District Court, W.D. Texas)"]!.strength, byRef["23-50894 (District Court, W.D. Texas)"]!.strength, "full name > surname only")
        XCTAssertGreaterThan(byRef["23-50894 (District Court, W.D. Texas)"]!.strength, byRef["1:19-cv-9 (District Court, W.D. Texas)"]!.strength, "surname in caption > text only")
        XCTAssertTrue(ledger.leads.allSatisfy { $0.strength <= OfficialLead.ceiling && $0.profileID == p.id })
        XCTAssertNotNil(ledger.researchedAt[p.id.uuidString])
    }

    func testRepeatRunsAddNothingAndAcceptedRecordsAreNotReproposed() async throws {
        var (ledger, p) = try fixture()
        let court = FakeCourt(response([row("Miller v. Salvaggio", "23-50894"), row("Bradshaw v. Salvaggio", "5:20-cv-1168")]))
        let researcher = OfficialResearcher(court: CourtListenerClient(fetcher: court))
        _ = try await researcher.research(p, ledger: &ledger, now: now)
        try ledger.accept(candidateID: ledger.pending[0].id, subject: nil, agencyID: nil)
        let again = try await researcher.research(p, ledger: &ledger, now: now.addingTimeInterval(86_400))
        XCTAssertEqual(again.newCandidates, 0); XCTAssertEqual(again.leadsAdded, 0); XCTAssertEqual(again.skippedKnown, 2)
        XCTAssertEqual(ledger.candidates.count, 2); XCTAssertEqual(ledger.leads.count, 2)
    }

    func testRunIsBoundedAndFailuresDoNotMarkTheOfficialAsResearched() async throws {
        var (ledger, p) = try fixture()
        let many = (0..<(OfficialResearcher.maxCandidates + 15)).map { row("Doe v. Salvaggio", "1:22-cv-\($0)") }
        let r = try await OfficialResearcher(court: CourtListenerClient(fetcher: FakeCourt(response(many)))).research(p, ledger: &ledger, now: now)
        XCTAssertEqual(r.newCandidates, OfficialResearcher.maxCandidates)

        var (l2, p2) = try fixture()
        let throttled = FakeCourt("{}"); throttled.status = 429
        do { _ = try await OfficialResearcher(court: CourtListenerClient(fetcher: throttled)).research(p2, ledger: &l2, now: now); XCTFail() }
        catch { XCTAssertEqual(error as? CourtClientError, .http(429)) }
        XCTAssertNil(l2.researchedAt[p2.id.uuidString], "a failed run is retried next time")
    }

    func testDueOfficialsRespectTheWeeklyInterval() throws {
        var (ledger, p) = try fixture()
        XCTAssertEqual(OfficialResearcher.due(in: ledger, now: now).map(\.id), [p.id])
        ledger.researchedAt[p.id.uuidString] = now.addingTimeInterval(-3 * 86_400)
        XCTAssertTrue(OfficialResearcher.due(in: ledger, now: now).isEmpty)
        ledger.researchedAt[p.id.uuidString] = now.addingTimeInterval(-8 * 86_400)
        XCTAssertEqual(OfficialResearcher.due(in: ledger, now: now).count, 1)
        // Names too short or ambiguous to search safely are skipped.
        _ = try ledger.addProfile(name: "Al", role: "", citation: cite)
        XCTAssertEqual(OfficialResearcher.due(in: ledger, now: now).count, 1)
    }

    func testAcceptAndAttachUsesTheLeadOnlyWhenTheHumanChoosesIt() async throws {
        var (ledger, p) = try fixture()
        let court = FakeCourt(response([row("Miller v. Salvaggio", "23-50894")]))
        _ = try await OfficialResearcher(court: CourtListenerClient(fetcher: court)).research(p, ledger: &ledger, now: now)
        let candidate = ledger.pending[0]
        XCTAssertEqual(ledger.lead(for: candidate)?.profileID, p.id)
        try ledger.acceptAndAttach(candidateID: candidate.id, to: p.id)
        XCTAssertEqual(ledger.incidents.first?.subjectID, p.id)
        XCTAssertTrue(ledger.leads.isEmpty, "a decided lead is cleared")
        XCTAssertThrowsError(try ledger.acceptAndAttach(candidateID: candidate.id, to: UUID()), "unknown official")
    }

    func testOldLedgersDecodeWithoutLeads() throws {
        var (ledger, _) = try fixture()
        ledger.researchedAt["x"] = now
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ledger)) as! [String: Any]
        obj.removeValue(forKey: "leads"); obj.removeValue(forKey: "researchedAt")
        let old = try JSONDecoder().decode(RecordsLedger.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertTrue(old.leads.isEmpty); XCTAssertTrue(old.researchedAt.isEmpty)
    }
}
