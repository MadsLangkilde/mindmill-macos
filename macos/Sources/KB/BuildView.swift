import KBCore
import KBEngine
import SwiftUI

/// Plan ⇄ Build, in the main window's toolbar.
struct ModePicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let needs = model.waitingTally.build
        HStack(spacing: 2) {
            segment(.plan, title: "Plan", badge: model.planSessionsNeedingUser.count)
            segment(.build, title: "Build", badge: needs)
        }
        // Its own container, with the toolbar's glass hidden: the picked capsule sits inset by the same margin all
        // round, so both capsules have one shape.
        .padding(3)
        .background(Color.secondary.opacity(0.12), in: Capsule())
        .fixedSize()
        .help(needs > 0
              ? (model.overseerNeedsUser && needs == 1 ? "The overview session asks you something in Build (⌃⌘B)"
                 : "\(needs) session\(needs == 1 ? " needs" : "s need") your input in Build (⌃⌘B)")
              : "Plan: the knowledge base and planning (⌃⌘P). Build: implementation sessions (⌃⌘B).")
    }

    private func segment(_ mode: AppMode, title: String, badge: Int) -> some View {
        let selected = model.shownMode == mode
        return Button {
            model.clickMode(mode)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: mode.icon)
                Text(title)
                if badge > 0 { NeedsBadge(count: badge) }
            }
            .font(.callout.weight(selected ? .semibold : .regular))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(selected ? Color.secondary.opacity(0.25) : .clear, in: Capsule())
            .shadow(color: .black.opacity(selected ? 0.12 : 0), radius: 1, y: 0.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// An orange count that pulses: sessions waiting for the user.
struct NeedsBadge: View {
    let count: Int

    var body: some View {
        Pulsing { pulse in
            Text("\(count)")
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(minWidth: 16, minHeight: 16)
                .padding(.horizontal, count > 9 ? 3 : 0)
                .background(Color.orange, in: Capsule())
                .scaleEffect(pulse ? 1.15 : 1)
                .shadow(color: .orange.opacity(pulse ? 0.7 : 0), radius: pulse ? 4 : 0)
        }
    }
}

/// Build mode: the overview session on top, leads with their sessions, and every other session.
struct BuildView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.kbTheme) private var theme
    @AppStorage(BuildView.myWorkSideKey) private var myWorkSide = false
    static let myWorkSideKey = "buildMyWorkOnRight"
    @AppStorage("buildMyWorkWidth") private var myWorkWidth = 306.0
    /// My Work's width on screen, only for where a drag of the divider starts; the layout never reads it.
    @State private var shownMyWorkWidth = 306.0
    static let minSessionWidth: CGFloat = 320

    var body: some View {
        NavigationSplitView {
            BuildSidebar()
                .themedSidebar()
                .navigationSplitViewColumnWidth(min: SplitViewMemory.sidebarRange.min, ideal: SplitViewMemory.sidebarRange.ideal, max: SplitViewMemory.sidebarRange.max)
        } detail: {
            if myWorkSide {
                // The widths come from the space the layout is given, never from a measurement fed back into
                // the views, which could resize back and forth.
                SidePanelLayout(preferred: myWorkWidth, mainMin: Self.minSessionWidth) {
                    detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                    PanelDivider(width: $myWorkWidth, shown: shownMyWorkWidth, range: 200...620)
                    Group {
                        if let id = model.selectedMindmill { RemoteMyWorkPanel(id: id) } else { MyWorkView() }
                    }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .sidePanel()
                        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { shownMyWorkWidth = $0 }
                }
            } else {
                detail.frame(minWidth: Self.minSessionWidth, maxWidth: .infinity)
            }
        }
        // The sidebar floats over the window: behind it goes the same colour as the session beside it, not the
        // window's black.
        .background(Color(hex: theme.contentBackground) ?? Color(nsColor: .textBackgroundColor))
        // Opened straight into Build, the window kept the toolbar's own grey band above the session until Plan had
        // been shown once; hidden, the toolbar shows the session colour as it does after that.
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: $myWorkSide) {
                    Label("My Work on the Right", systemImage: "checklist")
                }
                .help(myWorkSide ? "Hide My Work on the right" : "Show My Work on the right, next to the session")
            }
        }
        .onAppear { model.startCrewEngine() }
    }

    /// Every Build screen sits on the session colour, which also shows behind the floating sidebar, so no screen
    /// (the overview while it loads, a factory, Test, a PR) leaves a seam against it.
    private var detail: some View {
        panes
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(hex: theme.contentBackground) ?? Color(nsColor: .textBackgroundColor))
            .onChange(of: model.buildSelection) { _, new in
                model.buildLayout.picked(new) { model.openSessionWindow($0) }
            }
            .onAppear {
                model.engine.sessions.loadIfNeeded()
                model.buildLayout.prune { item in
                    item == AppModel.testTag || item == AppModel.readyTag || item.hasPrefix(AppModel.factoryTag)
                        || item.hasPrefix("pr:") || model.session(item) != nil
                }
                let pick = model.buildLayout.appeared(selection: model.buildSelection) { model.openSessionWindow($0) }
                if pick != model.buildSelection { model.buildSelection = pick }
            }
    }

    /// The panes; another Mindmill shows only its own screen.
    @ViewBuilder private var panes: some View {
        if let id = model.selectedMindmill {
            if let s = model.remoteSessionSelection, let m = model.links.mindmills[id] {
                RemoteSessionView(mindmill: m, sessionID: s).id(id + "/" + s)
            } else if let f = model.remoteSelection?.factory {
                RemoteFactoryView(mindmillID: id, factoryID: f).id(id + "/" + f)
            } else {
                RemoteMindmillView(id: id).id(id)
            }
        } else {
            PaneGrid(layout: model.buildLayout, activated: { model.buildSelection = $0 }) { pane in
                BuildPaneContent(item: pane.item)
            }
        }
    }
}

/// What a Build pane shows: a session, a factory, Test, Ready to Start, a pull request, or the overview.
struct BuildPaneContent: View {
    @Environment(AppModel.self) private var model
    let item: String?

    var body: some View {
        if item == AppModel.testTag {
            TestView()
        } else if item == AppModel.readyTag {
            ReadyToStartView()
        } else if let item, item.hasPrefix(AppModel.factoryTag) {
            let id = String(item.dropFirst(AppModel.factoryTag.count))
            FactoryView(factoryID: id.isEmpty ? nil : id).id(item)
        } else if let raw = item, raw.hasPrefix("pr:"), let id = Int(raw.dropFirst(3)) {
            PullRequestDetailView(id: id, inBuild: true).id(id)
        } else if let s = model.session(item), s.role != .overseer {
            SessionView(session: s).id(s.id)
        } else {
            OverviewSessionView()
        }
    }
}

/// The session, the divider and My Work side by side. My Work keeps the width the user chose while the session
/// still gets its minimum; in a narrow window the session gives way first.
private struct SidePanelLayout: Layout {
    var preferred: Double
    var mainMin: Double
    static let panelMin = 200.0
    /// The least the session gets when the window is too narrow for both.
    static let mainFloor = 120.0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let divider = subviews.count == 3 ? subviews[1].sizeThatFits(.unspecified).width : 0
        let least = Self.mainFloor + divider + Self.panelMin
        let width = max(least, proposal.width ?? (mainMin + divider + preferred))
        let height = proposal.height ?? subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let divider = subviews[1].sizeThatFits(.unspecified).width
        let w = SidePanelFit.widths(available: b.width, divider: divider, preferred: preferred,
                                    panelMin: Self.panelMin, mainMin: mainMin)
        subviews[0].place(at: b.origin, proposal: ProposedViewSize(width: w.main, height: b.height))
        subviews[1].place(at: CGPoint(x: b.minX + w.main, y: b.minY), proposal: ProposedViewSize(width: divider, height: b.height))
        subviews[2].place(at: CGPoint(x: b.minX + w.main + divider, y: b.minY),
                          proposal: ProposedViewSize(width: w.panel, height: b.height))
    }
}

/// The gap between the session and My Work; drag it to resize My Work.
private struct PanelDivider: View {
    @Binding var width: Double
    /// What is on screen, which can be narrower than `width` in a small window; a drag starts from here.
    let shown: Double
    let range: ClosedRange<Double>
    @State private var start: Double?

    var body: some View {
        // My Work's own edge is the line; this is only the handle beside it.
        Color.clear
            .frame(width: 4)
            .overlay(Color.clear.frame(width: 10).contentShape(Rectangle()))
            .onHover { inside in inside ? NSCursor.resizeLeftRight.push() : NSCursor.pop() }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in
                    let from = start ?? shown
                    start = from
                    width = min(max(from - v.translation.width, range.lowerBound), range.upperBound)
                }
                .onEnded { _ in start = nil })
    }
}

// MARK: Sidebar

struct BuildSidebar: View {
    @Environment(AppModel.self) private var model
    @State private var showArchived = false
    @State private var showQuestions = true
    @AppStorage("buildCollapsedLeads") private var collapsedRaw = ""
    private static let overviewTag = "overview"

    private var collapsed: Set<String> { Set(collapsedRaw.split(separator: ",").map(String.init)) }

    /// Picking a folded lead unfolds it. Done here rather than with a tap on the row, which on the Mac can keep the
    /// list from taking the click.
    private func picked(_ id: String) {
        if collapsed.contains(id), model.session(id)?.role == .lead { toggle(id) }
    }

    private func toggle(_ id: String) {
        var c = collapsed
        if c.contains(id) { c.remove(id) } else { c.insert(id) }
        collapsedRaw = c.sorted().joined(separator: ",")
    }

    @AppStorage("buildCollapsedScopes") private var collapsedScopesRaw = ""

    /// A session picked from elsewhere, such as one just started from My Work: open the section it is in, and its lead
    /// when it works under one, so it shows.
    private func reveal(_ id: String?) {
        guard let id, let s = model.session(id) else { return }
        if model.archivedBuildSessions.contains(where: { $0.id == id }) {
            showArchived = true
        } else if model.questionBuildSessions.contains(where: { $0.id == id }) {
            showQuestions = true
        } else {
            scopeExpanded(s.project).wrappedValue = true
        }
        if let lead = s.parentID, collapsed.contains(lead) { toggle(lead) }
    }

    private func scopeExpanded(_ scope: String?) -> Binding<Bool> {
        let key = scope ?? "-"
        return Binding(
            get: { !collapsedScopesRaw.split(separator: ",").contains(Substring(key)) },
            set: { open in
                var c = Set(collapsedScopesRaw.split(separator: ",").map(String.init))
                if open { c.remove(key) } else { c.insert(key) }
                collapsedScopesRaw = c.sorted().joined(separator: ",")
            })
    }

    @ViewBuilder
    private func sessionRows(_ s: WorkSession) -> some View {
        let members = s.role == .lead ? model.members(of: s) : []
        let folded = collapsed.contains(s.id)
        HStack(alignment: .top, spacing: 2) {
            if members.isEmpty {
                Color.clear.frame(width: 14, height: 1)
            } else {
                Button { toggle(s.id) } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                        .rotationEffect(.degrees(folded ? 0 : 90))
                        .frame(width: 14, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
                .help(folded ? "Show the \(members.count) sessions under it" : "Hide the sessions under it")
            }
            VStack(alignment: .leading, spacing: 1) {
                CrewSessionRow(session: s, showScope: false)
                if folded {
                    Text("\(members.count) session\(members.count == 1 ? "" : "s") under it")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .runningRow(model.isWorking(s), id: s.id)
        .tag(s.id).crewContextMenu(s)
        ForEach(members.filter { !folded || $0.crewState.needsUser }) { m in
            CrewSessionRow(session: m, showScope: false).padding(.leading, 30).runningRow(model.isWorking(m), id: m.id).tag(m.id).crewContextMenu(m)
        }
    }

    var body: some View {
        if let id = model.selectedMindmill {
            RemoteBuildSidebar(id: id)
        } else {
            local
        }
    }

    /// The chosen project's or scope's sessions and factories; All shows every one.
    private var local: some View {
        let query = model.listQuery(.buildSessions)
        let visible = model.index.visibleScopes(model.projectID)
        let inScope: (String?) -> Bool = { s in visible.map { v in s.map(v.contains) ?? false } ?? true }
        let factories = model.factories.filter { f in visible.map { !$0.isDisjoint(with: f.rules.scopes) } ?? true }
        let listedFactories = Set(factories.map(\.id))
        let all = model.topLevelBuildSessions
        let top = all.filter { inScope($0.project) && !(FactoryLoop.factoryID(about: $0.about).map(listedFactories.contains) ?? false) }
        let archived = model.archivedBuildSessions.filter { inScope($0.project) }
        let rows = rowIDs(factories: factories, top: top, archived: archived)
        return VStack(spacing: 0) {
            ListSearchField(key: .buildSessions, prompt: "Search sessions")
            ScrollViewReader { proxy in
            List(selection: Binding(get: { model.shownBuildSelection ?? Self.overviewTag },
                                    set: { new in
                                        guard model.clickedSession(new) else { return }
                                        picked(new)
                                        model.clickBuild(new == Self.overviewTag ? nil : new)
                                    })) {
                overviewRow.sidebarRow(selected: model.shownBuildSelection == nil).tag(Self.overviewTag)
                if model.factories.isEmpty {
                    FactorySidebarRow().sidebarRow(selected: model.shownBuildSelection == AppModel.factoryTag).tag(AppModel.factoryTag)
                }
                if query.isEmpty { TestSidebarRow().sidebarRow(selected: model.shownBuildSelection == AppModel.testTag).tag(AppModel.testTag) }
                if query.isEmpty { ReadySidebarRow().sidebarRow(selected: model.shownBuildSelection == AppModel.readyTag).tag(AppModel.readyTag) }
                if query.isEmpty, !factories.isEmpty {
                    Section {
                        ForEach(factories) { f in
                            FactoryListRow(factory: f).sidebarRow(selected: model.shownBuildSelection == AppModel.factoryTag + f.id).tag(AppModel.factoryTag + f.id)
                            ForEach(model.engine.factories.sessions(about: f.id)) { s in
                                CrewSessionRow(session: s, showScope: false).padding(.leading, 18).runningRow(model.isWorking(s), id: s.id).tag(s.id).crewContextMenu(s)
                            }
                        }
                    } header: {
                        HStack {
                            Text("Software Factories")
                            Spacer()
                            HeaderButton(systemImage: "plus", help: "New software factory") {
                                model.factoryEditor = FactoryEditRequest(factoryID: nil)
                            }
                        }
                        .sessionHeaderSpacing()
                    }
                }
                if !query.isEmpty {
                    // Every session, older and archived ones too, newest first.
                    let found = model.buildSessions.filter { $0.role != .overseer && inScope($0.project) && $0.matches(query) }.sorted { $0.updated > $1.updated }
                    if found.isEmpty {
                        Section("Found · 0") { ListSearchNoMatch(query: query) }
                    }
                    ForEach(ScopeSections.split(found, order: model.index.projects.map(\.id)) { $0.project }, id: \.scope) { section in
                        Section {
                            ForEach(section.items) { s in CrewSessionRow(session: s, showScope: false).runningRow(model.isWorking(s), id: s.id).tag(s.id).crewContextMenu(s) }
                        } header: {
                            ScopeSectionHeader(scope: section.scope, sessions: section.items, found: true).sessionHeaderSpacing()
                        }
                    }
                } else if !model.buildStatusKnown {
                    Section("Sessions") {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Loading sessions…").foregroundStyle(.secondary).font(.callout)
                        }
                    }
                } else {
                    if top.isEmpty {
                        Section("Sessions") {
                            if all.isEmpty {
                                Text("No sessions yet").foregroundStyle(.secondary).font(.callout)
                            } else {
                                Text("No sessions in \(model.projectID.map(model.scopeChoiceTitle) ?? "this scope") yet.")
                                    .foregroundStyle(.secondary).font(.callout)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let everything = ScopeChoices(model.index).all {
                                    Button("Show All \(all.count)") { model.selectProject(everything) }
                                        .buttonStyle(.link)
                                }
                            }
                        }
                    }
                    ForEach(ScopeSections.split(top, order: model.index.projects.map(\.id)) { $0.project }, id: \.scope) { section in
                        FoldableSection(isExpanded: scopeExpanded(section.scope), headerSpacing: true) {
                            ForEach(section.items) { s in sessionRows(s) }
                        } header: {
                            ScopeSectionHeader(scope: section.scope, sessions: section.items)
                        }
                    }
                    let questions = model.questionBuildSessions.filter { inScope($0.project) }
                    if !questions.isEmpty {
                        FoldableSection(isExpanded: $showQuestions, headerSpacing: true) {
                            ForEach(questions) { s in
                                CrewSessionRow(session: s).runningRow(model.isWorking(s), id: s.id).tag(s.id).crewContextMenu(s)
                            }
                        } header: {
                            Text("Questions · \(questions.count)")
                                .help("Sessions started with Ask Mindmill or a question, apart from the work")
                        }
                    }
                    if !archived.isEmpty {
                        FoldableSection(isExpanded: $showArchived, headerSpacing: true) {
                            ForEach(archived) { s in
                                CrewSessionRow(session: s).runningRow(model.isWorking(s), id: s.id).tag(s.id).crewContextMenu(s)
                            }
                        } header: {
                            Text("Archived · \(archived.count)")
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .animation(.smooth(duration: 0.35), value: rows)
            .onAppear {
                model.refreshPullRequests()
                model.refreshMyWork()
                model.refreshDonePRs()
            }
            .onChange(of: model.buildSelection) { _, new in
                reveal(new)
                guard let new, model.session(new) != nil else { return }
                DispatchQueue.main.async { withAnimation(.smooth) { proxy.scrollTo(new) } }
            }
            }
            Divider()
            HStack {
                Button {
                    model.newLeadRequest = NewLeadRequest(project: model.projectID)
                } label: {
                    Label("New Session…", systemImage: "plus.circle")
                }
                Spacer()
                Menu {
                    Button("Strategies…") { model.strategiesSheet = StrategiesSheetRequest() }
                    Toggle("Show My Work on the Right", isOn: Binding(
                        get: { UserDefaults.standard.bool(forKey: BuildView.myWorkSideKey) },
                        set: { UserDefaults.standard.set($0, forKey: BuildView.myWorkSideKey) }))
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    /// Every row in order, so the list can animate rows coming and going.
    private func rowIDs(factories: [Factory], top: [WorkSession], archived: [WorkSession]) -> [String] {
        var ids: [String] = []
        for f in factories {
            ids.append(f.id)
            ids += model.engine.factories.sessions(about: f.id).map(\.id)
        }
        for s in top {
            ids.append(s.id)
            ids += model.members(of: s).map(\.id)
        }
        ids.append("#archived")
        ids += archived.map(\.id)
        return ids
    }

    private var overviewRow: some View {
        let needs = model.waitingTally.overview
        return HStack(spacing: 8) {
            Image(systemName: "binoculars.fill").foregroundStyle(Color.accentColor).frame(width: 18)
            Text("Overview").font(.body.weight(.medium))
            Spacer()
            if model.overseer?.chat.isBusy == true { ProgressView().controlSize(.mini) }
            if let o = model.overseer, o.crewState.needsUser {
                StatusPill(status: o.crewState == .blocked ? .needsPermission : .needsInput, compact: true)
                    .help("The overview session is waiting for your answer")
            }
            if needs > 0 {
                Text("\(needs)").font(.caption.weight(.bold)).foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Color.orange, in: Capsule())
                    .help("\(needs) thing\(needs == 1 ? "" : "s") wait\(needs == 1 ? "s" : "") on you; the overview session lists them")
            }
        }
        .padding(.vertical, 3)
    }
}

/// A Build sidebar section's header: which scope (and project) the sessions under it work in, how many there are,
/// and how many need you, so a folded section still says so.
struct ScopeSectionHeader: View {
    @Environment(AppModel.self) private var model
    let scope: String?
    let sessions: [WorkSession]
    var found = false

    var body: some View {
        let needs = sessions.reduce(0) { n, s in
            n + (s.crewState.needsUser ? 1 : 0) + (s.role == .lead ? model.members(of: s).filter(\.crewState.needsUser).count : 0)
        }
        HStack(spacing: 6) {
            Image(systemName: scope == nil ? "questionmark.folder" : "folder")
            ViewThatFits(in: .horizontal) {
                if let project { Text(title) + Text("  \(project)").foregroundStyle(.tertiary) }
                Text(title)
            }
            Text(found ? "\(sessions.count) found" : "\(sessions.count)").foregroundStyle(.tertiary).monospacedDigit()
            Spacer(minLength: 0)
            if needs > 0 {
                Text("\(needs)").font(.caption2.weight(.bold)).foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.orange, in: Capsule())
                    .help("\(needs) session\(needs == 1 ? "" : "s") here need you")
            }
        }
        .help(scope == nil ? "Sessions without a scope" : "Sessions working in \(title)" + (project.map { " (\($0))" } ?? ""))
    }

    private var title: String {
        guard let scope else { return "No scope" }
        return model.index.project(scope)?.title ?? scope
    }

    /// The project the scope belongs to, when there is more than one project and its name adds something.
    private var project: String? {
        guard let scope, model.index.groups.count > 1, let g = model.index.group(of: scope), g.title != title else { return nil }
        return g.title
    }
}

struct StateDot: View {
    let state: CrewSessionState
    var size: CGFloat = 8

    var body: some View {
        Circle()
            .fill(Self.color(state))
            .frame(width: size, height: size)
            .overlay {
                if state == .working {
                    Circle().stroke(Self.color(state).opacity(0.4), lineWidth: 3).scaleEffect(1.6)
                }
            }
            .help(state.label)
    }

    static func color(_ s: CrewSessionState) -> Color {
        switch s {
        case .working: return .green
        case .waiting, .blocked: return .orange
        case .idle: return .blue.opacity(0.7)
        case .stopped: return .secondary.opacity(0.4)
        }
    }
}

struct CrewSessionRow: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession
    var showScope = true

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            SessionTitleBlock(session: session, bold: session.role == .lead, showScope: showScope)
                .frame(maxWidth: .infinity, alignment: .leading)
            if session.role != .member, let pr = model.readyPRs(session).first?.pr {
                Spacer(minLength: 0)
                Button("Complete") { model.completePRRequest = CompletePRRequest(id: pr.id) }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .controlSize(.mini)
                    .help("!\(pr.id) is ready: merge it")
            }
        }
        .sessionRowSpacing()
    }
}

extension View {
    /// The room a session row gets in a list: clear of the section heading above it and of the sessions around it.
    func sessionRowSpacing() -> some View { padding(.vertical, 4) }
    /// The room under a session list's section heading, so it stands clear of the first row.
    func sessionHeaderSpacing() -> some View { padding(.bottom, 8) }
}

enum RelativeTime {
    static func short(_ date: Date) -> String {
        let s = Int(Date().timeIntervalSince(date))
        if s < 60 { return "now" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86_400 { return "\(s / 3600)h" }
        return "\(s / 86_400)d"
    }
}

struct CrewContextMenu: ViewModifier {
    @Environment(AppModel.self) private var model
    let session: WorkSession

    func body(content: Content) -> some View {
        content
            .itemProvider { NSItemProvider.session(session.id) }
            .contextMenu {
            Button("Open") { model.buildSelection = session.id }
            if session.role != .overseer {
                Button("Open Beside") { model.buildLayout.drop(session.id, on: model.buildLayout.active, .trailing) }
                Button("Open Below") { model.buildLayout.drop(session.id, on: model.buildLayout.active, .bottom) }
                if model.inWindow(session.id) {
                    Button("Find Its Window") { model.findSessionWindow(session.id) }
                    Button("Bring Back to the Main Window") { model.bringWindowBack(session.id) }
                } else {
                    Button("Open in New Window") { model.openSessionWindow(session.id) }
                }
            }
            if session.role == .lead {
                Button("Add a Session Under It…") { model.newLeadRequest = NewLeadRequest(parent: session.id) }
            }
            StrategyMenuItems(session: session)
            Divider()
            if session.role != .lead { Button("Make It a Lead") { model.makeLead(session) } }
            let leads = model.leads.filter { $0.id != session.id && $0.id != session.parentID }
            if !leads.isEmpty, session.role != .lead || model.members(of: session).isEmpty {
                Menu("Move Under") {
                    ForEach(leads) { l in Button(l.title) { model.move(session, under: l) } }
                }
            }
            if session.role == .member { Button("Take It Out of the Crew") { model.detach(session) } }
            Divider()
            if session.chat.isRunning {
                Button(session.role == .lead ? "Stop" : "Stop Session") { model.stopSession(session) }
                if session.role == .lead, !model.members(of: session).isEmpty {
                    Button("Stop the Lead and Its Sessions") { model.stopCrew(session) }
                }
            }
            Button("Continue in Terminal") { model.openSessionInTerminal(session) }
            if session.role != .overseer, let pr = model.linkedPR(session) {
                Divider()
                PRActionItems(pr: pr, session: session)
            }
            if let id = model.reviewedPR(session) {
                Divider()
                Menu("Vote on !\(String(id))") {
                    ReviewVoteItems(prID: id) { model.castVote($0, on: id, from: session) }
                }
            }
            ForEach(model.readyPRs(session).filter { $0.session.id != session.id }, id: \.pr.id) { item in
                Button("Complete !\(item.pr.id)…") { model.completePRRequest = CompletePRRequest(id: item.pr.id) }
            }
            Divider()
            if model.isArchived(session) {
                Button("Move Out of the Archive") { model.setArchived(session, false) }
            } else {
                Button("Archive") { model.setArchived(session, true) }
            }
            Button("Delete", role: .destructive) { model.deleteSession(session) }
        }
    }
}

extension View {
    func crewContextMenu(_ s: WorkSession) -> some View { modifier(CrewContextMenu(session: s)) }
}

// MARK: Overview

/// The overview session as a full conversation, with every lead and session in a panel on the right.
struct OverviewSessionView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if let o = model.overseer {
                SessionView(session: o).id(o.id)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: model.overseer?.id) {
            // Also after "Delete Session" on it: a fresh overview session takes its place.
            if model.overseer == nil { model.ensureOverseer() }
        }
    }
}

/// Shown in the overview session before anything was said.
struct OverviewEmptyState: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Overview", systemImage: "binoculars.fill").font(.title2.weight(.semibold)).foregroundStyle(Color.accentColor)
            Text("This session sees every lead and session in \(model.overseer?.project.map(model.scopeChoiceTitle) ?? "Build"). Ask how things stand, tell the leads what to do, or have it start new work.")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Self.prompts, id: \.self) { p in
                    Button {
                        model.askOverseer(p)
                    } label: {
                        Label(p, systemImage: "text.bubble")
                    }
                    .buttonStyle(.link)
                }
            }
            .padding(.top, 4)
        }
        .padding(.top, 24)
    }

    static let prompts = [
        "Ask every lead for a one-line status, then give me the picture.",
        "What needs me right now, most urgent first?",
        "Look at the open follow-ups and proposed backlog items and suggest what to start next. Don't start anything yet.",
    ]
}

/// The right-hand panel: running leads with their sessions, then everything that isn't running.



// MARK: New lead

struct NewLeadSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var request: NewLeadRequest

    var body: some View {
        let parent = model.session(request.parent)
        VStack(alignment: .leading, spacing: 14) {
            Text(parent.map { "Add a Session Under “\($0.title)”" } ?? "New Session").font(.title3.weight(.semibold))
            if parent == nil {
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(isOn: $request.incognito) { Label("Incognito", systemImage: "eye.slash") }
                    Text("Never saved, nothing from it goes into the knowledge base, and it's gone when you close Mindmill.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if parent == nil {
                AdaptiveCardLayout(spacing: 10, stackedSpacing: 6, minInfoWidth: 220) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Just start").fontWeight(.medium)
                        Text("A blank session in \(model.index.project(request.project ?? "")?.title ?? "this scope"). It gets its title from what you write first, and goes away if you write nothing.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        model.quickStartSession(project: request.project, incognito: request.incognito)
                        dismiss()
                    } label: { Label("Quick Start", systemImage: "bolt.fill") }
                        .buttonStyle(.borderedProminent)
                        .fixedSize()
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
                Text("Or set it up:").font(.callout.weight(.medium)).padding(.top, 2)
            }
            Text(parent == nil
                 ? "A session works in the project's code. Give it sessions under it, or a strategy that starts them, and it leads them."
                 : "The session works in the lead's project and reports to the lead.")
                .font(.callout).foregroundStyle(.secondary)
            Form {
                TextField("Title", text: $request.title, prompt: Text(parent == nil ? "Login flow" : "Tests for the login flow"))
                if parent == nil {
                    Picker("Scope", selection: $request.project) {
                        ForEach(model.index.projects) { p in Text(p.title).tag(Optional(p.id)) }
                    }
                }
                Picker("Strategy", selection: $request.strategy) {
                    Text("None").tag(String?.none)
                    ForEach(model.strategies) { s in Text(s.title).tag(Optional(s.slug)) }
                }
                .onChange(of: request.strategy) { _, slug in
                    guard let st = model.strategies.first(where: { $0.slug == slug }) else { return }
                    if st.spawns {
                        request.helpers = .auto
                        request.helperCount = st.maxSessions
                    }
                }
                if parent == nil {
                    Picker("Sessions under it", selection: $request.helpers) {
                        Text("None").tag(NewLeadRequest.Helpers.alone)
                        Text("Auto").tag(NewLeadRequest.Helpers.auto)
                        Text("Fixed").tag(NewLeadRequest.Helpers.fixed)
                    }
                    .pickerStyle(.segmented)
                    if request.helpers != .alone {
                        Stepper(request.helpers == .auto ? "Up to \(request.helperCount)" : "Exactly \(request.helperCount)",
                                value: $request.helperCount, in: 1...8)
                    }
                }
                if let a = request.about.flatMap(EntryID.init) {
                    LabeledContent("About", value: model.index.entry(a)?.title ?? a.stem)
                }
            }
            .formStyle(.grouped)
            .multilineTextAlignment(.leading)
            .frame(height: parent == nil ? (request.helpers == .alone ? 230 : 265) : 150)
            if let slug = request.strategy, let st = model.strategies.first(where: { $0.slug == slug }) {
                VStack(alignment: .leading, spacing: 6) {
                    if !st.summary.isEmpty { Text(st.summary).font(.caption).foregroundStyle(.secondary) }
                    StrategyTeamDiagram(strategy: st, compact: true)
                    StrategyMiniFlow(strategy: st)
                }
            }
            Text("Brief").font(.callout.weight(.medium))
            TextEditor(text: $request.brief)
                .font(.body)
                .frame(minHeight: 110)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.25)))
            Text(request.helpers == .alone || parent != nil
                 ? "What to do and when it is done. Leave it empty to start with a blank conversation."
                 : "What to do and when it is done. It leads the sessions it starts, and they report to it.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Start") {
                    model.startLead(request)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(request.title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

/// My Work beside the session: a quiet area of its own, a shade off the session's colour and unlike the sidebar's
/// glass, reaching from the window's top to its bottom, with a hairline where it meets the session.
private struct SidePanel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background {
                Color.primary.opacity(0.035)
                    .overlay(alignment: .leading) { Color(nsColor: .separatorColor).frame(width: 0.5) }
                    .ignoresSafeArea(.container, edges: [.top, .bottom])
            }
    }
}

extension View {
    fileprivate func sidePanel() -> some View { modifier(SidePanel()) }
}
