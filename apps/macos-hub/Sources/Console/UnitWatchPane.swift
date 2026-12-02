import AccountabilityKit
import CoreLocation
import MapKit
import PlateKit
import PlateSync
import SwiftData
import SwiftUI

/// Vehicle-level watching (item 4, 2026-12-01): watch a fleet unit + agency; see vehicle-level and agency-level
/// history (unit, agency, ~1 km geohash-6 bucket, time); optional local alert. Person-level sections join sightings to
/// recorded persons and draw per-person histories and maps. On-device only; nothing syncs or publishes.
@MainActor
struct UnitWatchPane: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \PendingSubmission.createdAt, order: .reverse) private var rows: [PendingSubmission]
    @State private var store = UnitWatchStore(directory: RecordsWorkspace.defaultDirectory)
    @State private var unitText = ""
    @State private var agencyText = ""
    @State private var notifyOnMatch = false
    @State private var selectedWatchID: UUID?
    @State private var selectedPersonID: UUID?
    @State private var holdUnit = ""
    @State private var holdAgency = ""
    @State private var holdReason = ""

    private var workspace: RecordsWorkspace { RecordsWorkspace.shared }

    /// Fleet sightings known locally (from the review outbox), reduced to unit-level facts.
    private var sightings: [UnitSighting] {
        rows.compactMap { row in
            guard let dto = try? JSONDecoder.withISODates.decode(SightingSubmissionDTO.self, from: row.payloadJSON) else { return nil }
            return UnitSighting(dto: dto)
        }
    }

    private var selectedWatch: UnitWatch? { store.watches.first { $0.id == selectedWatchID } ?? store.watches.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            HSplitView {
                watchSidebar.frame(minWidth: 240)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let w = selectedWatch { watchDetail(w) }
                        personSection
                    }.padding(12)
                }
            }
        }
        .padding(12)
        .task { UnitWatchNotifier.connect(store: store); await UnitWatchNotifier.requestAuthorization(); await store.process(sightings: sightings, ledger: workspace.ledger) }
        .onChange(of: sightings) { _, new in Task { await store.process(sightings: new, ledger: workspace.ledger) } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Unit watch").font(.title2.weight(.semibold))
            Text("Watch a fleet unit + agency; history shows unit, agency, ~1 km bucket and time. Optional local alert. On this Mac only; nothing syncs or publishes.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("Unit number (e.g. 4421)", text: $unitText).frame(width: 160)
                TextField("Agency key (e.g. US-MA/boston/police)", text: $agencyText).frame(width: 220)
                Toggle("Local alert", isOn: $notifyOnMatch).toggleStyle(.checkbox)
                Button("Watch") {
                    if let w = store.addWatch(unitNumber: unitText, agencyKey: agencyText, notifyOnMatch: notifyOnMatch) {
                        selectedWatchID = w.id; unitText = ""; agencyText = ""
                        Task { await store.process(sightings: sightings, ledger: workspace.ledger) }
                    }
                }.disabled(unitText.trimmingCharacters(in: .whitespaces).isEmpty || agencyText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !store.lastError.isEmpty { Text(store.lastError).font(.caption).foregroundStyle(.red) }
            if !store.recentAlerts.isEmpty {
                DisclosureGroup("Local alerts (\(store.recentAlerts.count))") {
                    ForEach(store.recentAlerts.prefix(10)) { a in
                        Text("\(a.sighting.unitNumber) · \(a.sighting.agencyKey ?? "?") · \(a.sighting.geohash6) · \(a.sighting.capturedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }.font(.caption)
            }
        }
    }

    private var watchSidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Watched units").font(.headline)
            if store.watches.isEmpty { Text("No watches yet.").font(.caption).foregroundStyle(.secondary) }
            ForEach(store.watches) { w in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(w.unitNumber) · \(w.agencyKey)").font(.caption)
                        Toggle("local alert", isOn: Binding(get: { w.notifyOnMatch }, set: { store.setNotifyOnMatch($0, id: w.id) }))
                            .toggleStyle(.checkbox).font(.caption2)
                    }
                    Spacer()
                    Button { store.removeWatch(id: w.id) } label: { Image(systemName: "trash") }.buttonStyle(.plain).controlSize(.small)
                }
                .padding(6)
                .background(selectedWatch?.id == w.id ? HubTheme.inset : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
                .onTapGesture { selectedWatchID = w.id }
            }
            Divider().padding(.vertical, 4)
            Text("Do-no-harm holds (Rule 4)").font(.subheadline)
            Text("Held units never show, join or alert.").font(.caption2).foregroundStyle(.secondary)
            ForEach(store.safetyHolds) { h in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(h.unitNumber) · \(h.agencyKey)").font(.caption2)
                        Text(h.reason).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { store.removeSafetyHold(id: h.id) } label: { Image(systemName: "trash") }.buttonStyle(.plain).controlSize(.small)
                }
            }
            TextField("Unit", text: $holdUnit).font(.caption)
            TextField("Agency key", text: $holdAgency).font(.caption)
            TextField("Reason", text: $holdReason).font(.caption)
            Button("Hold") {
                _ = store.addSafetyHold(unitNumber: holdUnit, agencyKey: holdAgency, reason: holdReason)
                holdUnit = ""; holdAgency = ""; holdReason = ""
            }.controlSize(.small).disabled(holdUnit.trimmingCharacters(in: .whitespaces).isEmpty || holdAgency.trimmingCharacters(in: .whitespaces).isEmpty)
            Spacer()
        }.padding(8)
    }

    private func watchDetail(_ w: UnitWatch) -> some View {
        let vehicle = store.vehicleHistory(for: w, sightings: sightings)
        let agency = store.agencyHistory(for: w, sightings: sightings)
        return VStack(alignment: .leading, spacing: 8) {
            GroupBox("Vehicle history — \(w.unitNumber) · \(w.agencyKey) (\(vehicle.count))") {
                sightingList(vehicle, empty: "No sightings of this unit yet.")
            }
            GroupBox("Agency history — \(w.agencyKey) (\(agency.count))") {
                sightingList(agency.prefix(25).map { $0 }, empty: "No sightings for this agency yet.")
            }
        }
    }

    private func sightingList(_ items: [UnitSighting], empty: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if items.isEmpty { Text(empty).font(.caption2).foregroundStyle(.secondary) }
            ForEach(items.prefix(25)) { s in
                Text("\(s.unitNumber.isEmpty ? "—" : s.unitNumber) · \(s.agencyKey ?? "?") · \(s.geohash6) · \(s.capturedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
    }

    // MARK: Per-person history + map

    private var personSection: some View {
        let rows = store.personHistory(sightings: sightings, ledger: workspace.ledger)
        let people = Array(Set(rows.map(\.person.id))).sorted { a, b in
            (rows.first { $0.person.id == a }?.person.name ?? "") < (rows.first { $0.person.id == b }?.person.name ?? "")
        }
        let shown = selectedPersonID.flatMap { id in rows.filter { $0.person.id == id } } ?? rows
        return GroupBox("Per-person history (\(rows.count))") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Sightings joined to recorded persons (officers or any recorded person) through cited links or direct confirmation. Inferred links are labelled; nothing syncs or publishes. Person records carry no location.")
                    .font(.caption2).foregroundStyle(.secondary)
                if people.count > 1 {
                    Picker("Person", selection: $selectedPersonID) {
                        Text("All persons").tag(UUID?.none)
                        ForEach(people, id: \.self) { id in
                            Text(rows.first { $0.person.id == id }?.person.name ?? "?").tag(UUID?.some(id))
                        }
                    }.frame(maxWidth: 300)
                }
                if shown.isEmpty { Text("No sightings joined to a recorded person yet.").font(.caption2).foregroundStyle(.secondary) }
                ForEach(shown.prefix(25)) { row in
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: row.link?.isModeratorConfirmed == false ? "questionmark.circle" : "person.crop.circle.badge.checkmark")
                            .foregroundStyle(row.link?.isModeratorConfirmed == false ? .orange : .green).font(.caption)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(row.person.name) (\(row.person.role))").font(.caption.weight(.medium))
                            Text("\(row.unitNumber.isEmpty ? "—" : row.unitNumber) · \(row.agencyKey ?? "?") · \(row.geohash6) · \(row.capturedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption2).foregroundStyle(.secondary)
                            Text(row.join == .direct ? "direct confirmation" : (row.link?.isModeratorConfirmed == true ? "confirmed link" : "inferred link — labelled, not confirmed"))
                                .font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                }
                if !shown.isEmpty {
                    Map(initialPosition: .automatic) {
                        ForEach(Array(shown.prefix(100).enumerated()), id: \.offset) { _, row in
                            if let c = Geohash.decodeCenter(row.geohash6) {
                                Annotation(row.person.name, coordinate: CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude)) {
                                    Image(systemName: "person.circle.fill").foregroundStyle(.blue)
                                }
                            }
                        }
                    }.frame(height: 220).clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
        }
    }
}
