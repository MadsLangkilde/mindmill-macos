import AppKit
import KBCore
import KBEngine
import SwiftUI

struct SessionsWindow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: Binding(get: { model.shownSessionSelection },
                                    set: { model.clickPlanSession($0) })) {
                let groups = model.planGroups(scope: nil)
                if groups.sections.isEmpty && groups.older.isEmpty {
                    ListEmptyState(title: "No sessions yet", systemImage: "bubble.left.and.text.bubble.right")
                }
                PlanSessionSections(groups: groups, inSessionsWindow: true)
            }
            .animation(.smooth(duration: 0.35), value: model.planGroups(scope: nil).rows)
            .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
            .toolbar {
                ToolbarItem {
                    Button { model.newSession() } label: { Label("New Session", systemImage: "square.and.pencil") }
                        .help("New \(Brain.name) session (⇧⌘K)")
                }
                ToolbarItem {
                    Button { model.newAssistantSession() } label: { Label("New Assistant Session", systemImage: "wand.and.stars") }
                        .help("A session that can do anything in Mindmill for you (⌥⌘A)")
                }
            }
        } detail: {
            if let s = model.selectedSession {
                SessionView(session: s).id(s.id)
            } else {
                SessionStartView()
            }
        }
        .frame(minWidth: 760, minHeight: 520)
        .modifier(RestoreAlert())
        .navigationTitle(model.selectedSession?.title ?? "\(Brain.name)")
        .onAppear {
            model.loadSessionsIfNeeded()
            model.loadMeetingChatsIfNeeded()
            if model.selectedSession?.space != .plan {
                model.selectedSessionID = model.sessions.first { $0.space == .plan && $0.role != .overseer }?.id
            }
        }
    }
}

/// Shown when no session is selected: quick starts.
struct SessionStartView: View {
    @Environment(AppModel.self) private var model

    private let starts: [(title: String, icon: String, message: String?)] = [
        ("Blank session", "bubble.left.and.text.bubble.right", nil),
        ("Create a PBI or bug", "plus.rectangle.on.rectangle", "/mindmill:create-pbi"),
        ("Plan my day", "sun.max", "/mindmill:today"),
        ("Brief me on the project", "doc.text.magnifyingglass", "/mindmill:brief"),
        ("Write as me", "pencil.and.scribble", "/mindmill:write-as-me"),
    ]

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "sparkles").font(.system(size: 38)).foregroundStyle(Color.accentColor)
            Text("Work on something with \(Brain.name)").font(.title2.weight(.semibold))
            Text("\(Brain.name) works in \(model.project?.title ?? "the knowledge base") and can run any skill. Type / in a session to pick one.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            VStack(spacing: 8) {
                ForEach(starts, id: \.title) { start in
                    Button {
                        model.newSession(title: start.message == nil ? nil : start.title, message: start.message,
                                         display: start.message == nil ? nil : start.title)
                    } label: {
                        Label(start.title, systemImage: start.icon).frame(width: 240, alignment: .leading)
                    }
                    .controlSize(.large)
                }
            }
        }
        .padding(.horizontal, 30)
        .padding(.top, 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

struct SessionView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.kbTheme) private var theme
    @Bindable var session: WorkSession
    /// Under an item: no header of its own; the panel around it has one.
    var compact = false
    @FocusState private var inputFocused: Bool
    @State private var multiPicked: Set<String> = []
    @State private var suggestionIndex = 0
    @State private var skills: [SkillInfo] = []
    @State private var dropTargeted = false
    @State private var viewSize: CGSize = .zero
    @AppStorage(PanelDock.key("waitingPanel.overseer")) private var overseerDock = PanelDock.standard.rawValue
    @AppStorage(PanelDock.key("waitingPanel.lead")) private var leadDock = PanelDock.standard.rawValue

    private var hasWaitingPanel: Bool { session.space == .build && (session.role == .overseer || session.role == .lead) }

    private var waitingDock: PanelDock {
        PanelDock(rawValue: session.role == .lead ? leadDock : overseerDock) ?? .standard
    }

    private func setWaitingDock(_ dock: PanelDock) {
        if session.role == .lead { leadDock = dock.rawValue } else { overseerDock = dock.rawValue }
    }

    private var waitingPanel: some View {
        WaitingOnYouPanel(session: session, dock: waitingDock) { point in
            setWaitingDock(PanelDock.drop(at: point, in: viewSize))
        } move: { setWaitingDock($0) }
    }
    /// The way of working picked in an empty session; it starts with the first message.
    @State private var startStrategy: String?
    @State private var finding = false
    @State private var findText = ""
    @State private var findIndex = 0
    @State private var scrollTarget: UUID?
    @FocusState private var findFocused: Bool
    /// The conversation is scrolled to (near) its end; new output keeps it there. Scrolled up, a bar offers the way back.
    @State private var atEnd = true
    /// The user is scrolling the conversation: nothing scrolls it for them meanwhile.
    @State private var userScrolling = false
    /// How many of the latest message groups are drawn; "Show Earlier" raises it.
    @State private var shownGroups = SessionTranscriptWindow.initial
    @State private var newBelow = false
    @State private var jumpToEnd = 0

    private var takeBack: ClaudeChat.Item? { model.engine.sessions.lastTakeBack(in: session) }

    /// Esc takes the last message back into the box, as Cancel and Edit does.
    private func takeBackOnEscape() -> KeyPress.Result {
        guard !finding, let item = takeBack else { return .ignored }
        model.cancelMessage(item, in: session)
        inputFocused = true
        return .handled
    }

    var body: some View {
        VStack(spacing: 0) {
            if !compact {
                header
                Divider()
            }
            KeepSessionBar(session: session)
            if finding { findBar }
            if session.space == .build { workBanner }
            if session.space == .build, session.role != .member, let pr = model.linkedPR(session), !pr.draft,
               PRProblem.of(pr) == .conflicts, model.status(session) != .approved {
                MergeConflictBanner(pr: pr, session: session)
            }
            if session.space == .plan { CreatedItemsBar(session: session) }
            if let brief = session.brief { SessionBriefHeader(title: session.title, brief: brief) }
            if hasWaitingPanel, waitingDock == .top { waitingPanel }
            transcript
                .environment(\.captureTarget, .session(session.id))
            if newBelow, !atEnd { newBelowBar }
            Divider()
            if !session.chat.denials.isEmpty, !session.chat.isBusy { denialCard }
            if session.chat.needsAzureSignIn, !session.chat.isBusy { AzureSignInCard(session: session) }
            if hasWaitingPanel, waitingDock != .top {
                waitingPanel
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity, alignment: waitingDock == .bottomLeading ? .leading : .trailing)
            }
            if session.space == .build, session.role != .overseer { completeAsks }
            if session.space == .build, model.asksToArchive(session) { ArchiveAsk(session: session) }
            if session.space == .build, session.researchAskShown { ResearchAsk(session: session) }
            if session.space == .build, session.testAskShown { TestAskCard(session: session) }
            if let s = session.subject { subjectChip(s) }
            if let ask = session.overviewAsk { OverviewAskCard(session: session, ask: ask) }
            if session.archiveAsk { ArchiveAskCard(session: session) }
            if let ask = session.trustAsk { TrustAskCard(session: session, ask: ask) }
            if session.role != .overseer {
                // Cut to a height without a scroll, the cards below the first few could not be reached.
                FittingScroll(maxHeight: 260, minHeight: 60) {
                    SuggestionCards(origins: model.engine.suggestionOrigins(session), title: "Suggested by this session", inset: 12)
                }
            }
            SessionLiveBar(session: session)
            if session.background != nil {
                BackgroundSessionBar(session: session)
            } else {
                if !suggestions.isEmpty { suggestionList }
                inputBar
            }
        }
        .background(Color(hex: theme.contentBackground) ?? Color(nsColor: .textBackgroundColor))
        .coordinateSpace(name: WaitingOnYouPanel.space)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { viewSize = $0 }
        .onKeyPress(.escape) { takeBackOnEscape() }
        .onAppear { inputFocused = true }
        .onChange(of: model.findRequest) { _, _ in
            guard isInFront else { return }
            openFind()
        }
        .onAppear { if session.space == .plan { model.planFindTarget = session.id } }
        .onDisappear { if model.planFindTarget == session.id { model.planFindTarget = nil } }
    }

    /// The session the user sees: the one picked in Build, the Overview when nothing is, or the one open in the
    /// Claude window.
    private var isInFront: Bool {
        if session.space == .build {
            return model.mode == .build && (model.buildSelection == session.id || (session.role == .overseer && model.buildSelection == nil))
        }
        return model.planFindTarget == session.id || model.selectedSessionID == session.id
    }

    // MARK: Find

    /// The messages that have the text searched for, in order.
    private var findMatches: [UUID] {
        guard !TextFind.query(findText).isEmpty else { return [] }
        return groups.filter { g in g.items.contains { TextFind.contains($0.text, findText) } }.map(\.id)
    }

    private func openFind() {
        finding = true
        findFocused = true
        if !findText.isEmpty { scrollTarget = findMatches.first }
    }

    private var findBar: some View {
        let matches = findMatches
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find in this conversation", text: $findText)
                .textFieldStyle(.plain)
                .focused($findFocused)
                .onSubmit { step(1) }
                .onChange(of: findText) { _, _ in
                    findIndex = 0
                    scrollTarget = findMatches.first
                }
            Text(TextFind.position(current: findIndex, count: matches.count, query: findText))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .fixedSize()
            Button { step(-1) } label: { Image(systemName: "chevron.up") }
                .disabled(matches.count < 2).help("Previous match (⇧↩)")
                .keyboardShortcut(.return, modifiers: .shift)
            Button { step(1) } label: { Image(systemName: "chevron.down") }
                .disabled(matches.count < 2).help("Next match (↩)")
            Button("Done") { closeFind() }
                .keyboardShortcut(.cancelAction)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 18)
        .padding(.vertical, 7)
        .background(Color.secondary.opacity(0.06))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func step(_ by: Int) {
        let matches = findMatches
        guard !matches.isEmpty else { return }
        findIndex = (findIndex + by + matches.count) % matches.count
        scrollTarget = matches[findIndex]
    }

    private func closeFind() {
        finding = false
        findText = ""
        scrollTarget = nil
        inputFocused = true
    }

    // MARK: Header

    private var header: some View {
        AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 180) {
            Image(systemName: "sparkles").foregroundStyle(Color.accentColor).font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                TextField("Title", text: $session.title, axis: .vertical).textFieldStyle(.plain).font(.headline).lineLimit(1...3)
                Text(location).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                PlannedInLink(session: session)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ChipRow(spacing: 10) { headerActions }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var headerActions: some View {
        if session.space == .build {
            let badges = model.badges(session)
            if session.role != .overseer {
                if model.isWorking(session) { WorkingWord() }
                SessionBadgePills(session: session, badges: badges)
            } else if let activity = badges.activity, activity.needsUser || activity == .running {
                StatusPill(status: activity)
            }
        }
        if session.space == .build, session.role != .member, let pr = model.linkedPR(session), pr.openThreads > 0, !pr.draft {
            CommentsButton(pr: pr, session: session)
        }
        if session.space == .build, session.role != .overseer, let pr = model.linkedPR(session) {
            PRMenuButton(pr: pr, session: session)
        }
        if session.space == .build, let id = model.reviewedPR(session) {
            ReviewVoteMenu(prID: id, session: session)
        }
        if let item = model.sessionWorkItem(session), let scope = session.project {
            WorkItemHeaderButton(item: item, scope: scope)
        }
        if session.space == .build, session.role != .overseer, session.project != nil { TestHeaderButton(session: session) }
        if session.role != .overseer { StrategyButton(session: session) }
        if session.role != .overseer, model.liveVoiceAvailable, model.voiceMode.sessionID != session.id {
            Button { model.startLiveVoice(in: session) } label: { Label("Talk", systemImage: "waveform") }
                .help("Talk live with this session through \(model.voiceEngineName): it hands what you say to \(Brain.name) and tells you its progress and answer")
        }
        Button { finding ? closeFind() : openFind() } label: { Label("Find", systemImage: "magnifyingglass") }
            .help(finding ? "Close the search" : "Find in this conversation (⌘F)")
        if session.space == .plan { PlanArchiveButton(session: session) }
        if session.chat.isBusy {
            Button { model.stopSession(session) } label: { Label("Stop", systemImage: "stop.circle") }
                .help("Stop \(Brain.name). Your next message continues the same conversation.")
        }
        Menu {
            Button("Continue in Terminal") { model.openSessionInTerminal(session) }
            Button("Reconnect Tools") { model.reconnectSession(session) }
                .disabled(session.chat.isBusy || session.claudeSessionID == nil)
                .help("Start \(Brain.name) again on this conversation, for when a tool such as the doc connector dropped out")
            if session.space == .plan, !session.isResearchSession, !session.isAssistant {
                Button("Move to Build") { model.moveToBuild(session) }
            }
            if session.role == .solo || session.role == .member, !session.isResearchSession, !session.isAssistant {
                Button("Move to Research in Plan") { model.moveToResearch(session) }
            }
            Button("Copy Conversation") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(session.chat.items.filter { $0.role == .user || $0.role == .assistant || $0.role == .voice }
                    .map { item in
                        if let sender = item.sender { return "**\(sender.name):** " + sender.body }
                        return (item.role == .user ? "**You:** " : "") + item.text
                    }
                    .joined(separator: "\n\n"), forType: .string)
            }
            Divider()
            if session.space == .build {
                if model.isArchived(session) {
                    Button("Move Out of the Archive") { model.setArchived(session, false) }
                } else {
                    Button("Archive") { model.setArchived(session, true) }
                }
            }
            Button("Delete Session", role: .destructive) { model.deleteSession(session) }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    /// The session's pull request, when it is approved but something still blocks it.
    @ViewBuilder
    private var workBanner: some View {
        if let pr = model.linkedPR(session), !pr.draft, pr.openThreads == 0, model.status(session) == .approved, !pr.canComplete {
            AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 200) {
                Image(systemName: "checkmark.seal").foregroundStyle(.mint).font(.title3)
                VStack(alignment: .leading, spacing: 1) {
                    Text("!\(String(pr.id)) is approved").font(.callout.weight(.semibold))
                    Text("Before it can be completed: \(pr.blockers.joined(separator: ", ").lowercased())")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    Button("Open PR") { model.openPRInBuild(pr.id) }
                    Button("Fix Blockers") { model.fixBlockers(pr, in: session) }
                        .buttonStyle(.borderedProminent)
                        .disabled(session.chat.isBusy || pr.blockers.allSatisfy { $0 == PRBlocker.buildQueued || $0 == PRBlocker.buildExpired })
                        .help("This session fixes the build or the conflicts, pushes, and tells you when the PR can be completed")
                }
                .fixedSize()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .background(Color.mint.opacity(0.08))
            Divider()
        }
    }

    private var location: String {
        let project = session.project.flatMap { model.index.project($0)?.title } ?? "Knowledge base"
        let path = session.workingDirectory.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
        var parts: [String] = []
        switch session.role {
        case .overseer: return session.project.map { "Overview session · sees every session in \(model.scopeChoiceTitle($0))" }
            ?? "Overview session · sees every session"
        case .lead: parts.append("Lead")
        case .member: parts.append("Under " + (model.session(session.parentID)?.title ?? "a lead"))
        case .solo: break
        }
        parts += [project, path]
        return parts.joined(separator: " · ")
    }

    // MARK: Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // A plain stack: a lazy one leaves the view blank when its height changes while anchored at the
                // bottom (the input shrinking, a reply growing). Only the latest groups are drawn, to keep it light.
                VStack(alignment: .leading, spacing: 16) {
                    if session.chat.items.isEmpty && !session.chat.isBusy {
                        if session.role == .overseer { OverviewEmptyState() } else { emptyState }
                    }
                    let matches = finding ? findMatches : []
                    let current = matches.isEmpty ? nil : matches[min(findIndex, matches.count - 1)]
                    let all = groups
                    let shown = finding ? all : Array(all.suffix(shownGroups))
                    if shown.count < all.count {
                        Button("Show Earlier Messages (\(all.count - shown.count))") { shownGroups += SessionTranscriptWindow.step }
                            .buttonStyle(.borderless)
                            .frame(maxWidth: .infinity)
                    }
                    let marks = TranscriptTimes.marks(shown.map(\.timeEntry))
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, group in
                        VStack(alignment: .leading, spacing: 5) {
                            if let day = marks[i].day { DayHeading(title: day).padding(.bottom, 4) }
                            groupView(group, isLast: group.id == all.last?.id).id(group.id)
                                .padding(matches.contains(group.id) ? 6 : 0)
                                .background {
                                    if matches.contains(group.id) {
                                        RoundedRectangle(cornerRadius: 8)
                                            .fill(Color.yellow.opacity(group.id == current ? 0.16 : group.isTools ? 0.08 : 0))
                                            .overlay(RoundedRectangle(cornerRadius: 8)
                                                .strokeBorder(Color.yellow.opacity(group.id == current ? 0.7 : 0), lineWidth: 1.5))
                                    }
                                }
                            if let time = marks[i].time, let at = group.items.first?.at {
                                MessageTime(text: time, at: at)
                                    .frame(maxWidth: .infinity, alignment: group.items.first.map(\.isTheUsers) == true ? .trailing : .leading)
                            }
                        }
                    }
                    if session.chat.isBusy {
                        WorkingIndicator(activity: session.chat.activity).id("busy")
                    }
                    if !session.queued.isEmpty {
                        Label(session.queued.count == 1 ? "1 message waiting: it goes when \(Brain.name) is done with this turn."
                              : "\(session.queued.count) messages waiting: they go together when \(Brain.name) is done with this turn.",
                              systemImage: "tray.full")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .frame(maxWidth: 860, alignment: .leading)
                .environment(\.findHighlight, finding ? findText : "")
                .frame(maxWidth: .infinity)
                Color.clear.frame(height: 18).id("end")
            }
            .modifier(EndTracker(atEnd: $atEnd, scrolling: $userScrolling))
            .onChange(of: atEnd) { _, now in if now { newBelow = false } }
            .onChange(of: userScrolling) { _, now in if !now, atEnd, !finding { scrollToEnd(proxy) } }
            .onChange(of: session.chat.items.count) { old, new in
                guard !finding else { return }
                // Your own message always takes the view to the end.
                if session.chat.items.last.map(\.isTheUsers) == true { atEnd = true }
                // A conversation loading in (many items at once) jumps; one new message glides.
                follow(proxy, animated: old > 0 && new - old <= 2)
            }
            .onChange(of: session.chat.items.last?.text.count) { _, _ in if !finding { follow(proxy, animated: false) } }
            .onChange(of: session.chat.isBusy) { _, _ in if !finding { follow(proxy) } }
            .onChange(of: jumpToEnd) { _, _ in
                atEnd = true
                newBelow = false
                scrollToEnd(proxy)
            }
            .onChange(of: scrollTarget) { _, id in
                guard let id else { return }
                withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
            }
            .onAppear { openAtEnd(proxy) }
            .onChange(of: session.id) { _, _ in
                shownGroups = SessionTranscriptWindow.initial
                openAtEnd(proxy)
            }
            .onChange(of: session.input.isEmpty) { _, _ in if atEnd && !finding { scrollToEnd(proxy, animated: false) } }
        }
    }

    /// Opening a session shows its newest message, again once its rows have laid out.
    private func openAtEnd(_ proxy: ScrollViewProxy) {
        atEnd = true
        newBelow = false
        scrollToEnd(proxy, animated: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { if atEnd { scrollToEnd(proxy, animated: false) } }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy, animated: Bool = true) {
        if animated {
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) }
        } else {
            proxy.scrollTo("end", anchor: .bottom)
        }
    }

    /// Keeps the end in view while you're there; scrolled up, it only says something new arrived.
    private func follow(_ proxy: ScrollViewProxy, animated: Bool = true) {
        if atEnd {
            if !userScrolling { scrollToEnd(proxy, animated: animated) }
        } else if !session.chat.items.isEmpty {
            newBelow = true
        }
    }

    /// In the layout under the conversation, never over it.
    private var newBelowBar: some View {
        Button { jumpToEnd += 1 } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle.fill")
                Text(session.chat.isBusy ? "New output below" : "A response is ready below")
                Spacer(minLength: 0)
                Text("Scroll to the end").foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .background(Color.accentColor.opacity(0.08))
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What do you want to work on?").font(.title3.weight(.semibold))
            Text("Describe the task, or type / to run a skill such as /mindmill:create-pbi. \(Brain.name) can read the knowledge base and the project's code, and asks before anything leaves this Mac.")
                .foregroundStyle(.secondary)
            if session.role == .solo, session.parentID == nil, session.strategy == nil, !model.strategies.isEmpty {
                StartWayPicker(selection: $startStrategy)
                    .padding(.top, 14)
            }
        }
        .padding(.top, 24)
    }

    private struct Group: Identifiable {
        let id: UUID
        let items: [ClaudeChat.Item]
        /// For a reply, the options the user picked from its choices.
        var picks: Set<String>?
        var isTools: Bool { items.first?.role == .tool }

        var timeEntry: TranscriptTimes.Entry { items.first?.timeEntry ?? .init(at: nil, side: .other) }
    }

    /// Which messages of the user only answered a reply's choices: hidden, with the option marked in the reply.
    private var answered: ChoiceAnswer.Answered {
        ChoiceAnswer.answered(session.chat.items.map { item in
            (item.id, item.role == .user ? .user : item.role == .assistant ? .reply : .other, item.text)
        })
    }

    /// Consecutive tool calls fold into one group; answers to a reply's choices show in the reply instead.
    private var groups: [Group] {
        var out: [Group] = []
        let answered = answered
        let brief = session.brief?.trimmingCharacters(in: .whitespacesAndNewlines)
        let briefItem = session.chat.items.first { $0.role == .user }
            .flatMap { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == brief ? $0.id : nil }
        for item in session.chat.items where item.id != briefItem && (!answered.answers.contains(item.id) || !item.attachments.isEmpty) {
            if item.role == .tool, let last = out.last, last.isTools {
                out[out.count - 1] = Group(id: last.id, items: last.items + [item])
            } else {
                out.append(Group(id: item.id, items: [item], picks: answered.picks[item.id]))
            }
        }
        return out
    }

    @ViewBuilder
    private func groupView(_ group: Group, isLast: Bool) -> some View {
        if group.isTools {
            ToolSteps(items: group.items, running: session.chat.isBusy && isLast)
                .help(TranscriptTimes.span(group.items.compactMap(\.at)).map { "Ran at \($0)" } ?? "")
        } else if let item = group.items.first {
            switch item.role {
            case .user, .voice:
                if let sender = item.sender {
                    CrewMessageView(sender: sender, spoken: item.spoken)
                } else {
                    let waiting = session.queued.contains { $0.itemID == item.id }
                    VStack(alignment: .trailing, spacing: 4) {
                        if !item.attachments.isEmpty { MessageAttachments(attachments: item.attachments) }
                        if !item.text.isEmpty { UserMessageView(text: item.text, spoken: item.spoken) }
                        if waiting || item.tag.map(session.chat.pendingTags.contains) == true {
                            HStack(spacing: 8) {
                                if waiting { Text("Waiting for this turn to end").foregroundStyle(.secondary) }
                                Button {
                                    model.cancelMessage(item, in: session)
                                } label: {
                                    Label("Cancel and Edit", systemImage: "arrow.uturn.backward")
                                }
                                .buttonStyle(.link)
                                .help("Take this message back (Esc): it returns to the box below to change. If \(Brain.name) has started on it, it stops.")
                            }
                            .font(.caption)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            case .assistant:
                if session.isDismissed(item) {
                    DismissedQuestionView(text: item.text)
                } else {
                    MarkdownDocument(text: item.text, choices: choicesHandler(for: item), answered: group.picks,
                                     previews: model.previewOpener(session, item))
                }
            case .error:
                VStack(alignment: .leading, spacing: 6) {
                    Label(item.text, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red).font(.callout).textSelection(.enabled)
                    if session.chat.needsSignIn, ClaudeAuth.isSignInProblem(item.text), item.id == lastErrorID {
                        Button("Sign In Again…") { model.openClaudeSignIn() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .help("Sign in to \(Brain.name) in the browser; this session then sends your message again")
                    } else if item.id == session.chat.retryItemID {
                        Button { model.retryLast(in: session) } label: {
                            Label("Retry", systemImage: "arrow.clockwise")
                        }
                        .controlSize(.small)
                        .help("Send your last message again")
                    }
                }
            case .limit:
                LimitLine(text: item.text)
            case .status, .tool:
                Text(item.text).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var lastErrorID: UUID? { session.chat.items.last { $0.role == .error }?.id }

    private func choicesHandler(for item: ClaudeChat.Item) -> ChoiceHandler? {
        guard let waiting = session.waitingChoices, waiting.itemID == item.id else { return nil }
        return ChoiceHandler(
            multi: waiting.multi,
            picked: multiPicked,
            toggle: { option in
                if multiPicked.contains(option) { multiPicked.remove(option) } else { multiPicked.insert(option) }
            },
            choose: { answer in
                multiPicked = []
                if session.role == .overseer {
                    model.askOverseer(answer, to: session)
                } else {
                    model.send(answer, in: session)
                    model.userAnswered(session, answer)
                }
            },
            dismiss: { model.dismissQuestion(session) })
    }

    // MARK: Bottom

    /// Asks to complete each pull request that is ready: the session's own, and for a lead, those of the
    /// sessions under it.
    @ViewBuilder
    private var completeAsks: some View {
        let ready = model.readyPRs(session).filter { !model.completeAsksDeclined.contains($0.pr.id) }
        ForEach(ready, id: \.pr.id) { item in
            let pr = item.pr
            AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 220) {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("!\(String(pr.id)) in \(pr.repo) is ready to complete. Complete it now?").font(.callout.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(pr.title).font(.caption).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Text(detail(pr, from: item.session))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if model.prBusy.contains(pr.id) {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Completing…").font(.callout).foregroundStyle(.secondary)
                    }
                    .fixedSize()
                } else {
                    HStack(spacing: 8) {
                        Button("Not Now") { model.completeAsksDeclined.insert(pr.id) }
                            .help("Stop asking in this session until Mindmill restarts. Complete stays in the session's menu.")
                        Button("Open PR") { model.openPRInBuild(pr.id) }
                        Button("Complete…") { model.completePRRequest = CompletePRRequest(id: pr.id) }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                    }
                    .fixedSize()
                }
            }
            .padding(12)
            .background(Color.green.opacity(0.08))
            Divider()
        }
    }

    private func detail(_ pr: PullRequest, from: WorkSession) -> String {
        var parts = ["\(pr.approvals) approval\(pr.approvals == 1 ? "" : "s")", "checks passed", "no open comments"]
        if from.id != session.id { parts.insert("From “\(SessionTitle.split(from.title).text)”", at: 0) }
        return parts.joined(separator: " · ")
    }

    private var denialCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(Brain.name) wasn't allowed to run:").font(.callout.weight(.medium))
                ForEach(session.chat.denials, id: \.self) { d in
                    Text(d).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            Button("Allow for This Session") { model.allowDenied(in: session) }
                .help(session.chat.denials.map(AppModel.allowPattern).joined(separator: ", "))
        }
        .padding(12)
        .background(Color.orange.opacity(0.08))
    }

    private func subjectChip(_ s: AskSubject) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "paperclip").foregroundStyle(Color.accentColor)
            Text("About: ").foregroundStyle(.secondary) + Text(s.title).fontWeight(.medium)
            Spacer()
            Button { session.subject = nil } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var suggestions: [SkillInfo] {
        let t = session.input
        guard t.hasPrefix("/"), !t.contains(" "), !t.contains("\n") else { return [] }
        let all = skills.isEmpty
            ? (session.chat.commands.isEmpty ? model.fallbackCommands(for: session) : session.chat.commands).map { name in
                let parts = name.split(separator: ":", maxSplits: 1).map(String.init)
                return parts.count == 2 ? SkillInfo(name: parts[1], description: "", source: .command, plugin: parts[0])
                    : SkillInfo(name: name, description: "", source: .command)
            }
            : skills
        return SkillCatalog.matches(all, query: String(t.dropFirst()))
    }

    /// Each new slash looks again: a skill can appear in the repository at any time (a branch switched, a pull).
    private func loadSkills() {
        Task { skills = await model.engine.skillCatalog(scope: session.project, session: session) }
    }

    private var suggestionList: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(suggestions.enumerated()), id: \.element.id) { i, skill in
                        Button {
                            session.input = skill.command + " "
                            inputFocused = true
                        } label: {
                            SkillSuggestionRow(skill: skill, selected: i == min(suggestionIndex, suggestions.count - 1))
                        }
                        .buttonStyle(.plain)
                        .id(i)
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(maxHeight: 240)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: suggestionIndex) { _, i in proxy.scrollTo(i) }
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(alignment: .top) { Divider() }
    }

    private var inputBar: some View {
        VStack(spacing: 0) {
        if let limit = model.engine.usage.limit {
            Label("You can send again when \(Brain.name)'s \(limit.name.dropFirst(4)) resets at \(ClaudeLimit.when(limit.resetsAt ?? limit.resumeAt))."
                  + (session.limitStopped ? " This session carries on by itself then." : ""), systemImage: "hourglass")
                .font(.callout).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.top, 8)
        }
        PendingAttachments(session: session)
        HStack(alignment: .bottom, spacing: 8) {
            TextField(session.chat.items.isEmpty ? "Describe the task, or type / for a skill…" : "Reply…",
                      text: $session.input, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.body)
                .lineLimit(1...)
                .scrollingInput(session.input, maxLines: 10)
                .focused($inputFocused)
                .padding(.vertical, 10)
                .padding(.leading, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textInputArea { inputFocused = true }
                .onSubmit(submit)
                .onKeyPress(.escape) { takeBackOnEscape() }
                .onKeyPress(.tab) {
                    guard let pick = currentSuggestion else { return .ignored }
                    session.input = pick.command + " "
                    return .handled
                }
                .onKeyPress(.downArrow) {
                    guard !suggestions.isEmpty else { return .ignored }
                    suggestionIndex = min(suggestionIndex + 1, suggestions.count - 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    guard !suggestions.isEmpty else { return .ignored }
                    suggestionIndex = max(suggestionIndex - 1, 0)
                    return .handled
                }
                .onChange(of: session.input) { old, new in
                    suggestionIndex = 0
                    if new.hasPrefix("/"), !old.hasPrefix("/") { loadSkills() }
                }
                .onChange(of: model.skillsRevision) { _, _ in if session.input.hasPrefix("/") { loadSkills() } }
                .promptKeys($session.input, paused: !suggestions.isEmpty, history: PromptHistory(sessionMessages: session.chat.items.filter { $0.role == .user }.map(\.text)))
                .pastesAttachments(active: inputFocused) { model.attachFromPasteboard($0, to: session) }
            Button { model.pickAttachments(for: session) } label: { Image(systemName: "paperclip") }
                .buttonStyle(.borderless)
                .help("Attach files, images or folders. You can also paste them (⌘V), or a picture you copied in a browser, or drop them here.")
                .padding(.bottom, 14)
            ShareWebPageButton(target: .session(session.id))
                .padding(.bottom, 14)
            DictationButton(text: $session.input, onSend: submit)
                .padding(.bottom, 14)
            Button(action: submit) {
                Image(systemName: "arrow.up.circle.fill").font(.title2)
            }
            .buttonStyle(.borderless)
            .disabled((session.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && session.pendingAttachments.isEmpty
                       && session.pastedTexts.isEmpty)
                      || model.engine.usage.limit != nil)
            .keyboardShortcut(.return, modifiers: [.command])
            .padding(.bottom, 10)
        }
        .padding(.trailing, 12)
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { model.attachDropped($0, to: session) }
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(dropTargeted ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: dropTargeted ? 2 : 1))
        .padding(12)
    }

    private var currentSuggestion: SkillInfo? {
        suggestions.isEmpty ? nil : suggestions[min(suggestionIndex, suggestions.count - 1)]
    }

    private func submit() {
        guard model.engine.usage.limit == nil else { return }
        if let pick = currentSuggestion, session.input.hasPrefix("/"), !session.input.contains(" "), pick.command != session.input {
            session.input = pick.command + " "
            return
        }
        let files = session.pendingAttachments
        let pastes = session.pastedTexts
        let typed = session.input
        let full = PastedText.message(typed: typed, pastes: pastes)
        if !session.isIncognito { model.recordPrompt(typed) }
        session.pastedTexts = []
        if session.role == .overseer {
            session.input = ""
            model.askOverseer(full, attachments: files, to: session)
        } else if session.chat.items.isEmpty, let slug = startStrategy, let st = model.strategies.first(where: { $0.slug == slug }) {
            session.input = ""
            startStrategy = nil
            model.start(full, with: st, in: session, attachments: files)
        } else if session.overviewAsk != nil, files.isEmpty {
            session.input = ""
            model.engine.sessions.answerOverviewAsk(session, full)
        } else {
            model.send(full, in: session, display: pastes.isEmpty ? nil : PastedText.display(typed: typed, pastes: pastes), attachments: files)
            model.userAnswered(session, full)
        }
    }
}

/// In an empty session: work on it alone, or with a strategy. Auto crew comes first; the choice starts with the
/// first message. The header's Strategy menu changes it later.
private struct StartWayPicker: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("How do you want to work on it?").font(.headline)
            card(title: "Just this session", summary: "You and \(Brain.name), one conversation.", icon: "bubble.left.and.text.bubble.right",
                 selected: selection == nil, flow: nil) { selection = nil }
            ForEach(ordered) { st in
                card(title: st.title, summary: st.summary, icon: st.spawns ? "person.3.fill" : "point.3.connected.trianglepath.dotted",
                     selected: selection == st.slug, flow: st) { selection = st.slug }
            }
            Text(selection == nil ? "Pick a strategy any time from Strategy at the top."
                 : "It starts with your first message. Describe the task below.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: 560, alignment: .leading)
    }

    private var ordered: [Strategy] {
        model.strategies.sorted { a, b in
            if (a.slug == "auto-crew") != (b.slug == "auto-crew") { return a.slug == "auto-crew" }
            return false
        }
    }

    private func card(title: String, summary: String, icon: String, selected: Bool, flow: Strategy?,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Label(title, systemImage: icon).font(.body.weight(.medium))
                    if !summary.isEmpty {
                        Text(summary).font(.callout).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    if let flow { StrategyMiniFlow(strategy: flow) }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(selected ? Color.accentColor.opacity(0.10) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.15)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct WorkingIndicator: View {
    let activity: String?

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(activity.map { "Working… \($0)" } ?? "Thinking…")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

/// A command in a small code box: monospaced, scrolls sideways, copyable.
struct CommandBlock: View {
    let code: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(code)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(12)
                .fixedSize(horizontal: true, vertical: true)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.15)))
    }
}

/// A run of tool calls, folded to one line; expands to show each step.
struct ToolSteps: View {
    let items: [ClaudeChat.Item]
    let running: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption2.weight(.semibold))
                    Image(systemName: "wrench.and.screwdriver").font(.caption)
                    Text(expanded ? "\(items.count) step\(items.count == 1 ? "" : "s")" : summary)
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { item in
                        let step = ToolDescription.step(item.text)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(step.title).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                            if let code = step.code { CommandBlock(code: code) }
                        }
                    }
                }
                .padding(.leading, 18)
            }
        }
        .padding(.vertical, 2)
    }

    private var summary: String {
        let step = items.last.map { ToolDescription.step($0.text).title } ?? ""
        return items.count == 1 ? step : "\(items.count) steps · \(step)"
    }
}

/// What the user sent, in a bubble on the right; a message from anyone else (another session, the overview, the app,
/// a factory, the voice assistant) goes to `CrewMessageView` instead. Markdown shows formatted and code in a box.
struct UserMessageView: View {
    let text: String
    var minLeading: CGFloat = 80
    /// Said out loud in live voice.
    var spoken = false
    @Environment(\.findHighlight) private var highlight

    var body: some View {
        if let m = ChatSender.of(role: "user", text: text, from: nil) {
            CrewMessageView(sender: m, minTrailing: minLeading)
        } else {
            HStack(alignment: .bottom, spacing: 6) {
                Spacer(minLength: minLeading)
                if spoken {
                    Image(systemName: "mic.fill").font(.caption2).foregroundStyle(.secondary)
                        .help("Said out loud")
                }
                Group {
                    if Self.isPlain(text) {
                        Text(Self.linked(text).highlighting(highlight)).textSelection(.enabled)
                    } else {
                        MarkdownDocument(text: text)
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The text with every web address in it a link to click.
    static func linked(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return out }
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let url = match.url, let r = Range(match.range, in: text), let range = Range(r, in: out) else { continue }
            out[range].link = url
        }
        return out
    }

    /// One short line without markup reads best as it is, and keeps the bubble narrow.
    static func isPlain(_ s: String) -> Bool {
        !s.contains("\n") && !s.contains("`") && !s.contains("**") && !s.contains("|")
    }
}

/// A message someone other than the user sent into this conversation (another session, the overview session, Mindmill,
/// a factory, the voice assistant, someone the user shares a factory with): on the left, since the user didn't write
/// it, folded to its sender and first words until opened, and formatted when open. While finding, one that holds the
/// text opens by itself.
struct CrewMessageView: View {
    let sender: ChatSender
    var spoken = false
    var minTrailing: CGFloat = 80
    @State private var expanded = false
    @Environment(\.findHighlight) private var highlight

    private var text: String { sender.body }

    static func icon(_ kind: ChatSender.Kind) -> String {
        switch kind {
        case .session: return "envelope.fill"
        case .overview: return "rectangle.3.group.fill"
        case .app: return "gearshape.fill"
        case .factory: return "gearshape.2.fill"
        case .voice: return "waveform"
        case .cli: return "terminal.fill"
        case .person: return "person.fill"
        }
    }

    var body: some View {
        let open = expanded || (!highlight.isEmpty && !TextFind.ranges(of: highlight, in: text).isEmpty)
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Button { expanded.toggle() } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: open ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .frame(width: 10)
                        Image(systemName: Self.icon(sender.kind)).font(.caption)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sender.kind == .voice ? (spoken ? "Voice, out loud" : "Voice, for you") : "From \(sender.name)")
                                .font(.caption.weight(.semibold))
                            if !open {
                                Text(CrewMessage.preview(text)).font(.caption).lineLimit(1).truncationMode(.tail)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(open ? "Fold it" : "Show the whole message")
                if open {
                    MarkdownDocument(text: CrewMessage.readable(text))
                        .padding(.leading, 16)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.18)))
            Spacer(minLength: minTrailing)
        }
    }
}

/// Whether a scroll view shows its end, on macOS 15 and later; before that it always counts as at the end, so
/// new output keeps scrolling into view as it did.
/// Whether the conversation is scrolled to its end, and whether the user is scrolling it. It opens at the end; after
/// that, growing replies don't move it: following the end is the transcript's, and only while the user is there.
/// Following stops once they scroll well away from the end and starts again only when they reach it, so the two
/// never fight over the position.
private struct EndTracker: ViewModifier {
    @Binding var atEnd: Bool
    @Binding var scrolling: Bool

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .onScrollGeometryChange(for: Double.self) { g in
                    g.contentSize.height - g.contentOffset.y - g.containerSize.height
                } action: { _, gap in
                    let now = ScrollEnd.atEnd(gap: gap, was: atEnd)
                    if now != atEnd { atEnd = now }
                }
                .onScrollPhaseChange { _, phase in
                    let now = phase == .tracking || phase == .interacting || phase == .decelerating
                    if now != scrolling { scrolling = now }
                }
        } else {
            content.defaultScrollAnchor(.bottom)
        }
    }
}

extension View {
    /// The whole area focuses the text field and shows the text cursor, not just the line of text.
    func textInputArea(focus: @escaping () -> Void) -> some View {
        contentShape(Rectangle())
            .onTapGesture(perform: focus)
            .onContinuousHover { phase in
                switch phase {
                case .active: NSCursor.iBeam.set()
                case .ended: NSCursor.arrow.set()
                }
            }
    }
}

/// Where a new day starts in a conversation: "Today", "Yesterday", a weekday or a date, between two thin lines.
struct DayHeading: View {
    let title: String

    var body: some View {
        HStack(spacing: 10) {
            Rectangle().fill(Color.secondary.opacity(0.2)).frame(height: 1)
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .fixedSize()
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.secondary.opacity(0.12)))
            Rectangle().fill(Color.secondary.opacity(0.2)).frame(height: 1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The quiet time under a message; hovering shows the full date.
struct MessageTime: View {
    let text: String
    let at: Date

    var body: some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .monospacedDigit()
            .help(at.formatted(date: .complete, time: .shortened))
    }
}

/// One skill in the list that opens when typing `/`: its command, what it does, and where it comes from.
struct SkillSuggestionRow: View {
    let skill: SkillInfo
    let selected: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(skill.command).font(.callout.monospaced()).fixedSize()
            Text(skill.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(Self.source(skill)).font(.caption2).foregroundStyle(.tertiary).fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(selected ? Color.accentColor.opacity(0.14) : Color.clear)
        .contentShape(Rectangle())
    }

    static func source(_ s: SkillInfo) -> String {
        switch s.source {
        case .user: return "Mine"
        case .project: return "This project"
        case .plugin: return s.plugin ?? "Plugin"
        case .command: return s.plugin ?? "Built in"
        }
    }
}

enum SessionTranscriptWindow {
    static let initial = 80
    static let step = 80
}

/// The title and what the user asked for, pinned at the top of a session started with a brief, instead of the brief
/// showing as the first message. A long brief folds to a few lines.
struct SessionBriefHeader: View {
    let title: String
    let brief: String
    @State private var expanded = false

    var body: some View {
        let long = brief.count > 280 || brief.components(separatedBy: "\n").count > 4
        VStack(spacing: 4) {
            Text(SessionTitle.split(title).text).font(.headline).multilineTextAlignment(.center)
            Text(brief)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(expanded ? nil : 4)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if long {
                Button(expanded ? "Show Less" : "Show All") { expanded.toggle() }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.secondary.opacity(0.05))
        .overlay(alignment: .bottom) { Divider() }
    }
}

extension ClaudeChat.Item {
    /// The user's own message, shown on the right; anything someone else sent goes on the left.
    var isTheUsers: Bool { role == .user && sender == nil }
}

/// A question the session sent the overview session for the user: answered here, or there; either settles both.
/// A session that tried to archive itself without the user's word: it asks, with buttons.
struct ArchiveAskCard: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession

    var body: some View {
        AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 200) {
            Image(systemName: "archivebox").foregroundStyle(.orange).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text("Archive this session?").font(.callout.weight(.semibold))
                Text("It thinks its work is done. Nothing is archived until you say so.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button("Keep It Open") { model.engine.sessions.answerArchiveAsk(session, archive: false) }
                Button("Archive") { model.engine.sessions.answerArchiveAsk(session, archive: true) }
                    .buttonStyle(.borderedProminent)
            }
            .fixedSize()
        }
        .padding(12)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }
}

/// A session asks to have folders trusted in Claude Code (`claude --bg` refuses the others): one click answers.
struct TrustAskCard: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession
    let ask: TrustAsk

    var body: some View {
        AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 200) {
            Image(systemName: "checkmark.shield").foregroundStyle(.orange).font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text(ask.folders.count == 1 ? "Trust this folder in Claude Code?" : "Trust these folders in Claude Code?")
                    .font(.callout.weight(.semibold))
                ForEach(ask.folders, id: \.self) { f in
                    Text(KBConfig.abbreviateTilde(f)).font(.caption.monospaced()).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text((ask.why.isEmpty ? "" : ask.why + ". ") + "Claude Code can then run sessions there that read and change its files, as the trust prompt in a terminal allows.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button("Not Now") { answer(false) }
                Button("Trust") { answer(true) }
                    .buttonStyle(.borderedProminent)
            }
            .fixedSize()
        }
        .padding(12)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    private func answer(_ trust: Bool) {
        do { try model.engine.sessions.answerTrust(session, trust: trust) } catch {
            model.notice = "Couldn't change Claude Code's settings: \(error.localizedDescription)"
        }
    }
}

/// A question the user dismissed: kept in the conversation, small and greyed out, so it doesn't take focus.
struct DismissedQuestionView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label("You dismissed this question", systemImage: "xmark.circle")
                .font(.caption2.weight(.medium))
            Text(MarkdownDocument.inline(DismissedQuestion.condensed(text)))
                .font(.caption)
                .lineLimit(6)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

struct OverviewAskCard: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession
    let ask: OverviewAsk

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Label("Asked you through the overview session", systemImage: "binoculars")
                    .font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                DismissQuestionButton { model.dismissQuestion(session) }
            }
            Text(ask.question).font(.callout).fixedSize(horizontal: false, vertical: true)
            if !ask.options.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(ask.options, id: \.self) { option in
                        Button(option) { model.engine.sessions.answerOverviewAsk(session, option) }
                            .fixedSize()
                    }
                }
            }
            Text("Or write your answer below. Answering here or in the overview session settles it in both.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }
}

/// In place of the message box for a session Claude Code runs in the background (started by a project's skill): its
/// lead talks to it; the user can open it in Terminal, where it can be answered, or stop it.
private struct BackgroundSessionBar: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession

    @State private var answering = false

    private var lead: String { session.parentID.flatMap { model.session($0)?.title } ?? "the session that started it" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let p = session.backgroundPrompt, session.crewState == .blocked {
                prompt(p)
            } else {
                note
            }
            ChipRow(spacing: 8, alignment: .top) {
                Button { model.openSessionInTerminal(session) } label: { Label("Open in Terminal", systemImage: "terminal") }
                if session.crewState != .stopped {
                    Button { model.engine.sessions.stop(session) } label: { Label("Stop", systemImage: "stop.circle") }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .padding(12)
    }

    /// What it waits for in Claude Code, with its choices as buttons; a click answers it there.
    private func prompt(_ p: BackgroundPrompt) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("It waits for your answer in Claude Code", systemImage: "hand.raised.fill")
                .font(.caption.weight(.semibold)).foregroundStyle(.orange)
            Text(p.title).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            if !p.detail.isEmpty {
                Text(p.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(p.options.enumerated()), id: \.offset) { i, option in
                    Button {
                        answering = true
                        Task {
                            do { try await model.engine.sessions.answerBackground(session, option: i) } catch {
                                model.notice = "Couldn't answer it: \(error.localizedDescription)"
                            }
                            answering = false
                        }
                    } label: {
                        Text(option).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.bordered)
                    .disabled(answering)
                }
            }
            .frame(maxWidth: 520, alignment: .leading)
        }
    }

    private var note: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(session.crewState == .blocked
                 ? "It waits for you in Claude Code, for a permission or an answer. Open it in Terminal to answer."
                 : "Claude Code runs this session in the background, and “\(lead)” talks to it. Open it in Terminal to write to it yourself.")
                .font(.callout)
                .foregroundStyle(session.crewState == .blocked ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
