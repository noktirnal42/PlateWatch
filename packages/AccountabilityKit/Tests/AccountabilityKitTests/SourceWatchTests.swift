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
