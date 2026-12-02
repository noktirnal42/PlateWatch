import XCTest
@testable import AccountabilityKit
import PlateKit

private final class ScriptedFetcher: HTTPFetching, @unchecked Sendable {
    var script: [String: [HTTPFetchResponse]] = [:]
    var requests: [URLRequest] = []
    func fetch(_ request: URLRequest) async throws -> (data: Data, status: Int) { let r = try await fetchResponse(request); return (r.data, r.status) }
    func fetchResponse(_ request: URLRequest) async throws -> HTTPFetchResponse {
        requests.append(request)
        let key = request.url!.absoluteString
        guard var queue = script[key], !queue.isEmpty else { throw URLError(.cannotConnectToHost) }
        let next = queue.count > 1 ? queue.removeFirst() : queue[0]
        script[key] = queue
        return next
    }
}

final class SourceWatchTests: XCTestCase {
    private let a = URL(string: "https://pd.example.gov/roster")!
    private let b = URL(string: "https://courts.example.gov/docket/1")!
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func ok(_ body: String, headers: [String: String] = [:]) -> HTTPFetchResponse { .init(data: Data(body.utf8), status: 200, headers: headers) }
    private func code(_ c: Int) -> HTTPFetchResponse { .init(data: Data(), status: c) }

    func testOnlyPublicHttpsHostsAreWatchable() {
        XCTAssertTrue(SourceWatchLog.isWatchable(URL(string: "https://pd.example.gov/a")!))
        for bad in ["http://pd.example.gov/a", "https://127.0.0.1/a", "https://localhost/a", "https://192.168.1.5/a", "https://[::1]/a",
                    "https://printer.local/a", "https://svc.internal/a", "https://u:p@pd.example.gov/a", "https://pd.example.gov:8443/a", "ftp://x.gov/a"] {
            XCTAssertFalse(SourceWatchLog.isWatchable(URL(string: bad)!), bad)
        }
    }

    func testFirstCheckRecordsABaselineThenDetectsChangeGoneAndRecovery() async {
        let f = ScriptedFetcher()
        f.script[a.absoluteString] = [ok("v1", headers: ["etag": "\"1\""]), ok("v2"), code(404), ok("v2")]
        var log = SourceWatchLog(); log.sync(urls: [a])
        let w = SourceWatcher(fetcher: f, pause: {})
        var r = await w.check(&log, now: t0)
        XCTAssertEqual(r.checked, 1); XCTAssertEqual(log.sources[0].state, .unchanged, "baseline recorded, nothing to compare yet")
        XCTAssertNotNil(log.sources[0].baselineHash)
        // Not due again inside the interval.
        r = await w.check(&log, now: t0.addingTimeInterval(3600)); XCTAssertEqual(r.checked, 0)
        // Next day: conditional request sent, content differs.
        r = await w.check(&log, now: t0.addingTimeInterval(86_500))
        XCTAssertEqual(f.requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"1\"")
        XCTAssertEqual(log.sources[0].state, .changed); XCTAssertEqual(r.changed, 1)
        let oldBaseline = log.sources[0].baselineHash
        // 404 later: gone, and the old baseline is kept as evidence.
        r = await w.check(&log, now: t0.addingTimeInterval(2 * 86_500))
        XCTAssertEqual(log.sources[0].state, .gone); XCTAssertEqual(r.gone, 1)
        XCTAssertEqual(log.sources[0].baselineHash, oldBaseline)
        // Acknowledging adopts the latest content as the new baseline.
        r = await w.check(&log, now: t0.addingTimeInterval(3 * 86_500))
        XCTAssertEqual(log.sources[0].state, .changed, "back with different content than the baseline")
        log.acknowledge(url: a)
        XCTAssertEqual(log.sources[0].state, .unchanged)
        XCTAssertNotEqual(log.sources[0].baselineHash, oldBaseline)
    }

    func testNotModifiedAndSameBodyAreUnchanged() async {
        let f = ScriptedFetcher()
        f.script[a.absoluteString] = [ok("same"), code(304)]
        f.script[b.absoluteString] = [ok("same"), ok("same")]
        var log = SourceWatchLog(); log.sync(urls: [a, b])
        let w = SourceWatcher(fetcher: f, pause: {})
        _ = await w.check(&log, now: t0)
        let r = await w.check(&log, now: t0.addingTimeInterval(90_000))
        XCTAssertEqual(r.changed, 0)
        XCTAssertTrue(log.sources.allSatisfy { $0.state == .unchanged })
    }

    func testFailuresBecomeUnreachableOnlyAfterRepeatsAndThrottleStopsTheRun() async {
        let f = ScriptedFetcher()   // no script for a ⇒ every request throws
        f.script[b.absoluteString] = [code(429)]
        var log = SourceWatchLog(); log.sync(urls: [a, b])
        let w = SourceWatcher(fetcher: f, pause: {})
        var r = await w.check(&log, now: t0)
        XCTAssertEqual(log.sources.first { $0.url == a }?.state, .new, "one failure is not yet a finding")
        XCTAssertTrue(r.throttled, "a 429 ends the run so we stop asking")
        r = await w.check(&log, now: t0.addingTimeInterval(90_000))
        XCTAssertEqual(log.sources.first { $0.url == a }?.state, .unreachable)
        XCTAssertEqual(log.sources.first { $0.url == a }?.failures, 2)
    }

    func testRunIsBoundedAndSyncDropsUncitedSources() async {
        let f = ScriptedFetcher()
        let urls = (0..<(SourceWatcher.maxPerRun + 10)).map { URL(string: "https://h\($0).example.gov/p")! }
        for u in urls { f.script[u.absoluteString] = [ok("x")] }
        var log = SourceWatchLog(); log.sync(urls: urls)
        let r = await SourceWatcher(fetcher: f, pause: {}).check(&log, now: t0)
        XCTAssertEqual(r.checked, SourceWatcher.maxPerRun)
        log.sync(urls: [urls[0], URL(string: "http://insecure.example.gov/x")!])
        XCTAssertEqual(log.sources.map(\.url), [urls[0]], "uncited and unwatchable sources are dropped")
        XCTAssertTrue(f.requests.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent")?.contains("PlateWatch") == true })
    }

    func testLedgerReportsItsCitedUrls() throws {
        var ledger = RecordsLedger()
        let cite = SourceCitation(sourceType: .agencyRoster, url: a)
        let jane = try ledger.addProfile(name: "Jane Doe", role: "", citation: cite)
        _ = try ledger.proposeLink(profileID: jane.id, unitNumber: "D1", agencyKey: "k",
                                   citation: SourceCitation(sourceType: .courtDocket, url: b))
        XCTAssertEqual(Set(ledger.citedURLs()), [a, b])
    }

    private struct Policy: SourcePolicy {
        var answers: [String: String]
        func allows(_ url: URL) async -> Bool? {
            switch answers[url.host ?? ""] { case "deny": false; case "unknown": nil; default: true }
        }
    }

    func testRobotsDisallowSkipsFetchUnavailableDefersAndAllowedProceeds() async {
        let f = ScriptedFetcher()
        f.script[a.absoluteString] = [ok("x")]
        f.script[b.absoluteString] = [ok("y")]
        let c = URL(string: "https://third.example.gov/p")!
        f.script[c.absoluteString] = [ok("z")]
        var log = SourceWatchLog(); log.sync(urls: [a, b, c])
        let policy = Policy(answers: ["pd.example.gov": "deny", "courts.example.gov": "unknown"])   // a disallowed, b unknown, c allowed
        let w = SourceWatcher(fetcher: f, policy: policy, pause: {})
        let r = await w.check(&log, now: t0)
        XCTAssertEqual(f.requests.map { $0.url!.host }, ["third.example.gov"], "only the allowed page was fetched")
        XCTAssertEqual(r.blocked, 1); XCTAssertEqual(r.deferred, 1); XCTAssertEqual(r.checked, 1)
        XCTAssertEqual(log.sources.first { $0.url == a }?.state, .blocked)
        XCTAssertNil(log.sources.first { $0.url == b }?.lastCheckedAt, "an unknown policy is retried next run, not counted as checked")
        XCTAssertEqual(log.sources.first { $0.url == b }?.failures, 0)
        XCTAssertFalse(log.flagged.contains { $0.state == .blocked }, "robots is not a finding about the record")
        XCTAssertEqual(log.blocked.count, 1)
    }

    // MARK: CourtListener API substitute (pages return 403 to scrapers)

    private let courtPage = URL(string: "https://www.courtlistener.com/docket/68132742/miller-v-salvaggio/")!
    private let courtAPI = "https://www.courtlistener.com/api/rest/v4/dockets/68132742/"
    private func docketJSON(caseName: String = "Miller v. Salvaggio", lastFiling: String = "2025-06-01",
                            modified: String = "2025-06-02T00:00:00Z") -> HTTPFetchResponse {
        let body = #"{"id":68132742,"case_name":"\#(caseName)","docket_number":"5:23-cv-1","court_id":"txwd","court":"https://www.courtlistener.com/api/rest/v4/courts/txwd/","date_filed":"2023-01-01","date_terminated":null,"date_last_filing":"\#(lastFiling)","date_modified":"\#(modified)","resource_uri":"https://www.courtlistener.com/api/rest/v4/dockets/68132742/"}"#
        return .init(data: Data(body.utf8), status: 200)
    }

    func testCourtListenerDocketIsVerifiedThroughTheAPIWhenThePageRefusesFetches() async {
        let f = ScriptedFetcher()
        f.script[courtAPI] = [docketJSON(), docketJSON(caseName: "Miller v. Salvaggio (consolidated)"), code(404)]
        var log = SourceWatchLog(); log.sync(urls: [courtPage])
        let w = SourceWatcher(fetcher: f, policy: Policy(answers: [:]), substitute: CourtListenerDocketSource(token: "tok"), pause: {})
        var r = await w.check(&log, now: t0)
        XCTAssertEqual(r.checked, 1)
        XCTAssertEqual(f.requests.count, 1)
        XCTAssertEqual(f.requests[0].url?.absoluteString, courtAPI, "the page URL itself is never fetched")
        XCTAssertEqual(f.requests[0].value(forHTTPHeaderField: "Authorization"), "Token tok")
        XCTAssertNil(f.requests[0].value(forHTTPHeaderField: "If-None-Match"), "the page's ETag does not describe the API response")
        XCTAssertTrue(f.requests[0].value(forHTTPHeaderField: "User-Agent")?.contains("PlateWatch") == true)
        XCTAssertEqual(log.sources[0].state, .unchanged, "baseline recorded from the API content")

        r = await w.check(&log, now: t0.addingTimeInterval(86_500))
        XCTAssertEqual(log.sources[0].state, .changed); XCTAssertEqual(r.changed, 1)

        r = await w.check(&log, now: t0.addingTimeInterval(2 * 86_500))
        XCTAssertEqual(log.sources[0].state, .gone); XCTAssertEqual(r.gone, 1)
    }

    func testCourtListenerSubstituteHandlesOnlyDocketPagesAndTheTokenIsOptional() {
        let s = CourtListenerDocketSource()
        XCTAssertEqual(s.request(for: courtPage)?.url?.absoluteString, courtAPI)
        XCTAssertNil(s.request(for: URL(string: "https://www.courtlistener.com/opinion/1/x/")!), "only dockets have this API shape")
        XCTAssertNil(s.request(for: URL(string: "https://pd.example.gov/docket/1/x")!), "only CourtListener")
        XCTAssertNil(s.request(for: URL(string: "https://evilcourtlistener.com/docket/1/x/")!), "look-alike host")
        XCTAssertNil(s.request(for: courtPage)?.value(forHTTPHeaderField: "Authorization"), "no key, no header")
        XCTAssertEqual(CourtListenerDocketSource(token: "t").request(for: courtPage)?.value(forHTTPHeaderField: "Authorization"), "Token t")
    }

    func testCourtListenerHashIgnoresUnrelatedMetadataButCatchesTheDocketAndNewFilings() {
        let s = CourtListenerDocketSource()
        let base = docketJSON()
        let editedMetadata = docketJSON(modified: "2026-01-01T00:00:00Z")
        let renamed = docketJSON(caseName: "Miller v. Salvaggio et al.")
        let newFiling = docketJSON(lastFiling: "2026-01-02")
        XCTAssertEqual(s.content(from: base, for: courtPage), s.content(from: editedMetadata, for: courtPage),
                       "an unrelated metadata edit is not a citation change")
        XCTAssertNotEqual(s.content(from: base, for: courtPage), s.content(from: renamed, for: courtPage))
        XCTAssertNotEqual(s.content(from: base, for: courtPage), s.content(from: newFiling, for: courtPage),
                          "a new filing asks the reader to look again")
    }

    func testUnparseableAPIResponseIsAFailedCheckNotAGonePage() async {
        let f = ScriptedFetcher()
        f.script[courtAPI] = [ok("<html>not a docket</html>"), ok("<html>still not a docket</html>"), docketJSON()]
        var log = SourceWatchLog(); log.sync(urls: [courtPage])
        let w = SourceWatcher(fetcher: f, substitute: CourtListenerDocketSource(), pause: {})
        var r = await w.check(&log, now: t0)
        XCTAssertEqual(r.failed, 1); XCTAssertEqual(log.sources[0].state, .new, "one bad response is not yet a finding")
        XCTAssertNotEqual(log.sources[0].state, .gone)
        _ = await w.check(&log, now: t0.addingTimeInterval(86_500))
        XCTAssertEqual(log.sources[0].state, .unreachable, "repeated unverifiable responses are reported as unreachable")
        _ = await w.check(&log, now: t0.addingTimeInterval(2 * 86_500))
        XCTAssertEqual(log.sources[0].state, .unchanged, "a later valid response clears the failure state")
    }

    private struct PageGatedSubstitute: SourceSubstitute {
        let target: URL
        func request(for url: URL) -> URLRequest? { url == target ? URLRequest(url: URL(string: "https://example.gov/api")!) : nil }
        func content(from response: HTTPFetchResponse, for url: URL) -> Data? { response.data }
    }

    func testAPageGatedSubstituteStaysBehindRobots() async {
        let f = ScriptedFetcher()
        let s = PageGatedSubstitute(target: a)
        var log = SourceWatchLog(); log.sync(urls: [a])
        let w = SourceWatcher(fetcher: f, policy: Policy(answers: ["pd.example.gov": "deny"]), substitute: s, pause: {})
        let r = await w.check(&log, now: t0)
        XCTAssertTrue(f.requests.isEmpty, "an API stand-in that does not opt out is still gated by the page's robots decision")
        XCTAssertEqual(r.blocked, 1); XCTAssertEqual(log.sources[0].state, .blocked)
        XCTAssertTrue(s.request(for: a) != nil && s.usesPagePolicy, "the default is to respect the policy")
    }

    func testCourtListenerAPIRequestIsNotGatedByTheHTMLCrawlRules() async {
        // CourtListener's robots.txt disallows the HTML site for unnamed agents (and 403s our robots request) while advertising
        // its REST API; the page is never fetched. This is the one documented opt-out, and it is deliberate.
        XCTAssertFalse(CourtListenerDocketSource().usesPagePolicy)
        let f = ScriptedFetcher()
        f.script[courtAPI] = [docketJSON()]
        var log = SourceWatchLog(); log.sync(urls: [courtPage])
        let w = SourceWatcher(fetcher: f, policy: Policy(answers: ["www.courtlistener.com": "deny"]),
                              substitute: CourtListenerDocketSource(), pause: {})
        let r = await w.check(&log, now: t0)
        XCTAssertEqual(r.checked, 1); XCTAssertEqual(log.sources[0].state, .unchanged)
        XCTAssertEqual(f.requests.map { $0.url?.absoluteString }, [courtAPI], "only the API is asked; never the page")
    }

    func test429ThroughTheSubstituteStopsTheRun() async {
        let f = ScriptedFetcher()
        f.script[courtAPI] = [code(429)]
        var log = SourceWatchLog(); log.sync(urls: [courtPage])
        let w = SourceWatcher(fetcher: f, substitute: CourtListenerDocketSource(), pause: {})
        let r = await w.check(&log, now: t0)
        XCTAssertTrue(r.throttled); XCTAssertEqual(r.checked, 1)
    }

    func testFlagLookupForCitationsReportsTheWorstState() {
        var log = SourceWatchLog(); log.sync(urls: [a, b])
        log.sources[0].state = .changed; log.sources[1].state = .gone
        let cA = SourceCitation(sourceType: .agencyRoster, url: a), cB = SourceCitation(sourceType: .courtDocket, url: b)
        XCTAssertEqual(log.worstFlag(for: [cA]), .changed)
        XCTAssertEqual(log.worstFlag(for: [cA, cB]), .gone)
        XCTAssertNil(log.worstFlag(for: [SourceCitation(sourceType: .foiaRelease)]))
        log.acknowledge(url: a); log.acknowledge(url: b)
        XCTAssertNil(log.worstFlag(for: [cA, cB]))
    }
}
