import AVFoundation
import FeedIngest
import PlateSync
import SwiftUI

/// The Hub's main window: one place to see and control every source, the analysis models, review, and
/// (for enrolled moderators only) moderation.
struct ConsoleView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case dashboard = "Dashboard", live = "Live", feeds = "Public feeds", map = "Map", cameras = "Cameras & ingest", review = "Review", models = "Models", records = "Records & FOIA", watch = "Unit watch"
        case moderation = "Moderation", settings = "Settings", assistant = "Assistant", research = "NVIDIA research"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .dashboard: return "gauge.with.dots.needle.33percent"
            case .live: return "eye"
            case .review: return "tray.full"
            case .feeds: return "antenna.radiowaves.left.and.right"
            case .map: return "map"
            case .cameras: return "video"
            case .models: return "cpu"
            case .records: return "doc.text.magnifyingglass"
            case .watch: return "binoculars"
            case .moderation: return "checkmark.shield"
            case .settings: return "gearshape"
            case .assistant: return "sparkles"
            case .research: return "doc.text.magnifyingglass"
            }
        }
    }

    let hub: HubController
    @Environment(\.openWindow) private var openWindow
    @State private var selection: Pane? = .dashboard
    @State private var feedsVisited = false
    @State private var visited: Set<Pane> = []
    @AppStorage("hubAppearance") private var appearance = "system"
    @AppStorage(Phosphor.defaultsKey) private var phosphor = Phosphor.green.rawValue
    /// Whether a moderator credential exists. Read off the main thread: a Keychain access prompt must never freeze the window.
    @State private var moderator = false

    private var panes: [Pane] { Pane.allCases.filter { $0 != .moderation || moderator } }

    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 2) {
                HUDLabel("PlateWatch Hub", color: HubTheme.accent).padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 8)
                ForEach(panes) { pane in
                    Button { selection = pane } label: { HUDSidebarRow(title: pane.rawValue, icon: pane.icon, selected: selection == pane,
                                                       badge: pane == .records ? RecordsWorkspace.shared.inbox.total : 0) }
                        .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6).padding(.vertical, 8)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(HubTheme.inset.opacity(0.9))
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
        } detail: {
            ZStack {
                // Mount on first visit, then retain browser controls and native scroll on navigation.
                if selection == .feeds || feedsVisited {
                    FeedsPane(hub: hub, isActive: selection == .feeds, onOpenLive: { selection = .live }, onShowOnMap: { selection = .map })
                        .opacity(selection == .feeds ? 1 : 0)
                        .allowsHitTesting(selection == .feeds)
                        .accessibilityHidden(selection != .feeds).disabled(selection != .feeds)
                }
                if selection == .map || visited.contains(.map) {
                    MapPane(hub: hub, isActive: selection == .map, onOpenLive: { selection = .live })
                        .opacity(selection == .map ? 1 : 0).allowsHitTesting(selection == .map)
                        .accessibilityHidden(selection != .map).disabled(selection != .map)
                }
                if selection == .live || visited.contains(.live) {
                    LivePane(hub: hub, isActive: selection == .live)
                        .opacity(selection == .live ? 1 : 0).allowsHitTesting(selection == .live)
                        .accessibilityHidden(selection != .live).disabled(selection != .live)
                }
                if selection == .records || visited.contains(.records) {
                    RecordsPane().opacity(selection == .records ? 1 : 0)
                        .allowsHitTesting(selection == .records).accessibilityHidden(selection != .records).disabled(selection != .records)
                }
                if selection == .assistant || visited.contains(.assistant) {
                    AssistantPane(hub: hub, assistant: hub.assistant).opacity(selection == .assistant ? 1 : 0)
                        .allowsHitTesting(selection == .assistant).accessibilityHidden(selection != .assistant).disabled(selection != .assistant)
                }
                if selection == .research || visited.contains(.research) {
                    NIMResearchPane().opacity(selection == .research ? 1 : 0)
                        .allowsHitTesting(selection == .research).accessibilityHidden(selection != .research).disabled(selection != .research)
                }
                if selection == .watch || visited.contains(.watch) {
                    UnitWatchPane().opacity(selection == .watch ? 1 : 0)
                        .allowsHitTesting(selection == .watch).accessibilityHidden(selection != .watch).disabled(selection != .watch)
                }
                if selection == .review || visited.contains(.review) {
                    ReviewPane(hub: hub, onQueueChange: hub.refreshPendingCount).opacity(selection == .review ? 1 : 0)
                        .allowsHitTesting(selection == .review).accessibilityHidden(selection != .review).disabled(selection != .review)
                }
                Group {
                switch selection ?? .dashboard {
                case .dashboard: DashboardPane(hub: hub, onNavigate: { selection = $0 })
                case .live: Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                case .review: Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                case .watch: Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                case .feeds, .map: Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                case .cameras: CamerasPane(hub: hub)
                case .models: ModelsPane(hub: hub)
                case .records: Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                case .moderation: ModerationPane(onSignOut: { moderator = false; selection = .dashboard })
                case .settings: SettingsPane(hub: hub, moderator: $moderator)
                case .assistant, .research: Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(HUDBackdrop())
        }
        .hubChrome(backdrop: false)
        .onChange(of: selection) { _, pane in
            if pane == .feeds { feedsVisited = true }
            if let pane { visited.insert(pane) }
            hub.agentBridge?.currentPane = String(describing: pane ?? .dashboard)
        }
        .onAppear { hub.agentBridge?.currentPane = String(describing: selection ?? .dashboard) }
        .onDisappear { hub.agentBridge?.currentPane = "closed" }
        .onReceive(NotificationCenter.default.publisher(for: HubAgentBridge.navigation)) { note in
            if let key = note.object as? String {
                selection = Pane.allCases.first { String(describing: $0) == key } ?? selection
            }
        }
        .task { moderator = await Task.detached { ModeratorAccess.isEnrolled }.value }
        .navigationTitle((HubQAFixture.enabled ? "Synthetic QA · " : "") + (selection?.rawValue ?? "PlateWatch Hub"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Hub Help", systemImage: "questionmark.circle") { openWindow(id: "hub-help") }
                    .help("Feed status, favorites, blocks and Live analysis (⌘?)")
            }
        }
        .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
        .frame(minWidth: 1000, minHeight: 600)
    }
}

private struct Stat: View {
    let title: String, value: String
    var icon = "chart.bar"
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                HUDLabel(title)
                Spacer(minLength: 4)
                Image(systemName: icon).font(.system(size: 12)).foregroundStyle(HubTheme.accent.opacity(0.85))
            }
            Text(value).font(HubTheme.mono(30, .semibold)).monospacedDigit().foregroundStyle(HubTheme.textPrimary)
                .shadow(color: HubTheme.accent.opacity(0.35), radius: 8)
                .minimumScaleFactor(0.6).lineLimit(1)
        }
        .padding(14).frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        .hudPanel()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityIdentifier("dashboard-stat-\(identifierSlug)")
    }

    private var identifierSlug: String {
        title.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}

struct DashboardPane: View {
    @ObservedObject var hub: HubController
    let onNavigate: (ConsoleView.Pane) -> Void
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    HUDLabel("PlateWatch Hub · situation overview", color: HubTheme.accent)
                    Text("Your fleet observatory").font(.system(size: 30, weight: .semibold, design: .rounded))
                    Text("On-device analysis · fleet-only evidence · counts for this session")
                        .font(HubTheme.mono(11)).foregroundStyle(HubTheme.textSecondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150))], spacing: 12) {
                    Stat(title: "Frames analysed", value: "\(hub.framesAnalyzed)", icon: "viewfinder")
                    Stat(title: "Public feed frames", value: "\(hub.feedFramesAnalyzed)", icon: "antenna.radiowaves.left.and.right")
                    Stat(title: "Fleet hits today", value: "\(hub.fleetHitsToday)", icon: "car.side")
                    Stat(title: "Skipped while busy", value: "\(hub.framesDropped)", icon: "pause.circle")
                    Stat(title: "Outbox pending", value: "\(hub.pendingCount)", icon: "tray.and.arrow.up")
                    Stat(title: "Active PlateWatch sessions", value: hub.presenceStatus == "Live" ? "\(hub.presenceAggregate.activeSessions)" : (hub.presenceEnabled ? "—" : "Off"), icon: "person.2.wave.2")
                    Stat(title: "Live processors", value: hub.presenceStatus == "Live" ? "\(hub.presenceAggregate.activeProcessors)" : (hub.presenceEnabled ? "—" : "Off"), icon: "wave.3.right")
                }
                HStack(spacing: 12) {
                    dashboardAction("Browse cameras", icon: "antenna.radiowaves.left.and.right", pane: .feeds)
                    dashboardAction("Review evidence", icon: "tray.full", pane: .review)
                    dashboardAction("Records & FOIA", icon: "doc.text.magnifyingglass", pane: .records)
                }.buttonStyle(HUDButtonStyle())
                hudSection("Sources") {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("Analysis", value: hub.modelStatus)
                        LabeledContent("Delivery", value: hub.syncStatus)
                        LabeledContent("Snapshot server", value: hub.snapshotServerStatus)
                        LabeledContent("RTSP streams", value: hub.rtspServerStatus)
                        LabeledContent("Live demand") {
                            if hub.presenceEnabled {
                                if hub.presenceStatus == "Live" {
                                    Text("\(hub.presenceAggregate.activeSessions) sessions · \(hub.presenceAggregate.activeProcessors) processors · refreshed ")
                                    + Text(hub.presenceAggregate.generatedAt, style: .time)
                                } else {
                                    Text(hub.presenceStatus)
                                }
                            } else {
                                Text("Opt-in in Settings")
                            }
                        }
                        LabeledContent("Ingest folder") {
                            Text(hub.ingestFolder.lastPathComponent).help(hub.ingestFolder.path)
                                .textSelection(.enabled)
                        }
                        FeedStatusRow(runner: hub.feedRunner)
                    }.padding(4)
                }
                hudSection("Plate reading") {
                    Text(hub.platesAllowed
                         ? "Enabled for this Hub's location."
                         : "Off: no home location set (or none we can place in the US). Set the home location in Settings.")
                        .padding(4)
                }
            }.padding(24)
        }
    }

    /// A titled console panel in place of `GroupBox` (same content, HUD styling).
    private func hudSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HUDLabel(title)
            content().font(.callout)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .hudPanel()
    }

    private func dashboardAction(_ title: String, icon: String, pane: ConsoleView.Pane) -> some View {
        Button(title, systemImage: icon) {
            onNavigate(pane)
        }.help("Open \(title.lowercased())")
    }
}

struct CamerasPane: View {
    @ObservedObject var hub: HubController
    @State private var rtspURL = ""
    @State private var devices: [AVCaptureDevice] = []

    private var rtspCandidate: String {
        rtspURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var validRTSPURL: URL? {
        guard let url = URL(string: rtspCandidate),
              url.scheme?.lowercased() == "rtsp",
              url.host?.isEmpty == false else { return nil }
        return url
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox("Wi-Fi / IP cameras") {
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent("Snapshot endpoint", value: hub.snapshotPort == 0 ? hub.snapshotServerStatus
                                       : "http://<this-mac>:\(hub.snapshotPort)/snapshot (Bonjour: _platewatch-snapshot._tcp)")
                        LabeledContent("Watched folder", value: hub.ingestFolder.path)
                        Button("Choose folder…") { hub.chooseIngestFolder() }
                    }.padding(4)
                }
                GroupBox("RTSP streams") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            TextField("rtsp://camera.local/stream", text: $rtspURL).textFieldStyle(.roundedBorder)
                            Button("Start") {
                                guard let url = validRTSPURL else { return }
                                hub.startRTSPStream(url: url.absoluteString)
                                rtspURL = ""
                            }
                            .disabled(validRTSPURL == nil)
                        }
                        if !rtspURL.isEmpty && validRTSPURL == nil {
                            Label("Enter an rtsp:// URL with a camera host.", systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(HubTheme.amber)
                        }
                        ForEach(hub.rtspStreams.keys.sorted(), id: \.self) { url in
                            let s = hub.rtspStreams[url]
                            HStack {
                                Text(url).monospaced().lineLimit(1)
                                Spacer()
                                Text("\(s?.status ?? "") · \(s?.framesAnalyzed ?? 0) frames · \(s?.fleetHits ?? 0) hits").font(.caption)
                                Button("Stop") { hub.stopRTSPStream(url: url) }
                            }
                        }
                    }.padding(4)
                }
                GroupBox("Cameras on this Mac (incl. iPhone via Continuity Camera)") {
                    VStack(alignment: .leading, spacing: 6) {
                        if devices.isEmpty { Text("None found.").foregroundStyle(.secondary) }
                        ForEach(devices, id: \.uniqueID) { Label($0.localizedName, systemImage: "camera") }
                        Text("Open the Live pane to analyse a camera or a video file.")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(4)
                }
            }.padding()
        }
        .onAppear {
            devices = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
                                                       mediaType: .video, position: .unspecified).devices
        }
    }
}

struct ModelsPane: View {
    @ObservedObject var hub: HubController
    @State private var refreshing = false

    private var statusIsHealthy: Bool {
        hub.modelStatus.localizedStandardContains("active")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    HUDLabel("PlateWatch Hub · model center", color: HubTheme.accent)
                    Text("On-device analysis")
                        .font(.system(size: 30, weight: .semibold, design: .rounded))
                    Text("Pinned local assets, visible health, and no frame uploads")
                        .font(HubTheme.mono(11)).foregroundStyle(HubTheme.textSecondary)
                }

                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: statusIsHealthy ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(statusIsHealthy ? HubTheme.live : HubTheme.amber)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Analysis availability").font(.headline)
                            Text(hub.modelStatus).foregroundStyle(.secondary)
                        }
                        Spacer()
                        HUDStatusChip(text: statusIsHealthy ? "Ready" : "Check", color: statusIsHealthy ? HubTheme.live : HubTheme.amber)
                    }
                    Divider()
                    Label("CoreML runs locally on this Mac. Models are resolved from the SHA-256-pinned registry; a developer override may be used from Application Support.", systemImage: "lock.shield")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
                .hudPanel()

                VStack(alignment: .leading, spacing: 10) {
                    HUDLabel("Operations")
                    HStack {
                        Label("Refresh the local model inventory", systemImage: "arrow.clockwise")
                        Spacer()
                        Button(refreshing ? "Checking…" : "Check for model updates") {
                            refreshing = true
                            Task {
                                await hub.refreshModels()
                                refreshing = false
                            }
                        }
                        .disabled(refreshing)
                    }
                    Text("A refresh checks the configured source and updates only verified model assets. It does not upload frames or change the fleet-only moderation boundary.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .hudPanel()
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .topLeading)
        }
    }
}

struct SettingsPane: View {
    @ObservedObject var hub: HubController
    @Binding var moderator: Bool
    @AppStorage("hubGeohash6") private var geohash = ""
    @AppStorage("hubSnapshotPort") private var port = 8088
    @AppStorage("hubAppearance") private var appearance = "system"
    @AppStorage(Phosphor.defaultsKey) private var phosphor = Phosphor.green.rawValue
    @State private var server = ""
    @State private var token = ""
    @State private var note = ""
    @State private var presenceServer = SyncSettings.load().mirrorURL ?? ""
    @State private var presenceServerMessage = ""

    private func savePresenceServer() {
        do {
            var settings = SyncSettings.load()
            settings.mirrorURL = presenceServer
            try settings.save()
            presenceServerMessage = "Saved. Presence uses \(SyncBackends.mirrorURL().absoluteString)."
            hub.refreshPresence()
        } catch { presenceServerMessage = error.localizedDescription }
    }

    var body: some View {
        Form {
            BackendConnectionSection()
            NIMSettingsSection()
            Section("Appearance") {
                Picker("Phosphor", selection: $phosphor) {
                    ForEach(Phosphor.allCases) { Text($0.title).tag($0.rawValue) }
                }.pickerStyle(.segmented)
                Text("The console's glow colour: classic green, or amber. Fleet hits on video use the other colour so they stand out.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Color scheme", selection: $appearance) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }.pickerStyle(.segmented)
                Text("Applies to the Hub console. Your Mac’s appearance stays unchanged.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HomeLocationSection(hub: hub, geohash: $geohash)
            Section("Source API keys") {
                Text("Catalogue providers whose supported access route requires a developer key. Keys are stored in this Mac's Keychain and are sent only to that provider's catalogue API — never to camera image hosts. After saving a key, import the catalogue from the Public feeds pane.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(SourceCredentials.providers) { provider in
                    SourceKeyRow(provider: provider)
                }
            }
            Section("Hub") {
                TextField("Preferred snapshot port", value: $port, format: .number.grouping(.never))
                    .onSubmit { Task { await hub.restartSnapshotServer(port: UInt16(clamping: port)) } }
                Toggle("Share live processing counts", isOn: Binding(get: { hub.presenceEnabled }, set: { hub.presenceEnabled = $0 }))
                    .onChange(of: hub.presenceEnabled) { _, _ in hub.refreshPresence() }
                Text("Shares only an anonymous, expiring count of active processing consoles and selected feeds. No plates, frames, names, or history leave this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Presence status") { Text(hub.presenceStatus).foregroundStyle(hub.presenceStatus == "Live" ? Color.green : Color.secondary) }
                Text("Signed builds share counts through iCloud (CloudKit public database: anonymous leases that expire after two minutes). Unsigned development builds use the server address below instead.")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("Development server (https://…, blank = this Mac, port 8083)", text: $presenceServer)
                    .onSubmit { savePresenceServer() }
                if !presenceServerMessage.isEmpty { Text(presenceServerMessage).font(.caption).foregroundStyle(.secondary) }
            }
            if ModeratorAccess.enrollmentOffered || moderator {
                Section("Moderator") {
                    if moderator {
                        Text("Enrolled for \(ModeratorAccess.serverURL?.host ?? "?")")
                        Button("Sign out") { ModeratorAccess.remove(); moderator = false }
                    } else {
                        TextField("Server URL (https://…)", text: $server)
                        SecureField("Moderator token", text: $token)
                        Button("Enrol") {
                            if let url = URL(string: server), url.scheme == "https" || url.host == "127.0.0.1" || url.host == "localhost",
                               ModeratorAccess.enroll(token: token, server: url) {
                                token = ""; moderator = true; note = ""
                            } else { note = "Enter an https:// server URL (or localhost) and a token." }
                        }.disabled(server.isEmpty || token.isEmpty)
                        if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.red) }
                    }
                }
            }
        }
        .formStyle(.grouped).padding()
    }
}
