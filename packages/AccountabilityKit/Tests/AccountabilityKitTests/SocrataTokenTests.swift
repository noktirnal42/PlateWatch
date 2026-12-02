import XCTest
@testable import AccountabilityKit

private final class TokenRecorder: HTTPFetching, @unchecked Sendable {
    var requests: [URLRequest] = []
    func fetch(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        requests.append(request)
        return (Data("[]".utf8), 200)
    }
}

final class SocrataTokenTests: XCTestCase {
    private func req(_ s: String) -> URLRequest { URLRequest(url: URL(string: s)!) }

    func testHeaderIsSetOnlyForValidTokensOnSocrataStyleHttpsRequests() {
        let ok = SocrataAppToken.apply("AbC123xyz890", to: req("https://data.example.gov/resource/abcd-1234.json"))
        XCTAssertEqual(ok.value(forHTTPHeaderField: "X-App-Token"), "AbC123xyz890")
        // Surrounding whitespace from a paste is tolerated.
        XCTAssertEqual(SocrataAppToken.apply(" AbC123xyz890\n", to: req("https://data.example.gov/api/views/abcd-1234.json"))
            .value(forHTTPHeaderField: "X-App-Token"), "AbC123xyz890")
        for bad in [nil, "", "short", "has space inside1", "evil\r\nX-Other: 1", "tok;en12345", String(repeating: "a", count: 65)] as [String?] {
            XCTAssertNil(SocrataAppToken.apply(bad, to: req("https://data.example.gov/resource/abcd-1234.json"))
                .value(forHTTPHeaderField: "X-App-Token"), "\(bad ?? "nil")")
        }
    }

    func testTokenNeverGoesToPlainHttpOrNonDataEndpoints() {
        let t = "AbC123xyz890"
        XCTAssertNil(SocrataAppToken.apply(t, to: req("http://data.example.gov/resource/abcd-1234.json")).value(forHTTPHeaderField: "X-App-Token"))
        XCTAssertNil(SocrataAppToken.apply(t, to: req("https://cctv.example.gov/images/cam1.jpg")).value(forHTTPHeaderField: "X-App-Token"),
                     "image hosts and arbitrary paths never receive it")
    }

    func testRosterFetcherSendsTheTokenOnEveryPageAndNothingWithout() async throws {
        let source = RosterCatalog.source(id: "seattle-pd")!
        let withToken = TokenRecorder()
        _ = try await RosterFetcher(fetcher: withToken, appToken: "AbC123xyz890", pause: {}).fetch(source)
        XCTAssertFalse(withToken.requests.isEmpty)
        XCTAssertTrue(withToken.requests.allSatisfy { $0.value(forHTTPHeaderField: "X-App-Token") == "AbC123xyz890" })
        let without = TokenRecorder()
        _ = try await RosterFetcher(fetcher: without, pause: {}).fetch(source)
        XCTAssertTrue(without.requests.allSatisfy { $0.value(forHTTPHeaderField: "X-App-Token") == nil }, "the token is optional")
    }

    func testThrottlingIsReportedAsAnActionableStatus() async {
        struct Throttled: HTTPFetching { func fetch(_ r: URLRequest) async throws -> (data: Data, status: Int) { (Data(), 429) } }
        let source = RosterCatalog.source(id: "seattle-pd")!
        do { _ = try await RosterFetcher(fetcher: Throttled(), pause: {}).fetch(source); XCTFail() }
        catch {
            XCTAssertEqual(error as? RosterFetcher.FetchError, .http(429))
            XCTAssertTrue(SocrataAppToken.isThrottle(status: 429))
            XCTAssertFalse(SocrataAppToken.isThrottle(status: 500))
        }
    }
}
