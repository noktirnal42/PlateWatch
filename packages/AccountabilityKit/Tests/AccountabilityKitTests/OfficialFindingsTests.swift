import XCTest
@testable import AccountabilityKit
import PlateKit

private final class RouteFetcher: HTTPFetching, @unchecked Sendable {
    var routes: [(match: String, body: String)] = []; var requests: [URLRequest] = []
    func fetch(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        requests.append(request)
        let url = request.url!.absoluteString
        guard let r = routes.first(where: { url.contains($0.match) }) else { return (Data("{}".utf8), 404) }
        return (Data(r.body.utf8), 200)
    }
}

final class OfficialFindingsTests: XCTestCase {
    private let cite = SourceCitation(sourceType: .agencyRoster, url: URL(string: "https://pd.example.gov/staff"))
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func jane() throws -> OfficialProfile { try OfficialProfile(name: "Jane Q. Doe", role: "Chief of Police", citations: [cite]) }

    private let searchHit = #"{"query":{"search":[{"title":"Jane Doe (police officer)","pageid":7,"snippet":"Jane Doe is an American <span class=\"searchmatch\">police</span> chief of Springfield."},{"title":"Jane Doe (actress)","pageid":8,"snippet":"Jane Doe is an actress."},{"title":"Springfield Police Department","pageid":9,"snippet":"The department employs Jane Doe as chief."}]}}"#
    private let pageInfo = #"{"query":{"pages":{"7":{"title":"Jane Doe (police officer)","fullurl":"https://en.wikipedia.org/wiki/Jane_Doe_(police_officer)","original":{"source":"https://upload.wikimedia.org/wikipedia/commons/a/ab/Jane_Doe.jpg"},"pageimage":"Jane_Doe.jpg"}}}}"#
    private let deptInfo = #"{"query":{"pages":{"9":{"title":"Springfield Police Department","fullurl":"https://en.wikipedia.org/wiki/Springfield_Police_Department"}}}}"#
    private let fileInfo = #"{"query":{"pages":{"1":{"title":"File:Jane_Doe.jpg","imageinfo":[{"descriptionurl":"https://commons.wikimedia.org/wiki/File:Jane_Doe.jpg","extmetadata":{"LicenseShortName":{"value":"CC BY-SA 4.0"}}}]}}}}"#

    func testWikipediaProviderKeepsOnlyQualifiedPagesAndFindsTheLicensedPhoto() async throws {
        let f = RouteFetcher()
        f.routes = [("list=search", searchHit), ("prop=pageimages", pageInfo), ("commons.wikimedia.org", fileInfo)]
        let found = try await WikipediaProvider(fetcher: f).findings(for: try jane(), now: now)
        // Qualified: the police-officer article (full name in title + police context) and the department page (name + context in snippet).
        // Dropped: the actress (no police context).
        XCTAssertEqual(Set(found.filter { $0.kind == .website }.map(\.title)), ["Jane Doe (police officer)", "Springfield Police Department"])
        let photo = try XCTUnwrap(found.first { $0.kind == .photo })
        XCTAssertEqual(photo.license, "CC BY-SA 4.0")
        XCTAssertEqual(photo.imageURL?.host, "upload.wikimedia.org")
        XCTAssertEqual(photo.citation.url?.host, "commons.wikimedia.org", "the photo is cited to its Commons file page")
        XCTAssertTrue(found.allSatisfy { $0.status == .unverified && $0.strength <= OfficialFinding.ceiling })
        XCTAssertTrue(f.requests.allSatisfy { $0.url?.scheme == "https" && ["en.wikipedia.org", "commons.wikimedia.org"].contains($0.url?.host ?? "") }, "only these two hosts are contacted")
        XCTAssertTrue(f.requests.first!.url!.absoluteString.lowercased().contains("%22jane%20doe%22"), "searches the quoted name without the middle initial")
    }

    func testBraveProviderNeedsAKeyAndFiltersToNameMatches() async throws {
        let body = #"{"web":{"results":[{"title":"Chief Jane Doe | Springfield PD","url":"https://springfield.gov/police/chief","description":"Meet Jane Doe, Chief of Police."},{"title":"Jane Doe recipes","url":"https://food.example.com/jane","description":"cooking"},{"title":"Chief Jane Doe","url":"http://insecure.example.com/x","description":"Jane Doe police"}]}}"#
        let f = RouteFetcher(); f.routes = [("api.search.brave.com", body)]
        let none = try await BraveSearchProvider(fetcher: f, apiKey: nil).findings(for: try jane(), now: now)
        XCTAssertTrue(none.isEmpty); XCTAssertTrue(f.requests.isEmpty, "no key, no request")
        let found = try await BraveSearchProvider(fetcher: f, apiKey: "KEY123").findings(for: try jane(), now: now)
        XCTAssertEqual(found.map(\.title), ["Chief Jane Doe | Springfield PD"], "off-topic and non-https results are dropped")
        XCTAssertEqual(found[0].citation.sourceType, .officialPost, ".gov host is an official publication")
        XCTAssertEqual(f.requests[0].value(forHTTPHeaderField: "X-Subscription-Token"), "KEY123")
    }

    func testFindingsAreDedupedKeptUnverifiedAndConfirmOnlyOnAHumanDecision() async throws {
        var ledger = RecordsLedger()
        let p = try ledger.addProfile(name: "Jane Q. Doe", role: "Chief of Police", citation: cite)
        let f = RouteFetcher()
        f.routes = [("list=search", searchHit), ("Springfield", deptInfo), ("prop=pageimages", pageInfo), ("commons.wikimedia.org", fileInfo)]
        let r = OfficialFindingsResearcher(providers: [WikipediaProvider(fetcher: f)])
        let first = try await r.research(p, ledger: &ledger, now: now)
        XCTAssertEqual(first.added, 3)
        XCTAssertTrue(ledger.profiles[0].photos.isEmpty, "nothing is attached to the profile automatically")
        XCTAssertEqual(ledger.profiles[0].citations.count, 1)
        let again = try await r.research(p, ledger: &ledger, now: now.addingTimeInterval(1))
        XCTAssertEqual(again.added, 0); XCTAssertEqual(ledger.findings.count, 3)

        let photo = ledger.findings.first { $0.kind == .photo }!, site = ledger.findings.first { $0.kind == .website }!
        try ledger.confirmFinding(id: photo.id)
        XCTAssertEqual(ledger.profiles[0].photos.count, 1); XCTAssertEqual(ledger.profiles[0].photos[0].citation.url?.host, "commons.wikimedia.org")
        try ledger.confirmFinding(id: site.id)
        XCTAssertEqual(ledger.profiles[0].citations.count, 2)
        try ledger.confirmFinding(id: photo.id)   // idempotent
        XCTAssertEqual(ledger.profiles[0].photos.count, 1)

        let other = ledger.findings.first { $0.status == .unverified }!
        try ledger.dismissFinding(id: other.id)
        _ = try await r.research(p, ledger: &ledger, now: now.addingTimeInterval(2))
        XCTAssertEqual(ledger.findings.filter { $0.id == other.id }.first?.status, .dismissed, "a dismissed finding is not re-proposed")
        XCTAssertEqual(ledger.findings.count, 3)
        XCTAssertEqual(ledger.unverifiedFindings(for: p.id).count, 0)
    }

    func testRemovingAnOfficialRemovesTheirFindingsAndLeads() async throws {
        var ledger = RecordsLedger()
        let p = try ledger.addProfile(name: "Jane Q. Doe", role: "Chief", citation: cite)
        ledger.findings.append(OfficialFinding(profileID: p.id, kind: .website, title: "x", url: URL(string: "https://a.example.gov/x")!,
                                               reason: "r", strength: 0.2, citation: cite, at: now))
        ledger.removeProfile(id: p.id)
        XCTAssertTrue(ledger.findings.isEmpty)
    }

    func testNewsProvidersFindNameMatchesFromGDELTAndTheLocalFeedLibrary() async throws {
        let gdelt = #"{"articles":[{"url":"https://www.ksat.com/news/chief-doe","title":"Chief Jane Doe announces retirement","domain":"ksat.com","seendate":"20261101T120000Z"},{"url":"https://blog.example.net/x","title":"Local roundup","domain":"blog.example.net","seendate":"20261102T120000Z"},{"url":"http://insecure.example.com/a","title":"Jane Doe police","domain":"insecure.example.com"}]}"#
        let f = RouteFetcher(); f.routes = [("api.gdeltproject.org", gdelt)]
        let found = try await GDELTNewsProvider(fetcher: f).findings(for: try jane(), now: now)
        XCTAssertEqual(found.count, 2, "https only")
        XCTAssertGreaterThan(found.first { $0.title.contains("Chief Jane Doe") }!.strength, found.first { $0.title == "Local roundup" }!.strength, "name in the headline is stronger")
        XCTAssertTrue(found.allSatisfy { $0.citation.sourceType == .newsReport && $0.status == .unverified })
        XCTAssertEqual(f.requests[0].url?.host, "api.gdeltproject.org")

        let feedID = UUID()
        let items = [RSSItem(id: "1", feedID: feedID, title: "Springfield chief Jane Doe sworn in", link: URL(string: "https://paper.example.com/a"), summary: "", author: nil, publishedAt: nil, fetchedAt: now),
                     RSSItem(id: "2", feedID: feedID, title: "Weather", link: URL(string: "https://paper.example.com/w"), summary: "Sunny with Jane Doe, police chief, mentioned", author: nil, publishedAt: nil, fetchedAt: now),
                     RSSItem(id: "3", feedID: feedID, title: "Unrelated", link: URL(string: "https://paper.example.com/u"), summary: "nothing", author: nil, publishedAt: nil, fetchedAt: now)]
        let local = try await LocalNewsProvider(items: items).findings(for: try jane(), now: now)
        XCTAssertEqual(Set(local.map(\.url.lastPathComponent)), ["a", "w"])
    }

    private struct Failing: FindingProvider {
        let name = "Failing source"
        func findings(for profile: OfficialProfile, now: Date) async throws -> [OfficialFinding] { throw CourtClientError.http(429) }
    }

    func testAFailingSourceIsReportedAndDoesNotStopTheOthers() async throws {
        var ledger = RecordsLedger()
        let p = try ledger.addProfile(name: "Jane Q. Doe", role: "Chief of Police", citation: cite)
        let feed = [RSSItem(id: "1", feedID: UUID(), title: "Chief Jane Doe sworn in", link: URL(string: "https://paper.example.com/a"), summary: "", author: nil, publishedAt: nil, fetchedAt: now)]
        let r = try await OfficialFindingsResearcher(providers: [Failing(), LocalNewsProvider(items: feed)]).research(p, ledger: &ledger, now: now)
        XCTAssertEqual(r.added, 1); XCTAssertEqual(r.failures, ["Failing source: HTTP 429"])
    }

    func testGDELTRequestsAreSpacedByTheirPublishedLimit() async throws {
        let f = RouteFetcher(); f.routes = [("api.gdeltproject.org", #"{"articles":[]}"#)]
        let provider = GDELTNewsProvider(fetcher: f, minimumInterval: 0.3)
        let start = Date()
        _ = try await provider.findings(for: try jane(), now: now)
        _ = try await provider.findings(for: try jane(), now: now)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.3, "the second call waited")
        XCTAssertEqual(GDELTNewsProvider.defaultMinimumInterval, 5.5, "GDELT asks for one request every 5 seconds")
    }

    func testSocialSearchKeepsOnlyOfficialCapacityPublicProfilesAndNeedsAKey() async throws {
        let body = #"{"web":{"results":[{"title":"Chief Jane Doe (@ChiefDoe) / X","url":"https://x.com/ChiefDoe","description":"Chief of Police, Springfield Police Department. Official account."},{"title":"Jane Doe | Facebook","url":"https://www.facebook.com/jane.doe.1234","description":"Jane Doe is on Facebook. Photos, family, birthday party."},{"title":"Jane Doe - Chief of Police - Springfield PD | LinkedIn","url":"https://www.linkedin.com/in/jane-doe-police","description":"Chief of Police at Springfield Police Department"},{"title":"Springfield Police (@SpringfieldPD) / X","url":"https://x.com/SpringfieldPD","description":"Official account of the Springfield Police Department."},{"title":"Chief Jane Doe on a blog","url":"https://blog.example.com/post","description":"Jane Doe police"}]}}"#
        let f = RouteFetcher(); f.routes = [("api.search.brave.com", body)]
        let none = try await SocialProfileProvider(fetcher: f, apiKey: nil).findings(for: try jane(), now: now)
        XCTAssertTrue(none.isEmpty)
        XCTAssertTrue(f.requests.isEmpty, "no key, no request")
        let found = try await SocialProfileProvider(fetcher: f, apiKey: "KEY123").findings(for: try jane(), now: now)
        XCTAssertEqual(Set(found.map(\.url.host!)), ["x.com", "www.linkedin.com"], "the personal Facebook page, the department's own account and a blog are dropped")
        XCTAssertTrue(found.allSatisfy { $0.kind == .social && $0.status == .unverified && $0.strength <= 0.3 })
        XCTAssertTrue(found.allSatisfy { $0.reason.contains("official") }, "every finding says why it was kept")
        let q = f.requests.first!.url!.absoluteString.lowercased()
        XCTAssertTrue(q.contains("site%3ax.com") || q.contains("site:x.com") || q.contains("site%3a"), "restricted to social platforms")
        // Confirming a social profile files it with the profile's citations; never a photo or content copy.
        var ledger = RecordsLedger()
        let p = try ledger.addProfile(name: "Jane Q. Doe", role: "Chief of Police", citation: cite)
        ledger.findings = found.map { var x = $0; x.profileID = p.id; return x }
        try ledger.confirmFinding(id: ledger.findings[0].id)
        XCTAssertEqual(ledger.profiles[0].citations.count, 2); XCTAssertTrue(ledger.profiles[0].photos.isEmpty)
    }
}
