import AccountabilityKit
import PlateKit
import SwiftUI

/// Officials (public capacity only), unit links and record attachment. Every step is an explicit, cited human action:
/// a link starts as an inference that is never shown, and is confirmed only with an external citation.
struct RecordsPeopleView: View {
    @State private var workspace = RecordsWorkspace.shared
    @State private var name = ""
    @State private var role = ""
    @State private var rosterURL = ""
    @State private var selected: OfficialProfile.ID?
    @State private var unit = ""
    @State private var agencyKey = ""
    @State private var linkURL = ""
    @State private var confirmURL = ""
    @State private var confirmType: SourceCitation.SourceType = .agencyRoster
    @State private var message = ""
    @State private var sourceID = RosterCatalog.all[0].id
    @State private var importing = false
    @State private var search = ""
    @State private var addType: SourceCitation.SourceType = .agencyRoster
    @State private var reviewReason = ""

    private var profile: OfficialProfile? { workspace.ledger.profiles.first { $0.id == selected } }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ScrollView { VStack(alignment: .leading, spacing: 8) {
                if !workspace.ledger.pendingLinks.isEmpty { GroupBox("Proposed links awaiting review") { linkQueue } }
                GroupBox("Add an official (public capacity)") { addForm }
                List(workspace.ledger.profiles, selection: $selected) { p in
                    VStack(alignment: .leading) { Text(p.name).fontWeight(.medium); Text(p.role).font(.caption).foregroundStyle(.secondary) }.tag(p.id)
                }.frame(height: 150)
                GroupBox("Cited sources — still there?") { sourceCheck }
                GroupBox("Police rosters (open data)") { catalogue }
                GroupBox("Import a roster from a CSV file") {
                    VStack(alignment: .leading) {
                        Text("Reads only the name, role and unit columns you name; everything else in the file is ignored and not stored. Rows arrive as pending.")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("Import roster…") { importRoster() }
                            if !workspace.ledger.pendingRoster.isEmpty {
                                Text("\(workspace.ledger.pendingRoster.count) pending").font(.caption)
                            }
                        }
                        ForEach(workspace.ledger.pendingRoster.prefix(8)) { c in
                            HStack {
                                Text("\(c.name) · \(c.role)\(c.unitNumber.map { " · unit \($0)" } ?? "")").font(.caption).lineLimit(1)
                                Button("Accept") { _ = try? workspace.ledger.acceptRoster(candidateID: c.id) }.controlSize(.small)
                                Button("Reject") { workspace.ledger.rejectRoster(candidateID: c.id) }.controlSize(.small)
                            }
                        }
                        if workspace.ledger.pendingRoster.count > 8 { Text("…and \(workspace.ledger.pendingRoster.count - 8) more").font(.caption2) }
                        if !workspace.lastError.isEmpty { Text(workspace.lastError).font(.caption).foregroundStyle(.red) }
                    }.padding(4)
                }
            } }.frame(width: 340)
            Divider()
            if let p = profile { detail(p) } else {
                ContentUnavailableView("Officials and unit links", systemImage: "person.text.rectangle",
                                       description: Text("Add an official with a source, propose which fleet unit they are assigned to, and confirm it with a second, external citation. Only confirmed links ever appear next to a recognised vehicle."))
            }
        }
    }

    @ViewBuilder private func detail(_ p: OfficialProfile) -> some View {
        let links = workspace.ledger.links.filter { $0.officialID == p.id }
        let records = workspace.ledger.incidents.filter { $0.subjectID == p.id }
        let unassigned = workspace.ledger.incidents.filter { $0.subjectID == nil }
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(p.name).font(.title3.bold())
                Text(p.role)
                HStack {
                    Button(workspace.researching.contains(p.id) ? "Researching…" : "Research now", systemImage: "magnifyingglass") {
                        Task { await workspace.researchOfficial(p.id) }
                    }.disabled(workspace.researching.contains(p.id))
                    Text(workspace.ledger.researchedAt[p.id.uuidString].map { "Last researched \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Not researched yet")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Social profiles", isOn: Binding(get: { workspace.includeSocialProfiles }, set: { workspace.includeSocialProfiles = $0 }))
                        .toggleStyle(.checkbox).font(.caption)
                        .help("Also look for public social-media profiles that name the person with an official role. Needs the Brave Search key; results are unverified links only (no content or photos are fetched).")
                    Toggle("Scan all pending cases", isOn: Binding(get: { workspace.scanAllInboxCases }, set: { workspace.scanAllInboxCases = $0 }))
                        .toggleStyle(.checkbox).font(.caption)
                        .help("Off: only pending Inbox cases that research linked to an officer you watch are read for co-defendants. On: every pending lawsuit is read, which can start many files at once.")
                    Toggle("Automatic", isOn: Binding(get: { workspace.autoResearchOfficials }, set: { workspace.autoResearchOfficials = $0 }))
                        .toggleStyle(.checkbox).font(.caption)
                        .help("Search court dockets for officials when they are entered and weekly after. Sends only the name you entered to CourtListener. New dockets are added to the Inbox as pending leads.")
                    Button("Export officer file…", systemImage: "square.and.arrow.up") { exportOfficerFile(p) }.controlSize(.small)
                        .help("One compressed, integrity-checked archive: profile JSON, findings, artifacts and vault .pwz files. Local only.")
                    Button("Import officer file…", systemImage: "square.and.arrow.down") { importOfficerFile() }.controlSize(.small)
                        .help("Re-import an officer archive into this Mac's records. Byte-identical restore.")
                }
                if !workspace.lastResearchNote.isEmpty { Text(workspace.lastResearchNote).font(.caption2).foregroundStyle(.secondary) }
                if let pay = p.compensation, !pay.isEmpty {
                    GroupBox("Published pay\(p.compensationAsOf.map { " (\($0))" } ?? "")") {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(pay.enumerated()), id: \.offset) { _, c in Text("\(c.label): \(c.value)").font(.caption) }
                            Text("As published in the cited payroll dataset; not verified or adjusted.").font(.caption2).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
                    }
                }
                ForEach(Array(p.citations.enumerated()), id: \.offset) { _, c in if let u = c.url { Link(u.absoluteString, destination: u).font(.caption) } }
                ForEach(workspace.ledger.officerProposals.filter { $0.profileID == p.id && $0.status == .started }) { o in
                    Label(o.evidence, systemImage: "doc.badge.gearshape").font(.caption2).foregroundStyle(.orange)
                }
                if !p.photos.isEmpty {
                    GroupBox("Confirmed photos (linked, not stored)") {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(p.photos.enumerated()), id: \.offset) { _, ph in
                                HStack { Link("photo", destination: ph.url).font(.caption); if let src = ph.citation.url { Link("source", destination: src).font(.caption) } }
                            }
                        }.padding(4)
                    }
                }
                let agencies = Set(workspace.ledger.incidents.filter { $0.subjectID == p.id }.flatMap { i in workspace.ledger.caseEntities.filter { $0.caseKey == i.id.uuidString }.map(\.name) })
                if !agencies.isEmpty {
                    Text("Agencies named alongside in their cases: \(agencies.sorted().joined(separator: "; "))").font(.caption).foregroundStyle(.secondary)
                }
                let docs = workspace.ledger.artifacts(for: p.id)
                let pages = workspace.ledger.fileContents(for: p.id).pages
                do {
                    GroupBox("Documents & exhibits (\(docs.count))\(pages.isEmpty ? "" : " · \(pages.count) confirmed page(s)")") {
                        VStack(alignment: .leading, spacing: 4) {
                            Button("Add files…", systemImage: "paperclip") { addFiles(to: p.id) }.controlSize(.small)
                            ForEach(docs.prefix(40)) { a in
                                HStack {
                                    Image(systemName: a.kind == .exhibit ? "paperclip" : "doc.text").foregroundStyle(.secondary).frame(width: 16)
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(a.title).font(.caption).lineLimit(2)
                                        Text([a.kind.rawValue, a.pageCount.map { "\($0) p." },
                                              a.hasLocalCopy ? "copy saved" + (a.storedBytes.map { " (\(ByteCountFormatter.string(fromByteCount: Int64(a.localBytes ?? 0), countStyle: .file)) → \(ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)))" } ?? "") : nil]
                                            .compactMap { $0 }.joined(separator: " · "))
                                            .font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 4)
                                    Button("Open") { workspace.open(a) }.controlSize(.small)
                                    if OfficialArtifact.isSavable(a.url), !a.hasLocalCopy {
                                        Button("Save copy") { Task { await workspace.saveCopy(a.id) } }.controlSize(.small)
                                    }
                                }
                            }
                            if docs.count > 40 { Text("…and \(docs.count - 40) more").font(.caption2) }
                            ForEach(pages.prefix(10)) { f in Link("\(f.title) (\(f.url.host ?? ""))", destination: f.url).font(.caption) }
                            Text("Public court filings, linked to their source. A saved copy is kept on this Mac only.").font(.caption2).foregroundStyle(.secondary)
                        }.padding(4)
                    }
                }
                let found = workspace.ledger.unverifiedFindings(for: p.id)
                if !found.isEmpty {
                    GroupBox("Found automatically — unverified (\(found.count))") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Each came from the cited source below. A name match can be a namesake: open it, check it is the same person, then confirm. Confirmed photos and pages become part of this file.")
                                .font(.caption2).foregroundStyle(.secondary)
                            ForEach(found.prefix(12)) { f in
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Link(f.title, destination: f.url).font(.caption).lineLimit(2)
                                        Text("\(f.kind == .photo ? "photo" : f.kind == .social ? "social profile" : "page") · \(f.url.host ?? "") · \(Int(f.strength * 100))%\(f.license.map { " · \($0)" } ?? "") — \(f.reason)")
                                            .font(.caption2).foregroundStyle(.secondary).lineLimit(3)
                                    }
                                    Spacer(minLength: 4)
                                    Button("Confirm") { Task { await workspace.confirmFinding(id: f.id) } }.controlSize(.small)
                                    Button("Dismiss") { try? workspace.ledger.dismissFinding(id: f.id) }.controlSize(.small)
                                }
                            }
                            if found.count > 12 { Text("…and \(found.count - 12) more").font(.caption2) }
                        }.padding(4)
                    }
                }

                GroupBox("Unit links") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(links) { l in
                            HStack {
                                Text("\(l.unitNumber) · \(l.agencyKey ?? "?")")
                                Text(l.rejection != nil ? "rejected" : l.canPublish ? "confirmed" : "inferred \(Int(l.confidence * 100))% — hidden").font(.caption)
                                    .foregroundStyle(l.canPublish ? .green : .orange)
                                if !l.canPublish {
                                    TextField("External source URL", text: $confirmURL).frame(width: 220)
                                    Picker("", selection: $confirmType) {
                                        ForEach([SourceCitation.SourceType.agencyRoster, .foiaRelease, .openDataPortal, .officialPost], id: \.self) { Text($0.rawValue).tag($0) }
                                    }.labelsHidden().frame(width: 130)
                                    Button("Confirm") { confirm(l) }.disabled(confirmURL.isEmpty)
                                    Button("Reject") { reject(l) }
                                }
                                if l.canPublish { Button("Revoke") { revoke(l) } }
                                if l.rejection != nil {
                                    Text("rejected: \(l.rejection?.reason ?? "")").font(.caption).foregroundStyle(.red)
                                    Button("Reopen") { try? workspace.ledger.reopenLink(id: l.id) }
                                }
                            }
                        }
                        let history = workspace.ledger.audit.filter { $0.officialID == p.id }.suffix(8)
                        if !history.isEmpty {
                            DisclosureGroup("Decision history (\(history.count) latest)") {
                                ForEach(Array(history.reversed())) { e in
                                    Text("\(e.at.formatted(date: .abbreviated, time: .shortened)) · \(e.action.rawValue) · unit \(e.unit)\(e.reason.map { " · \($0)" } ?? "")")
                                        .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }.font(.caption)
                        }
                        HStack {
                            TextField("Reason (required to reject or revoke)", text: $reviewReason).frame(width: 220)
                            TextField("Unit no.", text: $unit).frame(width: 90)
                            TextField("Agency key (as recognised)", text: $agencyKey).frame(width: 190)
                            TextField("Source URL", text: $linkURL)
                            Button("Propose link") { propose(p) }.disabled(unit.isEmpty || agencyKey.isEmpty || linkURL.isEmpty)
                        }
                    }.padding(4)
                }
                GroupBox("Cited records") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(records) { r in
                            HStack {
                                Text("\(r.kind.rawValue) · \(r.reference)\(r.status.isEmpty ? "" : " · \(r.status)")").font(.caption)
                                Button("Detach") { if let i = workspace.ledger.incidents.firstIndex(where: { $0.id == r.id }) { workspace.ledger.incidents[i].subjectID = nil } }
                                    .controlSize(.small)
                            }
                        }
                        if !unassigned.isEmpty {
                            Menu("Attach an accepted record…") {
                                ForEach(unassigned) { r in
                                    Button("\(r.kind.rawValue) · \(r.reference)") { try? workspace.ledger.attach(incidentID: r.id, to: p.id) }
                                }
                            }
                            Text("You choose the person. A matching name is not evidence on its own — check the source's agency and dates first.")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }.padding(4)
                }
                Button("Remove this official and their links", role: .destructive) { workspace.ledger.removeProfile(id: p.id); selected = nil }
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.red) }
            }.padding().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func addFiles(to id: UUID) {
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = true; panel.canChooseDirectories = false
        panel.message = "Choose attachments, screenshots, saved pages or photos to keep in this officer's file. They are stored compressed on this Mac."
        guard panel.runModal() == .OK else { return }
        workspace.addFiles(panel.urls, to: id)
    }

    private func propose(_ p: OfficialProfile) {
        guard let url = URL(string: linkURL), url.scheme?.hasPrefix("http") == true else { message = "A source URL is required."; return }
        do {
            try workspace.ledger.proposeLink(profileID: p.id, unitNumber: unit, agencyKey: agencyKey,
                                             citation: SourceCitation(sourceType: .agencyRoster, url: url, retrievedAt: Date()))
            unit = ""; linkURL = ""; message = ""
        } catch { message = "\(error)" }
    }

    @ViewBuilder private var sourceCheck: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Re-fetches the pages your records cite (at most once a day each, 50 per run) and flags any that changed or vanished. A change means look again, not that the record is wrong.")
                .font(.caption2).foregroundStyle(.secondary)
            HStack {
                Button(workspace.checkingSources ? "Checking…" : "Check now", systemImage: "arrow.triangle.2.circlepath") {
                    Task { await workspace.checkCitedSources() }
                }.disabled(workspace.checkingSources)
                Toggle("Daily", isOn: Binding(get: { workspace.autoCheckSources }, set: { workspace.autoCheckSources = $0 }))
                    .toggleStyle(.checkbox).font(.caption)
                    .help("Check cited pages automatically once a day while the Hub is open. Off by default.")
                Text("\(workspace.ledger.citedURLs().count) cited").font(.caption2)
                if let r = workspace.lastSourceReport {
                    Text("checked \(r.checked) · changed \(r.changed) · gone \(r.gone)\(r.blocked > 0 ? " · robots-blocked \(r.blocked)" : "")\(r.deferred > 0 ? " · deferred \(r.deferred)" : "")\(r.throttled ? " · throttled, stopped" : "")").font(.caption2)
                }
            }
            ForEach(workspace.sourceWatch.flagged.prefix(8)) { s in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Link(s.url.host ?? s.url.absoluteString, destination: s.url).font(.caption).lineLimit(1)
                        Text("\(s.state.rawValue)\(s.lastCheckedAt.map { " · \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "")")
                            .font(.caption2).foregroundStyle(s.state == .changed ? .orange : .red)
                    }
                    Spacer()
                    Button("Reviewed") { workspace.sourceWatch.acknowledge(url: s.url) }.controlSize(.small)
                }
            }
            if !workspace.sourceWatch.blocked.isEmpty {
                Text("\(workspace.sourceWatch.blocked.count) cited page(s) are not checked because the site's robots.txt disallows automated fetches.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if workspace.sourceWatch.flagged.count > 8 { Text("…and \(workspace.sourceWatch.flagged.count - 8) more").font(.caption2) }
        }.padding(4)
    }

    @ViewBuilder private var linkQueue: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Each is an inference from the cited source and is never shown next to a vehicle until you confirm it with an external citation (open the official below).")
                .font(.caption2).foregroundStyle(.secondary)
            ForEach(workspace.ledger.pendingLinks.prefix(10)) { l in
                let who = workspace.ledger.profiles.first { $0.id == l.officialID }?.name ?? "?"
                let clash = workspace.ledger.linkConflicts(for: l.id)
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(who) → unit \(l.unitNumber) · \(l.agencyKey ?? "?")").font(.caption).lineLimit(1)
                        Text("\(Int(l.confidence * 100))% · \(l.citations.count) source\(l.citations.count == 1 ? "" : "s")")
                            .font(.caption2).foregroundStyle(.secondary)
                        if !clash.isEmpty { Text("⚠︎ \(clash.count) other official(s) claimed for this unit").font(.caption2).foregroundStyle(.orange) }
                    }
                    Spacer()
                    Button("Open") { selected = l.officialID }.controlSize(.small)
                    Button("Reject") { reject(l) }.controlSize(.small)
                }
            }
            if workspace.ledger.pendingLinks.count > 10 { Text("…and \(workspace.ledger.pendingLinks.count - 10) more").font(.caption2) }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.red) }
        }.padding(4)
    }

    private func reject(_ l: PersonLink) {
        do { try workspace.ledger.rejectLink(id: l.id, reason: reviewReason); reviewReason = ""; message = "" }
        catch { message = "Enter a reason in the field beside Propose link to reject." }
    }

    private func revoke(_ l: PersonLink) {
        do { try workspace.ledger.revokeLink(id: l.id, reason: reviewReason); reviewReason = ""; message = "" }
        catch { message = "Enter a reason to revoke." }
    }

    private func confirm(_ l: PersonLink) {
        guard let url = URL(string: confirmURL), url.scheme?.hasPrefix("http") == true else { message = "An external source URL is required."; return }
        do { try workspace.ledger.confirmLink(id: l.id, citation: SourceCitation(sourceType: confirmType, url: url, retrievedAt: Date())); confirmURL = ""; message = "" }
        catch { message = "\(error)" }
    }

    private func exportOfficerFile(_ p: OfficialProfile) {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.data]; panel.nameFieldStringValue = p.name + "." + OfficerFileArchive.fileExtension
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try workspace.exportOfficerFile(id: p.id, to: url); workspace.lastError = "Exported officer file to \(url.lastPathComponent)." }
        catch { workspace.lastError = "Export failed: \(error.localizedDescription)" }
    }

    private func importOfficerFile() {
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = false; panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try workspace.importOfficerFile(from: url); workspace.lastError = "Imported officer file \(url.lastPathComponent)." }
        catch { workspace.lastError = "Import failed: \(error.localizedDescription)" }
    }

    private func importRoster() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url, let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let alert = NSAlert()
        alert.messageText = "Import roster \(url.lastPathComponent)"
        alert.informativeText = "Name the agency, where the roster was published, and which headers hold the name, role and unit. Header names must match the file exactly."
        func field(_ placeholder: String) -> NSTextField {
            let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24)); f.placeholderString = placeholder; return f
        }
        let agency = field("Agency name (e.g. Example Police Department)")
        let key = field("Agency key as recognised (optional, needed for unit links)")
        let page = field("URL where this roster is published (required)")
        let nameCol = field("Name column header"), roleCol = field("Role column header (optional)"), unitCol = field("Unit column header (optional)")
        let stack = NSStackView(views: [agency, key, page, nameCol, roleCol, unitCol]); stack.orientation = .vertical
        stack.frame = NSRect(x: 0, y: 0, width: 340, height: 170)
        alert.accessoryView = stack
        alert.addButton(withTitle: "Import"); alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let source = URL(string: page.stringValue), source.scheme?.hasPrefix("http") == true,
              !agency.stringValue.isEmpty, !nameCol.stringValue.isEmpty else {
            workspace.lastError = "Agency, a source URL and the name column are required."; return
        }
        let n = workspace.importRoster(
            csv: text,
            source: .init(title: url.deletingPathExtension().lastPathComponent, agencyName: agency.stringValue,
                          agencyKey: key.stringValue.isEmpty ? nil : key.stringValue, releasedBy: agency.stringValue, url: source),
            columns: .init(name: nameCol.stringValue, role: roleCol.stringValue.isEmpty ? nil : roleCol.stringValue,
                           unit: unitCol.stringValue.isEmpty ? nil : unitCol.stringValue))
        message = "\(n) new roster row(s) added as pending."
    }

    private var source: RosterSource { RosterCatalog.source(id: sourceID) ?? RosterCatalog.all[0] }

    @ViewBuilder private var catalogue: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Source", selection: $sourceID) {
                ForEach(RosterCatalog.all) { s in
                    Text(workspace.rosterSnapshots[s.id].map { "\(s.title) ✓ \($0.entries.count)" } ?? s.title).tag(s.id)
                }
            }.labelsHidden()
            Text(source.note).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(workspace.rosterSnapshots[source.id] == nil ? "Import" : "Re-import", systemImage: "arrow.down.circle") {
                    importing = true; message = ""
                    let s = source
                    Task { let n = await workspace.importCatalogRoster(s); message = n > 0 ? "Imported \(n) names from \(s.title)." : ""; importing = false }
                }.disabled(importing)
                if importing { ProgressView().controlSize(.small); Text("\(workspace.rosterProgress[source.id] ?? 0) rows…").font(.caption) }
                Link("Dataset page", destination: source.datasetPage).font(.caption)
            }
            Text("Requests only name, job title and the published pay columns from the agency's own open-data portal; age, gender and ethnicity columns are never downloaded.")
                .font(.caption2).foregroundStyle(.secondary)
            if let snap = workspace.rosterSnapshots[source.id] {
                Text("Imported \(snap.importedAt.formatted(date: .abbreviated, time: .omitted))\(snap.asOf.map { " · as of \($0)" } ?? "")")
                    .font(.caption2).foregroundStyle(.secondary)
                if !source.payFields.isEmpty, snap.entries.first?.pay.isEmpty ?? false {
                    Text("This snapshot was imported before pay columns were added — Re-import to include pay.").font(.caption2).foregroundStyle(.orange)
                }
                TextField("Search this roster by name or title", text: $search)
                let hits = search.count < 2 ? [] : Array(snap.entries.lazy.filter {
                    $0.name.localizedCaseInsensitiveContains(search) || $0.role.localizedCaseInsensitiveContains(search) }.prefix(12))
                ForEach(Array(hits.enumerated()), id: \.offset) { _, e in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(e.name) · \(e.role)").font(.caption).lineLimit(1)
                            if !e.pay.isEmpty { Text(e.pay.map { "\($0.label) \($0.value)" }.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
                        }
                        Spacer()
                        Button("Add as official") { if let p = workspace.addOfficial(e, from: source) { selected = p.id; agencyKey = source.agencyKey } }
                            .controlSize(.small)
                    }
                }
                if search.count >= 2, hits.isEmpty { Text("No match.").font(.caption) }
            }
            if !workspace.lastError.isEmpty { Text(workspace.lastError).font(.caption).foregroundStyle(.red) }
            if !message.isEmpty { Text(message).font(.caption) }
        }.padding(4)
    }

    private var addForm: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Name as published", text: $name)
            TextField("Role as published (e.g. Chief of Police)", text: $role)
            Picker("Source is", selection: $addType) {
                ForEach([SourceCitation.SourceType.agencyRoster, .officialPost, .openDataPortal, .courtDocket, .newsReport, .foiaRelease], id: \.self) {
                    Text($0.rawValue).tag($0)
                }
            }
            TextField("Source page URL (a page that names them and their role)", text: $rosterURL)
            let withURL = workspace.ledger.incidents.filter { $0.citations.first?.url != nil }
            if !withURL.isEmpty {
                Menu("Use the source of an accepted record…") {
                    ForEach(withURL) { r in
                        Button("\(r.kind.rawValue) · \(r.reference)") {
                            rosterURL = r.citations.first?.url?.absoluteString ?? ""
                            addType = r.citations.first?.sourceType ?? .courtDocket
                        }
                    }
                }.controlSize(.small).fixedSize()
            }
            Button("Add with citation", systemImage: "plus") {
                guard let url = URL(string: rosterURL.trimmingCharacters(in: .whitespaces)), url.scheme?.hasPrefix("http") == true else {
                    message = "A source URL starting with http(s):// is required — every official needs a cited source."; return
                }
                do {
                    let p = try workspace.ledger.addProfile(name: name.trimmingCharacters(in: .whitespaces), role: role,
                        citation: SourceCitation(sourceType: addType, url: url, retrievedAt: Date()))
                    selected = p.id; name = ""; role = ""; rosterURL = ""; message = "Added \(p.name)."
                } catch { message = "Could not add: \(error)" }
            }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(message.hasPrefix("Added") ? Color.secondary : Color.red) }
            Text("Names, roles and a citation only — no home addresses, family or personal details. A docket that names someone as a party is a source for who they are, not a finding about them.")
                .font(.caption2).foregroundStyle(.secondary)
        }.padding(4)
    }
}
