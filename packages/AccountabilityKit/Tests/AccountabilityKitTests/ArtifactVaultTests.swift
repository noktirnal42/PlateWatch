import XCTest
@testable import AccountabilityKit
import PlateKit

final class ArtifactVaultTests: XCTestCase {
    private func tempDir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("vault-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: u) }
        return u
    }

    func testCodecRoundTripsAndCompressesRepetitiveContent() throws {
        let text = Data(String(repeating: "<html><body>Police report paragraph. </body></html>\n", count: 400).utf8)
        let packed = try ArtifactCodec.compress(text)
        XCTAssertLessThan(packed.count, text.count / 4, "text-like content shrinks a lot")
        XCTAssertEqual(try ArtifactCodec.decompress(packed), text)
        // Incompressible data still round-trips (stored as is, never larger than a small header).
        let random = Data((0..<4096).map { _ in UInt8.random(in: 0...255) })
        let p2 = try ArtifactCodec.compress(random)
        XCTAssertLessThanOrEqual(p2.count, random.count + ArtifactCodec.headerSize)
        XCTAssertEqual(try ArtifactCodec.decompress(p2), random)
        XCTAssertEqual(try ArtifactCodec.decompress(try ArtifactCodec.compress(Data())), Data())
    }

    func testCorruptOrForeignDataIsRejectedNotReturned() throws {
        var packed = try ArtifactCodec.compress(Data("evidence".utf8))
        packed[packed.count - 1] ^= 0xFF
        XCTAssertThrowsError(try ArtifactCodec.decompress(packed)) { XCTAssertEqual($0 as? ArtifactCodec.CodecError, .integrity) }
        XCTAssertThrowsError(try ArtifactCodec.decompress(Data("not an artifact".utf8))) { XCTAssertEqual($0 as? ArtifactCodec.CodecError, .notAnArtifact) }
    }

    func testVaultStoresCompressedDedupesByContentAndOpensTransparently() throws {
        let vault = ArtifactVault(directory: tempDir(), cacheDirectory: tempDir())
        let pdf = Data("%PDF-1.4\n".utf8) + Data(String(repeating: "page content ", count: 2000).utf8)
        let a = try vault.store(pdf, originalName: "Complaint.pdf")
        let b = try vault.store(pdf, originalName: "Complaint copy.pdf")
        XCTAssertEqual(a.sha256, b.sha256); XCTAssertEqual(a.fileName, b.fileName, "identical content is stored once")
        XCTAssertEqual(a.originalBytes, pdf.count); XCTAssertLessThan(a.storedBytes, a.originalBytes)
        let onDisk = try Data(contentsOf: vault.directory.appendingPathComponent(a.fileName))
        XCTAssertNotEqual(onDisk, pdf, "what is on disk is the compressed container")
        XCTAssertEqual(try vault.load(fileName: a.fileName), pdf)

        let opened = try vault.openableURL(fileName: a.fileName, displayName: "Complaint.pdf")
        XCTAssertEqual(opened.lastPathComponent, "Complaint.pdf"); XCTAssertEqual(try Data(contentsOf: opened), pdf)
        XCTAssertTrue(opened.path.hasPrefix(vault.cacheDirectory.path), "extracted into the cache, never next to the vault")
        // Opening again reuses the extracted file; purging removes it.
        XCTAssertEqual(try vault.openableURL(fileName: a.fileName, displayName: "Complaint.pdf"), opened)
        vault.purgeCache(olderThan: 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: opened.path))
    }

    func testDisplayNamesCannotEscapeTheCacheAndOversizeFilesAreRefused() throws {
        let vault = ArtifactVault(directory: tempDir(), cacheDirectory: tempDir())
        let a = try vault.store(Data("x".utf8), originalName: "x.txt")
        let url = try vault.openableURL(fileName: a.fileName, displayName: "../../etc/passwd")
        XCTAssertTrue(url.path.hasPrefix(vault.cacheDirectory.path)); XCTAssertEqual(url.lastPathComponent, "passwd")
        XCTAssertThrowsError(try vault.openableURL(fileName: "../outside", displayName: "a"))
        XCTAssertThrowsError(try vault.store(Data(count: ArtifactVault.maxFileBytes + 1), originalName: "big.bin")) {
            XCTAssertEqual($0 as? ArtifactVault.VaultError, .tooLarge)
        }
    }

    func testArtifactRecordsTheStoredCopyAndFileArtifactsAreSupported() throws {
        let vault = ArtifactVault(directory: tempDir(), cacheDirectory: tempDir())
        let stored = try vault.store(Data("screenshot bytes".utf8), originalName: "Shot 1.png")
        var art = OfficialArtifact(profileID: UUID(), kind: .file, title: "Shot 1.png", url: URL(string: "file:///local/Shot%201.png")!,
                                   citation: SourceCitation(sourceType: .communityVerified), at: Date())
        art.recordCopy(fileName: stored.fileName, sha256: stored.sha256, bytes: stored.originalBytes, storedBytes: stored.storedBytes, originalName: "Shot 1.png")
        XCTAssertTrue(art.hasLocalCopy); XCTAssertEqual(art.storedBytes, stored.storedBytes); XCTAssertEqual(art.originalFileName, "Shot 1.png")
        // Old records (without the new fields) still decode.
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(art)) as! [String: Any]
        obj.removeValue(forKey: "storedBytes"); obj.removeValue(forKey: "originalFileName")
        XCTAssertNoThrow(try JSONDecoder().decode(OfficialArtifact.self, from: JSONSerialization.data(withJSONObject: obj)))
    }
}
