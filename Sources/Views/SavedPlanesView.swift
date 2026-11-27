import SwiftUI

/// "My planes": tail numbers the user saved, with where each one is right now.
struct SavedPlanesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var adding = false

    var body: some View {
        NavigationStack {
            List {
                let flown = model.saved.filter { $0.kind == .flownOn }
                let following = model.saved.filter { $0.kind == .following }
                if model.saved.isEmpty {
                    ContentUnavailableView {
                        Label("No saved planes yet", systemImage: "airplane.circle")
                    } description: {
                        Text("Add a tail number, or tap Save on any plane.")
                    } actions: {
                        Button("Add a tail number") { adding = true }.buttonStyle(.glassProminent)
                    }
                    .listRowBackground(Color.clear)
                }
                if !following.isEmpty { Section("Following") { ForEach(following) { row($0) } } }
                if !flown.isEmpty { Section("Planes I've flown on") { ForEach(flown) { row($0) } } }
                if let t = model.savedCheckedAt, !model.saved.isEmpty {
                    Section {} footer: {
                        Text("Checked \(t.formatted(date: .omitted, time: .shortened)). Saved on this device only.")
                    }
                }
            }
            .navigationTitle("My planes")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { adding = true } label: { Image(systemName: "plus") }.accessibilityLabel("Add a tail number")
                }
            }
            .refreshable { await model.refreshSaved() }
            .sheet(isPresented: $adding) { SavedPlaneEditor(plane: nil).environment(model) }
            .sheet(item: Binding(get: { model.editingSaved }, set: { model.editingSaved = $0 })) { p in
                SavedPlaneEditor(plane: p).environment(model)
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 540)
        #endif
        .task { await model.refreshSaved() }
    }

    @ViewBuilder private func row(_ p: SavedPlane) -> some View {
        let st = model.savedStatus[p.registration]
        Button { model.show(p) } label: {
            HStack(spacing: 12) {
                statusDot(st)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(p.registration).font(.body.weight(.semibold).monospaced())
                        if let t = p.typeCode { Text(t).font(.caption).foregroundStyle(.secondary) }
                        if p.notify { Image(systemName: "bell.fill").font(.caption2).foregroundStyle(Theme.accent) }
                    }
                    if !p.note.isEmpty { Text(p.note).font(.subheadline).lineLimit(1) }
                    Text(statusLine(p, st)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if st?.isLive == true { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .swipeActions {
            Button(role: .destructive) { model.remove(p) } label: { Label("Remove", systemImage: "trash") }
            Button { model.editingSaved = p } label: { Label("Edit", systemImage: "pencil") }
        }
        .contextMenu {
            Button { model.editingSaved = p } label: { Label("Edit", systemImage: "pencil") }
            Button(role: .destructive) { model.remove(p) } label: { Label("Remove", systemImage: "trash") }
        }
    }

    private func statusDot(_ st: SavedStatus?) -> some View {
        let c: Color
        switch st {
        case .flying: c = .green
        case .onGround: c = .orange
        default: c = .gray.opacity(0.5)
        }
        return Circle().fill(c).frame(width: 10, height: 10).shadow(color: st?.isLive == true ? c.opacity(0.8) : .clear, radius: 3)
    }

    private func statusLine(_ p: SavedPlane, _ st: SavedStatus?) -> String {
        let u = model.settings.units
        switch st {
        case .flying(let a):
            return ["Flying now", a.callsign.map { "as \($0)" }, u.altitude(a.altitudeFt)].compactMap { $0 }.joined(separator: " · ")
        case .onGround(let a):
            let ap = model.catalog.nearestAirports(to: Geo.Point(lat: a.lat, lon: a.lon), limit: 1).first
            return "On the ground" + (ap.map { " at \($0.code)" } ?? "")
        case .unknownCode:
            return "Not seen yet. It appears here the first time it flies."
        case .notTracked, .none:
            if let t = p.lastSeen { return "Not flying. Last seen \(t.formatted(.relative(presentation: .named)))" }
            return "Not flying right now"
        }
    }
}

/// Add or edit one saved plane.
struct SavedPlaneEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let plane: SavedPlane?
    @State private var registration = ""
    @State private var kind: SavedPlane.Kind = .following
    @State private var note = ""
    @State private var hasDate = false
    @State private var date = Date()
    @State private var notify = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Tail number, like N526DN", text: $registration)
                        .font(.body.monospaced())
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.characters)
                        #endif
                        .disabled(plane != nil)
                        .accessibilityIdentifier("tailField")
                    Picker("", selection: $kind) {
                        ForEach(SavedPlane.Kind.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    TextField("Note (optional)", text: $note)
                    Toggle("Date I flew on it", isOn: $hasDate)
                    if hasDate { DatePicker("Date", selection: $date, displayedComponents: .date) }
                }
                Section {
                    Toggle("Tell me when it takes off or lands", isOn: $notify)
                } footer: {
                    Text("Checked while the app is open, and now and then in the background.")
                }
                if let plane {
                    Section { Button("Remove", role: .destructive) { model.remove(plane); dismiss() } }
                }
            }
            .navigationTitle(plane == nil ? "Add a plane" : plane!.registration)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(SavedPlane.normalize(registration).count < 2)
                }
            }
            .onAppear {
                if let p = plane {
                    registration = p.registration; kind = p.kind; note = p.note; notify = p.notify
                    if let d = p.flownOn { hasDate = true; date = d }
                    if p.kind == .flownOn, p.flownOn == nil { hasDate = false }
                }
            }
            .onChange(of: kind) { _, k in if k == .flownOn, plane == nil { hasDate = true } }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }

    private func save() {
        if var p = plane {
            p.kind = kind; p.note = note; p.flownOn = hasDate ? date : nil; p.notify = notify
            model.update(p)
        } else {
            model.save(registration: registration, kind: kind, note: note, flownOn: hasDate ? date : nil, notify: notify)
            if notify { Notifier.askOnce() }
        }
        dismiss()
    }
}
