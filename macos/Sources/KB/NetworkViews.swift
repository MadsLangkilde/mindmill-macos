import AppKit
import KBCore
import KBEngine
import SwiftUI

extension AppModel {
    var network: NetworkCenter { engine.network }

    /// Saves who may join; sharing needs the listener, so turning it on turns remote access on too.
    func saveNetwork(_ s: NetworkSettings) {
        if s.isOn, !UserDefaults.standard.bool(forKey: RemoteServer.enabledKey) { setRemoteEnabled(true) }
        engine.network.save(s)
    }

    func saveSharing(_ factoryID: String, _ sharing: FactorySharing) {
        engine.factories.editSharing(factoryID) { $0 = sharing }
    }

    /// How a rule's audience reads in a list.
    func audienceTitle(_ who: AccessAudience) -> String {
        switch who {
        case .person(let id):
            guard let p = network.people.person(id) else { return "Someone (\(PersonKey.words(keyID: id)))" }
            return p.email.isEmpty ? p.name : "\(p.name) · \(p.email)"
        case .email(let e): return model_personName(email: e).map { "\($0) · \(e)" } ?? e
        case .team(let id): return "Team: \(index.groups.first { $0.id == id }?.title ?? id)"
        case .trusted: return "Everyone you trust"
        case .everyone: return "Everyone who may connect"
        }
    }

    private func model_personName(email: String) -> String? {
        people.all.first { $0.email.lowercased() == email }?.name
    }
}

/// The owner's people and a role, shown the same way everywhere.
private struct RolePicker: View {
    let permissions: Set<FactoryPermission>
    var allowNone = false
    let set: (FactoryRole) -> Void

    var body: some View {
        let role = FactoryRole.matching(permissions)
        Menu {
            ForEach(FactoryRole.allCases.filter { allowNone || $0 != .none }) { r in
                Button { set(r) } label: {
                    if r == role { Label(r.title, systemImage: "checkmark") } else { Text(r.title) }
                }
                .help(r.summary)
            }
        } label: {
            Text(role?.title ?? NetworkAccess.label(permissions))
        }
        .fixedSize()
        .help(role?.summary ?? "A custom set of permissions")
    }
}

// MARK: - Settings → Network

/// Settings → Network: who may connect to this Mindmill from their own Mindmill, what they may do with open
/// factories, the people it knows, join requests, team lists and invites.
struct NetworkSettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(RemoteServer.enabledKey) private var remoteOn = false
    @State private var name = ""
    @State private var email = ""
    @State private var inviteFactory = ""
    @State private var inviteRole: FactoryRole = .viewer
    @State private var newLink: String?

    var body: some View {
        let net = model.network
        let s = net.settings
        Form {
            Section {
                TextField("Your name", text: $name).onSubmit(saveIdentity)
                TextField("Your email", text: $email).onSubmit(saveIdentity)
                LabeledContent("Your key") {
                    Text(net.ownerWords).textSelection(.enabled).foregroundStyle(.secondary)
                }
                .help("Others see these four words when you join their Mindmill. Compare them to be sure it's you.")
            } header: {
                Text("You")
            } footer: {
                Text("This is how other people's Mindmills know you. No account is involved: your Mindmill made a key of its own.")
            }

            Section {
                Picker("Who may connect", selection: Binding(get: { s.joining }, set: { v in update { $0.joining = v } })) {
                    ForEach(NetworkJoining.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Show this Mac to Mindmills nearby", isOn: Binding(get: { s.advertise }, set: { v in update { $0.advertise = v } }))
                    .disabled(!s.isOn)
                    .help("Announce Mindmill on the local network so others find it without a QR code or link")
                if s.isOn && !remoteOn {
                    AdaptiveCardLayout(minInfoWidth: 200) {
                        Text("Remote access is off, so nobody can connect.").foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Turn On") { model.setRemoteEnabled(true) }
                    }
                }
            } header: {
                Text("Other people's Mindmills")
            } footer: {
                Text("Your paired phones always have full access. Others only get what you share with them, factory by factory.")
            }

            if !net.requests.isEmpty {
                Section("Waiting to join") {
                    ForEach(net.requests) { JoinRequestRow(request: $0) }
                }
            }

            Section {
                defaultRow("Everyone who may connect", who: .everyone)
                defaultRow("People you trust", who: .trusted,
                           help: "People you allowed, who came with an invite, or who are on one of your projects' team lists")
                FoldingDisclosure("Editors may change") {
                    EditableKeys(keys: Binding(get: { s.editable }, set: { v in update { $0.editable = v } }))
                }
            } header: {
                Text("Open factories")
            } footer: {
                Text("What others may do with a factory you open on the network, when its own sharing doesn't say more. Private factories are only for the people they name.")
            }

            Section {
                TeamListsView()
            } header: {
                Text("Team lists")
            } footer: {
                Text("A team list is a file in the project's repository with each member's name, email and key. Whoever can push to the repository can add themselves, so the repository decides who the team is. Commit and push it like any other change.")
            }

            Section("People") {
                if net.people.people.isEmpty {
                    Text("Nobody has joined yet.").foregroundStyle(.secondary)
                }
                ForEach(net.people.people) { PersonRow(person: $0) }
            }

            Section {
                AdaptiveCardLayout(minInfoWidth: 200) {
                    ChipRow(spacing: 8) {
                        Picker("Factory", selection: $inviteFactory) {
                            Text("No factory").tag("")
                            ForEach(model.factories) { Text($0.name).tag($0.id) }
                        }
                        .fixedSize()
                        if !inviteFactory.isEmpty {
                            RolePicker(permissions: inviteRole.permissions) { inviteRole = $0 }
                        }
                    }
                    Button("Create Invite Link") {
                        let i = net.createInvite(note: "", factories: inviteFactory.isEmpty ? [:] : [inviteFactory: inviteRole], days: 7, uses: 1)
                        newLink = net.inviteLink(i)
                        copy(newLink ?? "")
                    }
                    .disabled(!s.isOn)
                }
                if let newLink {
                    Text("Copied. Send it to the person; it works once, for 7 days.").font(.callout).foregroundStyle(.secondary)
                    Text(newLink).font(.caption.monospaced()).textSelection(.enabled).lineLimit(3)
                }
                ForEach(net.invites.filter { $0.isValid() }) { i in
                    AdaptiveCardLayout(minInfoWidth: 180) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(i.factories.isEmpty ? "Invite" : i.factories.map { id, r in
                                "\(r.title) of \(model.factory(id)?.name ?? "a factory")"
                            }.joined(separator: ", "))
                            Text("Until \(i.expires.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                        }
                        ChipRow(spacing: 6) {
                            Button("Copy Link") { copy(net.inviteLink(i)) }
                            Button("Revoke") { net.revokeInvite(i.code) }
                        }
                    }
                }
            } header: {
                Text("Invites")
            } footer: {
                Text("Whoever opens the link in Mindmill comes in at once, even from another network (over Tailscale), with the role you picked.")
            }
        }
        .formStyle(.grouped)
        .multilineTextAlignment(.leading)
        .frame(minWidth: 340, maxWidth: 600)
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            name = net.ownerName
            email = net.ownerEmail
            model.loadPeople()
        }
    }

    private func defaultRow(_ title: String, who: AccessAudience, help: String? = nil) -> some View {
        let s = model.network.settings
        let current = s.defaults.filter { $0.who == who }.reduce(into: Set<FactoryPermission>()) { $0.formUnion($1.permissions) }
        return AdaptiveCardLayout(minInfoWidth: 160) {
            Text(title).help(help ?? "")
            RolePicker(permissions: current.isEmpty ? [] : current, allowNone: true) { role in
                update { st in
                    st.defaults.removeAll { $0.who == who }
                    if role != .none { st.defaults.append(AccessRule(who: who, role: role)) }
                }
            }
        }
    }

    private func update(_ edit: (inout NetworkSettings) -> Void) {
        var s = model.network.settings
        edit(&s)
        model.saveNetwork(s)
    }

    private func saveIdentity() { model.network.setIdentity(name: name, email: email) }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Ticks for the settings editors may change.
private struct EditableKeys: View {
    @Binding var keys: [String]

    var body: some View {
        ChipRow(spacing: 6) {
            ForEach(FactoryEditable.choices, id: \.key) { c in
                Toggle(c.title, isOn: Binding(get: { keys.contains(c.key) }, set: { on in
                    keys.removeAll { $0 == c.key }
                    if on { keys.append(c.key) }
                }))
                .toggleStyle(.button)
            }
        }
    }
}

private struct TeamListsView: View {
    @Environment(AppModel.self) private var model
    @State private var problem: String?
    @State private var tick = 0

    var body: some View {
        let net = model.network
        let groups = model.index.groups
        let places = groups.map { g in (g, net.teamPlaces(project: g.id)) }.filter { !$0.1.isEmpty }
        let _ = tick
        if places.isEmpty {
            Text("No project has a git repository on this Mac yet.").foregroundStyle(.secondary)
        }
        ForEach(places, id: \.0.id) { g, repos in
            let members = net.teamLists()[g.id]?.members.count ?? 0
            VStack(alignment: .leading, spacing: 4) {
                Text(g.title).fontWeight(.medium)
                Text(members == 0 ? "No team list yet." : "\(members) on the team list.").font(.caption).foregroundStyle(.secondary)
                ForEach(repos, id: \.url) { r in
                    AdaptiveCardLayout(minInfoWidth: 160) {
                        Label(r.location.name, systemImage: "folder").foregroundStyle(.secondary)
                        if r.listed {
                            Label("You're on it", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            Button("Add Me") {
                                do { try net.joinTeam(at: r.url); problem = nil } catch { problem = error.localizedDescription }
                                tick += 1
                            }
                            .help("Adds your name, email and key to knowledgebase/\(TeamList.fileName) in this repository")
                        }
                    }
                }
            }
        }
        if let problem { Text(problem).foregroundStyle(.orange) }
    }
}

private struct PersonRow: View {
    @Environment(AppModel.self) private var model
    let person: NetworkPerson

    var body: some View {
        let net = model.network
        let connected = net.connectedDevices(person.id)
        let teams = net.teams(of: person.id)
        AdaptiveCardLayout(minInfoWidth: 180) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle().fill(connected.isEmpty ? Color.secondary.opacity(0.4) : .green).frame(width: 7, height: 7)
                    Text(person.name.isEmpty ? "Unnamed" : person.name).fontWeight(.medium)
                    if person.status == .owner { Text("You").font(.caption).foregroundStyle(.secondary) }
                    if person.status == .blocked { Text("Blocked").font(.caption).foregroundStyle(.red) }
                }
                Text([person.email, connected.isEmpty ? person.devices.joined(separator: ", ") : "Connected from " + connected.joined(separator: ", ")]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(via(teams)).font(.caption).foregroundStyle(.tertiary)
            }
            Menu {
                Button("Allowed") { net.setStatus(person.id, .approved) }.disabled(person.status == .approved)
                Button("It's Me (full access)") { net.setStatus(person.id, .owner) }.disabled(person.status == .owner)
                Button("Block") { net.setStatus(person.id, .blocked) }.disabled(person.status == .blocked)
                Divider()
                Button("Forget") { net.forget(person.id) }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .fixedSize()
        }
    }

    private func via(_ teams: Set<String>) -> String {
        var parts = ["Key: \(PersonKey.words(keyID: person.id))"]
        switch person.via {
        case .approved: parts.append("you allowed them")
        case .invite: parts.append("came with an invite")
        case .team: parts.append("on a team list")
        case .open: parts.append("came in without asking")
        }
        let names = teams.map { id in model.index.groups.first { $0.id == id }?.title ?? id }.sorted()
        if !names.isEmpty { parts.append("team: " + names.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
}

/// One join request with the owner's choices.
struct JoinRequestRow: View {
    @Environment(AppModel.self) private var model
    let request: NetworkCenter.JoinRequest

    var body: some View {
        AdaptiveCardLayout(minInfoWidth: 200) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(request.name.isEmpty ? "Someone" : request.name) wants to join").fontWeight(.semibold)
                Text([request.email, request.device.isEmpty ? nil : "from \(request.device)"].compactMap { $0 }.filter { !$0.isEmpty }
                    .joined(separator: " · "))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Their key: \(request.words)" + (request.waiting ? "" : " · not connected now"))
                    .font(.caption).foregroundStyle(.secondary)
                    .help("Ask them which four words their Mindmill shows, to be sure it's them")
            }
            ChipRow(spacing: 6, alignment: .top) {
                Button("Allow") { model.network.decide(request.id, .allow) }
                    .buttonStyle(.borderedProminent)
                    .help("Let them in. What they may do is set per factory.")
                Button("Deny") { model.network.decide(request.id, .deny) }
                Menu("More") {
                    Button("It's Me: Full Access") { model.network.decide(request.id, .owner) }
                    Button("Block") { model.network.decide(request.id, .block) }
                }
                .fixedSize()
            }
        }
    }
}

/// Join requests above everything else, in the layout, until the owner answers.
struct JoinRequestBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let requests = model.network.requests.filter(\.waiting)
        if let first = requests.first {
            VStack(alignment: .leading, spacing: 4) {
                JoinRequestRow(request: first)
                if requests.count > 1 {
                    Button("\(requests.count - 1) more waiting…") { SettingsPane.network.select(); openSettings() }
                        .buttonStyle(.link)
                }
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.accentColor.opacity(0.1))
            .overlay(alignment: .bottom) { Divider() }
        }
    }
}

// MARK: - A factory's sharing

/// Who it runs for and who else sees it, under a factory's name.
struct FactoryOwnerLine: View {
    @Environment(AppModel.self) private var model
    let factory: Factory

    var body: some View {
        let s = factory.sharing ?? FactorySharing()
        let connected = model.network.settings.isOn ? model.engine.remote.guests.filter { c in
            c.guest.map { model.network.permissions($0, factory).contains(.see) } ?? false
        }.count : 0
        ChipRow(spacing: 8) {
            Label("Yours · runs on this Mac", systemImage: "person.crop.circle.badge.checkmark")
            Label(sharingText(s), systemImage: s.isShared && model.network.settings.isOn ? "person.2.fill" : "lock.fill")
            if connected > 0 { Label("\(connected) connected", systemImage: "dot.radiowaves.left.and.right").foregroundStyle(.green) }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    private func sharingText(_ s: FactorySharing) -> String {
        guard model.network.settings.isOn else { return s.isShared ? "Shared, but nobody may connect" : "Private" }
        let named = s.rules.filter(\.who.namesSomeone).count
        switch s.visibility {
        case .private: return named == 0 ? "Private" : "Private · \(named) named"
        case .network: return "Open on the network" + (named == 0 ? "" : " · \(named) named")
        }
    }
}

struct FactorySharingRequest: Identifiable {
    let id: String
}

/// Who else may see and use a factory, and what they may do.
struct FactorySharingSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss
    let factoryID: String
    @State private var sharing = FactorySharing()
    @State private var query = ""
    @State private var ownEditable = false

    var body: some View {
        let net = model.network
        VStack(spacing: 0) {
            Form {
                if !net.settings.isOn {
                    Section {
                        AdaptiveCardLayout(minInfoWidth: 200) {
                            Text("Nobody may connect to this Mindmill yet, so this only takes effect once you allow it.")
                                .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                            Button("Network Settings…") { SettingsPane.network.select(); openSettings() }
                        }
                    }
                }
                Section {
                    Picker("Who sees it", selection: $sharing.visibility) {
                        ForEach(FactorySharing.Visibility.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.radioGroup)
                    Text(sharing.visibility.summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if sharing.visibility == .network {
                        let d = net.settings.defaults.map { "\(model.audienceTitle($0.who)): \(NetworkAccess.label($0.permissions))" }
                        Text("Your defaults: " + (d.isEmpty ? "listed only" : d.joined(separator: "; ")) + ".")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Section("People and teams") {
                    if sharing.rules.isEmpty {
                        Text(sharing.visibility == .private ? "Only you." : "Nobody named; the defaults apply.").foregroundStyle(.secondary)
                    }
                    ForEach(sharing.rules) { rule in
                        AdaptiveCardLayout(minInfoWidth: 180) {
                            Text(model.audienceTitle(rule.who))
                                .foregroundStyle(sharing.visibility == .private && !rule.who.namesSomeone ? .secondary : .primary)
                                .help(sharing.visibility == .private && !rule.who.namesSomeone ? "Doesn't count while the factory is private" : "")
                            ChipRow(spacing: 6) {
                                RolePicker(permissions: rule.permissions) { role in
                                    if let i = sharing.rules.firstIndex(where: { $0.id == rule.id }) {
                                        sharing.rules[i].permissions = role.permissions
                                    }
                                }
                                Button { sharing.rules.removeAll { $0.id == rule.id } } label: { Image(systemName: "minus.circle") }
                                    .buttonStyle(.borderless)
                                    .help("Remove")
                            }
                        }
                    }
                    TextField("Add someone by name or email", text: $query)
                        .onSubmit(addTyped)
                    let found = NetworkSuggestion.suggest(query, known: net.people.people, teams: net.teamLists(), directory: model.people.all)
                        .filter { s in !sharing.rules.contains { $0.who == s.audience } }
                    if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                        ForEach(found) { s in
                            Button { add(s.audience) } label: {
                                HStack {
                                    Image(systemName: s.keyID == nil ? "envelope" : "person.crop.circle")
                                    Text(s.name.isEmpty ? s.email : "\(s.name) · \(s.email)")
                                    Spacer()
                                    Text(sourceTitle(s.source)).font(.caption).foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    ChipRow(spacing: 6) {
                        Menu("Add a Team") {
                            ForEach(model.index.groups, id: \.id) { g in
                                Button(g.title) { add(.team(g.id)) }.disabled(sharing.rules.contains { $0.who == .team(g.id) })
                            }
                        }
                        .fixedSize()
                        Button("Add Everyone You Trust") { add(.trusted) }.disabled(sharing.rules.contains { $0.who == .trusted })
                        Button("Add Everyone") { add(.everyone) }.disabled(sharing.rules.contains { $0.who == .everyone })
                    }
                }
                if sharing.rules.contains(where: { $0.permissions.contains(.edit) }) || net.settings.defaults.contains(where: { $0.permissions.contains(.edit) }) {
                    Section("Editors may change") {
                        Toggle("Use the list from Network settings", isOn: Binding(get: { sharing.editable == nil }, set: { on in
                            sharing.editable = on ? nil : net.settings.editable
                        }))
                        if sharing.editable != nil {
                            EditableKeys(keys: Binding(get: { sharing.editable ?? [] }, set: { sharing.editable = $0 }))
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .multilineTextAlignment(.leading)
            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    model.saveSharing(factoryID, sharing)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(minWidth: 360, idealWidth: 560, minHeight: 420, idealHeight: 640)
        .onAppear {
            sharing = model.factory(factoryID)?.sharing ?? FactorySharing()
            model.loadPeople()
        }
    }

    private func add(_ who: AccessAudience) {
        guard !sharing.rules.contains(where: { $0.who == who }) else { return }
        sharing.rules.append(AccessRule(who: who, role: .viewer))
        query = ""
    }

    private func addTyped() {
        let q = query.trimmingCharacters(in: .whitespaces)
        let net = model.network
        if let first = NetworkSuggestion.suggest(q, known: net.people.people, teams: net.teamLists(), directory: model.people.all).first {
            add(first.audience)
        } else if q.contains("@") {
            add(.email(q.lowercased()))
        }
    }

    private func sourceTitle(_ s: String) -> String {
        switch s {
        case "joined": "Has joined"
        case "team": "On a team list"
        case "ado": "Azure DevOps"
        case "manual": "Added by you"
        default: s
        }
    }
}
