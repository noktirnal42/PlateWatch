import XCTest
@testable import AccountabilityKit

/// Opt-in: stores real files from a folder in the vault, reopens them and compares bytes.
/// `PLATEWATCH_VAULT_SAMPLES=/path/to/folder swift test --filter ArtifactVaultLiveTests`
final class ArtifactVaultLiveTests: XCTestCase {
    func testRealFilesRoundTripThroughTheCompressedVault() throws {
        guard let folder = ProcessInfo.processInfo.environment["PLATEWATCH_VAULT_SAMPLES"] else { throw XCTSkip("set PLATEWATCH_VAULT_SAMPLES") }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vault-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let vault = ArtifactVault(directory: tmp.appendingPathComponent("v"), cacheDirectory: tmp.appendingPathComponent("c"))
        let files = try FileManager.default.contentsOfDirectory(atPath: folder).sorted()
        XCTAssertFalse(files.isEmpty)
        var original = 0, stored = 0
        for name in files {
            let data = try Data(contentsOf: URL(fileURLWithPath: folder).appendingPathComponent(name))
            let s = try vault.store(data, originalName: name)
            let opened = try vault.openableURL(fileName: s.fileName, displayName: name)
            XCTAssertEqual(try Data(contentsOf: opened), data, name)
            original += s.originalBytes; stored += s.storedBytes
            print("vault live: \(name) \(s.originalBytes) → \(s.storedBytes) bytes (\(s.storedBytes * 100 / max(1, s.originalBytes))%)")
        }
        print("vault live: total \(original) → \(stored) bytes")
    }
}
