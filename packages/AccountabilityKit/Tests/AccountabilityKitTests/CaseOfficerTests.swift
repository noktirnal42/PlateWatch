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
        // A look-alike host is not CourtListener: a suffix check alone let "evilcourtlistener.com" through.
        XCTAssertNil(CaseOfficerFinder.docketID(from: URL(string: "https://evilcourtlistener.com/docket/1/x/")!))
        XCTAssertNil(CaseOfficerFinder.docketID(from: URL(string: "https://courtlistener.com.evil.example/docket/1/x/")!))
        XCTAssertEqual(CaseOfficerFinder.docketID(from: URL(string: "https://courtlistener.com/docket/7/x/")!), 7)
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
        // A comma in a caption is a party separator. It used to be read as "Last, First", inventing a defendant "Jones Smith".
        XCTAssertEqual(CaseOfficerFinder.defendantsFromCaption("Roe v. Smith, Jones"), [])
        XCTAssertEqual(CaseOfficerFinder.defendantsFromCaption("Roe v. Smith, Jones and Doe, John"), [])
        XCTAssertEqual(CaseOfficerFinder.defendantsFromCaption("Roe v. John Smith, et al."), ["John Smith"])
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
        let rec = try IncidentRecord(kind: .lawsuit, reference: "23-50894 (District Court, W.D. Texas)", status: "terminated",
                                     citations: [SourceCitation(sourceType: .courtDocket, url: docket, excerptHashSHA256: "h")])
        ledger.incidents.append(rec)
        return (ledger, rec)
    }

    func testRosterBackedDefendantsGetAFileAutomaticallyAndEveryoneElseGoesToReview() throws {
        var (ledger, rec) = try ledgerWithWatchedCase()
        let rosterCite = SourceCitation(sourceType: .openDataPortal, url: URL(string: "https://data.example.gov/d/abcd-1234"))
        let index = RosterNameIndex(entries: [.init(name: "JOSEPH SALVAGGIO", role: "CHIEF OF POLICE", citation: rosterCite, state: "TX"),
                                              .init(name: "JOHN ROE", role: "OFFICER", citation: rosterCite, state: "TX"), .init(name: "JOHN ROE", role: "OFFICER", citation: rosterCite, state: "TX")])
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

    // MARK: public-capacity context, government defendants, inbox cases, co-defendants of watched officers

    func testGovernmentDefendantsAreExtractedAsAgenciesNotPeople() {
        let parties = [CaseParty(name: "City of Leon Valley, Texas", role: "Defendant"), CaseParty(name: "Bexar County Sheriff's Office", role: "Defendant"),
                       CaseParty(name: "Acme Towing LLC", role: "Defendant"), CaseParty(name: "Jane Miller", role: "Plaintiff"),
                       CaseParty(name: "Joseph Salvaggio", role: "Defendant")]
        XCTAssertEqual(CaseOfficerFinder.governmentDefendants(parties), ["City of Leon Valley, Texas", "Bexar County Sheriff's Office"])
    }

    func testCoDefendantsOfAGovernmentEntityGetAFileAutomaticallyWithTheAgencyRecorded() throws {
        var (ledger, rec) = try ledgerWithWatchedCase()
        let parties = [CaseParty(name: "City of Leon Valley, Texas", role: "Defendant"), CaseParty(name: "Pat Unknown", role: "Defendant"),
                       CaseParty(name: "Jane Miller", role: "Plaintiff")]
        let r = ledger.identifyOfficers(in: rec, parties: parties, roster: RosterNameIndex(entries: []), now: now)
        XCTAssertEqual(r.filesStarted, 1); XCTAssertEqual(r.proposed, 0); XCTAssertEqual(r.agenciesRecorded, 1)
        XCTAssertEqual(ledger.profiles.map(\.name), ["Pat Unknown"], "the plaintiff and the city never get a person file")
        XCTAssertEqual(ledger.officerProposals[0].status, .started)
        XCTAssertTrue(ledger.officerProposals[0].evidence.contains("government"))
        XCTAssertEqual(ledger.caseEntities.map(\.name), ["City of Leon Valley, Texas"])
        XCTAssertEqual(ledger.incidents[0].subjectID, ledger.profiles[0].id)
        XCTAssertEqual(ledger.identifyOfficers(in: ledger.incidents[0], parties: parties, roster: RosterNameIndex(entries: []), now: now).agenciesRecorded, 0, "idempotent")
    }

    func testCoDefendantOfAWatchedOfficerIsFiledEvenWithoutAGovernmentParty() throws {
        var (ledger, rec) = try ledgerWithWatchedCase()
        let watched = try ledger.addProfile(name: "Joseph Salvaggio", role: "Chief", citation: SourceCitation(sourceType: .agencyRoster, url: URL(string: "https://pd.example.gov/s")))
        ledger.incidents[0].subjectID = watched.id
        let parties = [CaseParty(name: "Joseph Salvaggio", role: "Defendant"), CaseParty(name: "Pat Unknown", role: "Defendant")]
        let r = ledger.identifyOfficers(in: ledger.incidents[0], parties: parties, roster: RosterNameIndex(entries: []), now: now)
        XCTAssertEqual(r.filesStarted, 1); XCTAssertEqual(ledger.profiles.count, 2)
        XCTAssertTrue(ledger.officerProposals[0].evidence.contains("watched officer"), ledger.officerProposals[0].evidence)
        _ = rec
    }

    func testPendingInboxCasesLinkedToAWatchedOfficerAreProcessedWithoutBecomingIncidents() throws {
        var ledger = RecordsLedger()
        let watched = try ledger.addProfile(name: "Joseph Salvaggio", role: "Chief", citation: SourceCitation(sourceType: .agencyRoster, url: URL(string: "https://pd.example.gov/s")))
        let cand = RecordCandidate(kind: .lawsuit, reference: "5:21-cv-1 (W.D. Tex.)", releasedBy: "Court", excerpt: "Roe v. Salvaggio — 5:21-cv-1 — W.D. Tex.",
                                   citation: SourceCitation(sourceType: .courtDocket, url: docket, excerptHashSHA256: "hh"))
        ledger.add([cand])
        let parties = [CaseParty(name: "Joseph Salvaggio", role: "Defendant"), CaseParty(name: "Pat Unknown", role: "Defendant"), CaseParty(name: "Rita Plaintiff", role: "Plaintiff")]
        let r = ledger.identifyOfficers(inCandidate: ledger.candidates[0], parties: parties, roster: RosterNameIndex(entries: []), linkedOfficer: watched.id, now: now)
        XCTAssertEqual(r.filesStarted, 1, "Pat Unknown is a co-defendant of the watched officer")
        XCTAssertEqual(Set(ledger.profiles.map(\.name)), ["Joseph Salvaggio", "Pat Unknown"])
        XCTAssertTrue(ledger.incidents.isEmpty, "the pending case is not accepted by this")
        XCTAssertEqual(ledger.pending.count, 1)
        XCTAssertEqual(ledger.identifyOfficers(inCandidate: ledger.candidates[0], parties: parties, roster: RosterNameIndex(entries: []), linkedOfficer: watched.id, now: now).filesStarted, 0)
        // Without a link or a government party, an individual is only proposed.
        var other = RecordsLedger(); other.add([cand])
        let o = other.identifyOfficers(inCandidate: other.candidates[0], parties: parties, roster: RosterNameIndex(entries: []), linkedOfficer: nil, now: now)
        XCTAssertEqual(o.filesStarted, 0); XCTAssertEqual(o.proposed, 2)
    }

    func testProcessedCasesAreRememberedSoPartiesAreNotRefetched() throws {
        var (ledger, rec) = try ledgerWithWatchedCase()
        XCTAssertFalse(ledger.wasIdentified(caseKey: rec.id.uuidString))
        ledger.markIdentified(caseKey: rec.id.uuidString, now: now)
        XCTAssertTrue(ledger.wasIdentified(caseKey: rec.id.uuidString))
    }

    func testASurnameLeadAloneDoesNotMakeCoDefendantsOfAPendingCaseOfficers() throws {
        var ledger = RecordsLedger()
        let watched = try ledger.addProfile(name: "Joseph Salvaggio", role: "Chief", citation: SourceCitation(sourceType: .agencyRoster, url: URL(string: "https://pd.example.gov/s")))
        ledger.add([RecordCandidate(kind: .lawsuit, reference: "1:99-cv-1", releasedBy: "Court", excerpt: "Roe v. Nino Salvaggio — 1:99-cv-1 — Court",
                                    citation: SourceCitation(sourceType: .courtDocket, url: docket, excerptHashSHA256: "n"))])
        // A different Salvaggio and a private co-defendant: the watched officer is not a party, so nothing is inferred.
        let parties = [CaseParty(name: "Nino Salvaggio", role: "Defendant"), CaseParty(name: "Pat Unknown", role: "Defendant")]
        let r = ledger.identifyOfficers(inCandidate: ledger.candidates[0], parties: parties, roster: RosterNameIndex(entries: []), linkedOfficer: watched.id, now: now)
        XCTAssertEqual(r.filesStarted, 0); XCTAssertEqual(r.proposed, 2)
        XCTAssertEqual(ledger.profiles.count, 1)
    }

    func testRosterMatchesAreScopedToTheCourtsState() throws {
        let rosterCite = SourceCitation(sourceType: .openDataPortal, url: URL(string: "https://data.cityofnewyork.us/d/abcd-1234"))
        let nyc = RosterNameIndex(entries: [.init(name: "EDDIE GONZALES", role: "POLICE OFFICER", citation: rosterCite, state: "NY")])
        let people = [CaseParty(name: "Eddie Gonzales", role: "Defendant")]
        var texas = RecordsLedger()
        let tx = try IncidentRecord(kind: .lawsuit, reference: "5:20-cv-642 (District Court, W.D. Texas)", citations: [SourceCitation(sourceType: .courtDocket, url: docket, excerptHashSHA256: "t")])
        texas.incidents.append(tx)
        let r = texas.identifyOfficers(in: tx, parties: people, roster: nyc, now: now)
        XCTAssertEqual(r.filesStarted, 0, "a New York roster says nothing about a Texas defendant"); XCTAssertEqual(r.proposed, 1)

        var ny = RecordsLedger()
        let nyCase = try IncidentRecord(kind: .lawsuit, reference: "1:20-cv-1 (District Court, S.D. New York)", citations: [SourceCitation(sourceType: .courtDocket, url: docket, excerptHashSHA256: "n")])
        ny.incidents.append(nyCase)
        XCTAssertEqual(ny.identifyOfficers(in: nyCase, parties: people, roster: nyc, now: now).filesStarted, 1)

        var federal = RecordsLedger()
        let fifth = try IncidentRecord(kind: .lawsuit, reference: "23-1 (Court of Appeals for the Fifth Circuit)", citations: [SourceCitation(sourceType: .courtDocket, url: docket, excerptHashSHA256: "f")])
        federal.incidents.append(fifth)
        XCTAssertEqual(federal.identifyOfficers(in: fifth, parties: people, roster: nyc, now: now).filesStarted, 0, "no state in the court name, so no roster evidence")
        XCTAssertEqual(CaseOfficerFinder.state(inCourt: "District Court, W.D. Texas"), "TX")
        XCTAssertEqual(CaseOfficerFinder.state(inCourt: "United States District Court for the Southern District of New York"), "NY")
        XCTAssertNil(CaseOfficerFinder.state(inCourt: "Court of Appeals for the Fifth Circuit"))
        XCTAssertEqual(CaseOfficerFinder.state(inCourt: "District of West Virginia"), "WV", "West Virginia is not Virginia")
    }

    func testPlaceholderGovernmentDefendantsAreNotRecordedAsAgencies() {
        let parties = [CaseParty(name: "John Doe Kirby Police Officers", role: "Defendant"), CaseParty(name: "State Police Officer John Doe", role: "Defendant"),
                       CaseParty(name: "Kirby Police Department", role: "Defendant")]
        XCTAssertEqual(CaseOfficerFinder.governmentDefendants(parties), ["Kirby Police Department"])
    }

    func testStartingAFileReusesAnExistingOneAndPendingProposalsResolveToIt() throws {
        var (ledger, rec) = try ledgerWithWatchedCase()
        _ = ledger.identifyOfficers(in: rec, parties: [CaseParty(name: "Pat Unknown", role: "Defendant")], roster: RosterNameIndex(entries: []), now: now)
        let proposal = ledger.officerProposals[0]
        // The same person gets a file some other way first.
        let existing = try ledger.addProfile(name: "Pat Unknown", role: "Officer", citation: SourceCitation(sourceType: .agencyRoster, url: URL(string: "https://pd.example.gov/s")))
        try ledger.startFile(from: proposal.id)
        XCTAssertEqual(ledger.profiles.count, 1, "no duplicate file")
        XCTAssertEqual(ledger.officerProposals[0].profileID, existing.id)
        XCTAssertEqual(ledger.incidents[0].subjectID, existing.id)

        var l2 = RecordsLedger(); l2.incidents = [rec]
        _ = l2.identifyOfficers(in: rec, parties: [CaseParty(name: "Pat Unknown", role: "Defendant")], roster: RosterNameIndex(entries: []), now: now)
        _ = try l2.addProfile(name: "Pat Unknown", role: "", citation: SourceCitation(sourceType: .courtDocket, url: docket))
        l2.reconcileOfficerProposals()
        XCTAssertEqual(l2.pendingOfficerProposals.count, 0, "a pending proposal whose person now has a file is resolved")
    }

    func testDuplicateFilesAreMergedWithEverythingRepointed() throws {
        var ledger = RecordsLedger()
        let a = try ledger.addProfile(name: "Joe Gonzales", role: "", citation: SourceCitation(sourceType: .courtDocket, url: URL(string: "https://www.courtlistener.com/docket/1/a/")))
        let b = try ledger.addProfile(name: "Joe Gonzales", role: "District Attorney", citation: SourceCitation(sourceType: .courtDocket, url: URL(string: "https://www.courtlistener.com/docket/2/b/")))
        let rec = try IncidentRecord(kind: .lawsuit, reference: "x", subjectID: b.id, citations: [SourceCitation(sourceType: .courtDocket, url: docket)])
        ledger.incidents.append(rec)
        ledger.artifacts.append(OfficialArtifact(profileID: b.id, kind: .document, title: "d", url: URL(string: "https://storage.courtlistener.com/d.pdf")!, citation: SourceCitation(sourceType: .courtDocket), at: now))
        ledger.officerProposals.append(OfficerProposal(name: "Joe Gonzales", partyRole: "Defendant", caseKey: "k", caseReference: "r", citation: SourceCitation(sourceType: .courtDocket), evidence: "e", status: .started, profileID: b.id, at: now))
        let removed = ledger.mergeDuplicateProfiles()
        XCTAssertEqual(removed, 1); XCTAssertEqual(ledger.profiles.count, 1)
        let keep = ledger.profiles[0]
        XCTAssertEqual(keep.id, a.id, "the oldest file is kept")
        XCTAssertEqual(keep.role, "District Attorney", "a role the kept file lacked is adopted")
        XCTAssertEqual(keep.citations.count, 2, "citations from both are kept")
        XCTAssertEqual(ledger.incidents[0].subjectID, keep.id); XCTAssertEqual(ledger.artifacts[0].profileID, keep.id); XCTAssertEqual(ledger.officerProposals[0].profileID, keep.id)
        XCTAssertEqual(ledger.mergeDuplicateProfiles(), 0)
    }

    func testFirstNameUnknownAndLaboratoryStyleNamesAreNotPeople() {
        let parties = ["FNU Lott", "LNU Smith", "North Louisiana Criminal Laboratory", "State Crime Lab", "Forensic Services Division"].map { CaseParty(name: $0, role: "Defendant") }
        XCTAssertEqual(CaseOfficerFinder.individualDefendants(parties), [])
        XCTAssertEqual(CaseOfficerFinder.individualDefendants([CaseParty(name: "Cole G. Richardson", role: "Defendant")]).map(\.name), ["Cole G. Richardson"])
    }

    // MARK: review 2026-12-01 — regressions for defects found while spot-checking the auto-created files

    func testAbbreviatedCourtNamesResolveToTheirState() {
        // CourtListener's search rows carry the reporter abbreviation ("court":"D. Mass."), not a full state name. The
        // previous rule only knew full names, so roster evidence could never fire on a real docket reference.
        XCTAssertEqual(CaseOfficerFinder.state(inCourt: "1:24-cv-00012 (D. Mass.)"), "MA")
        XCTAssertEqual(CaseOfficerFinder.state(inCourt: "D. Mass."), "MA")
        XCTAssertEqual(CaseOfficerFinder.state(inCourt: "W.D. Tex."), "TX")
        XCTAssertEqual(CaseOfficerFinder.state(inCourt: "S.D.N.Y."), "NY")
        XCTAssertEqual(CaseOfficerFinder.state(inCourt: "D.N.J."), "NJ")
        XCTAssertEqual(CaseOfficerFinder.state(inCourt: "D. Del."), "DE")
        XCTAssertEqual(CaseOfficerFinder.state(inCourt: "M.D. Fla."), "FL")
        XCTAssertEqual(CaseOfficerFinder.state(inCourt: "D. Ariz."), "AZ")
        XCTAssertEqual(CaseOfficerFinder.state(inCourt: "D. Or."), "OR")
        XCTAssertEqual(CaseOfficerFinder.state(inCourt: "S.D. W. Va."), "WV", "West Virginia, not Virginia")
        XCTAssertNil(CaseOfficerFinder.state(inCourt: "D.D.C."), "the District of Columbia is not a state")
        XCTAssertNil(CaseOfficerFinder.state(inCourt: "D.P.R."), "Puerto Rico is not a state")
        XCTAssertNil(CaseOfficerFinder.state(inCourt: "Court of Federal Claims"), "ending in \"ms\" is not Mississippi")
        XCTAssertNil(CaseOfficerFinder.state(inCourt: "Court of Appeals for Veterans Claims"))
        XCTAssertNil(CaseOfficerFinder.state(inCourt: "Court of Appeals for the Fifth Circuit"))
        XCTAssertEqual(CaseOfficerFinder.state(inCourt: "District Court, W.D. Texas"), "TX", "the full form still works")
    }

    func testAbbreviatedDocketReferenceNowScopesRosterEvidence() throws {
        var ledger = RecordsLedger()
        let docketInMass = URL(string: "https://www.courtlistener.com/docket/2/roe-v-x/")!
        let rec = try IncidentRecord(kind: .lawsuit, reference: "1:24-cv-00012 (D. Mass.)",
                                     citations: [SourceCitation(sourceType: .courtDocket, url: docketInMass, excerptHashSHA256: "m")])
        ledger.incidents.append(rec)
        let cite = SourceCitation(sourceType: .openDataPortal, url: URL(string: "https://data.example.gov/d/x"))
        let roster = RosterNameIndex(entries: [.init(name: "PAT UNKNOWN", role: "OFFICER", citation: cite, state: "MA")])
        let r = ledger.identifyOfficers(in: rec, parties: [CaseParty(name: "Pat Unknown", role: "Defendant")], roster: roster, now: now)
        XCTAssertEqual(r.filesStarted, 1, "the same-state roster entry is evidence even though the court is abbreviated")
        XCTAssertEqual(ledger.profiles.first?.role, "OFFICER")
    }

    func testEtAlSuffixIsNotPartOfAPersonsName() {
        XCTAssertEqual(CaseOfficerFinder.personName("John Smith, et al."), "John Smith")
        XCTAssertEqual(CaseOfficerFinder.personName("Smith, John, et al."), "John Smith")
        XCTAssertEqual(CaseOfficerFinder.personName("John Smith et al"), "John Smith")
        XCTAssertEqual(CaseOfficerFinder.personName("Al Smith"), "Al Smith", "a real \"Al\" is not a party-list suffix")
        XCTAssertEqual(CaseOfficerFinder.personName("John Smith, Jr., et al."), "John Smith")
    }

    func testBusinessNamesCarryingAGovernmentWordAreNotAgencies() {
        // These used to be recorded as government defendants, which auto-starts files for every individual co-defendant.
        let businesses = ["County Line Towing", "State Farm Insurance", "Police Athletic League", "District Towing & Recovery"]
            .map { CaseParty(name: $0, role: "Defendant") }
        XCTAssertEqual(CaseOfficerFinder.governmentDefendants(businesses), [])
        // Real government bodies keep qualifying.
        let real = ["City of Leon Valley, Texas", "Bexar County Sheriff's Office", "Kirby Police Department",
                    "Texas Department of Public Safety", "Metropolitan Water District", "Port Authority of New York and New Jersey"]
            .map { CaseParty(name: $0, role: "Defendant") }
        XCTAssertEqual(CaseOfficerFinder.governmentDefendants(real), real.map(\.name))
    }

    /// Known limitation, documented in `docs/REVIEW-CASE-OFFICERS-2026-12-01.md`: identity is first+last only (middle
    /// initials are dropped), so a namesake is attached to the wrong existing file. This test pins the current behaviour
    /// so a future fix is deliberate; it is not an endorsement.
    func testNamesakeLimitationAttachesTheCaseToAFileWithTheSameFirstAndLastName() throws {
        var ledger = RecordsLedger()
        let californian = try ledger.addProfile(name: "John A. Smith", role: "Officer",
            citation: SourceCitation(sourceType: .agencyRoster, url: URL(string: "https://pd.ca.example.gov/roster")))
        let rec = try IncidentRecord(kind: .lawsuit, reference: "1:24-cv-9 (W.D. Tex.)",
            citations: [SourceCitation(sourceType: .courtDocket, url: docket, excerptHashSHA256: "n")])
        ledger.incidents.append(rec)
        let r = ledger.identifyOfficers(in: rec, parties: [CaseParty(name: "John B. Smith", role: "Defendant")],
                                        roster: RosterNameIndex(entries: []), now: now)
        XCTAssertEqual(r.attached, 1)
        XCTAssertEqual(ledger.incidents[0].subjectID, californian.id, "known limitation: a different John Smith in another state")
        XCTAssertEqual(ledger.profiles.count, 1)
    }
}
