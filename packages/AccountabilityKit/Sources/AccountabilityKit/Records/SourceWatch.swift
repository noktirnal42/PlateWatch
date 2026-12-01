import Foundation
import PlateKit

/// Keeps the citations honest: re-checks the pages the ledger cites (rosters, dockets, FOIA releases) and flags a page that
/// **changed** or **disappeared**, so a record never silently outlives its source. This reads only URLs already cited in the
/// local ledger, at most once a day each and at most `SourceWatcher.maxPerRun` per run, with conditional requests.
///
/// A changed hash means "look again", not "the record is wrong": dynamic pages (dates, counters) can change without the cited
/// fact changing. Acknowledging adopts the new content as the baseline.
public struct WatchedSource: Sendable, Codable, Hashable, Identifiable {
    public enum State: String, Sendable, Codable { case new, unchanged, changed, gone, unreachable
        /// The site's robots.txt does not allow automated fetches of this page; it is left alone and not treated as a finding.
        case blocked }
    public var url: URL
    public var id: String { url.absoluteString }
    public var state: State = .new
    /// Hash of the content the citation was last accepted against.
    public var baselineHash: String?
    /// Hash of the most recent fetch (differs from `baselineHash` while `changed`).
    public var latestHash: String?
    public var etag: String?
    public var lastModified: String?
    public var lastCheckedAt: Date?
    public var lastChangedAt: Date?
    public var failures = 0
    public init(url: URL) { self.url = url }
}

public struct SourceWatchLog: Sendable, Codable, Equatable {
    public var sources: [WatchedSource] = []
    public init() {}

    /// Only public https hosts on the default port: no IP literals, localhost, `.local`/`.internal`, or embedded credentials.
    public static func isWatchable(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return false }
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".internal") || host.hasSuffix(".localhost") { return false }
        if host.contains(":") { return false }                                   // IPv6 literal
        let parts = host.split(separator: ".")
        if parts.count == 4, parts.allSatisfy({ Int($0) != nil }) { return false } // IPv4 literal
        return host.contains(".")
    }

    /// Makes the watch list exactly the watchable cited URLs, keeping existing state and dropping the rest.
    public mutating func sync(urls: [URL]) {
        let wanted = Array(NSOrderedSet(array: urls.filter(Self.isWatchable))) as! [URL]
        let existing = Dictionary(sources.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
        sources = wanted.map { existing[$0] ?? WatchedSource(url: $0) }
    }

    /// Adopts the latest content as the new baseline and clears the flag.
    public mutating func acknowledge(url: URL) {
        guard let i = sources.firstIndex(where: { $0.url == url }) else { return }
        if let latest = sources[i].latestHash { sources[i].baselineHash = latest }
        sources[i].state = .unchanged
        sources[i].failures = 0
    }

    public var blocked: [WatchedSource] { sources.filter { $0.state == .blocked } }

    /// The most serious flag (`gone` > `unreachable` > `changed`) among the pages these citations point to, if any.
    public func worstFlag(for citations: [SourceCitation]) -> WatchedSource.State? {
        let urls = Set(citations.compactMap(\.url))
        let rank: [WatchedSource.State: Int] = [.gone: 3, .unreachable: 2, .changed: 1]
        return flagged.filter { urls.contains($0.url) }.max { (rank[$0.state] ?? 0) < (rank[$1.state] ?? 0) }?.state
    }

    public var flagged: [WatchedSource] { sources.filter { [.changed, .gone, .unreachable].contains($0.state) } }
}

/// Whether automated fetches of a page are permitted (robots.txt). `nil` means the policy could not be determined right now.
public protocol SourcePolicy: Sendable {
    func allows(_ url: URL) async -> Bool?
}

public struct SourceWatcher: Sendable {
    public static let maxPerRun = 50
    public static let minInterval: TimeInterval = 20 * 3600
    public static let maxBytes = 2_000_000
    public static let userAgent = "PlateWatch source check (open-source accountability tool; once a day per cited page)"

    public struct Report: Sendable, Equatable {
        public var checked = 0, changed = 0, gone = 0, failed = 0, blocked = 0, deferred = 0
        public var throttled = false
    }

    private let fetcher: HTTPFetching
    private let policy: SourcePolicy?
    private let pause: @Sendable () async -> Void

    public init(fetcher: HTTPFetching = URLSessionFetcher(), policy: SourcePolicy? = nil,
                pause: @escaping @Sendable () async -> Void = { try? await Task.sleep(nanoseconds: 1_000_000_000) }) {
        self.fetcher = fetcher; self.policy = policy; self.pause = pause
    }

    @discardableResult
    public func check(_ log: inout SourceWatchLog, now: Date = Date()) async -> Report {
        var report = Report()
        for i in log.sources.indices {
            if report.checked >= Self.maxPerRun || report.throttled { break }
            if let last = log.sources[i].lastCheckedAt, now.timeIntervalSince(last) < Self.minInterval { continue }
            if let policy {
                switch await policy.allows(log.sources[i].url) {
                case .some(false):
                    log.sources[i].state = .blocked; log.sources[i].lastCheckedAt = now; report.blocked += 1; continue
                case .none:
                    report.deferred += 1; continue
                case .some(true):
                    if log.sources[i].state == .blocked { log.sources[i].state = .new }
                }
            }
            report.checked += 1
            var request = URLRequest(url: log.sources[i].url)
            request.timeoutInterval = 30
            request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            if let etag = log.sources[i].etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            if let modified = log.sources[i].lastModified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
            log.sources[i].lastCheckedAt = now
            do {
                let response = try await fetcher.fetchResponse(request)
                apply(response, to: &log.sources[i], now: now, report: &report)
            } catch {
                fail(&log.sources[i], report: &report)
            }
            await pause()
        }
        return report
    }

    private func apply(_ r: HTTPFetchResponse, to s: inout WatchedSource, now: Date, report: inout Report) {
        switch r.status {
        case 304:
            s.failures = 0
            if s.state != .changed { s.state = .unchanged }
        case 200:
            s.failures = 0
            let hash = Hashing.sha256Hex(r.data.prefix(Self.maxBytes))
            s.latestHash = hash
            s.etag = r.headers["etag"]; s.lastModified = r.headers["last-modified"]
            if s.baselineHash == nil { s.baselineHash = hash; s.state = .unchanged }
            else if s.baselineHash == hash { s.state = .unchanged }
            else { s.state = .changed; s.lastChangedAt = now; report.changed += 1 }
        case 404, 410:
            s.failures = 0
            s.state = .gone; report.gone += 1
        case 429:
            report.throttled = true
            fail(&s, report: &report)
        default:
            fail(&s, report: &report)
        }
    }

    private func fail(_ s: inout WatchedSource, report: inout Report) {
        s.failures += 1; report.failed += 1
        if s.failures >= 2 { s.state = .unreachable }
    }
}

public extension RecordsLedger {
    /// Every https URL the ledger cites (profiles, links, accepted records).
    func citedURLs() -> [URL] {
        let all = profiles.flatMap(\.citations) + links.flatMap(\.citations) + incidents.flatMap(\.citations)
        return all.compactMap(\.url)
    }
}
