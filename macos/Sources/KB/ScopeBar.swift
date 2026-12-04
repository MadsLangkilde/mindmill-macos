import KBCore
import KBEngine
import SwiftUI

extension AppModel {
    /// Shows this Mac's Mindmill (nil) or another one's, connecting to it if it isn't yet.
    func selectMindmill(_ id: String?) {
        // Picked again while not connected (refused, or the connection dropped): try again.
        if let id, let link = links.all.first(where: { $0.id == id }), links.mindmills[id]?.state != .admitted {
            links.connect(link)
        }
        guard id != selectedMindmill else { return }
        selectedMindmill = id
        remoteScope = nil
        if let id {
            buildSelection = Self.remoteTag + id
        } else if remoteSelection != nil {
            buildSelection = nil
        }
    }

    var selectedMindmillName: String {
        guard let id = selectedMindmill else { return "This Mac" }
        return links.mindmills[id]?.link.name ?? links.all.first { $0.id == id }?.name ?? "Another Mindmill"
    }

    /// A choice in the project selector by its name there: the scope that shows everything is All.
    func scopeChoiceTitle(_ id: String) -> String {
        if index.showsEverything(id) { return "All" }
        guard let p = index.project(id) else { return id }
        return p.wide ? "All of \(index.group(of: id)?.title ?? p.title)" : p.title
    }

    /// The project group new projects and scopes go into: the chosen scope's, else the first.
    var currentGroupID: String? { selectedGroup?.id ?? index.groups.first?.id }

    func newProject() {
        addProjectRequest = AddProjectRequest(project: currentGroupID)
    }

    func newScope() {
        addProjectRequest = currentGroupID.map { AddProjectRequest(project: $0, newScope: true) } ?? AddProjectRequest()
    }
}

/// Which Mindmill the window shows: this Mac's or another one on the network. Left of the project selector, in
/// Plan and Build alike.
struct MindmillSwitcher: View {
    @Environment(AppModel.self) private var model
    @State private var connecting = false

    var body: some View {
        let links = model.links
        Menu {
            choice(nil, title: "This Mac")
            if !links.all.isEmpty {
                Section("Other Mindmills") {
                    ForEach(links.all) { link in
                        let owner = links.mindmills[link.id]?.displayOwner ?? link.owner
                        choice(link.id, title: owner.isEmpty ? link.name : "\(link.name) · \(owner)")
                    }
                }
            }
            Divider()
            Button("Connect to Another Mindmill…") { connecting = true }
            Button("Network Settings…") { SettingsPane.network.select(); model.openSettingsAction?() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: model.selectedMindmill == nil ? "desktopcomputer" : "network")
                Text(model.selectedMindmillName)
                if let id = model.selectedMindmill { LinkDot(state: links.mindmills[id]?.state) }
            }
        }
        .fixedSize()
        .help("Which Mindmill to show: yours on this Mac, or another one you connect to")
        .sheet(isPresented: $connecting) { ConnectMindmillSheet() }
    }

    @ViewBuilder
    private func choice(_ id: String?, title: String) -> some View {
        Button {
            model.selectMindmill(id)
        } label: {
            if id == model.selectedMindmill { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}

/// The project or scope to show, from the Mindmill chosen beside it: All, one project, or a scope that shows
/// several projects together.
struct ScopeSwitcher: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if let id = model.selectedMindmill {
                remote(id)
            } else {
                local
            }
        }
        .fixedSize()
    }

    // MARK: This Mac

    private var local: some View {
        let choices = ScopeChoices(model.index)
        return Menu {
            if let all = choices.all { choice(all, title: "All") }
            ForEach(choices.groups) { g in
                let one = choices.groups.count == 1
                Section(one ? "Projects" : g.title) {
                    if let all = g.all { choice(all, title: "All of \(g.title)") }
                    ForEach(g.projects) { choice($0.id, title: $0.title) }
                }
                if !g.combined.isEmpty {
                    Section(one ? "Scopes" : "\(g.title) · Scopes") {
                        ForEach(g.combined) { p in
                            choice(p.id, title: p.title + "  (" + p.includes.compactMap { model.index.project($0)?.title }.joined(separator: ", ") + ")")
                        }
                    }
                }
            }
            Divider()
            Button("New Project…") { model.newProject() }
                .help("Add a repository as a project. It gets a scope of its own.")
            Button("New Scope…") { model.newScope() }
                .disabled(choices.groups.isEmpty)
                .help("A scope that shows several projects together, such as Mobile for Android and iOS")
            if let p = model.project, !model.index.showsEverything(p.id) {
                Button("\(p.title) Settings…") { model.projectSettingsRequest = ProjectSettingsRequest(project: p.id) }
            }
            Button("Edit Projects and Scopes…") { model.scopesSheet = true }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                Text(model.projectID.map(model.scopeChoiceTitle) ?? "No project")
            }
        }
        .help("Show all projects, one, or a scope of several (⌃⌘1–9)")
    }

    private var icon: String {
        guard let p = model.project else { return "folder" }
        return model.index.showsEverything(p.id) || p.wide ? "square.stack.3d.up" : p.combines ? "rectangle.stack" : "folder"
    }

    @ViewBuilder
    private func choice(_ id: String, title: String) -> some View {
        Button {
            model.selectProject(id)
        } label: {
            if id == model.projectID { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    // MARK: Another Mindmill

    @ViewBuilder
    private func remote(_ id: String) -> some View {
        if let index = model.links.mindmills[id]?.remoteIndex {
            own(index)
        } else {
            shared(id)
        }
    }

    /// My own Mindmill elsewhere: its projects and scopes, as on this Mac.
    private func own(_ index: KBIndex) -> some View {
        let choices = ScopeChoices(index)
        let current = model.remoteScope.flatMap { index.showsEverything($0) ? nil : index.project($0) }
        return Menu {
            remoteChoice(nil, title: "All")
            ForEach(choices.groups) { g in
                let one = choices.groups.count == 1
                Section(one ? "Projects" : g.title) {
                    if let all = g.all { remoteChoice(all, title: "All of \(g.title)") }
                    ForEach(g.projects) { remoteChoice($0.id, title: $0.title) }
                }
                if !g.combined.isEmpty {
                    Section(one ? "Scopes" : "\(g.title) · Scopes") {
                        ForEach(g.combined) { remoteChoice($0.id, title: $0.title) }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: current == nil ? "square.stack.3d.up" : current!.combines ? "rectangle.stack" : "folder")
                Text(current?.title ?? "All")
            }
        }
        .help("Show all of \(model.selectedMindmillName)'s projects, one, or a scope of several")
    }

    private func shared(_ id: String) -> some View {
        let scopes = Self.scopes(of: model.links.mindmills[id])
        let current = scopes.first { $0.id == model.remoteScope }
        return Menu {
            remoteChoice(nil, title: "All")
            if !scopes.isEmpty {
                Section("Projects") {
                    ForEach(scopes) { remoteChoice($0.id, title: $0.title) }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: current == nil ? "square.stack.3d.up" : "folder")
                Text(current?.title ?? "All")
            }
        }
        .help(scopes.isEmpty ? "The factories \(model.selectedMindmillName) shares with you, from every project"
              : "Show the factories \(model.selectedMindmillName) shares with you from all projects, or from one")
    }

    @ViewBuilder
    private func remoteChoice(_ id: String?, title: String) -> some View {
        Button {
            model.remoteScope = id
        } label: {
            if id == model.remoteScope { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    /// The scopes another Mindmill's shared factories work in, once each, in the order they come.
    static func scopes(of m: RemoteMindmill?) -> [SharedFactory.Scope] {
        var seen: Set<String> = []
        return (m?.factories ?? []).flatMap(\.scopes).filter { seen.insert($0.id).inserted }
    }
}

/// Plan while another Mindmill is chosen: it shares factories, not its knowledge, so there is nothing to plan here.
struct RemotePlanPlaceholder: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let name = model.selectedMindmillName
        ListEmptyState(title: "Plan shows your own Mindmill", systemImage: "network",
                       message: "\(name) shares factories with you, not its knowledge. Its factories are in Build.") {
            ChipRow(spacing: 10) {
                Button("Show Its Factories") { model.mode = .build }
                    .buttonStyle(.borderedProminent)
                Button("Back to This Mac") { model.selectMindmill(nil) }
            }
        }
    }
}
