import XCTest
import PlateKit
@testable import AccountabilityKit

final class OfficerFileArchiveTests: XCTestCase {
    private let roster = SourceCitation(sourceType: .agencyRoster, url: URL(string: "https://pd.example.gov/roster"), retrievedAt: Date(timeIntervalSince1970: 1_700_000_000))

    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pwarchive-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Builds a ledger with one officer, findings, artifacts (one with a saved vault copy), and a real `.pwz` in a vault folder.
    private func fixture() throws -> (ledger: RecordsLedger, vault: URL, profileID: OfficialProfile.ID, originalPWZ: Data) {
        let dir = tempDir()
        let vault = dir.appendingPathComponent("artifacts", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        let officer = try OfficialProfile(name: "Jane Doe", role: "Patrol Officer", citations: [roster], status: .active)
        let original = Data("original exhibit bytes \u{1F693}".utf8)
        let stored = try ArtifactVault(directory: vault, cacheDirectory: dir.appendingPathComponent("cache")).store(original, originalName: "exhibit.txt")
        let originalPWZ = try Data(contentsOf: vault.appendingPathComponent(stored.fileName))
        var artifact = OfficialArtifact(profileID: officer.id, kind: .exhibit, title: "Exhibit A",
                                        url: URL(string: "https://courts.example.gov/d/1/exhibit-a")!, citation: roster, at: Date(timeIntervalSince1970: 1_700_000_500))
        artifact.recordCopy(fileName: stored.fileName, sha256: stored.sha256, bytes: stored.originalBytes, storedBytes: stored.storedBytes, originalName: "exhibit.txt")
        let linkOnly = OfficialArtifact(profileID: officer.id, kind: .document, title: "Docket", url: URL(string: "https://courts.example.gov/d/1")!,
                                        citation: SourceCitation(sourceType: .courtDocket, retrievedAt: Date(timeIntervalSince1970: 1_700_000_600)), at: Date(timeIntervalSince1970: 1_700_000_600))
        let finding = OfficialFinding(profileID: officer.id, kind: .website, title: "City profile", url: URL(string: "https://pd.example.gov/people/jane")!,
                                      reason: "names her with her role", strength: 0.4, citation: roster, status: .confirmed, at: Date(timeIntervalSince1970: 1_700_000_700))
        let otherFinding = OfficialFinding(profileID: UUID(), kind: .photo, title: "x", url: URL(string: "https://x.example/y")!,
                                           reason: "not her", strength: 0.1, citation: roster, at: Date(timeIntervalSince1970: 1_700_000_800))
        var ledger = RecordsLedger(profiles: [officer])
        ledger.findings = [finding, otherFinding]
        ledger.artifacts = [artifact, linkOnly]
        return (ledger, vault, officer.id, originalPWZ)
    }

    // MARK: Round trip, byte-identical

    func testExportReimportReexportIsByteIdentical() throws {
        let (ledger, vault, profileID, originalPWZ) = try fixture()
        defer { try? FileManager.default.removeItem(at: vault.deletingLastPathComponent()) }

        let archive = try OfficerFileArchive.export(profileID: profileID, ledger: ledger, vaultDirectory: vault)
        // Single compressed container, integrity-checked.
        XCTAssertEqual(archive.prefix(4), Data("PWZ1".utf8))

        // Re-import into an empty ledger + empty vault directory.
        let restoredVault = tempDir()
        defer { try? FileManager.default.removeItem(at: restoredVault) }
        var restored = RecordsLedger()
        let contents = try OfficerFileArchive.reimport(archive: archive, into: &restored, vaultDirectory: restoredVault)

        // Restored data matches.
        XCTAssertEqual(restored.profiles.first { $0.id == profileID }, ledger.profiles.first { $0.id == profileID })
        XCTAssertEqual(restored.findings.filter { $0.profileID == profileID }.sorted { $0.id.uuidString < $1.id.uuidString },
                       ledger.findings.filter { $0.profileID == profileID }.sorted { $0.id.uuidString < $1.id.uuidString })
        XCTAssertEqual(restored.artifacts.filter { $0.profileID == profileID }.sorted { $0.id.uuidString < $1.id.uuidString },
                       ledger.artifacts.filter { $0.profileID == profileID }.sorted { $0.id.uuidString < $1.id.uuidString })
        XCTAssertEqual(contents.format, OfficerFileArchive.format)
        XCTAssertEqual(contents.version, OfficerFileArchive.version)

        // Vault .pwz file restored byte-identically, and its original content loads back.
        XCTAssertEqual(contents.vaultFiles.count, 1, "only artifacts with a saved local copy contribute vault files")
        let restoredPWZ = try Data(contentsOf: restoredVault.appendingPathComponent(contents.vaultFiles[0].fileName))
        XCTAssertEqual(restoredPWZ, originalPWZ, "vault .pwz bytes re-imported byte-identically")
        XCTAssertEqual(restoredPWZ, contents.vaultFiles[0].data)
        let roundTripped = try ArtifactCodec.decompress(restoredPWZ)
        XCTAssertEqual(roundTripped, Data("original exhibit bytes \u{1F693}".utf8))
        XCTAssertEqual(contents.vaultFiles[0].fileName, contents.vaultFiles[0].sha256 + ".pwz")

        // Re-export from the restored state: byte-identical archive.
        let reexport = try OfficerFileArchive.export(profileID: profileID, ledger: restored, vaultDirectory: restoredVault)
        XCTAssertEqual(reexport, archive, "re-import + re-export reproduces byte-identical output")
    }

    func testExportIsDeterministic() throws {
        let (ledger, vault, profileID, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: vault.deletingLastPathComponent()) }
        let a = try OfficerFileArchive.export(profileID: profileID, ledger: ledger, vaultDirectory: vault)
        let b = try OfficerFileArchive.export(profileID: profileID, ledger: ledger, vaultDirectory: vault)
        XCTAssertEqual(a, b)
    }

    // MARK: Integrity

    func testTamperedArchiveFailsIntegrity() throws {
        let (ledger, vault, profileID, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: vault.deletingLastPathComponent()) }
        let archive = try OfficerFileArchive.export(profileID: profileID, ledger: ledger, vaultDirectory: vault)

        // Flip a byte in the compressed body → integrity error.
        var flipped = archive
        flipped[flipped.count - 1] ^= 0xFF
        XCTAssertThrowsError(try OfficerFileArchive.inspect(archive: flipped)) { error in
            guard case OfficerFileArchive.ArchiveError.notAnArchive = error else { return XCTFail("\(error)") }
        }
        // Truncated.
        XCTAssertThrowsError(try OfficerFileArchive.inspect(archive: archive.prefix(archive.count / 2)))
        // Not an archive.
        XCTAssertThrowsError(try OfficerFileArchive.inspect(archive: Data("hello".utf8)))
        // Bad magic.
        var badMagic = archive; badMagic[0] = 0x58
        XCTAssertThrowsError(try OfficerFileArchive.inspect(archive: badMagic))
    }

    func testTamperedEmbeddedVaultFileFailsIntegrity() throws {
        let (ledger, vault, profileID, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: vault.deletingLastPathComponent()) }
        _ = try OfficerFileArchive.export(profileID: profileID, ledger: ledger, vaultDirectory: vault)
        // Rebuild an archive by hand with a tampered embedded .pwz byte.
        let original = try OfficerFileArchive.inspect(archive: try OfficerFileArchive.export(profileID: profileID, ledger: ledger, vaultDirectory: vault))
        var vf = original.vaultFiles[0]
        var bytes = vf.data; bytes[bytes.count - 1] ^= 0xFF
        vf.data = bytes
        let tampered = OfficerFileArchive.Contents(format: original.format, version: original.version, profileID: original.profileID,
                                                   profile: original.profile, findings: original.findings, artifacts: original.artifacts, vaultFiles: [vf])
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; encoder.dateEncodingStrategy = .custom { d, e in var c = e.singleValueContainer(); try c.encode(d.timeIntervalSinceReferenceDate) }
        let packed = try ArtifactCodec.compress(encoder.encode(tampered))
        var restored = RecordsLedger()
        XCTAssertThrowsError(try OfficerFileArchive.reimport(archive: packed, into: &restored, vaultDirectory: tempDir())) { error in
            guard case OfficerFileArchive.ArchiveError.integrity = error else { return XCTFail("\(error)") }
        }
    }

    func testUnsupportedVersionAndUnknownProfile() throws {
        let (ledger, vault, profileID, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: vault.deletingLastPathComponent()) }
        XCTAssertThrowsError(try OfficerFileArchive.export(profileID: UUID(), ledger: ledger, vaultDirectory: vault)) { error in
            XCTAssertEqual(error as? OfficerFileArchive.ArchiveError, .unknownProfile)
        }
        let archive = try OfficerFileArchive.export(profileID: profileID, ledger: ledger, vaultDirectory: vault)
        let contents = try OfficerFileArchive.inspect(archive: archive)
        let future = OfficerFileArchive.Contents(format: contents.format, version: 999, profileID: contents.profileID, profile: contents.profile,
                                                 findings: contents.findings, artifacts: contents.artifacts, vaultFiles: contents.vaultFiles)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; encoder.dateEncodingStrategy = .custom { d, e in var c = e.singleValueContainer(); try c.encode(d.timeIntervalSinceReferenceDate) }
        let packed = try ArtifactCodec.compress(encoder.encode(future))
        XCTAssertThrowsError(try OfficerFileArchive.inspect(archive: packed)) { error in
            XCTAssertEqual(error as? OfficerFileArchive.ArchiveError, .unsupportedVersion(999))
        }
    }

    func testMissingVaultFileThrows() throws {
        let (ledger, vault, profileID, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: vault.deletingLastPathComponent()) }
        // Artifact references a vault file that is not there.
        XCTAssertThrowsError(try OfficerFileArchive.export(profileID: profileID, ledger: ledger, vaultDirectory: tempDir()))
        // No vault directory at all.
        XCTAssertThrowsError(try OfficerFileArchive.export(profileID: profileID, ledger: ledger, vaultDirectory: nil))
        _ = vault
    }

    func testBadVaultNameThrows() throws {
        let officer = try OfficialProfile(name: "Jane Doe", citations: [roster])
        var a = OfficialArtifact(profileID: officer.id, kind: .file, title: "x", url: URL(string: "https://x.example")!, citation: roster, at: Date())
        a.recordCopy(fileName: "../../etc/passwd", sha256: "x", bytes: 1)
        var ledger = RecordsLedger(profiles: [officer])
        ledger.artifacts = [a]
        XCTAssertThrowsError(try OfficerFileArchive.export(profileID: officer.id, ledger: ledger, vaultDirectory: tempDir())) { error in
            XCTAssertEqual(error as? OfficerFileArchive.ArchiveError, .badVaultName("../../etc/passwd"))
        }
    }
}
