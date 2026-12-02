import Foundation

/// One officer file as a single compressed, integrity-checked archive (item 5, 2026-12-01).
///
/// The archive is a deterministic JSON payload (profile JSON, `OfficialFinding`s, `OfficialArtifact`s, and the artifact
/// vault `.pwz` files those artifacts reference, verbatim) wrapped in `ArtifactCodec`'s PWZ1 container: LZFSE
/// compression with original length + SHA-256 in the header, verified on the way out. Every embedded vault file also
/// carries its SHA-256 and its own PWZ1 container, which is re-verified on re-import. Re-importing an archive and
/// re-exporting produces byte-identical output. Local only; nothing is sent anywhere.
public enum OfficerFileArchive {
    public static let format = "platewatch-officer-file"
    public static let version = 1
    public static let fileExtension = "pwzofficer"

    public enum ArchiveError: Error, Equatable {
        case notAnArchive
        case unsupportedVersion(Int)
        case unknownProfile
        case missingVaultFile(String)
        case integrity(String)
        case badVaultName(String)
    }

    /// One artifact vault file, verbatim.
    public struct VaultFile: Sendable, Codable, Hashable {
        /// `<sha256>.pwz`
        public var fileName: String
        /// SHA-256 of the *original* (uncompressed) content; the `.pwz` name carries the same value.
        public var sha256: String
        /// The complete `.pwz` container bytes, exactly as stored in the vault.
        public var data: Data
        public init(fileName: String, sha256: String, data: Data) { self.fileName = fileName; self.sha256 = sha256; self.data = data }
    }

    /// The uncompressed archive payload.
    public struct Contents: Sendable, Codable, Hashable {
        public var format: String
        public var version: Int
        public var profileID: OfficialProfile.ID
        public var profile: OfficialProfile
        public var findings: [OfficialFinding]
        public var artifacts: [OfficialArtifact]
        public var vaultFiles: [VaultFile]
        public init(format: String, version: Int, profileID: OfficialProfile.ID, profile: OfficialProfile,
                    findings: [OfficialFinding], artifacts: [OfficialArtifact], vaultFiles: [VaultFile]) {
            self.format = format; self.version = version; self.profileID = profileID; self.profile = profile
            self.findings = findings; self.artifacts = artifacts; self.vaultFiles = vaultFiles
        }
    }

    // MARK: Export

    /// Builds one compressed archive for `profileID`. Vault `.pwz` files for artifacts with a saved local copy are
    /// read verbatim from `vaultDirectory` (the Hub's `records/artifacts` folder); a referenced file that cannot be
    /// read throws `missingVaultFile`. Sorting + `.sortedKeys` make output byte-stable for identical input.
    public static func export(profileID: OfficialProfile.ID, ledger: RecordsLedger, vaultDirectory: URL? = nil) throws -> Data {
        guard let profile = ledger.profiles.first(where: { $0.id == profileID }) else { throw ArchiveError.unknownProfile }
        let findings = ledger.findings.filter { $0.profileID == profileID }.sorted { $0.id.uuidString < $1.id.uuidString }
        let artifacts = ledger.artifacts.filter { $0.profileID == profileID }.sorted { $0.id.uuidString < $1.id.uuidString }
        var vaultFiles: [VaultFile] = []
        var seen = Set<String>()
        for a in artifacts {
            guard let name = a.localFileName, !name.isEmpty, !seen.contains(name) else { continue }
            seen.insert(name)
            guard Self.validVaultName(name) else { throw ArchiveError.badVaultName(name) }
            guard let dir = vaultDirectory else { throw ArchiveError.missingVaultFile(name) }
            let url = dir.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url) else { throw ArchiveError.missingVaultFile(name) }
            // Verify what we embed is itself a valid PWZ1 container before embedding it; name == content hash.
            let original: Data
            do { original = try ArtifactCodec.decompress(data) } catch { throw ArchiveError.integrity(name) }
            let sha = Hashing.sha256Hex(original)
            guard name.hasPrefix(sha) else { throw ArchiveError.integrity(name + ": name does not match content hash") }
            vaultFiles.append(VaultFile(fileName: name, sha256: sha, data: data))
        }
        vaultFiles.sort { $0.fileName < $1.fileName }
        let contents = Contents(format: format, version: version, profileID: profileID, profile: profile,
                                findings: findings, artifacts: artifacts, vaultFiles: vaultFiles)
        return try ArtifactCodec.compress(try encoded(contents))
    }

    /// Deterministic JSON encoding (sorted keys, seconds-since-1970 dates, no slash escaping).
    static func encoded(_ contents: Contents) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Emit `timeIntervalSinceReferenceDate` verbatim (no 1970-epoch re-rounding) for an exact round trip.
        encoder.dateEncodingStrategy = .custom { date, enc in
            var c = enc.singleValueContainer(); try c.encode(date.timeIntervalSinceReferenceDate)
        }
        return try encoder.encode(contents)
    }

    static func decoded(_ data: Data) throws -> Contents {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            Date(timeIntervalSinceReferenceDate: try dec.singleValueContainer().decode(Double.self))
        }
        guard let contents = try? decoder.decode(Contents.self, from: data) else { throw ArchiveError.notAnArchive }
        guard contents.format == format else { throw ArchiveError.notAnArchive }
        guard contents.version == version else { throw ArchiveError.unsupportedVersion(contents.version) }
        return contents
    }

    // MARK: Import

    /// Reads + verifies an archive without changing anything.
    public static func inspect(archive: Data) throws -> Contents {
        let inner: Data
        do { inner = try ArtifactCodec.decompress(archive) } catch { throw ArchiveError.notAnArchive }
        let contents = try decoded(inner)
        try verifyVaultFiles(contents.vaultFiles)
        return contents
    }

    /// Re-imports an archive: the profile, findings and artifacts are restored into `ledger` (profile replaced; findings
    /// and artifacts merged, nothing duplicated, restored byte-identically), and every embedded vault `.pwz` file is
    /// written verbatim back into `vaultDirectory`. Returns the verified contents.
    @discardableResult
    public static func reimport(archive: Data, into ledger: inout RecordsLedger, vaultDirectory: URL? = nil) throws -> Contents {
        let contents = try inspect(archive: archive)
        // Profile
        if let i = ledger.profiles.firstIndex(where: { $0.id == contents.profile.id }) { ledger.profiles[i] = contents.profile }
        else { ledger.profiles.append(contents.profile) }
        // Findings: replace same-id, append new, keep stable order.
        for f in contents.findings {
            if let i = ledger.findings.firstIndex(where: { $0.id == f.id }) { ledger.findings[i] = f } else { ledger.findings.append(f) }
        }
        // Artifacts: replace same-id, append new.
        for a in contents.artifacts {
            if let i = ledger.artifacts.firstIndex(where: { $0.id == a.id }) { ledger.artifacts[i] = a } else { ledger.artifacts.append(a) }
        }
        // Vault files, verbatim.
        if !contents.vaultFiles.isEmpty {
            guard let dir = vaultDirectory else { throw ArchiveError.missingVaultFile(contents.vaultFiles[0].fileName) }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for vf in contents.vaultFiles {
                guard Self.validVaultName(vf.fileName) else { throw ArchiveError.badVaultName(vf.fileName) }
                let url = dir.appendingPathComponent(vf.fileName)
                try vf.data.write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        }
        return contents
    }

    /// Verifies every embedded vault file: name shape, SHA-256 match, valid PWZ1 container, and name==content hash.
    static func verifyVaultFiles(_ files: [VaultFile]) throws {
        for vf in files {
            guard Self.validVaultName(vf.fileName) else { throw ArchiveError.badVaultName(vf.fileName) }
            let original: Data
            do { original = try ArtifactCodec.decompress(vf.data) } catch { throw ArchiveError.integrity(vf.fileName) }
            let sha = Hashing.sha256Hex(original)
            guard sha == vf.sha256.lowercased() else { throw ArchiveError.integrity(vf.fileName + ": sha256 mismatch") }
            guard vf.fileName.hasPrefix(sha) else { throw ArchiveError.integrity(vf.fileName + ": name does not match content hash") }
        }
    }

    static func validVaultName(_ name: String) -> Bool {
        name.range(of: "^[0-9a-f]{64}\\.pwz$", options: .regularExpression) != nil
    }
}
