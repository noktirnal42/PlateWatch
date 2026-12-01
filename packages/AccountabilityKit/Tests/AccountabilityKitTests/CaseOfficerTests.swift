import XCTest
@testable import AccountabilityKit
import PlateKit

private final class JSONFetcher: HTTPFetching, @unchecked Sendable {
    var body: String; var status = 200; var requests: [URLRequest] = []
    init(_ body: String) { self.body = body }
    func fetch(_ request: URLRequest) async throws -> (data: Data, status: Int) { requests.append(request); return (Data(body.utf8), status) }
}

final class CaseOfficerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let docket = URL(string: "https://www.courtlistener.com/docket/68132742/miller-v-salvaggio/")!

    func testDocketIDComesFromTheCitedUrl() {
        XCTAssertEqual(CaseOfficerFinder.docketID(from: docket), 68132742)
        XCTAssertNil(CaseOfficerFinder.docketID(from: URL(string: "https://example.com/x")!))
    }

    func testOnlyIndividualDefendantsAreEverConsidered() {
        let parties = [CaseParty(name: "Joseph Salvaggio", role: "Defendant"), CaseParty(name: "City of Leon Valley, Texas", role: "Defendant"),
                       CaseParty(name: "Jane Miller", role: "Plaintiff"), CaseParty(name: "Salvaggio, Joseph A., Jr.", role: "Defendant"),
                       CaseParty(name: "Bexar County Sheriff's Office", role: "Defendant"), CaseParty(name: "Smith", role: "Defendant"),
                       CaseParty(name: "Officer John Roe in his official capacity", role: "Defendant, Appellee")]
        let people = CaseOfficerFinder.individualDefendants(parties).map(\.name)
        XCTAssertEqual(people, ["Joseph Salvaggio", "Joseph A. Salvaggio", "John Roe"], "no plaintiffs, no organisations, no surname-only parties; 'Last, First' is reordered")
        XCTAssertEqual(CaseOfficerFinder.individualDefendants([CaseParty(name: "Jane Miller", role: "Plaintiff")]), [])
    }

    func testCaptionFallbackOnlyYieldsFullNamedDefendants() {
        XCTAssertEqual(CaseOfficerFinder.defendantsFromCaption("Miller v. Salvaggio"), [], "a surname alone cannot start a file")
        XCTAssertEqual(CaseOfficerFinder.defendantsFromCaption("Jane Miller v. Joseph Salvaggio and City of Leon Valley"), ["Joseph Salvaggio"])
        XCTAssertEqual(CaseOfficerFinder.defendantsFromCaption("United States v. Acme Inc."), [])
    }

    func testPartiesAreFetchedWithTheTokenAndParsed() async throws {
        let body = #"{"results":[{"name":"Joseph Salvaggio","party_types":[{"name":"Defendant"}]},{"name":"Jane Miller","party_types":[{"name":"Plaintiff"}]}]}"#
        let f = JSONFetcher(body)
        let parties = try await CourtListenerClient(fetcher: f, token: "tok").parties(docketID: 68132742)
        XCTAssertEqual(parties, [CaseParty(name: "Joseph Salvaggio", role: "Defendant"), CaseParty(name: "Jane Miller", role: "Plaintiff")])
        XCTAssertTrue(f.requests[0].url!.absoluteString.contains("docket=68132742"))
        XCTAssertEqual(f.requests[0].value(forHTTPHeaderField: "Authorization"), "Token tok")
        do { _ = try await CourtListenerClient(fetcher: f, token: nil).parties(docketID: 1); XCTFail("needs a token") }
        catch { XCTAssertEqual(error as? CourtClientError, .notAllowed("The CourtListener parties list needs an API token.")) }
    }

    private func ledgerWithWatchedCase() throws -> (RecordsLedger, IncidentRecord) {
        var ledger = RecordsLedger()
        let rec = try IncidentRecord(kind: .lawsuit, reference: "23-50894 (Fifth Circuit)", status: "terminated",
                                     citations: [SourceCitation(sourceType: .courtDocket, url: docket, excerptHashSHA256: "h")])
        ledger.incidents.append(rec)
        return (ledger, rec)
    }

    func testRosterBackedDefendantsGetAFileAutomaticallyAndEveryoneElseGoesToReview() throws {
        var (ledger, rec) = try ledgerWithWatchedCase()
        let rosterCite = SourceCitation(sourceType: .openDataPortal, url: URL(string: "https://data.example.gov/d/abcd-1234"))
        let index = RosterNameIndex(entries: [.init(name: "JOSEPH SALVAGGIO", role: "CHIEF OF POLICE", citation: rosterCite),
                                              .init(name: "JOHN ROE", role: "OFFICER", citation: rosterCite), .init(name: "JOHN ROE", role: "OFFICER", citation: rosterCite)])
        let people = [CaseParty(name: "Joseph Salvaggio", role: "Defendant"), CaseParty(name: "John Roe", role: "Defendant"),
                      CaseParty(name: "Pat Unknown", role: "Defendant")]
        let r = ledger.identifyOfficers(in: rec, parties: people, roster: index, now: now)

        XCTAssertEqual(r.filesStarted, 1); XCTAssertEqual(r.proposed, 2)
        let started = try XCTUnwrap(ledger.profiles.first { $0.name == "Joseph Salvaggio" })
        XCTAssertEqual(started.role, "CHIEF OF POLICE")
        XCTAssertTrue(started.citations.contains { $0.sourceType == .openDataPortal } && started.citations.contains { $0.sourceType == .courtDocket },
                      "the file cites both the roster and the docket")
        XCTAssertEqual(ledger.incidents[0].subjectID, started.id, "the watched case is attached to the new file")
        // Ambiguous roster names (two "John Roe") and unknown names are proposals, not files.
        XCTAssertEqual(Set(ledger.officerProposals.filter { $0.status == .pending }.map(\.name)), ["John Roe", "Pat Unknown"])
        XCTAssertEqual(ledger.profiles.count, 1)
        XCTAssertTrue(ledger.officerProposals.contains { $0.status == .started && $0.profileID == started.id && $0.evidence.contains("roster") })
    }

    func testIdentifyingTheSameCaseTwiceAddsNothingAndExistingOfficersAreReusedNotDuplicated() throws {
        var (ledger, rec) = try ledgerWithWatchedCase()
        let existing = try ledger.addProfile(name: "Joseph Salvaggio", role: "Chief of Police",
                                             citation: SourceCitation(sourceType: .agencyRoster, url: URL(string: "https://pd.example.gov/staff")))
        let people = [CaseParty(name: "Joseph Salvaggio", role: "Defendant"), CaseParty(name: "Pat Unknown", role: "Defendant")]
        let first = ledger.identifyOfficers(in: rec, parties: people, roster: RosterNameIndex(entries: []), now: now)
        XCTAssertEqual(first.attached, 1); XCTAssertEqual(first.proposed, 1); XCTAssertEqual(ledger.profiles.count, 1)
        XCTAssertEqual(ledger.incidents[0].subjectID, existing.id)
        let second = ledger.identifyOfficers(in: ledger.incidents[0], parties: people, roster: RosterNameIndex(entries: []), now: now)
        XCTAssertEqual(second.filesStarted + second.proposed + second.attached, 0)
        XCTAssertEqual(ledger.officerProposals.count, 1)
    }

    func testAcceptingAProposalStartsACitedFileAndDismissalIsRetained() throws {
        var (ledger, rec) = try ledgerWithWatchedCase()
        _ = ledger.identifyOfficers(in: rec, parties: [CaseParty(name: "Pat Unknown", role: "Defendant")], roster: RosterNameIndex(entries: []), now: now)
        let proposal = ledger.officerProposals[0]
        try ledger.startFile(from: proposal.id)
        let p = try XCTUnwrap(ledger.profiles.first)
        XCTAssertEqual(p.name, "Pat Unknown"); XCTAssertEqual(p.citations.first?.sourceType, .courtDocket)
        XCTAssertEqual(ledger.incidents[0].subjectID, p.id)
        XCTAssertEqual(ledger.officerProposals[0].status, .started)

        var l2 = RecordsLedger(); l2.incidents = ledger.incidents.map { var r = $0; r.subjectID = nil; return r }
        _ = l2.identifyOfficers(in: l2.incidents[0], parties: [CaseParty(name: "Pat Unknown", role: "Defendant")], roster: RosterNameIndex(entries: []), now: now)
        try l2.dismissOfficerProposal(id: l2.officerProposals[0].id)
        let again = l2.identifyOfficers(in: l2.incidents[0], parties: [CaseParty(name: "Pat Unknown", role: "Defendant")], roster: RosterNameIndex(entries: []), now: now)
        XCTAssertEqual(again.proposed, 0, "a dismissed proposal is not re-proposed")
    }

    func testLedgersWithoutProposalsStillDecode() throws {
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(RecordsLedger())) as! [String: Any]
        obj.removeValue(forKey: "officerProposals")
        XCTAssertTrue(try JSONDecoder().decode(RecordsLedger.self, from: JSONSerialization.data(withJSONObject: obj)).officerProposals.isEmpty)
    }
}
