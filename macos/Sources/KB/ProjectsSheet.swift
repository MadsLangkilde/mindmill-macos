import AppKit
import KBCore
import KBEngine
import SwiftUI

extension AppModel {
    @discardableResult
    func saveProjects(_ drafts: [ProjectDraft]) async throws -> [(project: String, scopes: [String])] {
        try await engine.saveProjects(drafts)
    }

    func remoteProjectsChanged() { engine.projectsChanged() }

    /// Opens a new project's first scope that works in a location, and its scan form when asked.
    func openNewProject(_ made: (project: String, scopes: [String]), scan: Bool) {
        let scopes = made.scopes.compactMap { index.project($0) }
        let located = scopes.filter { !$0.wide && !$0.paths.isEmpty }
        guard let first = located.first ?? scopes.first else { return }
        selectProject(first.id)
        selectSidebar(.project)
        projectPane = scan && !located.isEmpty ? .newScan(located.map(\.id)) : .home
    }
}

/// Every project with its locations and scopes, to set up a new one or change one. Opened for a new project, for a
/// project (optionally adding a location right away), or on the current one.
struct ProjectsSheet: View {
    enum Start: Equatable {
        case current
        case new
        case project(String, addLocation: Bool)
        /// The project group with a new scope, for one that shows several projects.
        case newScope(String)
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let start: Start
    @State private var registry = Registry()
    @State private var drafts: [String: ProjectDraft] = [:]
    @State private var originals: [String: ProjectDraft] = [:]
    @State private var order: [String] = []
    @State private var selection: String?
    @State private var scanAfter = true
    @State private var saving = false
    @State private var error: String?
    @State private var confirmCancel = false
    /// A new project's instance by its key, when it isn't the open one.
    @State private var targets: [String: String] = [:]
    /// Opened to add a project to this product: its add options come first.
    @State private var addingTo: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                projectList.frame(width: 230)
                Divider()
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer
        }
        .frame(minWidth: 760, idealWidth: 880, minHeight: 520, idealHeight: 680)
        .onAppear(perform: load)
        .confirmationDialog("Discard your changes to projects?", isPresented: $confirmCancel) {
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
    }

    private var changed: [String] { order.filter { drafts[$0] != originals[$0] } }

    private var projectList: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                Section("Products") {
                    ForEach(order, id: \.self) { key in
                        if let d = drafts[key] {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Text(d.title.isEmpty ? "New product" : d.title)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(d.title.isEmpty ? .secondary : .primary)
                                    if drafts[key] != originals[key] {
                                        Circle().fill(Color.accentColor).frame(width: 6, height: 6).help("Changed, not saved yet")
                                    }
                                }
                                Text(summary(d)).font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                            .tag(key)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            Divider()
            Button {
                addProject()
            } label: {
                Label("New Product", systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .padding(12)
        }
    }

    private func summary(_ d: ProjectDraft) -> String {
        let l = d.locations.count
        let s = d.scopes.count
        return "\(l) project\(l == 1 ? "" : "s") · \(s) scope\(s == 1 ? "" : "s")"
    }

    @ViewBuilder
    private var detail: some View {
        if let key = selection, drafts[key] != nil {
            VStack(spacing: 0) {
                if drafts[key]?.isNew == true, model.instances.instances.count > 1 {
                    instancePicker(key)
                    Divider()
                }
                ProjectEditor(draft: Binding(get: { drafts[key] ?? ProjectDraft() }, set: { drafts[key] = $0 }),
                              registry: registry, scanAfter: $scanAfter, addFirst: addingTo == key)
                    .id(key)
            }
        } else {
            ListEmptyState(title: "Products", systemImage: "square.stack.3d.up",
                           message: "A product, such as Acme App, holds projects (the folders its code is in, each with a scope of its own) and scopes that show several projects together, such as Mobile for Android and iOS.") {
                Button("New Product") { addProject() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func instancePicker(_ key: String) -> some View {
        AdaptiveCardLayout(spacing: 10, stackedSpacing: 6, minInfoWidth: 220) {
            Text(targets[key] == nil ? "Goes into \(model.instance.name), the open instance."
                 : "Goes into \(model.instances.instance(targets[key]!)?.name ?? "another instance"). Switch to it to work on it.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("Instance", selection: Binding(get: { targets[key] ?? model.instance.id },
                                                  set: { targets[key] = $0 == model.instance.id ? nil : $0 })) {
                ForEach(model.instances.instances) { Text($0.name).tag($0.id) }
            }
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var footer: some View {
        let problem = selection.flatMap { drafts[$0] }.flatMap { $0.problem(in: registry) }
            ?? changed.lazy.compactMap { k in drafts[k]?.problem(in: registry).map { "\(drafts[k]?.title ?? ""): \($0)" } }.first
        return HStack(alignment: .center, spacing: 10) {
            if let message = error ?? problem {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if saving { ProgressView().controlSize(.small) }
            Button("Cancel") {
                if changed.isEmpty { dismiss() } else { confirmCancel = true }
            }
            .keyboardShortcut(.cancelAction)
            Button(saveTitle) { save() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(changed.isEmpty || saving || changed.contains { drafts[$0]?.problem(in: registry) != nil })
        }
        .padding(12)
    }

    private var saveTitle: String {
        let c = changed
        if c.count == 1, drafts[c[0]]?.isNew == true { return "Add Project" }
        return "Save"
    }

    private func addProject() {
        let key = "new:\(UUID().uuidString)"
        drafts[key] = ProjectDraft()
        order.append(key)
        selection = key
    }

    private func load() {
        do {
            registry = try Registry.load(KBLayout.home(root: model.rootURL).appendingPathComponent("kb.json"))
        } catch {
            registry = Registry()
        }
        for p in registry.projects {
            guard let d = ProjectDraft(project: p.id, registry: registry) else { continue }
            drafts[p.id] = d
            originals[p.id] = d
            order.append(p.id)
        }
        switch start {
        case .new:
            addProject()
        case .project(let id, let addLocation):
            selection = drafts[id] != nil ? id : order.first
            addingTo = addLocation ? selection : nil
        case .newScope(let id):
            selection = drafts[id] != nil ? id : order.first
            if let id = selection { drafts[id]?.addScope() }
        case .current:
            selection = model.selectedGroup?.id ?? order.first
            if order.isEmpty { addProject() }
        }
    }

    private func save() {
        let keys = changed
        let elsewhere = keys.filter { targets[$0] != nil && drafts[$0]?.isNew == true }
        let list = keys.filter { !elsewhere.contains($0) }.compactMap { drafts[$0] }
        let newOnes = list.filter(\.isNew).count
        saving = true
        error = nil
        Task {
            do {
                var placed: [String] = []
                for key in elsewhere {
                    guard let d = drafts[key], let id = targets[key], let target = model.instances.instance(id) else { continue }
                    _ = try model.engine.addProject(d, to: target)
                    placed.append("\(d.title) to \(target.name)")
                    originals[key] = d
                }
                let made = list.isEmpty ? [] : try await model.saveProjects(list)
                saving = false
                dismiss()
                if !placed.isEmpty {
                    model.notice = "Added " + placed.joined(separator: " and ") + "."
                } else if newOnes == 1, let last = made.last, list.last?.isNew == true {
                    model.openNewProject(last, scan: scanAfter)
                } else {
                    model.notice = "Saved \(list.count == 1 ? list[0].title : "\(list.count) projects")."
                }
            } catch {
                saving = false
                self.error = error.localizedDescription
                if let r = try? Registry.load(KBLayout.home(root: model.rootURL).appendingPathComponent("kb.json")) { registry = r }
            }
        }
    }
}

/// One project: its name, its locations and its scopes.
struct ProjectEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var draft: ProjectDraft
    let registry: Registry
    @Binding var scanAfter: Bool
    var addFirst = false

    static func name(for url: URL) -> String {
        let n = url.lastPathComponent
        return n.prefix(1).uppercased() + n.dropFirst()
    }

    var body: some View {
        Form {
            if addFirst {
                locationsSection
                projectSection
            } else {
                projectSection
                locationsSection
            }
            scopesSection
            if !draft.removed.isEmpty { removedSection }
            if draft.isNew {
                Section {
                    Toggle("Scan the locations for knowledge next", isOn: $scanAfter)
                } footer: {
                    Text("Opens the scan form after saving. You pick what to look for, and tick what goes into the knowledge base.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .multilineTextAlignment(.leading)
    }

    // MARK: Project

    private var projectSection: some View {
        Section {
            TextField("Name", text: Binding(get: { draft.title }, set: { draft.setTitle($0, in: registry) }), prompt: Text("e.g. Acme App"))
            if draft.isNew {
                TextField("Id", text: Binding(get: { draft.newID }, set: { draft.setID($0) }), prompt: Text("made from the name"))
                    .font(.body.monospaced())
                    .help("The product's id in the knowledge base. It can't change later.")
            } else {
                LabeledContent("Id") { Text(draft.id).font(.body.monospaced()).textSelection(.enabled) }
            }
        } header: {
            Text(draft.isNew ? "New product" : "Product")
        }
    }

    // MARK: Locations

    private var locationsSection: some View {
        Section {
            if draft.locations.isEmpty {
                Text(draft.isNew ? "Choose at least one folder with code. Each becomes a project." : "No projects yet.")
                    .foregroundStyle(.secondary)
            }
            ForEach(draft.locations) { loc in
                LocationRow(location: loc,
                            name: Binding(get: { draft.locations.first { $0.id == loc.id }?.name ?? "" },
                                          set: { draft.renameLocation(loc.id, to: $0) }),
                            change: {
                                if let url = model.chooseFolders(message: "Where is \(loc.name)?", multiple: false).first {
                                    draft.moveLocation(loc.id, to: url.path)
                                }
                            },
                            remove: { draft.removeLocation(loc.id) })
            }
            AddLocationChoices(product: draft.title.isEmpty ? "the product" : draft.title) { path, name in
                draft.addLocation(path: path, name: name, withScope: true)
            }
        } header: {
            Text("Projects")
        } footer: {
            Text("The folders on this Mac the code is in, usually one repository each. Each is a project with a scope of its own, to see only that project. A session started in a folder works in the scopes that work there, and a folder's knowledgebase/ shows in Mindmill right away.")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Scopes

    /// All first, then each project's own scope, then the scopes that show several.
    private var orderedScopes: [ProjectDraft.Scope] {
        let wide: [ProjectDraft.Scope] = draft.scopes.filter(\.wide)
        let own: [ProjectDraft.Scope] = draft.scopes.filter { !$0.wide && $0.includes.isEmpty }
        let several: [ProjectDraft.Scope] = draft.scopes.filter { !$0.wide && !$0.includes.isEmpty }
        return wide + own + several
    }

    @ViewBuilder
    private var scopesSection: some View {
        ForEach(orderedScopes) { s in
            ScopeEditor(scope: Binding(get: { draft.scopes.first { $0.id == s.id } ?? s },
                                       set: { new in if let i = draft.scopes.firstIndex(where: { $0.id == s.id }) { draft.scopes[i] = new } }),
                        draft: $draft, registry: registry, entries: entries(of: s))
        }
        Section {
            Button {
                draft.addScope()
            } label: {
                Label("Add Scope of Several Projects", systemImage: "plus")
            }
        } footer: {
            Text("A scope shows what you see and work on. Every project has its own, and the project-wide one shows all of them. Add a scope to see several projects together, such as Mobile for Android and iOS, and pick them under Also shows.")
                .foregroundStyle(.secondary)
        }
    }

    private func entries(of s: ProjectDraft.Scope) -> Int {
        guard let id = s.existing else { return 0 }
        return model.index.entries.values.filter { $0.project == id }.count
    }

    private var removedSection: some View {
        Section("Deleted on Save") {
            ForEach(draft.removedTitles, id: \.id) { r in
                AdaptiveCardLayout(spacing: 10, minInfoWidth: 200) {
                    Image(systemName: "trash").foregroundStyle(.red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.title).strikethrough()
                        let n = model.index.entries.values.filter { $0.project == r.id }.count
                        Text(n == 0 ? "No entries live in it." : "Its \(n) entries move to \(r.moveTo).")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button("Keep") { draft.restoreScope(r.id) }
                }
            }
        }
    }
}

/// The two ways to add a project: a folder already on this Mac, or a git repository cloned into a folder picked here.
private struct AddLocationChoices: View {
    @Environment(AppModel.self) private var model
    let product: String
    let add: (_ path: String, _ name: String) -> Void
    @State private var cloning = false
    @State private var url = ""
    @State private var parent = ""
    @State private var folder = ""
    @State private var running = false
    @State private var problem: String?
    /// The server wanted a sign-in: which one, to offer the ways in.
    @State private var signIn: CloneSignInNeeded?
    @State private var username = ""
    @State private var token = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ChipRow(spacing: 10) {
                Button {
                    for url in model.chooseFolders(message: "Choose the folders \(product)'s code is in", multiple: true) {
                        add(url.path, ProjectEditor.name(for: url))
                    }
                } label: { Label("Choose Folder on This Mac…", systemImage: "folder.badge.plus") }
                Button { cloning.toggle() } label: { Label("Clone from Git…", systemImage: "arrow.down.circle") }
                    .disabled(running)
            }
            if cloning { cloneForm }
        }
    }

    private var guessed: String { GitClone.folderName(url) ?? "" }

    private var cloneForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Git URL", text: $url, prompt: Text("https://github.com/owner/repo.git"))
                .textFieldStyle(.roundedBorder)
                .disabled(running)
            AdaptiveCardLayout(spacing: 8, stackedSpacing: 6, minInfoWidth: 200) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Into").font(.caption).foregroundStyle(.secondary)
                    Text(parent.isEmpty ? "Choose a folder" : parent)
                        .font(.callout.monospaced())
                        .foregroundStyle(parent.isEmpty ? .secondary : .primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Choose…") {
                    if let picked = model.chooseFolders(message: "Choose the folder to clone into", multiple: false).first {
                        parent = Registry.tildePath(picked.path, home: NSHomeDirectory())
                    }
                }
                .disabled(running)
            }
            TextField("Folder name", text: $folder, prompt: Text(guessed.isEmpty ? "named after the repository" : guessed))
                .textFieldStyle(.roundedBorder)
                .disabled(running)
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let signIn { signInPanel(signIn) }
            ChipRow(spacing: 8) {
                Button {
                    clone()
                } label: {
                    if running {
                        HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Cloning…") }
                    } else {
                        Text("Clone and Add")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(running || !GitClone.isRemote(url) || parent.isEmpty)
                Button("Cancel") { cloning = false; problem = nil; signIn = nil; token = "" }
                    .buttonStyle(.borderless)
                    .disabled(running)
            }
            Text("Mindmill clones it with git on this Mac and adds the folder as a project. It uses your git sign-in, or the GitHub or Azure CLI's when you're signed in there.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .onAppear { if parent.isEmpty { parent = Self.defaultParent } }
    }

    /// ~/projects when there is one, else the home folder.
    static var defaultParent: String {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: NSHomeDirectory() + "/projects", isDirectory: &dir) && dir.boolValue ? "~/projects" : "~"
    }

    /// Ways in when the server wants a sign-in: the GitHub or Azure CLI's sign-in where it applies, or a user name and
    /// access token, which git keeps for later pulls.
    @ViewBuilder private func signInPanel(_ need: CloneSignInNeeded) -> some View {
        let host = need.host
        VStack(alignment: .leading, spacing: 8) {
            switch host {
            case .github?:
                ChipRow(spacing: 8) {
                    Button { model.runInTerminal(["gh auth login --hostname github.com --git-protocol https --web"], name: "github-sign-in") } label: {
                        Label("Sign In with GitHub…", systemImage: "person.badge.key")
                    }
                    Button("Try Again") { clone() }.disabled(running)
                }
                Text("Signs the GitHub CLI in from Terminal, in your browser. Then Try Again. Needs the GitHub CLI (brew install gh).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .azureDevOps?:
                ChipRow(spacing: 8) {
                    Button { model.startAzureLogin() } label: { Label("Sign In with Azure…", systemImage: "person.badge.key") }
                        .disabled(model.azureSignIn.isWaiting)
                    Button("Try Again") { clone() }.disabled(running)
                }
                Text(model.azureSignIn.isWaiting ? "Finish signing in in your browser, then Try Again."
                     : "Signs the Azure CLI in, in your browser. Then Try Again.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            default:
                EmptyView()
            }
            Text(host == .github || host?.isAzure == true ? "Or use an access token" : "Sign in with an access token")
                .font(.callout.weight(.medium))
            TextField("User name", text: $username, prompt: Text(host?.isAzure == true ? "any name" : "your user name"))
                .textFieldStyle(.roundedBorder)
            SecureField("Access token or password", text: $token)
                .textFieldStyle(.roundedBorder)
            ChipRow(spacing: 8) {
                Button("Clone with Token") { clone() }
                    .disabled(running || token.trimmingCharacters(in: .whitespaces).isEmpty)
                if let page = host?.tokenPage, let link = URL(string: page) {
                    Link("Make a Token…", destination: link)
                }
            }
            Text((host?.tokenHint ?? "") + " Git keeps it in your keychain for later pulls.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }

    private func clone() {
        running = true
        problem = nil
        let name = folder.trimmingCharacters(in: .whitespaces)
        let secret = token.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                let made = try await model.engine.cloneRepository(url: url, into: parent, name: name.isEmpty ? nil : name,
                                                                  username: secret.isEmpty ? nil : username, token: secret.isEmpty ? nil : secret)
                running = false
                guard let path = made["path"]?.string else { return }
                let full = (path as NSString).expandingTildeInPath
                add(full, ProjectEditor.name(for: URL(fileURLWithPath: full)))
                url = ""
                folder = ""
                token = ""
                signIn = nil
                cloning = false
            } catch let need as CloneSignInNeeded {
                running = false
                signIn = need
                problem = need.localizedDescription
            } catch {
                running = false
                problem = error.localizedDescription
            }
        }
    }
}

private struct LocationRow: View {
    let location: ProjectDraft.Location
    @Binding var name: String
    let change: () -> Void
    let remove: () -> Void

    var body: some View {
        let repo = ScopeRepo.of(paths: [location.path])
        let expanded = (location.path as NSString).expandingTildeInPath
        let exists = FileManager.default.fileExists(atPath: expanded)
        AdaptiveCardLayout(spacing: 10, minInfoWidth: 220) {
            Image(systemName: "folder").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                TextField("Name", text: $name, prompt: Text("e.g. Android app"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                Text(location.path)
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                ChipRow(spacing: 6) {
                    if !exists {
                        Chip(text: "Not on this Mac", color: .orange, systemImage: "exclamationmark.triangle")
                    } else if !ScopeRepo.isRepository(URL(fileURLWithPath: expanded)) {
                        Chip(text: "Not a git repository", color: .secondary, systemImage: "folder")
                    }
                    if repo.hasTeamFolder {
                        Chip(text: "knowledgebase/ · \(repo.teamEntries) entries", color: .green, systemImage: "checkmark.circle.fill")
                    }
                }
            }
            HStack(spacing: 6) {
                Button("Change…", action: change)
                Button(role: .destructive, action: remove) { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .help("Remove this location. Its folder stays where it is.")
            }
        }
        .padding(.vertical, 2)
    }
}

/// One scope of the project being edited.
private struct ScopeEditor: View {
    @Binding var scope: ProjectDraft.Scope
    @Binding var draft: ProjectDraft
    let registry: Registry
    let entries: Int

    var body: some View {
        let others = draft.scopes.filter { $0.id != scope.id && !$0.wide }
        let elsewhere = registry.scopes.filter { $0.project != draft.existing }
        Section {
            TextField("Title", text: $scope.title, prompt: Text(scope.wide ? "Overview" : "e.g. Android"))
            if scope.existing == nil {
                TextField("Id", text: $scope.newID, prompt: Text("made from the title"))
                    .font(.body.monospaced())
                    .help("The scope's folder id. It can't change later.")
            }
            if scope.wide {
                LabeledContent("Works in", value: "Every project in \(draft.title.isEmpty ? "the product" : draft.title)")
            } else {
                LabeledContent("Works in") {
                    if draft.locations.isEmpty {
                        Text("Add a project first").foregroundStyle(.secondary)
                    } else {
                        ChipRow(spacing: 6) {
                            ForEach(draft.locations) { loc in
                                ToggleChip(title: loc.name.isEmpty ? (loc.path as NSString).lastPathComponent : loc.name,
                                           isOn: Binding(get: { scope.paths.contains(loc.path) },
                                                         set: { on in
                                                             scope.paths.removeAll { $0 == loc.path }
                                                             if on { scope.paths.append(loc.path) }
                                                         }))
                            }
                        }
                    }
                }
                if !others.isEmpty {
                    LabeledContent("Also shows") {
                        VStack(alignment: .leading, spacing: 4) {
                            ChipRow(spacing: 6) {
                                ForEach(others) { o in
                                    ToggleChip(title: o.title.isEmpty ? "Untitled" : o.title,
                                               isOn: Binding(get: { scope.includes.contains(o.id) },
                                                             set: { on in
                                                                 scope.includes.removeAll { $0 == o.id }
                                                                 if on { scope.includes.append(o.id) }
                                                             }))
                                }
                            }
                            Text("Worked on together: its sessions can change these scopes' code, and their entries and work items show here too.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if !elsewhere.isEmpty {
                LabeledContent("Knowledge from") {
                    VStack(alignment: .leading, spacing: 4) {
                        ChipRow(spacing: 6) {
                            ForEach(elsewhere) { o in
                                let project = registry.projects.first { $0.id == o.project }?.title ?? o.project
                                ToggleChip(title: "\(o.title) · \(project)",
                                           isOn: Binding(get: { scope.related.contains(o.id) },
                                                         set: { on in
                                                             scope.related.removeAll { $0 == o.id }
                                                             if on { scope.related.append(o.id) }
                                                         }))
                            }
                        }
                        Label("Read only: sessions learn from their code and knowledge, but never change it.", systemImage: "eye")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            TextField("Git remotes", text: $scope.remotes, prompt: Text("_git/app: part of the origin URL, comma separated"))
                .help("Finds the scope for a clone of its repository somewhere else on the Mac.")
            if !scope.wide {
                ChipRow(spacing: 10) {
                    Button("Make Project-Wide") { draft.makeWide(scope.id) }
                        .help("The project-wide scope shows everything in the project.")
                    Button("Remove Scope", role: .destructive) { draft.removeScope(scope.id) }
                        .help(scope.existing == nil ? "Remove this new scope"
                              : entries == 0 ? "Delete this scope on Save" : "Delete this scope on Save. Its \(entries) entries move to the project-wide scope.")
                }
            }
        } header: {
            HStack(spacing: 6) {
                Text(scope.title.isEmpty ? "New scope" : scope.title)
                if scope.wide { Chip(text: "Project-wide", color: .accentColor) }
                else if !scope.includes.isEmpty { Chip(text: "Several projects", color: .purple) }
                if scope.existing == nil { Chip(text: "New", color: .green) }
                Spacer()
                if let id = scope.existing { Text(id).font(.caption.monospaced()).foregroundStyle(.secondary) }
            }
        }
    }
}

/// A pill that is on or off, for picking several things in a wrapping row.
struct ToggleChip: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                Text(title)
            }
            .font(.callout)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .foregroundStyle(isOn ? Color.accentColor : .primary)
            .background(isOn ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.1), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
