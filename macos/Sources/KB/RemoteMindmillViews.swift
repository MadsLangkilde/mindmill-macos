import AppKit
import KBCore
import KBEngine
import SwiftUI

extension AppModel {
    static let remoteTag = "remote:"

    var links: NetworkLinks { engine.links }

    /// Build's selection when it shows another Mindmill (`remote:<id>`) or one of its factories (`remote:<id>/<factory>`).
    var remoteSelection: (mindmill: String, factory: String?)? {
        guard let raw = buildSelection, raw.hasPrefix(Self.remoteTag) else { return nil }
        let parts = raw.dropFirst(Self.remoteTag.count).split(separator: "/", maxSplits: 1).map(String.init)
        guard let m = parts.first else { return nil }
        return (m, parts.count > 1 ? parts[1] : nil)
    }

    func showRemote(_ mindmill: String, factory: String? = nil) {
        mode = .build
        if selectedMindmill != mindmill {
            selectedMindmill = mindmill
            remoteScope = nil
        }
        buildSelection = Self.remoteTag + mindmill + (factory.map { "/" + $0 } ?? "")
    }

    /// A `mindmill://join` link, opened or pasted: kept, connected and shown.
    func openInvite(_ text: String) {
        do {
            let link = try links.open(invite: text)
            showRemote(link.id)
        } catch {
            notice = error.localizedDescription
        }
    }
}

/// A dot for a connection's state.
struct LinkDot: View {
    let state: RemoteMindmill.State?

    var body: some View {
        let color: Color = switch state {
        case .admitted?: .green
        case .connecting?, .pending?: .orange
        case .denied?, .failed?: .red
        default: .secondary.opacity(0.5)
        }
        Circle().fill(color).frame(width: 7, height: 7)
    }
}

/// Connect to a Mindmill nearby, or by an invite link.
struct ConnectMindmillSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var invite = ""

    var body: some View {
        let links = model.links
        VStack(spacing: 0) {
            Form {
                Section("Nearby") {
                    if links.nearby.isEmpty {
                        Text("No Mindmill on this network shows itself right now.").foregroundStyle(.secondary)
                    }
                    ForEach(links.nearby) { link in
                        AdaptiveCardLayout(minInfoWidth: 180) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(link.name).fontWeight(.medium)
                                if !link.owner.isEmpty { Text(link.owner).font(.caption).foregroundStyle(.secondary) }
                            }
                            Button("Connect") {
                                links.connect(link)
                                model.showRemote(link.id)
                                dismiss()
                            }
                        }
                    }
                }
                Section {
                    TextField("mindmill://join?…", text: $invite, axis: .vertical).lineLimit(1...4)
                    Button("Connect") {
                        model.openInvite(invite)
                        dismiss()
                    }
                    .disabled(MindmillLink.parse(invite: invite) == nil)
                } header: {
                    Text("Invite link")
                } footer: {
                    Text("An invite link also works from another network, such as over Tailscale.")
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(14)
        }
        .frame(minWidth: 360, idealWidth: 480, minHeight: 360)
    }
}

// MARK: - A Mindmill

struct RemoteMindmillView: View {
    @Environment(AppModel.self) private var model
    let id: String

    var body: some View {
        if let m = model.links.mindmills[id] {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    RemoteOwnerHeader(mindmill: m)
                    if m.state == .admitted {
                        if m.factories.isEmpty {
                            ListEmptyState(title: "Nothing shared with you", systemImage: "lock",
                                           message: "\(m.displayOwner.isEmpty ? "The owner" : m.displayOwner) hasn't shared a factory with you yet.") {}
                        }
                        ForEach(m.factories) { f in
                            Button { model.showRemote(id, factory: f.id) } label: {
                                AdaptiveCardLayout(minInfoWidth: 180) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(f.name).font(.headline)
                                        Text("\(statusTitle(f)) · you: \(f.roleTitle)").font(.callout).foregroundStyle(.secondary)
                                    }
                                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                                }
                                .padding(12)
                                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else if let link = model.links.all.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: 10) {
                Text(link.name).font(.title2.weight(.semibold))
                Text(link.owner.isEmpty ? "Someone else's Mindmill nearby." : "\(link.owner)'s Mindmill, nearby. Not yours.")
                    .foregroundStyle(.secondary)
                Button("Connect") { model.links.connect(link) }.buttonStyle(.borderedProminent)
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ListEmptyState(title: "That Mindmill is gone", systemImage: "desktopcomputer") {}
        }
    }
}

func statusTitle(_ f: SharedFactory) -> String {
    switch f.status {
    case "running": "Running"
    case "paused": "Paused"
    case "windingDown": "Finishing up"
    case "stopped": "Stopped"
    default: "Not started"
    }
}

/// Whose Mindmill this is, the connection, and connect, disconnect or forget.
private struct RemoteOwnerHeader: View {
    @Environment(AppModel.self) private var model
    let mindmill: RemoteMindmill

    var body: some View {
        let m = mindmill
        AdaptiveCardLayout(minInfoWidth: 220) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "desktopcomputer").font(.title2).foregroundStyle(Color.accentColor)
                    Text(m.link.name).font(.title2.weight(.semibold))
                }
                Label(m.displayOwner.isEmpty ? "Someone else's Mindmill" : "\(m.displayOwner)'s Mindmill · not yours",
                      systemImage: "person.crop.circle")
                    .foregroundStyle(.secondary)
                if m.youAreOwner { Label("They marked you as the owner: you may do everything", systemImage: "checkmark.seal").foregroundStyle(.secondary) }
                HStack(spacing: 6) {
                    LinkDot(state: m.state)
                    Text(m.state.title).fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
                if !m.ownerWords.isEmpty {
                    Text("Their key: \(m.ownerWords)").font(.caption).foregroundStyle(.tertiary)
                }
            }
            ChipRow(spacing: 6) {
                switch m.state {
                case .admitted, .connecting, .pending:
                    Button("Disconnect") { m.disconnect() }
                default:
                    Button("Connect") { model.links.connect(m.link) }.buttonStyle(.borderedProminent)
                }
                if model.links.isSaved(m.link.id) {
                    Button("Forget") {
                        model.links.forget(m.link.id)
                        model.selectMindmill(nil)
                    }
                }
            }
        }
    }
}

// MARK: - A factory on another Mindmill

/// Someone else's factory: its board and questions, and only the controls its owner allows.
struct RemoteFactoryView: View {
    @Environment(AppModel.self) private var model
    let mindmillID: String
    let factoryID: String
    @State private var problem: String?
    @State private var working = false
    @State private var editing = false

    var body: some View {
        if let m = model.links.mindmills[mindmillID], let f = m.factory(factoryID) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header(m, f)
                    if let problem {
                        Text(problem).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    if !f.questions.isEmpty { questions(m, f) }
                    if f.can.contains(.view) {
                        RemoteBoard(board: m.boards[f.id])
                    } else {
                        Text("You may only see that this factory exists.").foregroundStyle(.secondary)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .task(id: f.id) { if f.can.contains(.view) { m.loadBoard(f.id) } }
            .sheet(isPresented: $editing) { RemoteFactorySettingsSheet(mindmill: m, factory: f) }
        } else {
            ListEmptyState(title: "Not shared with you now", systemImage: "lock",
                           message: "The factory is gone, the owner stopped sharing it, or you aren't connected.") {}
        }
    }

    private func header(_ m: RemoteMindmill, _ f: SharedFactory) -> some View {
        AdaptiveCardLayout(minInfoWidth: 260) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Image(systemName: "gearshape.2.fill").foregroundStyle(Color.accentColor).font(.title2)
                    Text(f.name).font(.title2.weight(.semibold))
                }
                Label("Runs on \(m.link.name) · \(m.displayOwner.isEmpty ? "someone else" : m.displayOwner)'s · you're \(m.youAreOwner ? "the owner" : f.roleTitle)",
                      systemImage: "person.crop.circle.badge.questionmark")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(statusTitle(f) + (f.tasks.isEmpty ? "" : " · \(f.tasks.count) working")).font(.callout).foregroundStyle(.secondary)
            }
            ChipRow(spacing: 8) {
                if f.can.contains(.control) {
                    if f.running {
                        if f.isPaused {
                            Button { act(m, "factory.resume", f) } label: { Label("Resume", systemImage: "play.fill") }
                        } else if f.status == "running" {
                            Button { act(m, "factory.pause", f) } label: { Label("Pause", systemImage: "pause.fill") }
                        }
                        if f.status == "running" {
                            Button { act(m, "factory.stop", f) } label: { Label("Stop", systemImage: "stop.fill") }
                        }
                    } else {
                        Button { act(m, "factory.start", f) } label: { Label("Start", systemImage: "play.fill") }
                            .buttonStyle(.borderedProminent).tint(.green)
                    }
                }
                if f.can.contains(.edit) {
                    Button { editing = true } label: { Label("Settings…", systemImage: "slider.horizontal.3") }
                }
                Button { m.loadBoard(f.id, refresh: true) } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .disabled(!f.can.contains(.view))
                if working { ProgressView().controlSize(.small) }
            }
            .disabled(working || m.state != .admitted)
        }
    }

    private func questions(_ m: RemoteMindmill, _ f: SharedFactory) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Questions · \(f.questions.count)").font(.headline)
            ForEach(f.questions) { q in
                VStack(alignment: .leading, spacing: 6) {
                    if let n = q.workItem { Text("#\(n)").font(.caption).foregroundStyle(.secondary) }
                    Text(q.text).fixedSize(horizontal: false, vertical: true)
                    if f.can.contains(.answer) {
                        ChipRow(spacing: 6) {
                            ForEach(q.options, id: \.self) { o in
                                Button(o.replacingOccurrences(of: " (Recommended)", with: "")) {
                                    run(m) { try await m.run("factory.answer", ["question": .string(q.id), "answer": .string(o)]) }
                                }
                            }
                            Button("Let It Decide") { run(m) { try await m.run("factory.question.skip", ["question": .string(q.id)]) } }
                        }
                    }
                }
                .padding(12)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func act(_ m: RemoteMindmill, _ action: String, _ f: SharedFactory) {
        run(m) { try await m.run(action, ["factory": .string(f.id)]) }
    }

    private func run(_ m: RemoteMindmill, _ work: @escaping () async throws -> JSONValue) {
        working = true
        problem = nil
        Task {
            do { _ = try await work() } catch { problem = error.localizedDescription }
            working = false
            m.loadBoard(factoryID)
        }
    }
}

/// The lanes of a `factory.board` answer.
private struct RemoteBoard: View {
    let board: JSONValue?

    var body: some View {
        if let board {
            if let summary = board["summary"]?.string { Text(summary).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            ForEach(Array((board["lanes"]?.array ?? []).enumerated()), id: \.offset) { _, lane in
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(lane["title"]?.string ?? "") · \(lane["count"]?.int ?? 0)").font(.headline)
                    let cards = lane["cards"]?.array ?? []
                    if cards.isEmpty {
                        Text(lane["empty"]?.string ?? "Nothing here.").font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(Array(cards.enumerated()), id: \.offset) { _, c in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("#\(c["workItem"]?.int ?? 0) \(c["title"]?.string ?? "")").fixedSize(horizontal: false, vertical: true)
                            let line = [c["now"]?.string, c["waits"]?["text"]?.string, c["landing"]?["title"]?.string].compactMap { $0 }
                            if !line.isEmpty {
                                Text(line.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
                    }
                    if let more = lane["more"]?.int, more > 0 { Text("\(more) more").font(.caption).foregroundStyle(.secondary) }
                }
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading the board…").foregroundStyle(.secondary)
            }
        }
    }
}

/// The settings the owner lets me change, and only those.
private struct RemoteFactorySettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let mindmill: RemoteMindmill
    let factory: SharedFactory
    @State private var editable: [String] = []
    @State private var rules: [String: JSONValue] = [:]
    @State private var loaded = false
    @State private var problem: String?
    @State private var saving = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if !loaded { ProgressView() }
                if loaded && editable.isEmpty { Text("The owner lets you change nothing here.").foregroundStyle(.secondary) }
                if editable.contains("maxParallel") {
                    Stepper("Work items at once: \(rules["maxParallel"]?.int ?? 1)",
                            value: Binding(get: { rules["maxParallel"]?.int ?? 1 }, set: { rules["maxParallel"] = .number(Double($0)) }), in: 1...10)
                }
                if editable.contains("duration") {
                    Picker("Runs", selection: Binding(get: { rules["duration"]?.string ?? "untilStopped" }, set: { rules["duration"] = .string($0) })) {
                        ForEach(FactoryRules.Duration.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                    }
                }
                if editable.contains("hours"), rules["duration"]?.string == "hours" {
                    Stepper("Hours: \(Int(hours))", value: Binding(get: { hours }, set: { rules["hours"] = .number($0) }), in: 1...48)
                }
                ForEach(editable.filter { !["maxParallel", "duration", "hours", "until"].contains($0) }, id: \.self) { key in
                    if case .bool(let b)? = rules[key] {
                        Toggle(FactoryEditable.choices.first { $0.key == key }?.title ?? key,
                               isOn: Binding(get: { b }, set: { rules[key] = .bool($0) }))
                    }
                }
                if let problem { Text(problem).foregroundStyle(.orange) }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction).disabled(saving || editable.isEmpty)
            }
            .padding(14)
        }
        .frame(minWidth: 360, idealWidth: 460, minHeight: 300)
        .task {
            guard let r = try? await mindmill.call("factory.config.get", ["id": .string(factory.id)]) else {
                problem = "Couldn't read its settings."
                loaded = true
                return
            }
            editable = r["editable"]?.strings ?? []
            if case .object(let o)? = r["rules"] { rules = o.filter { editable.contains($0.key) } }
            loaded = true
        }
    }

    private var hours: Double { if case .number(let h)? = rules["hours"] { return h } else { return 4 } }

    private func save() {
        saving = true
        Task {
            do {
                _ = try await mindmill.call("factory.config.save", ["id": .string(factory.id), "rules": .object(rules)])
                mindmill.refresh()
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
            saving = false
        }
    }
}

// MARK: - Coupling my factory with someone else's

/// Couple one of my factories with a factory shared with me: who takes what, and what waits for what.
struct CouplingSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let factoryID: String
    @State private var partner = ""
    @State private var theirTags = ""
    @State private var myTags = ""
    @State private var waits: [FactoryCoupling.Wait] = []

    var body: some View {
        let f = model.factory(factoryID)
        let options = model.links.couplable()
        VStack(spacing: 0) {
            Form {
                if let f, !f.couplings.isEmpty {
                    Section("Coupled now") {
                        ForEach(f.couplings) { c in
                            AdaptiveCardLayout(minInfoWidth: 180) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(c.owner)'s “\(c.factoryName)” on \(c.mindmillName)")
                                    Text(summary(c)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                                Button("Uncouple") { model.links.uncouple(factoryID, c.id) }
                            }
                        }
                    }
                }
                Section {
                    if options.isEmpty {
                        Text("No factory shared with you allows coupling. Its owner gives you the Partner role in its sharing.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Picker("Partner factory", selection: $partner) {
                            Text("Choose…").tag("")
                            ForEach(options, id: \.1.id) { m, sf in
                                Text("\(sf.name) · \(m.displayOwner) on \(m.link.name)").tag(m.link.id + "/" + sf.id)
                            }
                        }
                        TextField("Their tags (theirs to take), comma-separated", text: $theirTags)
                        TextField("My tags (only these for mine; empty: any)", text: $myTags)
                    }
                } header: {
                    Text("Couple with")
                } footer: {
                    Text("Both factories leave each other's work items alone: what the other works on now, and items with the other's tags.")
                }
                if !options.isEmpty {
                    Section {
                        ForEach($waits) { $w in
                            ChipRow(spacing: 6) {
                                TextField("Items tagged", text: $w.whenTagged).frame(minWidth: 120)
                                Text("wait for")
                                TextField("tag", text: $w.waitFor).frame(minWidth: 100)
                                Button { waits.removeAll { $0.id == w.id } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                            }
                        }
                        Button("Add a Wait") { waits.append(.init(whenTagged: "", waitFor: "")) }
                    } header: {
                        Text("Waiting for the other's work")
                    } footer: {
                        Text("An item with the first tag isn't started while an open item with the second tag is left, such as UI items waiting for the API.")
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Couple") { couple(options) }.keyboardShortcut(.defaultAction).disabled(partner.isEmpty)
            }
            .padding(14)
        }
        .frame(minWidth: 380, idealWidth: 560, minHeight: 420)
    }

    private func tags(_ s: String) -> [String] {
        s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func summary(_ c: FactoryCoupling) -> String {
        var parts: [String] = []
        if !c.theirTags.isEmpty { parts.append("theirs: " + c.theirTags.joined(separator: ", ")) }
        if !c.myTags.isEmpty { parts.append("mine: " + c.myTags.joined(separator: ", ")) }
        parts += c.waits.map { "“\($0.whenTagged)” waits for “\($0.waitFor)”" }
        return parts.isEmpty ? "Leaves what the other works on alone." : parts.joined(separator: " · ")
    }

    private func couple(_ options: [(RemoteMindmill, SharedFactory)]) {
        guard let (m, sf) = options.first(where: { $0.0.link.id + "/" + $0.1.id == partner }) else { return }
        let w = waits.filter { !$0.whenTagged.trimmingCharacters(in: .whitespaces).isEmpty && !$0.waitFor.trimmingCharacters(in: .whitespaces).isEmpty }
        model.links.couple(factoryID, FactoryCoupling(mindmill: m.link.id, mindmillName: m.link.name, owner: m.displayOwner,
                                                      factory: sf.id, factoryName: sf.name, theirTags: tags(theirTags),
                                                      myTags: tags(myTags), waits: w))
        dismiss()
    }
}

/// Under my factory's name: the partners it works beside, and what waits for them.
struct FactoryCouplingLine: View {
    @Environment(AppModel.self) private var model
    let factory: Factory

    var body: some View {
        let partners = factory.couplings.map { c -> String in
            let seen = model.links.partnerSeen[c.id]
            return "\(c.owner)'s “\(c.factoryName)”" + (seen == nil ? " (not reached yet)" : "")
        } + factory.partnerClaims.filter { $0.isFresh() }.map { "\($0.owner)'s “\($0.factoryName)”" }
        let waits = model.engine.factories.couplingWaits(factory)
        if !partners.isEmpty || !waits.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                if !partners.isEmpty {
                    Label("Works beside " + partners.joined(separator: ", "), systemImage: "link")
                }
                ForEach(waits.prefix(4), id: \.item.id) { w in
                    Label("#\(w.item.id) waits for " + w.waitsFor.map { "#\($0)" }.joined(separator: ", "), systemImage: "hourglass")
                }
                if waits.count > 4 { Text("\(waits.count - 4) more wait").foregroundStyle(.tertiary) }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Build's sidebar on another Mindmill

/// Build's sidebar while another Mindmill is chosen: the Mindmill itself, then the factories it shares with me from
/// the chosen project.
struct RemoteBuildSidebar: View {
    @Environment(AppModel.self) private var model
    let id: String
    @State private var newSession = false

    var body: some View {
        let m = model.links.mindmills[id]
        let link = m?.link ?? model.links.all.first { $0.id == id }
        let shared = m?.factories ?? []
        let visible = model.remoteVisibleScopes(m)
        let factories = shared.filter { f in visible.map { v in f.scopes.contains { v.contains($0.id) } } ?? true }
        let sessions = m.map { RemoteSession.listed($0.sessions, space: "build", scopes: visible) } ?? []
        VStack(spacing: 0) {
            List(selection: Binding(get: { model.buildSelection }, set: { model.buildSelection = $0 ?? AppModel.remoteTag + id })) {
                HStack(spacing: 8) {
                    Image(systemName: "desktopcomputer").foregroundStyle(.secondary).frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(link?.name ?? model.selectedMindmillName).font(.body.weight(.medium)).lineLimit(2)
                        Text(subtitle(link, m)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    LinkDot(state: m?.state)
                }
                .padding(.vertical, 2)
                .tag(AppModel.remoteTag + id)
                if m?.state == .admitted {
                    Section("Shared Factories") {
                        if factories.isEmpty {
                            Text(shared.isEmpty ? "Nothing shared with you yet." : "None of them works in this project.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        ForEach(factories) { f in
                            HStack(spacing: 8) {
                                Image(systemName: "gearshape.2.fill").foregroundStyle(f.running ? Color.green : Color.secondary).frame(width: 18)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(f.name).lineLimit(2)
                                    Text(m?.youAreOwner == true ? "Yours, on another computer" : f.roleTitle).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 4)
                                if !f.questions.isEmpty, f.can.contains(.answer) { NeedsBadge(count: f.questions.count) }
                            }
                            .tag(AppModel.remoteTag + id + "/" + f.id)
                        }
                    }
                    if m?.youAreOwner == true {
                        Section {
                            if sessions.isEmpty {
                                Text(m?.remoteIndex == nil ? "Loading…" : "No Build sessions here.")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            ForEach(sessions) { s in
                                RemoteSessionRow(session: s)
                                    .tag(AppModel.remoteTag + id + "/" + AppModel.remoteSessionPrefix + s.id)
                            }
                        } header: {
                            Text("Sessions · \(sessions.count)").sessionHeaderSpacing()
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            Divider()
            HStack {
                if let m, m.youAreOwner, m.state == .admitted {
                    Button { newSession = true } label: { Label("New Session…", systemImage: "plus.circle") }
                    Spacer()
                    Button { model.selectMindmill(nil) } label: { Image(systemName: "desktopcomputer") }
                        .help("Back to this Mac")
                } else {
                    Button { model.selectMindmill(nil) } label: {
                        Label("Back to This Mac", systemImage: "desktopcomputer")
                    }
                    Spacer()
                }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .sheet(isPresented: $newSession) {
            if let m {
                NewRemoteSessionSheet(mindmill: m, space: "build") { sid in model.showRemoteSession(id, session: sid) }
            }
        }
    }

    private func subtitle(_ link: MindmillLink?, _ m: RemoteMindmill?) -> String {
        let owner = m?.displayOwner ?? link?.owner ?? ""
        let who = owner.isEmpty ? "" : owner + " · "
        guard let m else { return who + "Nearby" }
        switch m.state {
        case .admitted: return who + (m.factories.isEmpty ? "Shares nothing with you" : "\(m.factories.count) shared")
        case .idle: return who + (model.links.isSaved(m.link.id) ? "Not connected" : "Nearby")
        default: return who + m.state.title
        }
    }
}
