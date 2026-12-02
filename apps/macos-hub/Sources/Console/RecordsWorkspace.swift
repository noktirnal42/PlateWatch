import AccountabilityKit
import AppKit
import CryptoKit
import FeedIngest
import Foundation
import Observation
import PlateKit
import Security

/// Optional accounts for the court sources. Values live in the macOS Keychain only (never UserDefaults, never the
/// repo) and are typed by the user in the Records pane — nothing here reads, logs or transmits them except to the
/// matching court service.
enum RecordsCredentials {
    enum Item: String { case pacerLogin = "pacer-login", pacerPassword = "pacer-password", pacerClientCode = "pacer-client-code", courtListenerToken = "courtlistener-token" }
    private static let service = "org.platewatch.hub.records"

    static func read(_ item: Item) -> String? {
        var out: AnyObject?
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: item.rawValue, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func has(_ item: Item) -> Bool { read(item) != nil }

    @discardableResult
    static func write(_ value: String, for item: Item) -> Bool {
        remove(item)
        guard !value.isEmpty else { return true }
        let attrs: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: item.rawValue, kSecValueData as String: Data(value.utf8),
                                    kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }

    static func remove(_ item: Item) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: item.rawValue]
        SecItemDelete(q as CFDictionary)
    }
}

/// Adapts the Hub's robots.txt cache to the source watcher: cited pages whose site forbids automated fetches are left alone.
struct WatchRobotsPolicy: SourcePolicy {
    let cache: RobotsCache
    func allows(_ url: URL) async -> Bool? {
        switch await cache.decision(for: url) {
        case .allowed: true
        case .disallowed: false
        case .unavailable: nil
        }
    }
}

/// Everything the Records pane edits: the FOIA tracker, the candidate/record ledger and the PACER budget, each saved
/// as JSON under Application Support/PlateWatchHub/records. Local only — nothing syncs or publishes.
@MainActor @Observable
final class RecordsWorkspace {
    static let shared = RecordsWorkspace()

    var tracker: FOIATracker { didSet { save(tracker, trackerStore) } }
    var ledger: RecordsLedger {
        didSet {
            save(ledger, ledgerStore)
            // A newly entered official is researched automatically (court dockets today). Only their name, as entered, is sent.
            if autoResearchOfficials {
                let known = Set(oldValue.profiles.map(\.id))
                if ledger.profiles.contains(where: { !known.contains($0.id) }) { Task { @MainActor [weak self] in await self?.researchDueOfficials() } }
                // A case that gains an officer (attached by a person or by case identification) has its public documents filed on that officer.
                let before = Dictionary(oldValue.incidents.map { ($0.id, $0.subjectID) }, uniquingKeysWith: { a, _ in a })
                for incident in ledger.incidents where incident.subjectID != nil && (before[incident.id] ?? nil) != incident.subjectID {
                    let id = incident.id
                    Task { @MainActor [weak self] in await self?.collectArtifacts(forIncident: id); await self?.identifyOfficers(inIncident: id) }
                }
                let knownIncidents = Set(oldValue.incidents.map(\.id))
                for incident in ledger.incidents where incident.kind == .lawsuit && !knownIncidents.contains(incident.id) {
                    let id = incident.id
                    Task { @MainActor [weak self] in await self?.identifyOfficers(inIncident: id) }
                }
            }
        }
    }
    var budget: PacerBudget { didSet { save(budget, budgetStore) } }
    var rss: RSSLibrary { didSet { save(rss, rssStore) } }
    var sourceWatch: SourceWatchLog { didSet { save(sourceWatch, watchStore) } }
    private(set) var checkingSources = false
    /// Research officials automatically when they are entered and weekly after (on by default; off = only the Research button).
    var autoResearchOfficials: Bool = UserDefaults.standard.object(forKey: "hubRecords_autoResearch") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoResearchOfficials, forKey: "hubRecords_autoResearch") }
    }
    /// Owner policy 2026-12-01: also look for public, official-capacity social-media profiles (needs the Brave key; unverified findings only).
    var includeSocialProfiles: Bool = UserDefaults.standard.object(forKey: "hubRecords_includeSocial") as? Bool ?? true {
        didSet { UserDefaults.standard.set(includeSocialProfiles, forKey: "hubRecords_includeSocial") }
    }
    private(set) var researching: Set<UUID> = []
    private(set) var lastResearchNote = ""

    /// Researches one official now (court dockets). New dockets land in the Inbox as pending candidates with leads.
    func researchOfficial(_ id: UUID) async {
        guard let profile = ledger.profiles.first(where: { $0.id == id }), !researching.contains(id) else { return }
        researching.insert(id); defer { researching.remove(id) }
        let token = RecordsCredentials.read(.courtListenerToken)
        do {
            var l = ledger
            let r = try await OfficialResearcher(court: CourtListenerClient(token: token)).research(profile, ledger: &l)
            // Merge only what research touched, in case the ledger changed while the request was in flight.
            ledger.leads = l.leads; ledger.researchedAt = l.researchedAt
            for c in l.candidates where !ledger.candidates.contains(where: { RecordsLedger.key($0) == RecordsLedger.key(c) }) { ledger.candidates.append(c) }
            for incident in ledger.incidents where incident.subjectID == id && incident.kind == .lawsuit { await collectArtifacts(forIncident: incident.id) }
            await identifyAttachedCases()
            await identifyOfficersInInbox()
            // Websites, news and photos: unverified findings filed on the official's page.
            var providers: [FindingProvider] = [WikipediaProvider(), GDELTNewsProvider(), LocalNewsProvider(items: rss.items)]
            let search = WebSearchSelector.make(
                braveKey: SourceCredentials.key(for: "brave-search"),
                tavilyKey: SourceCredentials.key(for: "tavily"),
                searxngURL: SourceCredentials.key(for: "searxng-url")
            )
            if let search {
                providers.append(WebFindingsProvider(search: search))
                if includeSocialProfiles { providers.append(SocialFindingsProvider(search: search)) }
            }
            var l2 = ledger
            let f = (try? await OfficialFindingsResearcher(providers: providers).research(profile, ledger: &l2)) ?? FindingsReport()
            let failedSources = f.failures.isEmpty ? "" : " Some sources could not be reached and will be retried: \(f.failures.joined(separator: "; "))."
            ledger.findings = l2.findings
            lastResearchNote = "\(profile.name): \(r.found) docket(s) found, \(r.newCandidates) new in the Inbox; \(f.added) new website/news/photo finding(s) awaiting your confirmation.\(failedSources)"
        } catch {
            lastResearchNote = "\(profile.name): court search failed (\(error)). It will be retried."
        }
    }

    /// Files the case's public documents and exhibits (links) on the attached officer's file.
    func collectArtifacts(forIncident id: UUID) async {
        guard let incident = ledger.incidents.first(where: { $0.id == id }), incident.subjectID != nil else { return }
        var l = ledger
        let token = RecordsCredentials.read(.courtListenerToken)
        guard let r = try? await CaseArtifactCollector(court: CourtListenerClient(token: token)).collect(for: incident, into: &l), r.added > 0 else { return }
        ledger.artifacts = l.artifacts
        lastResearchNote = "Case \(incident.reference): \(r.added) document(s)/exhibit(s) filed on the officer's page."
    }

    // MARK: Compressed local copies (court archive PDFs, and files the operator adds)

    private var vault: ArtifactVault {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("PlateWatchHub/opened", isDirectory: true)
        return ArtifactVault(directory: directory.appendingPathComponent("artifacts", isDirectory: true), cacheDirectory: caches)
    }

    /// Opens the saved copy (extracted on the fly from its compressed container into a cache folder) or, without one, the public source.
    func open(_ a: OfficialArtifact) {
        if let stored = a.localFileName,
           let url = try? vault.openableURL(fileName: stored, displayName: a.originalFileName ?? (a.title.hasSuffix(".pdf") ? a.title : a.title + ".pdf")) {
            NSWorkspace.shared.open(url); return
        }
        if a.url.scheme == "https" { NSWorkspace.shared.open(a.url) }
        else { lastResearchNote = "The saved copy of “\(a.title)” could not be read (missing or damaged); it was not opened." }
    }

    /// Removes extracted copies older than a day; the compressed originals stay in the vault.
    func purgeOpenedCache() { vault.purgeCache(olderThan: 86_400) }

    /// Saves a local, compressed copy of a court archive PDF (https, court archive host only, ≤25 MB, must be a PDF) with its SHA-256.
    func saveCopy(_ id: UUID) async {
        guard let i = ledger.artifacts.firstIndex(where: { $0.id == id }), OfficialArtifact.isSavable(ledger.artifacts[i].url) else {
            lastResearchNote = "This document is a link only (it is not an archived PDF)."; return
        }
        var request = URLRequest(url: ledger.artifacts[i].url)
        request.setValue(FeedRunner.userAgent, forHTTPHeaderField: "User-Agent"); request.timeoutInterval = 60
        do {
            let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            guard data.count <= OfficialArtifact.maxCopyBytes, data.prefix(5) == Data("%PDF-".utf8) else { throw URLError(.cannotParseResponse) }
            let name = ledger.artifacts[i].title.replacingOccurrences(of: "/", with: "-").prefix(80) + ".pdf"
            let stored = try vault.store(data, originalName: String(name))
            ledger.artifacts[i].recordCopy(fileName: stored.fileName, sha256: stored.sha256, bytes: stored.originalBytes,
                                           storedBytes: stored.storedBytes, originalName: String(name))
            lastResearchNote = "Saved a copy of “\(ledger.artifacts[i].title)” (\(stored.originalBytes / 1024) KB → \(stored.storedBytes / 1024) KB compressed)."
        } catch {
            lastResearchNote = "Could not save a copy (the court archive may block automated downloads): open the source instead."
        }
    }

    // MARK: Finding confirmation + website snapshot capture (item 5, 2026-12-01)

    /// Renders a confirmed finding's page; injectable for tests. Production: `WKWebView.createPDF`.
    #if canImport(WebKit)
    var websitePDFRenderer: (any WebsitePDFRendering)? = WKWebViewPDFRenderer()
    #else
    var websitePDFRenderer: (any WebsitePDFRendering)? = nil
    #endif

    /// A person confirms a finding. Confirmed *website* findings additionally get a PDF snapshot of the page,
    /// captured on-device and stored in the artifact vault (nothing is fetched for social-media findings).
    func confirmFinding(id: UUID) async {
        guard let f = ledger.findings.first(where: { $0.id == id }) else { return }
        try? ledger.confirmFinding(id: id)
        if f.kind == .website, f.status != .confirmed { await captureSnapshot(forFinding: f) }
    }

    /// WKWebView `createPDF` of the finding's URL into the vault; adds a `.snapshot` artifact to the officer's file.
    @discardableResult
    func captureSnapshot(forFinding f: OfficialFinding) async -> Bool {
        guard f.kind == .website, f.url.scheme == "https", let renderer = websitePDFRenderer else { return false }
        do {
            let pdf = try await renderer.pdfData(for: f.url)
            guard !pdf.isEmpty, pdf.count <= ArtifactVault.maxFileBytes else { return false }
            let name = String(f.title.replacingOccurrences(of: "/", with: "-").prefix(60)) + "-snapshot.pdf"
            let stored = try vault.store(pdf, originalName: name)
            var a = OfficialArtifact(profileID: f.profileID, kind: .snapshot, title: "Snapshot of \(f.title)",
                                     url: f.url, citation: f.citation, at: Date())
            a.recordCopy(fileName: stored.fileName, sha256: stored.sha256, bytes: stored.originalBytes,
                         storedBytes: stored.storedBytes, originalName: name)
            // Not a duplicate capture.
            if !ledger.artifacts.contains(where: { $0.profileID == f.profileID && $0.kind == .snapshot && $0.localSHA256 == stored.sha256 }) {
                ledger.artifacts.append(a)
                ledger.trimArtifacts(for: f.profileID)
            }
            return true
        } catch { lastResearchNote = "Could not capture a snapshot of \(f.url.absoluteString): \(error.localizedDescription)"; return false }
    }

    // MARK: Officer file export / import (item 5, 2026-12-01)

    /// Exports one officer file as a single compressed integrity-checked archive (profile JSON, findings, artifacts,
    /// vault `.pwz` files). Local only.
    func exportOfficerFile(id: UUID, to url: URL) throws {
        let data = try OfficerFileArchive.export(profileID: id, ledger: ledger, vaultDirectory: directory.appendingPathComponent("artifacts", isDirectory: true))
        try data.write(to: url, options: .atomic)
    }

    /// Re-imports an officer archive into this workspace's ledger + artifact vault. Local only.
    func importOfficerFile(from url: URL) throws {
        let data = try Data(contentsOf: url)
        try OfficerFileArchive.reimport(archive: data, into: &ledger,
                                        vaultDirectory: directory.appendingPathComponent("artifacts", isDirectory: true))
    }

    /// Adds files the operator chooses (attachments, screenshots, saved pages, photos…) to an officer's file. They are stored compressed,
    /// by content hash, and open under their real names.
    func addFiles(_ urls: [URL], to profileID: UUID) {
        var added = 0, skipped = 0, saved = 0
        for url in urls {
            guard let data = try? Data(contentsOf: url), data.count <= ArtifactVault.maxFileBytes,
                  let stored = try? vault.store(data, originalName: url.lastPathComponent) else { skipped += 1; continue }
            if ledger.artifacts.contains(where: { $0.profileID == profileID && $0.localSHA256 == stored.sha256 }) { skipped += 1; continue }
            var a = OfficialArtifact(profileID: profileID, kind: .file, title: url.lastPathComponent,
                                     url: URL(string: "platewatch-artifact://\(stored.sha256)")!, citation: SourceCitation(sourceType: .communityVerified), at: Date())
            a.recordCopy(fileName: stored.fileName, sha256: stored.sha256, bytes: stored.originalBytes, storedBytes: stored.storedBytes, originalName: url.lastPathComponent)
            ledger.artifacts.append(a); added += 1; saved += stored.originalBytes - stored.storedBytes
        }
        lastResearchNote = "Added \(added) file(s) to the file" + (skipped > 0 ? " (\(skipped) skipped: unreadable, too large or already there)" : "")
            + (saved > 0 ? "; compression saved \(saved / 1024) KB." : ".")
    }

    /// Parties of a case: from CourtListener when a token is stored, otherwise the full-named defendants in the caption (the text
    /// before " — " in a candidate's excerpt).
    private func parties(citationURL: URL?, caption: String?) async -> [CaseParty] {
        if let url = citationURL, let docket = CaseOfficerFinder.docketID(from: url),
           let token = RecordsCredentials.read(.courtListenerToken), !token.isEmpty {
            // CourtListener throttles bursts (HTTP 429): wait and try again a couple of times rather than skipping the case.
            for attempt in 0..<3 {
                do { let found = try await CourtListenerClient(token: token).parties(docketID: docket); if !found.isEmpty { return found }; break }
                catch CourtClientError.http(429) { try? await Task.sleep(for: .seconds(10 * Double(attempt + 1))) }
                catch { break }
            }
        }
        return CaseOfficerFinder.defendantsFromCaption(caption ?? "").map { CaseParty(name: $0, role: "Defendant") }
    }

    /// Merges duplicate files for the same person and resolves proposals whose person already has a file. Cheap; run before each pass.
    func tidyOfficerFiles() {
        var l = ledger
        let merged = l.mergeDuplicateProfiles()
        l.reconcileOfficerProposals()
        if merged > 0 || l != ledger { ledger = l; if merged > 0 { lastResearchNote = "Merged \(merged) duplicate officer file(s)." } }
    }

    private func mergeCaseResults(_ l: RecordsLedger) {
        ledger.profiles = l.profiles; ledger.incidents = l.incidents; ledger.officerProposals = l.officerProposals
        ledger.caseEntities = l.caseEntities; ledger.identifiedCases = l.identifiedCases
    }

    private func note(_ r: CaseOfficerReport, _ reference: String) {
        guard r.filesStarted + r.proposed + r.attached + r.agenciesRecorded > 0 else { return }
        lastResearchNote = "Case \(reference): \(r.filesStarted) file(s) started automatically, \(r.attached) attached to an existing file, \(r.proposed) proposed in the Inbox, \(r.agenciesRecorded) agency(ies) recorded."
    }

    /// Identifies the officers and government defendants in a watched (accepted) lawsuit, including co-defendants of an officer the
    /// case was attached to. Runs once per case (until a party list becomes available).
    func identifyOfficers(inIncident id: UUID) async {
        guard let incident = ledger.incidents.first(where: { $0.id == id }), incident.kind == .lawsuit,
              !ledger.wasIdentified(caseKey: id.uuidString) else { return }
        let caption = ledger.candidates.first(where: { $0.review == .accepted && $0.kind == incident.kind && $0.reference == incident.reference })?.excerpt.components(separatedBy: " — ").first
        let people = await parties(citationURL: incident.citations.first?.url, caption: caption)
        guard !people.isEmpty, let current = ledger.incidents.first(where: { $0.id == id }) else { return }
        var l = ledger
        let r = l.identifyOfficers(in: current, parties: people, roster: rosterNameIndex())
        l.markIdentified(caseKey: id.uuidString)
        mergeCaseResults(l); note(r, incident.reference)
    }

    /// Same for a pending Inbox case. `onlyLinked` limits it to cases research linked to an officer you already watch (co-defendants
    /// of watched officers); the optional "scan all pending Inbox cases" setting lifts that.
    func identifyOfficers(inCandidate key: String, onlyLinked: Bool) async {
        guard let c = ledger.candidates.first(where: { RecordsLedger.key($0) == key }), c.kind == .lawsuit, c.review == .pending,
              !ledger.wasIdentified(caseKey: key) else { return }
        let lead = ledger.lead(for: c).flatMap { $0.strength >= 0.25 ? $0 : nil }
        if onlyLinked && lead == nil { return }
        let people = await parties(citationURL: c.citation.url, caption: c.excerpt.components(separatedBy: " — ").first)
        guard !people.isEmpty else { return }
        var l = ledger
        let r = l.identifyOfficers(inCandidate: c, parties: people, roster: rosterNameIndex(), linkedOfficer: lead?.profileID)
        l.markIdentified(caseKey: key)
        mergeCaseResults(l); note(r, c.reference)
    }

    /// Reads the parties of every watched case attached to an officer that has not been read yet (cases attached before this existed,
    /// or whose party list was not available earlier).
    func identifyAttachedCases() async {
        for incident in ledger.incidents where incident.kind == .lawsuit && incident.subjectID != nil && !ledger.wasIdentified(caseKey: incident.id.uuidString) {
            await identifyOfficers(inIncident: incident.id)
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// Scans the pending cases that research linked to an officer (and, if enabled, every pending lawsuit), a few per pass.
    func identifyOfficersInInbox(limit: Int = 10) async {
        var done = 0
        for c in ledger.pending where c.kind == .lawsuit && !ledger.wasIdentified(caseKey: RecordsLedger.key(c)) {
            if done >= limit { break }
            let linked = ledger.lead(for: c).map { $0.strength >= 0.25 } ?? false
            guard linked || scanAllInboxCases else { continue }
            await identifyOfficers(inCandidate: RecordsLedger.key(c), onlyLinked: !scanAllInboxCases)
            done += 1
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// Optional: also read the parties of every pending Inbox lawsuit (off by default: it can start many files at once).
    var scanAllInboxCases: Bool = UserDefaults.standard.bool(forKey: "hubRecords_scanAllInbox") {
        didSet { UserDefaults.standard.set(scanAllInboxCases, forKey: "hubRecords_scanAllInbox") }
    }

    private func rosterNameIndex() -> RosterNameIndex {
        var entries: [RosterNameIndex.Entry] = []
        for (sourceID, snap) in rosterSnapshots {
            guard let source = RosterCatalog.source(id: sourceID) else { continue }
            for e in snap.entries { entries.append(.init(name: e.name, role: e.role, citation: snap.citation(for: e, source: source), state: source.state)) }
        }
        return RosterNameIndex(entries: entries)
    }

    /// Researches every official that is due (never researched, or not in the last week), one request at a time.
    func researchDueOfficials() async {
        for p in OfficialResearcher.due(in: ledger) {
            await researchOfficial(p.id)
            try? await Task.sleep(for: .seconds(2))
        }
    }
    /// Everything awaiting a human decision, derived from the ledger and the source watch.
    var inbox: ReviewInbox { ReviewInbox.build(ledger: ledger, watch: sourceWatch) }
    private var undoState: (label: String, ledger: RecordsLedger, watch: SourceWatchLog)?
    var undoLabel: String? { undoState?.label }

    /// Applies an inbox decision and remembers the state before it, so the last decision can be undone.
    func decide(_ action: ReviewInbox.Action, on item: ReviewInbox.Item) throws {
        var l = ledger, w = sourceWatch
        try ReviewInbox.perform(action, on: item, ledger: &l, watch: &w)
        undoState = (item.kind == .source ? "review" : action == .accept ? "accept" : "reject", ledger, sourceWatch)
        ledger = l; sourceWatch = w
    }

    /// The research lead for an inbox record item, with the official's name.
    func lead(forInboxItem item: ReviewInbox.Item) -> (profileID: UUID, name: String, reason: String, strength: Double)? {
        guard item.kind == .record, let id = UUID(uuidString: String(item.id.dropFirst("record:".count))),
              let c = ledger.candidates.first(where: { $0.id == id }), let lead = ledger.lead(for: c),
              let p = ledger.profiles.first(where: { $0.id == lead.profileID }) else { return nil }
        return (p.id, p.name, lead.reason, lead.strength)
    }

    /// One human step: accept the record and attach it to the chosen official. Undoable like other inbox decisions.
    func acceptAndAttach(_ item: ReviewInbox.Item, to profileID: UUID) {
        guard let id = UUID(uuidString: String(item.id.dropFirst("record:".count))) else { return }
        var l = ledger
        guard (try? l.acceptAndAttach(candidateID: id, to: profileID)) != nil else { return }
        undoState = ("accept & attach", ledger, sourceWatch)
        ledger = l
    }

    func undoLast() {
        guard let u = undoState else { return }
        ledger = u.ledger; sourceWatch = u.watch; undoState = nil
    }
    private(set) var lastSourceReport: SourceWatcher.Report?
    private(set) var refreshingFeeds: Set<UUID> = []
    /// Minutes between automatic refreshes of every followed feed; 0 = off. Persisted in UserDefaults.
    var autoRefreshMinutes: Int = UserDefaults.standard.integer(forKey: "hubRecords_rssAutoRefreshMinutes") {
        didSet {
            UserDefaults.standard.set(autoRefreshMinutes, forKey: "hubRecords_rssAutoRefreshMinutes")
            startAutoRefresh()
        }
    }
    private(set) var lastAutoRefresh: Date?
    private var autoRefreshTask: Task<Void, Never>?
    var lastError = ""
    private(set) var currentCourtQuery = ""
    private(set) var currentCourtSource = ""
    private(set) var courtSearchRunning = false
    private var courtSearchGeneration = UUID()
    private var currentCourtIDs: Set<UUID> = []

    var currentCourtResults: [RecordCandidate] {
        ledger.pending.filter { currentCourtIDs.contains($0.id) }
    }

    /// Search membership is transient; saved candidates and accepted records are never deleted by a search.
    @discardableResult
    func runCourtSearch(query: String, source: String,
                        fetch: () async throws -> [RecordCandidate]) async -> Int {
        let generation = UUID()
        courtSearchGeneration = generation
        currentCourtQuery = query
        currentCourtSource = source
        currentCourtIDs = []
        courtSearchRunning = true
        lastError = ""
        defer { if courtSearchGeneration == generation { courtSearchRunning = false } }
        do {
            let found = try await fetch()
            guard courtSearchGeneration == generation else { return 0 }
            let added = ledger.add(found)
            // Ledger deduplication retains the original UUID, including when the same search is repeated.
            let keys = Set(found.map(Self.courtKey))
            currentCourtIDs = Set(ledger.candidates.filter { keys.contains(Self.courtKey($0)) }.map(\.id))
            return added
        } catch {
            guard courtSearchGeneration == generation else { return 0 }
            lastError = "\(source): \(error)"
            return 0
        }
    }

    private static func courtKey(_ c: RecordCandidate) -> String {
        "\(c.kind.rawValue)|\(c.reference)|\(c.citation.excerptHashSHA256 ?? "")"
    }
    /// Imported open-data rosters by source id (names + titles only; the portal is asked for nothing else).
    private(set) var rosterSnapshots: [String: RosterSnapshot] = [:]
    var rosterProgress: [String: Int] = [:]
    let directory: URL

    private let trackerStore: JSONFileStore<FOIATracker>
    private let ledgerStore: JSONFileStore<RecordsLedger>
    private let budgetStore: JSONFileStore<PacerBudget>
    private let rssStore: JSONFileStore<RSSLibrary>
    private let watchStore: JSONFileStore<SourceWatchLog>

    init(directory: URL = RecordsWorkspace.defaultDirectory) {
        self.directory = directory
        trackerStore = .init(url: directory.appendingPathComponent("foia-requests.json"))
        ledgerStore = .init(url: directory.appendingPathComponent("ledger.json"))
        budgetStore = .init(url: directory.appendingPathComponent("pacer-budget.json"))
        rssStore = .init(url: directory.appendingPathComponent("rss-feeds.json"))
        watchStore = .init(url: directory.appendingPathComponent("source-watch.json"))
        tracker = trackerStore.load(default: FOIATracker())
        ledger = ledgerStore.load(default: RecordsLedger())
        budget = budgetStore.load(default: PacerBudget())
        rss = rssStore.load(default: RSSLibrary())
        sourceWatch = watchStore.load(default: SourceWatchLog())
        for source in RosterCatalog.all {
            let snap = rosterStore(source.id).load(default: RosterSnapshot(sourceID: source.id, importedAt: .distantPast, asOf: nil, entries: []))
            if !snap.entries.isEmpty { rosterSnapshots[source.id] = snap }
        }
    }

    /// Re-checks the pages the ledger cites. Reads only URLs already cited locally; at most once a day each. Manual for now.
    func checkCitedSources() async {
        guard !checkingSources else { return }
        checkingSources = true
        defer { checkingSources = false }
        sourceWatch.sync(urls: ledger.citedURLs())
        var log = sourceWatch
        let robots = RobotsCache(session: URLSession(configuration: .ephemeral), userAgent: FeedRunner.userAgent)
        // CourtListener docket pages return 403 to ordinary fetches; verify those citations through its API instead. The token
        // is optional and only ever goes into the Authorization header of that request.
        let court = CourtListenerDocketSource(token: RecordsCredentials.read(.courtListenerToken))
        lastSourceReport = await SourceWatcher(policy: WatchRobotsPolicy(cache: robots), substitute: court).check(&log)
        sourceWatch = log
    }

    /// Opt-in daily check of cited pages (off by default, like feed auto-refresh). The watcher itself never re-fetches a page
    /// more than once per ~20 hours, so the loop only needs to wake a few times a day.
    var autoCheckSources: Bool = UserDefaults.standard.bool(forKey: "hubRecords_sourceAutoCheck") {
        didSet { UserDefaults.standard.set(autoCheckSources, forKey: "hubRecords_sourceAutoCheck"); startSourceSchedule() }
    }
    private var sourceTask: Task<Void, Never>?

    func startSourceSchedule() {
        sourceTask?.cancel(); sourceTask = nil
        guard autoCheckSources else { return }
        sourceTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.tidyOfficerFiles()
                await self.checkCitedSources()
                if self.autoResearchOfficials { await self.researchDueOfficials(); await self.identifyAttachedCases(); await self.identifyOfficersInInbox() }
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }

    private func rosterStore(_ id: String) -> JSONFileStore<RosterSnapshot> {
        JSONFileStore(url: directory.appendingPathComponent("roster-\(id).json"), pretty: false)
    }

    /// One-click import of a catalogue roster. Returns the entry count (0 on failure; the reason is in `lastError`).
    func importCatalogRoster(_ source: RosterSource) async -> Int {
        rosterProgress[source.id] = 0
        defer { rosterProgress[source.id] = nil }
        do {
            let snap = try await RosterFetcher(appToken: SourceCredentials.socrataToken).fetch(source) { n in Task { @MainActor in RecordsWorkspace.shared.rosterProgress[source.id] = n } }
            try rosterStore(source.id).save(snap)
            rosterSnapshots[source.id] = snap
            lastError = ""
            return snap.entries.count
        } catch { lastError = "Roster import failed (\(source.title)): \(error)\((error as? RosterFetcher.FetchError) == .http(429) ? " — Socrata is throttling; add an app token in Settings › Source API keys or retry later." : "")"; return 0 }
    }

    func addOfficial(_ entry: RosterSnapshot.Entry, from source: RosterSource) -> OfficialProfile? {
        guard let snap = rosterSnapshots[source.id] else { return nil }
        do { return try ledger.addProfile(from: entry, snapshot: snap, source: source) }
        catch { lastError = "\(error)"; return nil }
    }

    static var defaultDirectory: URL {
        #if DEBUG
        if CommandLine.arguments.contains("-PWVisualQA") { return FileManager.default.temporaryDirectory.appendingPathComponent("PlateWatchVisualQA/records") }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PlateWatchHub/records", isDirectory: true)
    }

    private func save<T: Codable & Sendable>(_ value: T, _ store: JSONFileStore<T>) {
        do { try store.save(value) } catch { lastError = "Could not save: \(error.localizedDescription)" }
    }

    /// Index used by the Review pane; rebuilt on demand (the ledger is small).
    var unitIndex: UnitRecordsIndex { UnitRecordsIndex(ledger: ledger) }

    /// Runs a CourtListener search and replaces the visible search results, preserving saved candidates.
    func searchCourtListener(query: String) async -> Int {
        let client = CourtListenerClient(token: RecordsCredentials.read(.courtListenerToken))
        return await runCourtSearch(query: query, source: "CourtListener") {
            let dockets = try await client.search(query: query)
            let now = Date()
            return dockets.map { $0.candidate(retrievedAt: now) }
        }
    }

    /// PACER party search with the user's own account and existing budget controls.
    func searchPacer(partyName: String, otpCode: String? = nil) async -> Int {
        return await runCourtSearch(query: partyName, source: "PACER") {
            guard let login = RecordsCredentials.read(.pacerLogin), let password = RecordsCredentials.read(.pacerPassword) else {
                throw CourtSearchFailure.message("Add your PACER login in Court sources first.")
            }
            var client = PacerClient(budget: budget)
            do {
                let dockets = try await client.findCases(partyName: partyName, loginID: login, password: password,
                                                         clientCode: RecordsCredentials.read(.pacerClientCode), otpCode: otpCode)
                budget = client.budget
                let now = Date()
                return dockets.map { $0.candidate(retrievedAt: now) }
            } catch PacerClient.Failure.budgetDenied(let reason) { throw CourtSearchFailure.message(reason) }
            catch PacerClient.Failure.authFailed(let why) {
                throw CourtSearchFailure.message("Sign-in failed (\(why)). Check your PACER credentials and client code.")
            }
        }
    }

    private enum CourtSearchFailure: Error, CustomStringConvertible {
        case message(String)
        var description: String { switch self { case .message(let text): text } }
    }

    func importList(csv: String, source: PublishedListImporter.Source, columns: PublishedListImporter.Columns) -> Int {
        do {
            let added = ledger.add(try PublishedListImporter().candidates(fromCSV: csv, source: source, columns: columns))
            lastError = ""
            return added
        } catch { lastError = "Import failed: \(error)"; return 0 }
    }

    func importRoster(csv: String, source: RosterImporter.Source, columns: RosterImporter.Columns) -> Int {
        do {
            let added = ledger.addRoster(try RosterImporter().candidates(fromCSV: csv, source: source, columns: columns))
            lastError = ""
            return added
        } catch { lastError = "Roster import failed: \(error)"; return 0 }
    }

    /// One-click import of a catalogue list into pending candidates. Returns how many were new.
    func importKnownList(_ source: RecordSource) async -> Int {
        do {
            let found = try await RecordSourceFetcher().candidates(from: source)
            lastError = ""
            return ledger.add(found)
        } catch { lastError = "Import failed (\(source.title)): \(error)"; return 0 }
    }

    // MARK: RSS reader

    /// Fetches one feed (https only, size-capped). Failures are kept on the subscription, not thrown.
    @discardableResult
    func refreshFeed(_ id: UUID, manual: Bool = true) async -> Int {
        guard let sub = rss.subscriptions.first(where: { $0.id == id }) else { return 0 }
        // Automatic passes leave a failing feed alone until its backoff expires; a manual refresh always tries.
        if !manual, !rss.isDueForAutomaticRefresh(id) { return 0 }
        guard refreshingFeeds.insert(id).inserted else { return 0 }
        defer { refreshingFeeds.remove(id) }
        do {
            switch try await RSSFetcher().fetchIfChanged(sub.url, etag: sub.etag, lastModified: sub.lastModified) {
            case .notModified:
                rss.recordNotModified(for: id)
                return 0
            case .updated(let parsed, let etag, let lastModified):
                rss.storeValidators(etag: etag, lastModified: lastModified, for: id)
                return rss.merge(parsed, into: id)
            }
        } catch {
            rss.recordFailure("\(error)", for: id)
            return 0
        }
    }

    /// Refreshes every subscription sequentially so no host is hit in parallel.
    @discardableResult
    func refreshAllFeeds(manual: Bool = true) async -> Int {
        var added = 0
        for sub in rss.subscriptions { added += await refreshFeed(sub.id, manual: manual) }
        return added
    }

    /// (Re)starts the timer. Safe to call repeatedly; one loop runs at a time and it sleeps between passes.
    func startAutoRefresh() {
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
        guard autoRefreshMinutes > 0 else { return }
        let interval = autoRefreshMinutes
        autoRefreshTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval * 60))
                guard !Task.isCancelled, let self else { return }
                await self.refreshAllFeeds(manual: false)
                self.lastAutoRefresh = Date()
            }
        }
    }

    func subscribeToFeed(urlText: String, title: String = "", group: String = "") async -> Bool {
        guard let url = URL(string: urlText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            lastError = "That is not a valid web address."; return false
        }
        do {
            let sub = try rss.subscribe(title: title, url: url, group: group)
            lastError = ""
            await refreshFeed(sub.id)
            return true
        } catch RSSLibrary.AddError.insecure { lastError = "Feed addresses must start with https://"
        } catch RSSLibrary.AddError.duplicate { lastError = "You already follow that feed."
        } catch { lastError = "That is not a valid feed address." }
        return false
    }

    func importOPML(_ data: Data) -> Int {
        var added = 0
        for entry in OPML.parse(data) {
            if (try? rss.subscribe(title: entry.title, url: entry.url, group: entry.group)) != nil { added += 1 }
        }
        return added
    }

    /// Saves a feed entry as a *pending* cited candidate in the normal review queue.
    @discardableResult
    func saveFeedItemForReview(_ item: RSSItem) -> Bool {
        let title = rss.subscriptions.first { $0.id == item.feedID }?.title ?? "RSS feed"
        return ledger.add([rss.candidate(for: item, feedTitle: title)]) > 0
    }
}
