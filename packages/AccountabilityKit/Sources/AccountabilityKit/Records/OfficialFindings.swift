import Foundation
import PlateKit

/// A web page or photo found automatically for an official. Findings are filed on the official's page as **unverified**, each with
/// the citation it came from; nothing becomes part of the confirmed profile (its photos and citations) until a person confirms it.
/// A name match alone can be a namesake, so every finding carries a capped strength and the reason it was kept.
public struct OfficialFinding: Sendable, Identifiable, Hashable, Codable {
    public static let ceiling = 0.5
    public enum Kind: String, Sendable, Codable { case website, photo
        /// A public social-media profile that names the person with an official role. Only its address and the search result's own
        /// title/description are kept; the profile's content is never fetched or stored.
        case social }
    public enum Status: String, Sendable, Codable { case unverified, confirmed, dismissed }

    public let id: UUID
    public var profileID: OfficialProfile.ID
    public var kind: Kind
    public var title: String
    /// The page (or, for a photo, the page it is cited to: its file/description page).
    public var url: URL
    /// A photo's image address. It is linked, never downloaded or stored.
    public var imageURL: URL?
    public var license: String?
    public var reason: String
    public var strength: Double
    public var citation: SourceCitation
    public var status: Status
    public var at: Date

    public init(id: UUID = UUID(), profileID: OfficialProfile.ID, kind: Kind, title: String, url: URL, imageURL: URL? = nil,
                license: String? = nil, reason: String, strength: Double, citation: SourceCitation,
                status: Status = .unverified, at: Date) {
        self.id = id; self.profileID = profileID; self.kind = kind; self.title = title; self.url = url; self.imageURL = imageURL
        self.license = license; self.reason = reason; self.strength = min(max(strength, 0), Self.ceiling)
        self.citation = citation; self.status = status; self.at = at
    }
}

/// A source of findings. Providers only receive the official's entered name and role, and only talk to their own fixed hosts.
public protocol FindingProvider: Sendable {
    var name: String { get }
    func findings(for profile: OfficialProfile, now: Date) async throws -> [OfficialFinding]
}

enum NameMatch {
    /// Given + family name tokens (initials dropped) from an official's name.
    static func tokens(_ name: String) -> [String] {
        PersonMatcher.normalise(name).split(separator: " ").map(String.init).filter { $0.count >= 2 }
    }
    static func containsFullName(_ text: String, name: String) -> Bool {
        let t = tokens(name); guard t.count >= 2 else { return false }
        let words = Set(PersonMatcher.normalise(text).split(separator: " ").map(String.init))
        return t.allSatisfy(words.contains)
    }
    static let context = ["police", "sheriff", "chief", "officer", "deputy", "detective", "trooper", "constable", "marshal", "commissioner", "fire", "department", "captain", "lieutenant", "sergeant"]
    static func hasContext(_ text: String) -> Bool {
        let words = Set(PersonMatcher.normalise(text).split(separator: " ").map(String.init))
        return context.contains(where: words.contains)
    }
    static func stripHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
    }
}

/// Wikipedia article and its lead photo (with its Commons licence). Keyless; contacts only en.wikipedia.org and commons.wikimedia.org.
public struct WikipediaProvider: FindingProvider {
    public let name = "Wikipedia / Wikimedia Commons"
    private let fetcher: HTTPFetching
    public init(fetcher: HTTPFetching = URLSessionFetcher()) { self.fetcher = fetcher }

    private func request(host: String, _ items: [URLQueryItem]) -> URLRequest {
        var c = URLComponents(); c.scheme = "https"; c.host = host; c.path = "/w/api.php"
        c.queryItems = items + [.init(name: "format", value: "json")]
        var r = URLRequest(url: c.url!)
        r.setValue("PlateWatch official research (open-source accountability tool)", forHTTPHeaderField: "User-Agent")
        return r
    }

    private func json(_ r: URLRequest) async throws -> [String: Any] {
        let (data, status) = try await fetcher.fetch(r)
        guard status == 200, let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CourtClientError.http(status) }
        return o
    }

    public func findings(for profile: OfficialProfile, now: Date) async throws -> [OfficialFinding] {
        let tokens = NameMatch.tokens(profile.name)
        guard tokens.count >= 2 else { return [] }
        let phrase = "\"\(tokens.joined(separator: " "))\""
        let result = try await json(request(host: "en.wikipedia.org", [.init(name: "action", value: "query"), .init(name: "list", value: "search"),
                                                                     .init(name: "srsearch", value: phrase), .init(name: "srlimit", value: "5")]))
        let hits = ((result["query"] as? [String: Any])?["search"] as? [[String: Any]]) ?? []
        var out: [OfficialFinding] = []
        var photoDone = false
        for hit in hits {
            guard let title = hit["title"] as? String else { continue }
            let snippet = NameMatch.stripHTML(hit["snippet"] as? String ?? "")
            let named = NameMatch.containsFullName(title, name: profile.name) || NameMatch.containsFullName(snippet, name: profile.name)
            guard named, NameMatch.hasContext(title + " " + snippet) else { continue }   // an actress with the same name is not this official
            let info = try await json(request(host: "en.wikipedia.org", [.init(name: "action", value: "query"), .init(name: "prop", value: "pageimages|info"),
                .init(name: "inprop", value: "url"), .init(name: "piprop", value: "original|name"), .init(name: "titles", value: title)]))
            let page = (((info["query"] as? [String: Any])?["pages"]) as? [String: Any])?.values.first as? [String: Any]
            guard let full = (page?["fullurl"] as? String).flatMap(URL.init(string:)) else { continue }
            let strength = NameMatch.containsFullName(title, name: profile.name) ? 0.4 : 0.25
            out.append(OfficialFinding(profileID: profile.id, kind: .website, title: title, url: full,
                reason: "Wikipedia names \(profile.name) with a law-enforcement context; confirm it is the same person",
                strength: strength, citation: SourceCitation(sourceType: .newsReport, url: full, retrievedAt: now,
                                                             excerptHashSHA256: Hashing.sha256Hex(title + snippet)), at: now))
            if !photoDone, let file = page?["pageimage"] as? String, let image = ((page?["original"] as? [String: Any])?["source"] as? String).flatMap(URL.init(string:)) {
                let meta = try await json(request(host: "commons.wikimedia.org", [.init(name: "action", value: "query"), .init(name: "prop", value: "imageinfo"),
                    .init(name: "iiprop", value: "extmetadata|url"), .init(name: "titles", value: "File:" + file)]))
                let fileInfo = ((((meta["query"] as? [String: Any])?["pages"]) as? [String: Any])?.values.first as? [String: Any])?["imageinfo"] as? [[String: Any]]
                if let desc = (fileInfo?.first?["descriptionurl"] as? String).flatMap(URL.init(string:)) {
                    let license = (((fileInfo?.first?["extmetadata"] as? [String: Any])?["LicenseShortName"]) as? [String: Any])?["value"] as? String
                    out.append(OfficialFinding(profileID: profile.id, kind: .photo, title: "Photo: \(file)", url: desc, imageURL: image, license: license,
                        reason: "Lead photo of the matching Wikipedia article; confirm it shows the same person and check the licence",
                        strength: strength - 0.1, citation: SourceCitation(sourceType: .newsReport, url: desc, retrievedAt: now,
                                                                           excerptHashSHA256: Hashing.sha256Hex(desc.absoluteString)), at: now))
                    photoDone = true
                }
            }
        }
        return out
    }
}

/// Process-wide spacing for GDELT, so concurrent researches and retries share the one-request-per-five-seconds allowance.
actor GDELTThrottle {
    static let shared = GDELTThrottle()
    private var last: Date?
    func wait(_ interval: TimeInterval) async {
        if let last {
            let remaining = interval - Date().timeIntervalSince(last)
            if remaining > 0 { try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
        }
        last = Date()
    }
}

/// Optional general web search through the Brave Search API (needs the owner's subscription key; does nothing without one).
public struct BraveSearchProvider: FindingProvider {
    public let name = "Brave Search"
    private let fetcher: HTTPFetching
    private let apiKey: String?
    public init(fetcher: HTTPFetching = URLSessionFetcher(), apiKey: String?) { self.fetcher = fetcher; self.apiKey = apiKey }

    public func findings(for profile: OfficialProfile, now: Date) async throws -> [OfficialFinding] {
        guard let apiKey, !apiKey.isEmpty, NameMatch.tokens(profile.name).count >= 2 else { return [] }
        var c = URLComponents(string: "https://api.search.brave.com/res/v1/web/search")!
        c.queryItems = [.init(name: "q", value: "\"\(NameMatch.tokens(profile.name).joined(separator: " "))\" \(profile.role)"), .init(name: "count", value: "10")]
        var r = URLRequest(url: c.url!)
        r.setValue(apiKey, forHTTPHeaderField: "X-Subscription-Token"); r.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, status) = try await fetcher.fetch(r)
        guard status == 200, let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CourtClientError.http(status) }
        let results = (((o["web"] as? [String: Any])?["results"]) as? [[String: Any]]) ?? []
        return results.compactMap { item in
            guard let title = item["title"] as? String, let u = (item["url"] as? String).flatMap(URL.init(string:)), u.scheme == "https", let host = u.host else { return nil }
            let text = title + " " + (item["description"] as? String ?? "")
            guard NameMatch.containsFullName(text, name: profile.name), NameMatch.hasContext(text) else { return nil }
            let official = host.hasSuffix(".gov") || host.hasSuffix(".us")
            return OfficialFinding(profileID: profile.id, kind: .website, title: title, url: u,
                reason: official ? "Government site names the person with a law-enforcement context" : "Web result names the person with a law-enforcement context",
                strength: official ? 0.45 : 0.25, citation: SourceCitation(sourceType: official ? .officialPost : .newsReport, url: u, retrievedAt: now,
                                                                         excerptHashSHA256: Hashing.sha256Hex(text)), at: now)
        }
    }
}

/// Keyless news search through GDELT's public DOC API (headline, link and date only). Contacts only api.gdeltproject.org.
public struct GDELTNewsProvider: FindingProvider {
    public let name = "GDELT news search"
    /// GDELT asks callers to make at most one request every five seconds; its answer to more is HTTP 429.
    public static let defaultMinimumInterval: TimeInterval = 5.5
    private let fetcher: HTTPFetching
    private let minimumInterval: TimeInterval
    public init(fetcher: HTTPFetching = URLSessionFetcher(), minimumInterval: TimeInterval = GDELTNewsProvider.defaultMinimumInterval) {
        self.fetcher = fetcher; self.minimumInterval = minimumInterval
    }

    public func findings(for profile: OfficialProfile, now: Date) async throws -> [OfficialFinding] {
        let tokens = NameMatch.tokens(profile.name)
        guard tokens.count >= 2 else { return [] }
        var c = URLComponents(string: "https://api.gdeltproject.org/api/v2/doc/doc")!
        c.queryItems = [.init(name: "query", value: "\"\(tokens.joined(separator: " "))\" (police OR sheriff OR chief OR officer OR deputy)"),
                        .init(name: "mode", value: "artlist"), .init(name: "maxrecords", value: "10"), .init(name: "format", value: "json"),
                        .init(name: "sort", value: "datedesc")]
        var r = URLRequest(url: c.url!)
        r.setValue("PlateWatch official research (open-source accountability tool)", forHTTPHeaderField: "User-Agent")
        await GDELTThrottle.shared.wait(minimumInterval)
        let (data, status) = try await fetcher.fetch(r)
        guard status == 200 else { throw CourtClientError.http(status) }
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }   // GDELT answers non-JSON text when there are no hits
        return ((o["articles"] as? [[String: Any]]) ?? []).compactMap { a in
            guard let title = a["title"] as? String, let u = (a["url"] as? String).flatMap(URL.init(string:)), u.scheme == "https" else { return nil }
            let inTitle = NameMatch.containsFullName(title, name: profile.name)
            return OfficialFinding(profileID: profile.id, kind: .website, title: title, url: u,
                reason: inTitle ? "News headline names the person" : "News article text matches the name and a law-enforcement term; the headline does not",
                strength: inTitle ? 0.35 : 0.2, citation: SourceCitation(sourceType: .newsReport, url: u, retrievedAt: now,
                                                                       excerptHashSHA256: Hashing.sha256Hex(title)), at: now)
        }
    }
}

/// Articles already pulled into the operator's own RSS library (no network): headline or summary naming the person.
public struct LocalNewsProvider: FindingProvider {
    public let name = "Your followed feeds"
    private let items: [RSSItem]
    public init(items: [RSSItem]) { self.items = items }

    public func findings(for profile: OfficialProfile, now: Date) async throws -> [OfficialFinding] {
        items.compactMap { item in
            guard let u = item.link, u.scheme == "https" else { return nil }
            let text = item.title + " " + item.summary
            guard NameMatch.containsFullName(text, name: profile.name), NameMatch.hasContext(text) else { return nil }
            let inTitle = NameMatch.containsFullName(item.title, name: profile.name)
            return OfficialFinding(profileID: profile.id, kind: .website, title: item.title, url: u,
                reason: "An article in a feed you follow names the person with a law-enforcement context",
                strength: inTitle ? 0.4 : 0.3, citation: SourceCitation(sourceType: .newsReport, url: u, retrievedAt: now,
                                                                       excerptHashSHA256: Hashing.sha256Hex(text)), at: now)
        }
    }
}

/// Public social-media profiles through the same Brave Search key (platform APIs need logins we do not use). Owner policy 2026-12-01:
/// **official-capacity profiles only**. A result is kept only when its title or description names the person *and* an official role
/// (chief, officer, department…), it is a personal/professional profile (not the department's own account, not a post), and it is on
/// a known platform. Everything is an unverified finding; nothing is fetched from the profile, no photos, no friends/family/personal text.
public struct SocialProfileProvider: FindingProvider {
    public let name = "Social media (official-capacity profiles)"
    static let platforms = ["x.com", "twitter.com", "facebook.com", "instagram.com", "linkedin.com", "youtube.com", "tiktok.com", "threads.net", "bsky.app"]
    /// Words that mark personal/family content: such a result is never kept even if the person is named.
    static let personal = ["birthday", "family", "wedding", "my kids", "photos", "wife", "husband", "daughter", "son ", "home address", "vacation"]
    private let fetcher: HTTPFetching
    private let apiKey: String?
    public init(fetcher: HTTPFetching = URLSessionFetcher(), apiKey: String?) { self.fetcher = fetcher; self.apiKey = apiKey }

    public func findings(for profile: OfficialProfile, now: Date) async throws -> [OfficialFinding] {
        let tokens = NameMatch.tokens(profile.name)
        guard let apiKey, !apiKey.isEmpty, tokens.count >= 2 else { return [] }
        var c = URLComponents(string: "https://api.search.brave.com/res/v1/web/search")!
        let sites = ["x.com", "linkedin.com", "facebook.com", "instagram.com"].map { "site:\($0)" }.joined(separator: " OR ")
        c.queryItems = [.init(name: "q", value: "\"\(tokens.joined(separator: " "))\" (police OR sheriff OR chief OR officer OR deputy) (\(sites))"), .init(name: "count", value: "10")]
        var r = URLRequest(url: c.url!)
        r.setValue(apiKey, forHTTPHeaderField: "X-Subscription-Token"); r.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, status) = try await fetcher.fetch(r)
        guard status == 200, let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CourtClientError.http(status) }
        let results = (((o["web"] as? [String: Any])?["results"]) as? [[String: Any]]) ?? []
        return results.compactMap { item in
            guard let title = item["title"] as? String, let u = (item["url"] as? String).flatMap(URL.init(string:)), u.scheme == "https",
                  let host = u.host?.lowercased(), Self.platforms.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return nil }
            let text = title + " " + (item["description"] as? String ?? "")
            let lower = text.lowercased()
            guard NameMatch.containsFullName(text, name: profile.name), NameMatch.hasContext(text),
                  !Self.personal.contains(where: lower.contains) else { return nil }
            // A department's own account names the department, not the person; a post URL is content, not a profile.
            guard !u.path.lowercased().contains("/status/"), !u.path.lowercased().contains("/posts/"), !u.path.lowercased().contains("/p/") else { return nil }
            return OfficialFinding(profileID: profile.id, kind: .social, title: title, url: u,
                reason: "Public \(host) profile naming the person with an official role (check it is the same person and an official/professional account)",
                strength: 0.3, citation: SourceCitation(sourceType: .newsReport, url: u, retrievedAt: now, excerptHashSHA256: Hashing.sha256Hex(text)), at: now)
        }
    }
}

public struct FindingsReport: Sendable, Equatable {
    public var added = 0, skipped = 0
    /// "<source>: <why>" for each source that failed this run (retried next time); the other sources still ran.
    public var failures: [String] = []
    public init() {}
}

public struct OfficialFindingsResearcher: Sendable {
    public static let maxPerRun = 15
    private let providers: [FindingProvider]
    public init(providers: [FindingProvider]) { self.providers = providers }

    @discardableResult
    public func research(_ profile: OfficialProfile, ledger: inout RecordsLedger, now: Date = Date()) async throws -> FindingsReport {
        var report = FindingsReport()
        for provider in providers {
            let found: [OfficialFinding]
            do { found = try await provider.findings(for: profile, now: now) }
            catch let CourtClientError.http(code) { report.failures.append("\(provider.name): HTTP \(code)"); continue }
            catch { report.failures.append("\(provider.name): \(error.localizedDescription)"); continue }
            for f in found {
                if ledger.findings.contains(where: { $0.profileID == profile.id && $0.url == f.url && $0.kind == f.kind }) { report.skipped += 1; continue }
                guard report.added < Self.maxPerRun else { return report }
                ledger.findings.append(f); report.added += 1
            }
        }
        return report
    }
}

public extension RecordsLedger {
    func unverifiedFindings(for profileID: OfficialProfile.ID) -> [OfficialFinding] {
        findings.filter { $0.profileID == profileID && $0.status == .unverified }.sorted { $0.strength > $1.strength }
    }

    /// A person confirms a finding: a photo joins the profile's cited photos, a page joins its citations. Idempotent.
    mutating func confirmFinding(id: OfficialFinding.ID) throws {
        guard let i = findings.firstIndex(where: { $0.id == id }) else { throw PeopleError.unknownIncident }
        guard let p = profiles.firstIndex(where: { $0.id == findings[i].profileID }) else { throw PeopleError.unknownProfile }
        let f = findings[i]
        switch f.kind {
        case .photo:
            if let image = f.imageURL, !profiles[p].photos.contains(where: { $0.url == image }) {
                profiles[p].photos.append(.init(url: image, citation: f.citation))
            }
        case .website, .social:
            if !profiles[p].citations.contains(where: { $0.url == f.citation.url }) { profiles[p].citations.append(f.citation) }
        }
        findings[i].status = .confirmed
    }

    mutating func dismissFinding(id: OfficialFinding.ID) throws {
        guard let i = findings.firstIndex(where: { $0.id == id }) else { throw PeopleError.unknownIncident }
        findings[i].status = .dismissed
    }
}
