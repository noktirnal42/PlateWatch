import AccountabilityKit
import PlateKit
import XCTest

/// Officer file export/import (item 5, 2026-12-01) through the Hub workspace; temp dirs only, the owner's ledger untouched.
@MainActor
final class OfficerFileArchiveHubTests: XCTestCase {
    private let roster = SourceCitation(sourceType: .agencyRoster, url: URL(string: "https://pd.example.gov/roster"), retrievedAt: Date())

    func testExportImportRoundTripThroughWorkspace() async throws {
        let dirA = FileManager.default.temporaryDirectory.appendingPathComponent("wsa-\(UUID().uuidString)")
        let dirB = FileManager.default.temporaryDirectory.appendingPathComponent("wsb-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dirA); try? FileManager.default.removeItem(at: dirB) }
        let a = RecordsWorkspace(directory: dirA)
        let officer = try OfficialProfile(name: "Jane Doe", role: "Patrol Officer", citations: [roster])
        a.ledger.profiles.append(officer)
        a.ledger.findings.append(OfficialFinding(profileID: officer.id, kind: .website, title: "City profile",
                                                 url: URL(string: "https://pd.example.gov/people/jane")!, reason: "names her", strength: 0.4,
                                                 citation: roster, status: .confirmed, at: Date(timeIntervalSince1970: 1)))
        // An artifact with a saved vault copy, stored in A's artifacts folder.
        let vault = ArtifactVault(directory: dirA.appendingPathComponent("artifacts", isDirectory: true),
                                  cacheDirectory: dirA.appendingPathComponent("cache", isDirectory: true))
        let original = Data("exhibit original bytes".utf8)
        let stored = try vault.store(original, originalName: "exhibit.txt")
        var art = OfficialArtifact(profileID: officer.id, kind: .exhibit, title: "Exhibit A",
                                   url: URL(string: "https://courts.example.gov/d/1/ex-a")!, citation: roster, at: Date(timeIntervalSince1970: 2))
        art.recordCopy(fileName: stored.fileName, sha256: stored.sha256, bytes: stored.originalBytes, storedBytes: stored.storedBytes, originalName: "exhibit.txt")
        a.ledger.artifacts.append(art)

        let archiveURL = dirA.appendingPathComponent("jane.pwzofficer")
        try a.exportOfficerFile(id: officer.id, to: archiveURL)
        let originalArchive = try Data(contentsOf: archiveURL)
        XCTAssertEqual(originalArchive.prefix(4), Data("PWZ1".utf8))

        // Re-import into a fresh workspace.
        let b = RecordsWorkspace(directory: dirB)
        try b.importOfficerFile(from: archiveURL)
        XCTAssertEqual(b.ledger.profiles.first { $0.id == officer.id }, officer)
        XCTAssertEqual(b.ledger.findings.filter { $0.profileID == officer.id }.count, 1)
        XCTAssertEqual(b.ledger.artifacts.filter { $0.profileID == officer.id }.count, 1)
        // Vault file restored byte-identically in B.
        let restoredPWZ = try Data(contentsOf: dirB.appendingPathComponent("artifacts").appendingPathComponent(stored.fileName))
        let originalPWZ = try Data(contentsOf: dirA.appendingPathComponent("artifacts").appendingPathComponent(stored.fileName))
        XCTAssertEqual(restoredPWZ, originalPWZ)
        XCTAssertEqual(try ArtifactCodec.decompress(restoredPWZ), original)

        // Re-export from B: byte-identical archive.
        let archiveURL2 = dirB.appendingPathComponent("jane2.pwzofficer")
        try b.exportOfficerFile(id: officer.id, to: archiveURL2)
        XCTAssertEqual(try Data(contentsOf: archiveURL2), originalArchive, "re-import + re-export reproduces byte-identical output")
    }
}
