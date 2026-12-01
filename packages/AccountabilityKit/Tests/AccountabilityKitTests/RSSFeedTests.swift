import XCTest
@testable import AccountabilityKit
import PlateKit

final class RSSFeedTests: XCTestCase {
    private let rss = """
    <?xml version="1.0"?><rss version="2.0"><channel><title>City Records</title>
    <item><title>Fleet &amp;amp; policy release</title><link>https://example.gov/a</link><guid>a-1</guid>
    <pubDate>Fri, 02 Oct 2026 12:00:00 +0000</pubDate>
    <description><![CDATA[<p>New <b>ALPR</b> policy&nbsp;posted.</p>]]></description></item>
    <item><title>Bad link</title><link>javascript:alert(1)</link></item>
    </channel></rss>
    """
    private let atom = """
    <feed xmlns="http://www.w3.org/2005/Atom"><title>Court News</title>
    <entry><title>Docket update</title><id>urn:1</id><link rel="alternate" href="https://example.org/d1"/>
    <updated>2026-10-03T10:00:00Z</updated><summary>Hearing set.</summary><author><name>Clerk</name></author></entry></feed>
    """

    func testParsesRSSAndStripsMarkup() throws {
        let f = try RSSParser.parse(Data(rss.utf8))
        XCTAssertEqual(f.title, "City Records")
        XCTAssertEqual(f.entries.count, 2)
        XCTAssertEqual(f.entries[0].summary, "New ALPR policy posted.")
        XCTAssertEqual(f.entries[0].link?.absoluteString, "https://example.gov/a")
        XCTAssertNotNil(f.entries[0].publishedAt)
        XCTAssertNil(f.entries[1].link, "javascript: links are dropped")
    }

    func testParsesAtom() throws {
        let f = try RSSParser.parse(Data(atom.utf8))
        XCTAssertEqual(f.title, "Court News")
        XCTAssertEqual(f.entries.first?.link?.absoluteString, "https://example.org/d1")
        XCTAssertEqual(f.entries.first?.author, "Clerk")
        XCTAssertNotNil(f.entries.first?.publishedAt)
    }

    func testRejectsNonFeeds() {
        XCTAssertThrowsError(try RSSParser.parse(Data("<html><body>hi</body></html>".utf8)))
        XCTAssertThrowsError(try RSSParser.parse(Data(count: RSSParser.maxBytes + 1)))
    }

    func testSubscribeRules() throws {
        var lib = RSSLibrary()
        XCTAssertThrowsError(try lib.subscribe(url: URL(string: "http://example.gov/feed")!)) { XCTAssertEqual($0 as? RSSLibrary.AddError, .insecure) }
        XCTAssertThrowsError(try lib.subscribe(url: URL(string: "file:///etc/passwd")!))
        try lib.subscribe(url: URL(string: "https://example.gov/feed")!)
        XCTAssertThrowsError(try lib.subscribe(url: URL(string: "https://example.gov/feed")!)) { XCTAssertEqual($0 as? RSSLibrary.AddError, .duplicate) }
    }

    func testMergeDedupesAndKeepsFlags() throws {
        var lib = RSSLibrary()
        let sub = try lib.subscribe(url: URL(string: "https://example.gov/feed")!)
        let parsed = try RSSParser.parse(Data(rss.utf8))
        XCTAssertEqual(lib.merge(parsed, into: sub.id), 2)
        lib.toggleStar(lib.items[0].id)
        lib.markAllRead()
        XCTAssertEqual(lib.merge(parsed, into: sub.id), 0)
        XCTAssertEqual(lib.items.count, 2)
        XCTAssertTrue(lib.items.allSatisfy(\.isRead))
        XCTAssertEqual(lib.visible(filter: .starred).count, 1)
        XCTAssertEqual(lib.unreadCount(), 0)
        XCTAssertEqual(lib.subscriptions[0].title, "City Records", "host-placeholder title adopts the feed's title")
    }

    func testSearchAndOrdering() throws {
        var lib = RSSLibrary()
        let a = try lib.subscribe(url: URL(string: "https://a.example/feed")!)
        let b = try lib.subscribe(url: URL(string: "https://b.example/feed")!)
        lib.merge(try RSSParser.parse(Data(rss.utf8)), into: a.id, at: Date(timeIntervalSince1970: 0))
        lib.merge(try RSSParser.parse(Data(atom.utf8)), into: b.id)
        XCTAssertEqual(lib.visible().first?.title, "Docket update", "newest first")
        XCTAssertEqual(lib.visible(query: "alpr").count, 1)
        XCTAssertEqual(lib.visible(feed: b.id).count, 1)
        lib.unsubscribe(a.id)
        XCTAssertEqual(lib.items.count, 1)
    }

    func testTrimKeepsStarred() throws {
        var lib = RSSLibrary()
        let sub = try lib.subscribe(url: URL(string: "https://a.example/feed")!)
        let entries = (0..<(RSSLibrary.maxItemsPerFeed + 5)).map {
            ParsedFeed.Entry(guid: "g\($0)", title: "t\($0)", link: nil, summary: "",
                             author: nil, publishedAt: Date(timeIntervalSince1970: Double($0)))
        }
        lib.merge(ParsedFeed(title: "x", entries: entries), into: sub.id)
        XCTAssertEqual(lib.items.count, RSSLibrary.maxItemsPerFeed)
        XCTAssertFalse(lib.items.contains { $0.title == "t0" })
    }

    func testCandidateIsPendingAndCited() throws {
        var lib = RSSLibrary()
        let sub = try lib.subscribe(url: URL(string: "https://a.example/feed")!)
        lib.merge(try RSSParser.parse(Data(rss.utf8)), into: sub.id)
        let item = lib.items.first { $0.link != nil }!
        let c = lib.candidate(for: item, feedTitle: "City Records")
        XCTAssertEqual(c.review, .pending)
        XCTAssertEqual(c.kind, .news)
        XCTAssertEqual(c.citation.sourceType, .newsReport)
        XCTAssertEqual(c.citation.url, item.link)
        XCTAssertNotNil(c.citation.excerptHashSHA256)
        var ledger = RecordsLedger()
        XCTAssertEqual(ledger.add([c]), 1)
        XCTAssertEqual(ledger.add([lib.candidate(for: item, feedTitle: "City Records")]), 0, "re-saving is deduplicated")
    }

    func testOPMLRoundTrip() throws {
        var lib = RSSLibrary()
        try lib.subscribe(title: "A & B", url: URL(string: "https://a.example/feed?x=1&y=2")!)
        let parsed = OPML.parse(Data(OPML.export(lib.subscriptions).utf8))
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].title, "A & B")
        XCTAssertEqual(parsed[0].url.absoluteString, "https://a.example/feed?x=1&y=2")
    }

    func testFetcherRefusesHTTPAndBadStatus() async {
        struct F: HTTPFetching { let status: Int; func fetch(_ r: URLRequest) async throws -> (data: Data, status: Int) { (Data(), status) } }
        do { _ = try await RSSFetcher(fetcher: F(status: 200)).fetch(URL(string: "http://x.example/f")!); XCTFail() }
        catch { XCTAssertEqual(error as? RSSFetcher.FetchError, .insecure) }
        do { _ = try await RSSFetcher(fetcher: F(status: 404)).fetch(URL(string: "https://x.example/f")!); XCTFail() }
        catch { XCTAssertEqual(error as? RSSFetcher.FetchError, .http(404)) }
    }

    func testGroups() throws {
        var lib = RSSLibrary()
        let a = try lib.subscribe(url: URL(string: "https://a.example/feed")!, group: "Courts")
        let b = try lib.subscribe(url: URL(string: "https://b.example/feed")!)
        lib.merge(try RSSParser.parse(Data(rss.utf8)), into: a.id)
        lib.merge(try RSSParser.parse(Data(atom.utf8)), into: b.id)
        XCTAssertEqual(lib.groups, ["Courts"])
        XCTAssertEqual(lib.visible(group: "Courts").count, 2)
        XCTAssertEqual(lib.unreadCount(inGroup: "Courts"), 2)
        lib.setGroup("  Agencies ", for: b.id)
        XCTAssertEqual(lib.groups, ["Agencies", "Courts"])
        lib.markAllRead(inGroup: "Agencies")
        XCTAssertEqual(lib.unreadCount(), 2, "only the Agencies feed was marked")
        XCTAssertEqual(lib.visible(group: "Nope").count, 0)
    }

    func testCatalogueIsHTTPSAndUnique() {
        XCTAssertFalse(RSSSuggestion.catalogue.isEmpty)
        XCTAssertTrue(RSSSuggestion.catalogue.allSatisfy { $0.url.scheme == "https" && !$0.publisher.isEmpty && !$0.group.isEmpty })
        XCTAssertEqual(Set(RSSSuggestion.catalogue.map(\.id)).count, RSSSuggestion.catalogue.count)
        var lib = RSSLibrary()
        XCTAssertNoThrow(try lib.subscribe(title: RSSSuggestion.catalogue[0].title, url: RSSSuggestion.catalogue[0].url, group: RSSSuggestion.catalogue[0].group))
    }

    // MARK: conditional GET and backoff

    private struct HeaderFetcher: HTTPFetching {
        let status: Int
        let body: Data
        let headers: [String: String]
        let seen: SeenRequests
        func fetch(_ request: URLRequest) async throws -> (data: Data, status: Int) { (body, status) }
        func fetchResponse(_ request: URLRequest) async throws -> HTTPFetchResponse {
            seen.add(request)
            return HTTPFetchResponse(data: body, status: status, headers: headers)
        }
    }
    private final class SeenRequests: @unchecked Sendable {
        private let lock = NSLock(); private var all: [URLRequest] = []
        func add(_ r: URLRequest) { lock.lock(); all.append(r); lock.unlock() }
        var last: URLRequest? { lock.lock(); defer { lock.unlock() }; return all.last }
    }

    func testConditionalFetchSendsValidatorsAndReadsNewOnes() async throws {
        let seen = SeenRequests()
        let fetcher = RSSFetcher(fetcher: HeaderFetcher(status: 200, body: Data(rss.utf8),
                                                        headers: ["etag": "\"v2\"", "last-modified": "Sat, 03 Oct 2026 00:00:00 GMT"], seen: seen))
        let result = try await fetcher.fetchIfChanged(URL(string: "https://x.example/f")!, etag: "\"v1\"", lastModified: "Fri, 02 Oct 2026 00:00:00 GMT")
        guard case .updated(let feed, let etag, let modified) = result else { return XCTFail() }
        XCTAssertEqual(feed.entries.count, 2)
        XCTAssertEqual(etag, "\"v2\""); XCTAssertEqual(modified, "Sat, 03 Oct 2026 00:00:00 GMT")
        XCTAssertEqual(seen.last?.value(forHTTPHeaderField: "If-None-Match"), "\"v1\"")
        XCTAssertEqual(seen.last?.value(forHTTPHeaderField: "If-Modified-Since"), "Fri, 02 Oct 2026 00:00:00 GMT")
    }

    func testNotModifiedIsNotAnErrorAndOtherStatusesAre() async throws {
        let seen = SeenRequests()
        let url = URL(string: "https://x.example/f")!
        let ok = try await RSSFetcher(fetcher: HeaderFetcher(status: 304, body: Data(), headers: [:], seen: seen))
            .fetchIfChanged(url, etag: "e", lastModified: nil)
        if case .notModified = ok {} else { XCTFail() }
        do { _ = try await RSSFetcher(fetcher: HeaderFetcher(status: 503, body: Data(), headers: [:], seen: seen)).fetchIfChanged(url, etag: nil, lastModified: nil); XCTFail() }
        catch { XCTAssertEqual(error as? RSSFetcher.FetchError, .http(503)) }
    }

    func testBackoffDoublesCapsAndResetsOnSuccess() throws {
        XCTAssertEqual(RSSSubscription.backoff(afterFailures: 1), 15 * 60)
        XCTAssertEqual(RSSSubscription.backoff(afterFailures: 2), 30 * 60)
        XCTAssertEqual(RSSSubscription.backoff(afterFailures: 20), 6 * 3600)
        var lib = RSSLibrary()
        let sub = try lib.subscribe(url: URL(string: "https://a.example/feed")!)
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        lib.recordFailure("HTTP 500", for: sub.id, at: t0)
        lib.recordFailure("HTTP 500", for: sub.id, at: t0)
        XCTAssertEqual(lib.subscriptions[0].consecutiveFailures, 2)
        XCTAssertFalse(lib.isDueForAutomaticRefresh(sub.id, now: t0.addingTimeInterval(60)), "still backing off")
        XCTAssertTrue(lib.isDueForAutomaticRefresh(sub.id, now: t0.addingTimeInterval(31 * 60)))
        lib.recordNotModified(for: sub.id, at: t0)
        XCTAssertEqual(lib.subscriptions[0].consecutiveFailures, 0)
        XCTAssertNil(lib.subscriptions[0].lastError)
        XCTAssertTrue(lib.isDueForAutomaticRefresh(sub.id, now: t0))
    }

    func testOldSavedSubscriptionsStillDecode() throws {
        let json = """
        {"id":"\(UUID().uuidString)","title":"Old","url":"https://a.example/feed","addedAt":"2026-10-01T00:00:00Z","group":"Courts"}
        """
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let sub = try decoder.decode(RSSSubscription.self, from: Data(json.utf8))
        XCTAssertEqual(sub.group, "Courts"); XCTAssertEqual(sub.consecutiveFailures, 0); XCTAssertNil(sub.etag)
    }

    func testSuggestionUsageNoteDoesNotClaimALicence() {
        XCTAssertTrue(RSSSuggestion.catalogue.allSatisfy { $0.usage.contains("never re-hosted") && $0.usage.contains("terms") })
    }

    func testToleratesBlankLinesAndBOMBeforeTheXMLDeclaration() throws {
        let sloppy = "\n\n" + rss
        XCTAssertEqual(try RSSParser.parse(Data(sloppy.utf8)).entries.count, 2)
        let bom = Data([0xEF, 0xBB, 0xBF]) + Data(rss.utf8)
        XCTAssertEqual(try RSSParser.parse(bom).entries.count, 2)
        XCTAssertThrowsError(try RSSParser.parse(Data("   ".utf8)))
    }
}
