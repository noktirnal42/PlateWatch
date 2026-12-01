import AccountabilityKit
import PlateKit
import XCTest

/// Website snapshot capture (item 5, 2026-12-01): a confirmed *website* finding gets a PDF snapshot into the vault;
/// nothing is fetched for social findings; offline renderer injected.
@MainActor
final class WebsiteSnapshotTests: XCTestCase {
    private let roster = SourceCitation(sourceType: .agencyRoster, url: URL(string: "https://pd.example.gov/roster"), retrievedAt: Date())

    private final class FakeRenderer: WebsitePDFRendering {
        var urls: [URL] = []
        var pdf: Data = Data("%PDF-1.7 fake snapshot".utf8)
        func pdfData(for url: URL) async throws -> Data { urls.append(url); return pdf }
    }

    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func workspace(withFinding kind: OfficialFinding.Kind = .website, url: String = "https://pd.example.gov/people/jane")
        throws -> (RecordsWorkspace, FakeRenderer, OfficialFinding) {
        let dir = tempDir()
        let ws = RecordsWorkspace(directory: dir)
        let renderer = FakeRenderer()
        ws.websitePDFRenderer = renderer
        let officer = try OfficialProfile(name: "Jane Doe", citations: [roster])
        ws.ledger.profiles.append(officer)
        let f = OfficialFinding(profileID: officer.id, kind: kind, title: "City profile", url: URL(string: url)!,
                                reason: "names her", strength: 0.4, citation: roster, at: Date())
        ws.ledger.findings.append(f)
        return (ws, renderer, f)
    }

    func testConfirmedWebsiteFindingCapturesPDFSnapshotIntoVault() async throws {
        let (ws, renderer, f) = try workspace()
        await ws.confirmFinding(id: f.id)
        // Finding confirmed…
        XCTAssertEqual(ws.ledger.findings.first?.status, .confirmed)
        // …and a PDF snapshot was rendered from the page URL into the vault.
        XCTAssertEqual(renderer.urls, [f.url])
        let snapshot = ws.ledger.artifacts.first { $0.kind == .snapshot }
        let artifact = try XCTUnwrap(snapshot)
        XCTAssertEqual(artifact.profileID, f.profileID)
        XCTAssertEqual(artifact.url, f.url)
        XCTAssertEqual(artifact.citation.url, f.citation.url, "citation preserved")
        XCTAssertTrue(artifact.hasLocalCopy)
        let pwzName = try XCTUnwrap(artifact.localFileName)
        XCTAssertTrue(pwzName.hasSuffix(".pwz"))
        // The vault file round-trips the exact PDF bytes.
        let vaultDir = ws.directory.appendingPathComponent("artifacts", isDirectory: true)
        let stored = try Data(contentsOf: vaultDir.appendingPathComponent(pwzName))
        XCTAssertEqual(try ArtifactCodec.decompress(stored), renderer.pdf)
        // Not duplicated on re-confirm.
        await ws.confirmFinding(id: f.id)
        XCTAssertEqual(ws.ledger.artifacts.filter { $0.kind == .snapshot }.count, 1)
    }

    func testSocialFindingsAreNeverFetchedForSnapshot() async throws {
        let (ws, renderer, f) = try workspace(withFinding: .social, url: "https://x.com/janedoe")
        await ws.confirmFinding(id: f.id)
        XCTAssertEqual(ws.ledger.findings.first?.status, .confirmed, "a person can still confirm a social profile link")
        XCTAssertTrue(renderer.urls.isEmpty, "social profile content is never fetched (LEGAL-ETHICS 2026-12-01 (2))")
        XCTAssertTrue(ws.ledger.artifacts.isEmpty)
    }

    func testNonHTTPSFindingGetsNoSnapshot() async throws {
        let (ws, renderer, f) = try workspace(url: "http://pd.example.gov/people/jane")
        await ws.confirmFinding(id: f.id)
        XCTAssertTrue(renderer.urls.isEmpty, "only https pages are rendered")
        XCTAssertTrue(ws.ledger.artifacts.isEmpty)
    }
}
