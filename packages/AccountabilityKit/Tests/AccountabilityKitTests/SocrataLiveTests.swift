import XCTest
@testable import AccountabilityKit

/// Opt-in: talks to a real Socrata portal with a real app token. Run with
/// `PLATEWATCH_SOCRATA_TOKEN=… swift test --filter SocrataLiveTests`. The token is read from the environment only and is never printed.
final class SocrataLiveTests: XCTestCase {
    func testPortalAcceptsTheTokenOnARosterRequest() async throws {
        guard let token = ProcessInfo.processInfo.environment["PLATEWATCH_SOCRATA_TOKEN"], !token.isEmpty else {
            throw XCTSkip("set PLATEWATCH_SOCRATA_TOKEN to run the live Socrata check")
        }
        XCTAssertTrue(SocrataAppToken.isValid(token), "the stored value does not look like an app token")
        let source = RosterCatalog.source(id: "seattle-pd")!
        let fetcher = RosterFetcher(appToken: token)
        let request = fetcher.request(source, select: source.requestedFields.joined(separator: ","), whereClause: source.filter, limit: 1)
        XCTAssertEqual(request.value(forHTTPHeaderField: SocrataAppToken.headerName), token, "the header is attached")
        let (data, status) = try await URLSessionFetcher().fetch(request)
        XCTAssertEqual(status, 200, "the portal did not answer the request cleanly")
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(rows.count, 1)

        // Observed 2026-12-01: this endpoint answers 200 for a wrong token too, so 200 shows the request works with the header
        // attached — not that Socrata recognised the token. Recognition only shows up as throttling behaviour (429) under load.
        var bad = request
        bad.setValue("notarealtoken0000000000", forHTTPHeaderField: SocrataAppToken.headerName)
        let (_, badStatus) = try await URLSessionFetcher().fetch(bad)
        print("socrata live: valid token → \(status), wrong token → \(badStatus)")
    }
}
