import CryptoKit
import Foundation

/// The on-disk container for saved artifacts: LZFSE-compressed (stored as-is when that would not help), with the original's length
/// and SHA-256 in the header so a damaged or tampered file is detected on the way out instead of being shown as evidence.
public enum ArtifactCodec {
    public enum CodecError: Error, Equatable { case notAnArtifact, integrity, unsupported }
    static let magic = Data("PWZ1".utf8)
    public static let headerSize = 4 + 1 + 8 + 32

    public static func compress(_ data: Data) throws -> Data {
        let hash = Data(SHA256.hash(data: data))
        var method: UInt8 = 0
        var body = data
        if !data.isEmpty, let packed = try? (data as NSData).compressed(using: .lzfse) as Data, packed.count < data.count { method = 1; body = packed }
        var out = magic
        out.append(method)
        var length = UInt64(data.count).bigEndian
        out.append(Data(bytes: &length, count: 8))
        out.append(hash)
        out.append(body)
        return out
    }

    public static func decompress(_ container: Data) throws -> Data {
        guard container.count >= headerSize, container.prefix(4) == magic else { throw CodecError.notAnArtifact }
        let method = container[4]
        let length = container.subdata(in: 5..<13).withUnsafeBytes { UInt64(bigEndian: $0.loadUnaligned(as: UInt64.self)) }
        let hash = container.subdata(in: 13..<45)
        let body = container.suffix(from: 45)
        let original: Data
        switch method {
        case 0: original = Data(body)
        case 1:
            guard let d = try? (Data(body) as NSData).decompressed(using: .lzfse) as Data else { throw CodecError.integrity }
            original = d
        default: throw CodecError.unsupported
        }
        guard UInt64(original.count) == length, Data(SHA256.hash(data: original)) == hash else { throw CodecError.integrity }
        return original
    }
}

/// A folder of compressed artifacts, named by the content's SHA-256 (so the same document attached to many officers is stored once).
/// Opening an artifact extracts it into a separate cache folder under its real name; the cache can be purged at any time.
public struct ArtifactVault: Sendable {
    public static let maxFileBytes = 100_000_000
    public enum VaultError: Error, Equatable { case tooLarge, badName, missing }

    public struct Stored: Sendable, Equatable {
        public var fileName: String, sha256: String
        public var originalBytes: Int, storedBytes: Int
    }

    public let directory: URL
    public let cacheDirectory: URL
    public init(directory: URL, cacheDirectory: URL) { self.directory = directory; self.cacheDirectory = cacheDirectory }

    @discardableResult
    public func store(_ data: Data, originalName: String) throws -> Stored {
        guard data.count <= Self.maxFileBytes else { throw VaultError.tooLarge }
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let name = sha + ".pwz"
        let url = directory.appendingPathComponent(name)
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int {
            return Stored(fileName: name, sha256: sha, originalBytes: data.count, storedBytes: size)
        }
        let packed = try ArtifactCodec.compress(data)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try packed.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return Stored(fileName: name, sha256: sha, originalBytes: data.count, storedBytes: packed.count)
    }

    private func validated(_ fileName: String) throws -> URL {
        guard fileName.range(of: "^[0-9a-f]{64}\\.pwz$", options: .regularExpression) != nil else { throw VaultError.badName }
        return directory.appendingPathComponent(fileName)
    }

    public func load(fileName: String) throws -> Data {
        let url = try validated(fileName)
        guard let packed = try? Data(contentsOf: url) else { throw VaultError.missing }
        return try ArtifactCodec.decompress(packed)
    }

    /// Extracts the artifact into the cache under `displayName` (reduced to a plain file name) and returns that URL, ready to open.
    public func openableURL(fileName: String, displayName: String) throws -> URL {
        _ = try validated(fileName)
        var clean = (displayName as NSString).lastPathComponent.replacingOccurrences(of: "/", with: "_")
        if clean.isEmpty || clean == "." || clean == ".." { clean = "artifact" }
        let folder = cacheDirectory.appendingPathComponent(String(fileName.prefix(16)), isDirectory: true)
        let target = folder.appendingPathComponent(clean)
        if FileManager.default.fileExists(atPath: target.path) { return target }
        let data = try load(fileName: fileName)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: target, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        return target
    }

    /// Deletes extracted copies older than the given age in seconds (0 removes them all). The compressed originals are untouched.
    public func purgeCache(olderThan seconds: TimeInterval) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for item in items {
            let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if Date().timeIntervalSince(modified) >= seconds { try? FileManager.default.removeItem(at: item) }
        }
    }
}
