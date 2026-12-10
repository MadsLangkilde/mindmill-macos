import AppKit
import KBCore
import KBEngine
import SwiftUI

extension ImplementPace {
    /// The repo's own skill for this pace, when it has one.
    var skill: String { self == .fast ? "implement-fast" : "implement" }
}

extension AppModel {
    func refreshMyWork(force: Bool = false) { engine.tracker.refreshMyWork(force: force) }

    func sessions(forKey key: String) -> [WorkSession] { engine.sessions.sessions(forKey: key) }

    /// Whether the project's repo has its own skill with this name.
    func repoHasSkill(_ name: String, project: String) -> Bool { engine.sessions.repoHasSkill(name, project: project) }

    /// Always asks how: the pace and the strategy. `show` opens the session in Build once it starts;
    /// from Plan it stays hidden, and the Implement button turns into "Implementing…".
    func startImplement(_ item: MyWork.Item, show: Bool) {
        implementRequest = ImplementRequest(item: item, show: show)
    }

    func beginImplement(_ item: MyWork.Item, pace: ImplementPace, strategy: Strategy?, show: Bool) {
        engine.sessions.beginImplement(item, pace: pace, strategy: strategy, show: show)
    }

    @discardableResult
    func markWorkStarted(_ id: Int, scope: String, ref: String) -> String? {
        engine.tracker.markWorkStarted(id, scope: scope, ref: ref)
    }

    func continueItem(_ item: MyWork.Item) { engine.sessions.continueItem(item) }

    func openItem(_ item: MyWork.Item) { engine.sessions.openItem(item) }

    func startReview(_ r: MyWork.Review) { engine.sessions.startReview(r) }

    func openSession(_ s: WorkSession) {
        mode = .build
        buildSelection = s.id
    }
}

/// A card's text with its button beside it, or under it when the card is too narrow for both, so the text is
/// never squeezed and nothing is cut off.
struct AdaptiveCard<Lead: View, Info: View, Action: View>: View {
    @ViewBuilder var lead: Lead
    @ViewBuilder var info: Info
    @ViewBuilder var action: Action

    var body: some View {
        AdaptiveCardLayout {
            HStack(spacing: 0) { lead }
            VStack(alignment: .leading, spacing: 0) { info }
            HStack(spacing: 0) { action }
        }
    }
}

enum MyWorkTab: String, CaseIterable {
    case new, inProgress, inPR, review

    var title: String {
        switch self {
        case .new: return "New"
        case .inProgress: return "In progress"
        case .inPR: return "In PR"
        case .review: return "To review"
        }
    }
}

struct MyWorkView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("myWorkCurrentSprintOnly") private var sprintOnly = true
    @AppStorage("myWorkTab") private var tab = MyWorkTab.new.rawValue
    @State private var width: CGFloat = 800

    var body: some View {
        let current = MyWorkTab(rawValue: tab) ?? .new
        VStack(spacing: 0) {
            header(current)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if model.buildSelection != AppModel.readyTag { SprintMomentCards() }
                    if let error = model.myWorkError, model.myWork == nil {
                        Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    } else if let work = model.myWork {
                        content(current, work)
                    } else {
                        ProgressView("Asking Azure DevOps…").frame(maxWidth: .infinity).padding(.top, 30)
                    }
                }
                .padding(18)
                .frame(maxWidth: 980, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .navigationTitle("My Work")
        .onAppear {
            model.refreshMyWork()
            model.refreshPullRequests()
            model.refreshDonePRs()
        }
    }

    private func header(_ current: MyWorkTab) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("My Work").font(.title2.weight(.semibold)).lineLimit(1).fixedSize()
                Spacer(minLength: 8)
                Button {
                    model.refreshMyWork(force: true)
                    model.refreshPullRequests(force: true)
                    model.refreshDonePRs(force: true)
                } label: {
                    if model.myWorkLoading || model.pullRequestsLoading || model.donePRsLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .buttonStyle(.borderless)
                .help("Refresh from Azure DevOps")
            }
            if !updated.isEmpty {
                Text(updated).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            FlowLayout(spacing: 6) {
                ForEach(MyWorkTab.allCases, id: \.self) { t in
                    tabButton(t, selected: t == current)
                }
            }
            if current == .new || current == .inProgress {
                Picker("Sprint", selection: $sprintOnly) {
                    Text("This Sprint").tag(true)
                    Text("All").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            ListSearchField(key: .myWork, prompt: "Search my work", inset: 0)
        }
        .padding(.horizontal, 18)
        .padding(.top, 22)
        .padding(.bottom, 12)
    }

    private var query: String { model.listQuery(.myWork) }

    /// Work started from here leaves the list: its session in Build's sidebar carries it on. In PR keeps its items for
    /// their pull requests.
    private func items(_ work: MyWork, _ stage: MyWork.Stage, currentSprintOnly: Bool) -> [MyWork.Item] {
        let all = work.items(stage, currentSprintOnly: currentSprintOnly)
            .filter { stage == .inPR || model.sessions(forKey: $0.sessionKey).isEmpty }
        return query.isEmpty ? all : all.filter { $0.matches(query) }
    }

    private func reviews(_ work: MyWork) -> [MyWork.Review] {
        let open = work.reviews.filter { model.sessions(forKey: $0.sessionKey).isEmpty }
        return query.isEmpty ? open : open.filter { $0.matches(query) }
    }

    private var donePRs: [CompletedPRs.PR] {
        let all = model.donePRs?.prs ?? []
        return query.isEmpty ? all : all.filter { $0.matches(query) }
    }

    private func tabButton(_ t: MyWorkTab, selected: Bool) -> some View {
        let n = count(t)
        let attention = t == .inPR && readyCount > 0
        return Button {
            tab = t.rawValue
        } label: {
            HStack(spacing: 5) {
                Text(t.title).lineLimit(1)
                Text("\(n)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(selected ? Color.white : (attention ? Color.white : Color.secondary))
                    .frame(minWidth: 16, minHeight: 16)
                    .background(selected ? Color.white.opacity(0.25) : (attention ? Color.green : Color.secondary.opacity(0.15)), in: Capsule())
            }
            .font(.callout.weight(selected ? .semibold : .regular))
            .padding(.horizontal, 11)
            .padding(.vertical, 4)
            .background(selected ? Color.accentColor : Color.secondary.opacity(0.1), in: Capsule())
            .foregroundStyle(selected ? Color.white : .primary)
            .fixedSize()
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help(t))
    }

    private func help(_ t: MyWorkTab) -> String {
        switch t {
        case .new: return "Assigned to you and not started"
        case .inProgress: return "Under way, no pull request yet"
        case .inPR: return readyCount > 0 ? "\(readyCount) ready to complete" : "Open pull requests, and merged ones still to clean up"
        case .review: return "Pull requests waiting for your review"
        }
    }

    private var updated: String {
        var s = ""
        if let at = model.myWorkFetched { s = "updated \(RelativeTime.short(at)) ago".replacingOccurrences(of: "now ago", with: "just now") }
        if let e = model.myWorkError, model.myWork != nil { s += " · refresh failed: \(e)" }
        return s
    }

    private var readyCount: Int { (model.pullRequests?.prs ?? []).filter { $0.canComplete && !$0.draft }.count }

    private func count(_ t: MyWorkTab) -> Int {
        guard let work = model.myWork else { return 0 }
        switch t {
        case .new: return items(work, .notStarted, currentSprintOnly: sprintOnly).count
        case .inProgress: return items(work, .inProgress, currentSprintOnly: sprintOnly).count
        case .inPR: return items(work, .inPR, currentSprintOnly: false).count + loosePRs(work).count + donePRs.count
        case .review: return reviews(work).count
        }
    }

    /// Your open pull requests that none of your work items lists.
    private func loosePRs(_ work: MyWork) -> [PullRequest] {
        let linked = Set(work.items.flatMap { $0.prs.map(\.id) })
        return (model.pullRequests?.prs ?? []).filter { !linked.contains($0.id) && (query.isEmpty || $0.matches(query)) }
    }

    @ViewBuilder
    private func content(_ t: MyWorkTab, _ work: MyWork) -> some View {
        switch t {
        case .new:
            rows(items(work, .notStarted, currentSprintOnly: sprintOnly),
                 empty: !query.isEmpty ? noMatch : sprintOnly ? "Nothing new in this sprint." : "Nothing waits to be started.")
            Button("See Everything Ready to Start…") { model.buildSelection = AppModel.readyTag }
                .buttonStyle(.link)
                .font(.callout)
                .help("Everything in the current sprint nobody has started, with a filter for whose and which kinds")
        case .inProgress:
            rows(items(work, .inProgress, currentSprintOnly: sprintOnly),
                 empty: !query.isEmpty ? noMatch : sprintOnly ? "Nothing in progress in this sprint." : "Nothing in progress.")
        case .inPR:
            let stuck = model.stuckPRs
            if !stuck.isEmpty {
                AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 200) {
                    Image(systemName: "exclamationmark.arrow.triangle.2.circlepath").foregroundStyle(.orange).font(.title3)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(stuck.count) approved PR\(stuck.count == 1 ? " is" : "s are") stuck").font(.callout.weight(.semibold))
                        Text(stuck.map { "!\($0.id): \($0.blockers.joined(separator: ", ").lowercased())" }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Group {
                        if let rescue = model.prRescueSession {
                            Button("Open the Session") { model.openSession(rescue) }
                        } else {
                            Button("Fix Them All…") { model.reportStuckPRs(force: true) }
                                .buttonStyle(.borderedProminent)
                                .help("The overview session asks you, then one session untangles them, fixes builds and conflicts, and completes them")
                        }
                    }
                    .fixedSize()
                }
                .padding(12)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
            let items = items(work, .inPR, currentSprintOnly: false)
            let loose = loosePRs(work)
            let done = donePRs
            if items.isEmpty && loose.isEmpty && done.isEmpty {
                empty(!query.isEmpty ? noMatch : "No open pull requests, and nothing to clean up.")
            }
            if !items.isEmpty {
                VStack(spacing: 8) { ForEach(items) { WorkItemRow(item: $0) } }
            }
            if !loose.isEmpty {
                group("Without a work item", count: loose.count) {
                    ForEach(loose) { pr in
                        PullRequestRow(pr: pr, card: true)
                            .onTapGesture { model.openPRInBuild(pr.id) }
                    }
                }
            }
            if !done.isEmpty {
                group("Merged · to clean up", count: done.count, accessory: done.count > 1 ? AnyView(
                    Button("Clean Up All…") { model.bulkCleanupRequest = BulkCleanupRequest(prs: done) }
                        .controlSize(.small)
                        .help("Remove the worktrees and branches of every merged pull request here, and archive their sessions")
                ) : nil) {
                    ForEach(done) { CleanupRow(pr: $0) }
                }
            }
        case .review:
            let reviews = reviews(work)
            if reviews.isEmpty { empty(!query.isEmpty ? noMatch : "Nothing waits for your review.") }
            VStack(spacing: 8) { ForEach(reviews) { ReviewRow(review: $0) } }
        }
    }

    private var noMatch: String { "Nothing in this tab matches “\(query)”." }

    @ViewBuilder
    private func rows(_ items: [MyWork.Item], empty text: String) -> some View {
        if items.isEmpty { empty(text) }
        VStack(spacing: 8) { ForEach(items) { WorkItemRow(item: $0) } }
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).padding(.top, 4)
    }

    private func group<C: View>(_ title: String, count: Int, accessory: AnyView? = nil, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(title.uppercased()) · \(count)").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if let accessory { accessory }
            }
            VStack(spacing: 8) { content() }
        }
        .padding(.top, 6)
    }
}

/// A merged pull request with a worktree or branch left behind.
struct CleanupRow: View {
    @Environment(AppModel.self) private var model
    let pr: CompletedPRs.PR

    var body: some View {
        AdaptiveCard {
            Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(.green).frame(width: 24)
        } info: {
            VStack(alignment: .leading, spacing: 3) {
                Text(pr.title).font(.body.weight(.medium)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Text("!\(String(pr.id)) · merged \(pr.closed.prefix(10))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                ChipRow(spacing: 6) {
                    ForEach(pr.leftovers, id: \.self) { Chip(text: $0, color: .gray) }
                }
            }
        } action: {
            Button("Clean Up…") { model.prCleanupRequest = pr }
                .help("Remove its worktree and branches, and archive its sessions")
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// How a work item's pull request stands, with Complete when it is ready.
struct PRStatusLine: View {
    @Environment(AppModel.self) private var model
    let ref: MyWork.PR

    var body: some View {
        let pr = model.pullRequests?.pr(ref.id)
        ChipRow(spacing: 6) {
            Link(destination: URL(string: ref.url)!) {
                Label("!\(String(ref.id))", systemImage: "arrow.triangle.pull")
            }
            .font(.caption)
            if let pr {
                if pr.draft {
                    Chip(text: "Draft", color: .blue)
                } else if pr.canComplete {
                    Chip(text: "Ready to complete", color: .green)
                    Button("Complete…") { model.completePRRequest = CompletePRRequest(id: pr.id) }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .controlSize(.small)
                } else if let waiting = WorkItemTurn.waitingOnOthers(pr) {
                    Text("\(waiting) · nothing for you to do").font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(pr.blockers.first ?? "In review").font(.caption).foregroundStyle(pr.openThreads > 0 ? Color.purple : .orange)
                }
                Button("Open") { model.openPRInBuild(pr.id) }.buttonStyle(.link).font(.caption)
            }
        }
    }
}

/// One PBI or bug: what it is, where it stands, and the one thing to do next.
struct WorkItemRow: View {
    @Environment(AppModel.self) private var model
    let item: MyWork.Item

    var body: some View {
        let session = model.sessions(forKey: item.sessionKey).first
        AdaptiveCard {
            Image(systemName: item.isBug ? "ladybug.fill" : "doc.text.fill")
                .font(.title3)
                .foregroundStyle(item.isBug ? Color.red : Color.blue)
                .frame(width: 24)
        } info: {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.body.weight(.medium)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                ChipRow(spacing: 6) {
                    Text("#\(String(item.id))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Chip(text: item.state, color: item.state == "Blocked" ? .orange : .gray)
                    if !item.sprintName.isEmpty { Text(item.sprintName).font(.caption).foregroundStyle(.secondary) }
                    if model.index.projects.count > 1 { ProjectChip(project: item.project) }
                }
                ForEach(item.prs) { PRStatusLine(ref: $0) }
            }
        } action: {
            if let session {
                ImplementingButton(session: session, pr: item.prs.lazy.compactMap { model.pullRequests?.pr($0.id) }.first, start: item.start)
            } else {
                ChipRow(spacing: 8) {
                    if item.stage == .notStarted {
                        ImplementButton(item: item, show: true)
                    } else {
                        Button("Continue") { model.continueItem(item) }
                            .help("Open a session that finds the branch and PR and tells you where it stands")
                    }
                    OpenItemSessionButton(item: item)
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(session?.crewState.needsUser == true ? 0 : 0.12)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(session?.crewState.needsUser == true ? 0.6 : 0)))
        .contextMenu {
            if let u = URL(string: item.url), !item.url.isEmpty {
                Button("Open in \(TrackerLink.name(forURL: item.url))") { NSWorkspace.shared.open(u) }
            }
            Button("Copy ID") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(String(item.id), forType: .string)
            }
            Divider()
            if session == nil {
                Button(item.start.button) { model.startImplement(item, show: true) }
                Button("Open Session") { model.openItem(item) }
            }
            Button("Continue in a New Session") { model.continueItem(item) }
            if let s = session {
                Divider()
                Button("Open Session") { model.openSession(s) }
            }
        }
    }
}

/// "Implement…" ("Start…" for a spike): asks how, then starts. Once a session works on the item it shows that
/// session's state and opens it in Build.
struct ImplementButton: View {
    @Environment(AppModel.self) private var model
    let item: MyWork.Item
    /// Open the session in Build when it starts; false from Plan.
    let show: Bool

    var body: some View {
        if let session = model.sessions(forKey: item.sessionKey).first {
            ImplementingButton(session: session, pr: item.prs.lazy.compactMap { model.pullRequests?.pr($0.id) }.first, start: item.start)
        } else {
            Button { model.startImplement(item, show: show) } label: { Label(item.start.button, systemImage: "play.fill") }
                .buttonStyle(.borderedProminent)
                .fixedSize()
                .help(item.start == .investigate
                      ? "A spike: \(Brain.name) investigates, writes the findings on the work item and suggests what follows, without a pull request"
                      : "Choose the pace and the strategy, then start")
        }
    }
}

/// A Build session on the work item with nothing sent yet, for the user to start it their own way.
struct OpenItemSessionButton: View {
    @Environment(AppModel.self) private var model
    let item: MyWork.Item

    var body: some View {
        Button { model.openItem(item) } label: { Label("Open Session", systemImage: "bubble.left") }
            .fixedSize()
            .help("Open a Build session for it without a first message, and write your own")
    }
}

/// A work item's session: "Implementing…" while it works, what it needs from you, or Open Session when it waits
/// on reviewers or has stopped. Opens it in Build.
struct ImplementingButton: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession
    var pr: PullRequest? = nil
    var start: WorkStart = .implement

    var body: some View {
        let state = session.crewState
        let turn = WorkItemTurn.of(state, pr: pr)
        Button { model.openSession(session) } label: {
            HStack(spacing: 6) {
                if turn == .implementing { ProgressView().controlSize(.mini) } else { StateDot(state: state) }
                Text(turn.buttonTitle(start))
                Image(systemName: "chevron.right").font(.caption2)
            }
        }
        .fixedSize()
        .help(help(turn))
    }

    private func help(_ turn: WorkItemTurn) -> String {
        switch turn {
        case .implementing: return "“\(session.title)” is working on it. Open it in Build."
        case .needsYou: return "“\(session.title)” needs you. Open it in Build."
        case .waitingForOthers(let line): return "\(line). Nothing waits on you; the session is archived when the PR completes."
        case .paused: return "“\(session.title)” isn't working right now. Open it in Build to carry on."
        }
    }
}

/// The session working on something: its state, one click away.
struct SessionLinkButton: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession

    var body: some View {
        let state = session.crewState
        Button {
            model.openSession(session)
        } label: {
            HStack(spacing: 6) {
                if state != .working { StateDot(state: state) }
                Text(state == .working ? "Working" : state.label).lineLimit(1)
                Image(systemName: "chevron.right").font(.caption2)
            }
        }
        .help("Open the session “\(session.title)”")
    }
}

struct ReviewRow: View {
    @Environment(AppModel.self) private var model
    let review: MyWork.Review

    var body: some View {
        let session = model.sessions(forKey: review.sessionKey).first
        AdaptiveCard {
            Image(systemName: "arrow.triangle.pull").font(.title3).foregroundStyle(.purple).frame(width: 24)
        } info: {
            VStack(alignment: .leading, spacing: 4) {
                Text(review.title).font(.body.weight(.medium)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Text("!\(String(review.id)) · \(review.author) · \(review.repo)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                ChipRow(spacing: 6) {
                    if review.required { Chip(text: "Required", color: .orange) } else if review.assigned { Chip(text: "Reviewer", color: .purple) }
                    Link("Open in Azure DevOps", destination: URL(string: review.url)!).font(.caption)
                }
            }
        } action: {
            if let session {
                SessionLinkButton(session: session)
            } else {
                Button {
                    model.startReview(review)
                } label: {
                    Label("Review", systemImage: "eye")
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .help("Opens a session that reviews it with you; nothing is posted without your yes")
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct ImplementRequest: Identifiable {
    let id = UUID()
    let item: MyWork.Item
    var show = true
    /// Nobody has it yet: it is assigned to the user as work starts.
    var assignToMe = false
}

/// Asks how to implement a work item: the pace, then the strategy. Strategies have details with a diagram;
/// your own can be edited or deleted, and new ones made, right here.
struct ImplementSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: ImplementRequest
    @State private var mode: ImplementPace = .guided
    @State private var entry = ProjectEntryPoints()
    @State private var way = ImplementWay.oneSession
    @State private var details: StrategySlug?
    @State private var editing: StrategyEditorRequest?
    @State private var deleting: Strategy?
    @AppStorage("implementMode") private var lastMode = ImplementPace.guided.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("\(request.item.start.verb) #\(String(request.item.id))").font(.title2.weight(.semibold))
            Text(request.item.title).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if request.item.start == .investigate {
                Label("A spike: \(Brain.name) finds out what it asks, writes the findings on the work item and suggests the work items that follow. No pull request.",
                      systemImage: "magnifyingglass")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("How to start").font(.headline)
                    Picker("How to start", selection: $mode) {
                        Text("Look at the project first, then ask me how to start").tag(ImplementPace.ask)
                        Text("Implement, asking me along the way").tag(ImplementPace.guided)
                        Text("Implement fast, straight to a PR").tag(ImplementPace.fast)
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    if entry.asksHowToStart {
                        Text(entryNote)
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text("Strategy").font(.headline)
            ScrollView {
                VStack(spacing: 8) {
                    card(nil)
                    ForEach(model.strategies.filter(\.isBuiltIn)) { card($0) }
                    let own = model.strategies.filter { !$0.isBuiltIn }
                    if !own.isEmpty {
                        Text("Yours").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                        ForEach(own) { card($0) }
                    }
                }
            }
            .frame(minHeight: 200, maxHeight: 360)
            Button { editing = .new } label: { Label("New Strategy…", systemImage: "plus") }
                .help("Define your own way of working: which sessions the lead starts, their models, and who reviews when")
            Divider()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(request.show ? "Start" : "Start in the Background") { start() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 560)
        .onAppear {
            entry = model.engine.sessions.entryPoints(project: request.item.project)
            mode = entry.asksHowToStart ? .ask : ImplementPace(rawValue: lastMode) ?? .guided
            let last = UserDefaults.standard.string(forKey: ImplementWay.lastKey)
            way = last.flatMap { l in l == ImplementWay.oneSession || model.strategies.contains { $0.slug == l } ? l : nil }
                ?? ImplementWay.oneSession
        }
        .sheet(item: $details) { StrategyDetailsSheet(slug: $0.id) }
        .sheet(item: $editing) { StrategyEditorSheet(request: $0) }
        .confirmationDialog("Delete “\(deleting?.title ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) {
                if let d = deleting {
                    if way == d.slug { way = ImplementWay.oneSession }
                    model.deleteStrategy(d)
                }
                deleting = nil
            }
        } message: {
            Text("Sessions already using it keep their instructions.")
        }
    }

    /// Why asking first is picked: what the project has of its own.
    private var entryNote: String {
        var has: [String] = []
        if !entry.skills.isEmpty { has.append("its own skills (" + entry.skills.map(\.name).joined(separator: ", ") + ")") }
        if !entry.commands.isEmpty { has.append("commands (" + entry.commands.map { "/" + $0 }.joined(separator: ", ") + ")") }
        if entry.startsSessions { has.append("instructions that start sessions of their own") }
        return "This project has " + has.joined(separator: ", ") + ", so \(Brain.name) reads it first and offers you the ways to start. Sessions it starts show under it."
    }

    private func card(_ st: Strategy?) -> some View {
        let tag = st?.slug ?? ImplementWay.oneSession
        let selected = way == tag
        let summary = st?.summary ?? (model.repoHasSkill(mode.skill, project: request.item.project)
            ? "Runs /\(mode.skill) in a single session. Its helpers work inside it and don't show as sessions."
            : "One \(Brain.name) session does all of it.")
        return HStack(alignment: .top, spacing: 10) {
            Button { way = tag } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                    Image(systemName: st == nil ? "bubble.left.and.text.bubble.right" : st?.spawns == true ? "person.3.fill" : "point.3.connected.trianglepath.dotted")
                        .foregroundStyle(.secondary).frame(width: 22)
                    VStack(alignment: .leading, spacing: 4) {
                        ChipRow(spacing: 6) {
                            Text(st?.title ?? "One session").font(.callout.weight(.semibold)).fixedSize()
                            if let st, st.spawns { Chip(text: "Sessions under it", color: .purple) }
                        }
                        Text(summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if let st { StrategyMiniFlow(strategy: st) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let st {
                VStack(alignment: .trailing, spacing: 4) {
                    Button { details = StrategySlug(id: st.slug) } label: { Image(systemName: "info.circle") }
                        .help("How it works, with a diagram")
                    if !st.isBuiltIn {
                        Button { editing = .edit(st) } label: { Image(systemName: "pencil") }.help("Edit")
                        Button(role: .destructive) { deleting = st } label: { Image(systemName: "trash") }.help("Delete")
                    }
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.08) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(selected ? 0.4 : 0.15)))
    }

    private func start() {
        UserDefaults.standard.set(way, forKey: ImplementWay.lastKey)
        if mode != .ask { lastMode = mode.rawValue }
        if request.assignToMe { model.assignToMe(request.item.id, scope: request.item.project) }
        model.beginImplement(request.item, pace: request.item.start == .implement ? mode : .guided,
                             strategy: model.strategies.first { $0.slug == way }, show: request.show)
        dismiss()
    }
}

struct StrategySlug: Identifiable {
    let id: String
}
