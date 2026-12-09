import AppKit
import KBCore
import KBEngine
import SwiftUI

extension AppModel {
    static let remoteSessionPrefix = "session:"

    var selectedRemote: RemoteMindmill? { selectedMindmill.flatMap { links.mindmills[$0] } }

    /// The session open in Build on another Mindmill of mine.
    var remoteSessionSelection: String? {
        guard let f = remoteSelection?.factory, f.hasPrefix(Self.remoteSessionPrefix) else { return nil }
        return String(f.dropFirst(Self.remoteSessionPrefix.count))
    }

    func showRemoteSession(_ mindmill: String, session: String) {
        showRemote(mindmill, factory: Self.remoteSessionPrefix + session)
    }

    /// The scopes whose sessions and factories show on another Mindmill; nil shows all.
    func remoteVisibleScopes(_ m: RemoteMindmill?) -> Set<String>? {
        guard let s = remoteScope else { return nil }
        return m?.remoteIndex?.visibleScopes(s) ?? [s]
    }

    /// The scope Plan reads entries from on another Mindmill of mine: the chosen one, else the one showing all.
    func remotePlanScope(_ m: RemoteMindmill) -> String? {
        guard let index = m.remoteIndex else { return remoteScope }
        return remoteScope ?? ScopeChoices(index).all ?? index.projects.first?.id
    }
}

// MARK: - Sessions

/// A session on another Mindmill of mine in a list: its title, status and the factory it works for.
struct RemoteSessionRow: View {
    let session: RemoteSession

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: session.role == "lead" ? "person.3" : session.isBuild ? "hammer" : "bubble.left.and.text.bubble.right")
                .foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(session.title).lineLimit(2)
                ChipRow(spacing: 4) {
                    StatusPill(status: session.state.status, compact: true)
                    if let f = session.factoryName {
                        Text(f).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    }
                }
                if let why = session.waitsFor {
                    Text(why).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if session.busy { ProgressView().controlSize(.mini) }
        }
        .padding(.leading, session.lead == nil ? 0 : 22)
        .padding(.vertical, 2)
    }
}

/// A session on another Mindmill of mine: its transcript, kept up to date, and a reply box.
struct RemoteSessionView: View {
    @Environment(AppModel.self) private var model
    let mindmill: RemoteMindmill
    let sessionID: String
    @State private var transcript: RemoteTranscript?
    @State private var draft = ""
    @State private var sending = false

    var body: some View {
        let t = transcript
        let s = t?.session ?? mindmill.session(sessionID)
        VStack(spacing: 0) {
            AdaptiveCardLayout(minInfoWidth: 220) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(s?.title ?? "Session").font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    ChipRow(spacing: 6) {
                        if let s { StatusPill(status: s.state.status) }
                        Label("On \(mindmill.link.name)", systemImage: "network").font(.caption).foregroundStyle(.secondary).fixedSize()
                        if let f = s?.factoryName { Label(f, systemImage: "gearshape.2").font(.caption).foregroundStyle(.secondary).fixedSize() }
                    }
                }
                if s?.busy == true || s?.state == .working {
                    Button {
                        Task {
                            do { try await t?.interrupt() } catch { model.notice = error.localizedDescription }
                        }
                    } label: { Label("Stop", systemImage: "stop.fill") }
                    .help("Stop what the session is doing now")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            if let k = s?.keeping, k != .saved {
                AdaptiveCardLayout(spacing: 10, minInfoWidth: 240) {
                    Label(k == .incognito ? "Incognito: not saved, and nothing from it goes into the knowledge base."
                          : "Not saved yet: save it, or go incognito.", systemImage: k == .incognito ? "eye.slash" : "tray.and.arrow.down")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ChipRow(spacing: 8) {
                        Button(k == .incognito ? "Save Instead" : "Save Session") { keep(.saved) }
                        if k == .undecided { Button { keep(.incognito) } label: { Label("Incognito", systemImage: "eye.slash") } }
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Color.secondary.opacity(0.06))
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if t?.loaded != true {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Loading the conversation…").foregroundStyle(.secondary)
                            }
                        } else if t?.items.isEmpty == true {
                            Text("Nothing said yet.").foregroundStyle(.secondary)
                        }
                        let lastReply = t?.items.last(where: { $0.role != "tool" && $0.role != "status" })
                        ForEach(t?.items ?? []) { item in
                            RemoteItemView(item: item,
                                           open: item.previews.map { p in { model.openPreviews(.remote(mindmill: mindmill.id, id: p.id)) } },
                                           choose: item.id == lastReply?.id && item.role == "assistant" && s?.busy != true ? { answer($0) } : nil)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: t?.items.count) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            }
            if let problem = t?.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let denials = t?.denials, !denials.isEmpty {
                Text("It was refused: " + denials.joined(separator: ", ") + ". Say in your reply whether it may go ahead.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Reply to the session…", text: $draft, axis: .vertical)
                    .lineLimit(1...8)
                    .textFieldStyle(.plain)
                    .onSubmit(send)
                Button("Send", action: send)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
            }
            .padding(12)
        }
        .task {
            let t = RemoteTranscript(sessionID: sessionID, mindmill: mindmill)
            transcript = t
            t.start()
        }
        .onDisappear { transcript?.stop() }
        .onChange(of: mindmill.sessionChanges[sessionID]) { _, _ in Task { await transcript?.load() } }
    }

    private func keep(_ k: SessionKeeping) {
        Task {
            do { try await transcript?.setKeeping(k) } catch { model.notice = error.localizedDescription }
        }
    }

    private func answer(_ option: String) {
        guard !sending, let t = transcript else { return }
        sending = true
        Task {
            do { try await t.send(ChoiceAnswer.label(option)) } catch { model.notice = error.localizedDescription }
            sending = false
        }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending, let t = transcript else { return }
        sending = true
        Task {
            do {
                try await t.send(text)
                draft = ""
            } catch {
                model.notice = error.localizedDescription
            }
            sending = false
        }
    }
}

/// One line of a remote transcript.
private struct RemoteItemView: View {
    let item: RemoteSessionItem
    /// Opens the reply's previews, when it has any.
    var open: (() -> Void)?
    /// Answers the reply's choices, when it is the one waiting.
    var choose: ((String) -> Void)?

    var body: some View {
        switch item.role {
        case "user":
            HStack {
                Spacer(minLength: 40)
                Text(item.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
            }
        case "assistant":
            MarkdownDocument(text: item.text,
                             choices: choose.map { pick in ChoiceHandler(multi: false, picked: [], toggle: { _ in }, choose: pick) },
                             previews: open)
        case "tool":
            Label(item.text, systemImage: "wrench.and.screwdriver")
                .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(3)
        case "error":
            Label(item.text, systemImage: "exclamationmark.octagon").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        case "limit":
            Label(item.text, systemImage: "hourglass").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        default:
            Text(item.text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    static func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

/// Starts a session on another Mindmill of mine.
struct NewRemoteSessionSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let mindmill: RemoteMindmill
    let space: String
    let started: (String) -> Void
    @State private var scope = ""
    @State private var message = ""
    @State private var starting = false

    var body: some View {
        let choices = mindmill.remoteIndex.map(ScopeChoices.init)
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("Scope", selection: $scope) {
                        ForEach(choices?.ordered ?? [], id: \.self) { id in
                            Text(mindmill.remoteIndex.map { Self.title(id, $0) } ?? id).tag(id)
                        }
                    }
                    TextField("What should it do?", text: $message, axis: .vertical).lineLimit(3...10)
                } header: {
                    Text("New \(space == "build" ? "Build" : "Plan") session on \(mindmill.link.name)")
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Start", action: start)
                    .keyboardShortcut(.defaultAction)
                    .disabled(starting || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(14)
        }
        .frame(minWidth: 360, idealWidth: 480)
        .onAppear { scope = model.remoteScope ?? choices?.all ?? choices?.ordered.first ?? "" }
    }

    static func title(_ id: String, _ index: KBIndex) -> String {
        index.showsEverything(id) ? "All" : index.project(id)?.title ?? id
    }

    private func start() {
        starting = true
        Task {
            do {
                let id = try await mindmill.newSession(space: space, scope: scope.isEmpty ? nil : scope,
                                                       message: message.trimmingCharacters(in: .whitespacesAndNewlines))
                dismiss()
                started(id)
            } catch {
                model.notice = error.localizedDescription
                starting = false
            }
        }
    }
}

// MARK: - My Work

/// Build's My Work panel while another Mindmill is chosen: on my own one, what waits on me there.
struct RemoteMyWorkPanel: View {
    @Environment(AppModel.self) private var model
    let id: String
    @State private var prs: [JSONValue] = []
    @State private var items: [JSONValue] = []
    @State private var loading = false

    var body: some View {
        let m = model.links.mindmills[id]
        if let m, m.youAreOwner, m.state == .admitted {
            let visible = model.remoteVisibleScopes(m)
            let waiting = m.sessions.filter { s in
                s.needsYou && !s.archived && (visible.map { v in s.scope.map(v.contains) ?? false } ?? true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("My Work on \(m.link.name)").font(.headline).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        if loading { ProgressView().controlSize(.small) }
                        Button { Task { await load(m) } } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless).help("Load again")
                    }
                    group("Needs you", count: waiting.count) {
                        ForEach(waiting) { s in
                            Button { model.showRemoteSession(id, session: s.id) } label: {
                                RemoteSessionRow(session: s).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    group("Work items assigned to you", count: items.count) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, i in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("#\(i["id"]?.int ?? 0) \(i["title"]?.string ?? "")").fixedSize(horizontal: false, vertical: true)
                                Text([i["type"]?.string, i["state"]?.string].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    group("Your pull requests", count: prs.count) {
                        ForEach(Array(prs.enumerated()), id: \.offset) { _, p in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p["title"]?.string ?? "").fixedSize(horizontal: false, vertical: true)
                                Text([p["repo"]?.string, p["merge_status"]?.string].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 22)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .task(id: (model.remoteScope ?? "") + (m.remoteIndex == nil ? "" : "+")) { await load(m) }
        } else {
            ListEmptyState(title: "My Work", systemImage: "checklist",
                           message: "Shown for your own Mindmills: mark this one \"It's me\" on its Mac, or connect to it.")
        }
    }

    @ViewBuilder
    private func group<Content: View>(_ title: String, count: Int, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(title) · \(count)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            if count == 0 { Text("Nothing here.").font(.callout).foregroundStyle(.tertiary) }
            content()
        }
    }

    private func load(_ m: RemoteMindmill) async {
        loading = true
        defer { loading = false }
        if let data = try? await m.run("prs.list") { prs = data["prs"]?.array ?? [] }
        guard let index = m.remoteIndex else { return }
        let visible = model.remoteVisibleScopes(m)
        let scopes = index.projects.filter { !$0.wide && !$0.combines && (visible?.contains($0.id) ?? true) }.map(\.id)
        var seen = Set<Int>()
        var found: [JSONValue] = []
        for s in scopes {
            guard let r = try? await m.call("tracker.items", ["scope": .string(s), "mine": true]) else { continue }
            for i in r["items"]?.array ?? [] where seen.insert(i["id"]?.int ?? -1).inserted { found.append(i) }
        }
        items = found
    }
}

// MARK: - Plan

/// Plan while another Mindmill is chosen: on my own one its sessions and knowledge, to read and reply; on someone
/// else's, that only factories are shared.
struct RemotePlanScreen: View {
    @Environment(AppModel.self) private var model
    let id: String

    var body: some View {
        if let m = model.links.mindmills[id], m.youAreOwner, m.state == .admitted {
            RemotePlanView(mindmill: m)
        } else {
            RemotePlanPlaceholder()
        }
    }
}

private struct RemotePlanView: View {
    @Environment(AppModel.self) private var model
    let mindmill: RemoteMindmill
    @State private var item: String? = "sessions"
    @State private var selected: String?
    @State private var newSession = false

    private static let sections: [KBSection] = (SidebarOrder.planning + SidebarOrder.work)
        .compactMap(KBSection.init(rawValue:)).filter { $0 != .inbox }

    var body: some View {
        let visible = model.remoteVisibleScopes(mindmill)
        let sessions = RemoteSession.listed(mindmill.sessions, space: "plan", scopes: visible)
        NavigationSplitView {
            List(selection: $item) {
                Label("Sessions", systemImage: "bubble.left.and.text.bubble.right")
                    .badge(sessions.filter(\.needsYou).count)
                    .tag("sessions")
                Section("Knowledge") {
                    ForEach(Self.sections, id: \.self) { s in
                        Label(s.title, systemImage: s.icon).tag(s.rawValue)
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } content: {
            Group {
                if item == "sessions" {
                    List(selection: $selected) {
                        if sessions.isEmpty {
                            Text("No Plan sessions here.").foregroundStyle(.secondary)
                        }
                        ForEach(sessions) { RemoteSessionRow(session: $0).tag($0.id) }
                    }
                    .toolbar {
                        ToolbarItem(placement: .primaryAction) {
                            Button { newSession = true } label: { Label("New Session", systemImage: "plus") }
                                .help("Start a Plan session on \(mindmill.link.name)")
                        }
                    }
                } else if let item, let section = KBSection(rawValue: item) {
                    RemoteEntryList(mindmill: mindmill, scope: model.remotePlanScope(mindmill), section: section, selection: $selected)
                }
            }
            .navigationSplitViewColumnWidth(min: 280, ideal: 360, max: 560)
        } detail: {
            if let selected, item == "sessions" {
                RemoteSessionView(mindmill: mindmill, sessionID: selected).id(selected)
            } else if let selected {
                RemoteEntryView(mindmill: mindmill, entryID: selected).id(selected)
            } else {
                ListEmptyState(title: item == "sessions" ? "Choose a session" : "Choose an entry", systemImage: "network",
                               message: "On \(mindmill.link.name), your Mindmill there.")
            }
        }
        .onChange(of: item) { _, _ in selected = nil }
        .sheet(isPresented: $newSession) {
            NewRemoteSessionSheet(mindmill: mindmill, space: "plan") { id in
                item = "sessions"
                selected = id
            }
        }
    }
}

private struct RemoteEntryList: View {
    let mindmill: RemoteMindmill
    let scope: String?
    let section: KBSection
    @Binding var selection: String?
    @State private var entries: [RemoteEntrySummary] = []
    @State private var loaded = false
    @State private var problem: String?

    var body: some View {
        List(selection: $selection) {
            if !loaded {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Loading…").foregroundStyle(.secondary) }
            } else if let problem {
                Text(problem).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else if entries.isEmpty {
                Text("No \(section.title.lowercased()) here.").foregroundStyle(.secondary)
            }
            ForEach(entries) { e in
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.title).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                    if !e.summary.isEmpty {
                        Text(e.summary).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if !e.date.isEmpty { Text(e.date).font(.caption).foregroundStyle(.tertiary) }
                }
                .padding(.vertical, 2)
                .tag(e.id)
            }
        }
        .task(id: (scope ?? "") + "/" + section.rawValue) { await load() }
    }

    private func load() async {
        loaded = false
        do {
            var p: [String: JSONValue] = ["section": .string(section.rawValue), "limit": 300]
            if let scope { p["scope"] = .string(scope) }
            let r = try await mindmill.call("entries.list", .object(p))
            entries = (r["entries"]?.array ?? []).compactMap(RemoteEntrySummary.decode)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
        loaded = true
    }
}

private struct RemoteEntryView: View {
    let mindmill: RemoteMindmill
    let entryID: String
    @State private var title = ""
    @State private var html: String?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let problem {
                ListEmptyState(title: "Couldn't load it", systemImage: "exclamationmark.triangle", message: problem)
            } else if let html {
                Text(title).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 8)
                MarkdownWebView(html: html, baseURL: nil) { url in
                    if url.hasPrefix("http"), let u = URL(string: url) { NSWorkspace.shared.open(u) }
                }
            } else {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Loading…").foregroundStyle(.secondary) }
                    .padding(20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            do {
                let r = try await mindmill.call("entry.get", ["id": .string(entryID)])
                title = r["frontmatter"]?["title"]?.string ?? entryID
                html = MarkdownRenderer.page(body: MarkdownRenderer().render(r["body"]?.string ?? ""))
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
