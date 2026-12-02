import AccountabilityKit
import SwiftUI

/// Everything that waits on a decision, in one list: proposed unit links, cited pages that changed or vanished, pending
/// records and pending roster rows. Decisions use the same cited, audited paths as the other tabs; links can only be
/// rejected here (confirming one needs an external citation, done in People). Every decision can be undone.
struct RecordsInboxView: View {
    @State private var workspace = RecordsWorkspace.shared
    @State private var filter: ReviewInbox.Kind?
    @State private var selection: String?
    @State private var reason = ""
    @State private var message = ""

    private var items: [ReviewInbox.Item] {
        workspace.inbox.items.filter { filter == nil || $0.kind == filter }
    }
    private var selected: ReviewInbox.Item? { items.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Show", selection: $filter) {
                    Text("All \(workspace.inbox.total)").tag(ReviewInbox.Kind?.none)
                    ForEach(ReviewInbox.Kind.allCases, id: \.self) { k in
                        Text("\(Self.name(k)) \(workspace.inbox.count(k))").tag(ReviewInbox.Kind?.some(k))
                    }
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 560)
                Spacer()
                if let undo = workspace.undoLabel {
                    Button("Undo \(undo)", systemImage: "arrow.uturn.backward") { workspace.undoLast(); message = "" }
                        .keyboardShortcut("z", modifiers: .command)
                }
            }
            if items.isEmpty {
                ContentUnavailableView(workspace.inbox.total == 0 ? "Nothing needs a decision" : "Nothing in this filter",
                                       systemImage: "tray",
                                       description: Text("New proposals, changed sources and pending records appear here."))
            } else {
                HStack(alignment: .top, spacing: 12) {
                    List(items, selection: $selection) { item in
                        HStack(spacing: 8) {
                            Image(systemName: Self.icon(item.kind)).foregroundStyle(item.flagged ? .orange : .secondary).frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title).lineLimit(1)
                                Text(item.detail).font(.caption).foregroundStyle(item.flagged ? .orange : .secondary).lineLimit(2)
                            }
                            Spacer(minLength: 0)
                            if let host = item.sourceHost { Text(host).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                        }.tag(item.id)
                    }.frame(minWidth: 380)
                    detail
                }
            }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .onChange(of: items.map(\.id)) { _, ids in if let s = selection, !ids.contains(s) { selection = ids.first } }
        .onAppear { if selection == nil { selection = items.first?.id } }
    }

    @ViewBuilder private var detail: some View {
        if let item = selected {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text(item.title).font(.headline)
                    if item.lines.isEmpty { Text(item.detail).font(.callout).foregroundStyle(.secondary) }
                    else {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(item.lines.enumerated()), id: \.offset) { _, line in
                                Text(line).font(.callout).foregroundStyle(line.hasPrefix("Research lead") ? Color.orange : Color.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    if let url = item.url { Link("Open the cited source", destination: url).font(.callout) }
                    if let lead = workspace.lead(forInboxItem: item) {
                        Label("Research lead for \(lead.name): \(lead.reason) (\(Int(lead.strength * 100))%). A lead is a suggestion, not evidence.", systemImage: "magnifyingglass")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Divider()
                    TextField(item.kind == .link ? "Reason (required to reject)" : "Reason (optional)", text: $reason)
                    HStack {
                        switch item.kind {
                        case .link:
                            Button("Review in People") { UserDefaults.standard.set(5, forKey: "hubRecords_tab") }
                        case .source:
                            Button("Reviewed", systemImage: "checkmark") { decide(.accept, item) }
                                .keyboardShortcut(.return, modifiers: .command)
                        case .record, .roster, .officer:
                            Button(item.kind == .officer ? "Start file" : "Accept", systemImage: "checkmark") { decide(.accept, item) }
                                .keyboardShortcut(.return, modifiers: .command)
                            if let lead = workspace.lead(forInboxItem: item), item.kind == .record {
                                Button("Accept & attach to \(lead.name)", systemImage: "person.badge.plus") {
                                    workspace.acceptAndAttach(item, to: lead.profileID); selection = nil
                                }.help("You are choosing this person: check the docket's parties and court first.")
                            }
                        }
                        if item.kind != .source {
                            Button("Reject", systemImage: "xmark", role: .destructive) { decide(.reject(reason: reason), item) }
                                .keyboardShortcut(.delete, modifiers: .command)
                        }
                    }
                    Text(Self.hint(item.kind)).font(.caption2).foregroundStyle(.secondary)
                }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(width: 360)
        }
    }

    private func decide(_ action: ReviewInbox.Action, _ item: ReviewInbox.Item) {
        let next = items.drop { $0.id != item.id }.dropFirst().first?.id ?? items.first { $0.id != item.id }?.id
        do { try workspace.decide(action, on: item); reason = ""; message = ""; selection = next }
        catch ReviewInbox.InboxError.reasonRequired { message = "Enter a reason to reject a link." }
        catch { message = "Could not apply: \(error)" }
    }

    private static func name(_ k: ReviewInbox.Kind) -> String {
        switch k { case .link: "Links"; case .source: "Sources"; case .record: "Records"; case .roster: "Roster"; case .officer: "Officers" }
    }
    private static func icon(_ k: ReviewInbox.Kind) -> String {
        switch k { case .link: "link"; case .source: "exclamationmark.arrow.triangle.2.circlepath"; case .record: "doc.text"; case .roster: "person.text.rectangle"; case .officer: "person.badge.shield.checkmark" }
    }
    private static func hint(_ k: ReviewInbox.Kind) -> String {
        switch k {
        case .link: "A link is only shown beside a vehicle after you confirm it with an external citation (People). Rejecting keeps it on file so it is not proposed again."
        case .source: "Re-read the page. If the cited fact still holds, mark it reviewed; if not, fix or remove the record."
        case .record: "Accepting stores the cited record. It is not attached to any person until you choose one in People."
        case .roster: "Accepting creates a cited profile, and a hidden proposed link when the row names a unit."
        case .officer: "A named individual defendant in a case you watch. Accept only if they are a public official acting in that capacity: it starts a cited file and attaches the case. Plaintiffs and organisations are never proposed."
        }
    }
}
