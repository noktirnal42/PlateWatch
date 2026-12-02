import Foundation
import PlateKit

/// Keeps the citations honest: re-checks the pages the ledger cites (rosters, dockets, FOIA releases) and flags a page that
/// **changed** or **disappeared**, so a record never silently outlives its source. This reads only URLs already cited in the
/// local ledger, at most once a day each and at most `SourceWatcher.maxPerRun` per run, with conditional requests. A cited
/// page whose site blocks automated fetches can be re-checked through the site's own API via a `SourceSubstitute` (currently
/// CourtListener dockets, which answer page fetches with 403).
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

/// A site that refuses automated page fetches but publishes the same source through an API. A substitute turns a cited URL
/// into the request that re-checks it and normalises the API response into the content the watcher hashes, so the citation
/// stays verifiable without scraping the site. The watcher still asks `SourcePolicy` about the cited page first and still uses
/// its injected `HTTPFetching`, so tests and the app keep one transport and one robots decision.
public protocol SourceSubstitute: Sendable {
    /// Whether the cited page's robots decision also governs this API request. True by default; false only for an official
    /// API the site publishes for programmatic use, where the page itself is never fetched.
    var usesPagePolicy: Bool { get }
    /// The API request that re-checks this cited page, or nil when this substitute does not handle it.
    func request(for url: URL) -> URLRequest?
    /// The stable content to hash, or nil when the response cannot verify the page (which counts as a failed check, not "gone").
    func content(from response: HTTPFetchResponse, for url: URL) -> Data?
}

public extension SourceSubstitute { var usesPagePolicy: Bool { true } }

/// Re-checks a CourtListener docket citation through its public REST API. The website answers ordinary page fetches with 403
/// (bot protection), which left every docket citation "unreachable"; the API returns the docket itself. Only `/docket/<id>/…`
/// pages are substituted, the token (when present) is optional, and the hash covers the docket's identifying facts plus its
/// last-filing date, so a new filing asks the reader to look again instead of reporting the record as wrong.
///
/// `usesPagePolicy` is false because the two interfaces are governed differently: CourtListener's robots.txt tells unnamed
/// crawlers not to crawl the HTML site (`User-agent: *` / `Disallow: /`, and it answers our own robots request with 403) while
/// the same file advertises "an extensive REST API" for programmatic access, and the API is what its own documentation
/// supports. The Hub already uses that API (with the owner's token) for court search and parties. The page is never fetched;
/// this is one API request per cited docket, at most once per ~20 h, at most `SourceWatcher.maxPerRun` per run. A future
/// substitute for a site without a published API keeps the default and stays behind the page's robots decision.
public struct CourtListenerDocketSource: SourceSubstitute {
    public static let apiBase = URL(string: "https://www.courtlistener.com/api/rest/v4/dockets/")!
    public static let userAgent = "PlateWatch source check (open-source accountability tool; once a day per cited page)"
    public let usesPagePolicy = false
    let token: String?
    public init(token: String? = nil) { self.token = token }

    public func request(for url: URL) -> URLRequest? {
        guard let host = url.host?.lowercased(), ["courtlistener.com", "www.courtlistener.com"].contains(host),
              let id = CaseOfficerFinder.docketID(from: url) else { return nil }
        guard let apiURL = URL(string: Self.apiBase.absoluteString + "\(id)/") else { return nil }
        var request = URLRequest(url: apiURL)
        request.timeoutInterval = 30
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token, !token.isEmpty { request.setValue("Token \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    /// The fields a citation relies on. `date_modified`, resource URLs and key order are deliberately excluded: editing
    /// unrelated metadata must not flag every citation on the docket. A 200 that is not a docket (an error page) returns nil.
    public func content(from response: HTTPFetchResponse, for url: URL) -> Data? {
        guard response.status == 200,
              let object = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else { return nil }
        var fields: [String: String] = [:]
        for key in ["id", "case_name", "case_name_short", "docket_number", "court_id", "date_filed", "date_terminated",
                    "date_last_filing", "docket_absolute_url"] {
            guard let value = object[key], let text = Self.stableText(value) else { continue }
            fields[key] = text
        }
        if let court = object["court"] as? String { fields["court"] = court }   // v4 serialises a URL or an object; never a date-bearing blob
        guard fields["case_name"] != nil || fields["docket_number"] != nil else { return nil }
        return try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
    }

    private static func stableText(_ value: Any) -> String? {
        switch value {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }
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
    private let substitute: SourceSubstitute?
    private let pause: @Sendable () async -> Void

    public init(fetcher: HTTPFetching = URLSessionFetcher(), policy: SourcePolicy? = nil,
                substitute: SourceSubstitute? = nil,
                pause: @escaping @Sendable () async -> Void = { try? await Task.sleep(nanoseconds: 1_000_000_000) }) {
        self.fetcher = fetcher; self.policy = policy; self.substitute = substitute; self.pause = pause
    }

    @discardableResult
    public func check(_ log: inout SourceWatchLog, now: Date = Date()) async -> Report {
        var report = Report()
        for i in log.sources.indices {
            if report.checked >= Self.maxPerRun || report.throttled { break }
            if let last = log.sources[i].lastCheckedAt, now.timeIntervalSince(last) < Self.minInterval { continue }
            let apiRequest = substitute?.request(for: log.sources[i].url)
            // A page fetch is always behind the policy. An official API substitute may opt out of the HTML crawl rules.
            if apiRequest == nil || substitute?.usesPagePolicy != false, let policy {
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
            log.sources[i].lastCheckedAt = now
            if let request = apiRequest {
                // A site that blocks page fetches but offers the same source through its API. No conditional headers: the
                // page's ETag does not describe the API response.
                do {
                    let response = try await fetcher.fetchResponse(request)
                    applySubstitute(response, to: &log.sources[i], url: log.sources[i].url, now: now, report: &report)
                } catch {
                    fail(&log.sources[i], report: &report)
                }
                await pause()
                continue
            }
            var request = URLRequest(url: log.sources[i].url)
            request.timeoutInterval = 30
            request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            if let etag = log.sources[i].etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            if let modified = log.sources[i].lastModified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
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

    /// The same outcome rules for an API stand-in. A 200 whose body cannot be normalised is a failed check, not "gone": a
    /// service or schema change must never claim the cited page was deleted.
    private func applySubstitute(_ r: HTTPFetchResponse, to s: inout WatchedSource, url: URL, now: Date, report: inout Report) {
        switch r.status {
        case 200:
            guard let data = substitute?.content(from: r, for: url) else { fail(&s, report: &report); return }
            s.failures = 0
            let hash = Hashing.sha256Hex(data.prefix(Self.maxBytes))
            s.latestHash = hash
            s.etag = nil; s.lastModified = nil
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
