import Foundation
import KBCore

/// The factory's board as the Mac shows it, for the phones (`factory.board`): its lanes and cards, why each card
/// that needs the user does, and where each item's code is (in main, in a pull request, only on a branch), from git
/// and the pull requests (`refreshLandings`).
extension FactoryLoop {
    public func landing(_ t: FactoryTask) -> WorkLanding? { landings[t.sessionID] }

    /// The factory and the run a session works for: its own task, or its lead's.
    public func task(forSession id: String) -> (factory: Factory, task: FactoryTask)? {
        loadIfNeeded()
        let lead = sessions.session(id)?.parentID
        for f in list {
            if let t = f.run?.tasks.last(where: { $0.sessionID == id || $0.sessionID == lead }) { return (f, t) }
        }
        return nil
    }

    // MARK: Where the code is

    /// Asks git and the pull requests where each task's code is: at most once a minute unless `force`, which also
    /// fetches from the remote now (otherwise every two minutes).
    public func refreshLandings(_ id: String, force: Bool = false) async {
        guard let f = factory(id), let run = f.run, !run.tasks.isEmpty else { return }
        if !force, let at = landingsChecked[id], Date().timeIntervalSince(at) < 60 { return }
        landingsChecked[id] = Date()
        let inputs = run.tasks.compactMap { t in sessions.session(t.sessionID).map { LandingTracker.input($0, workItem: t.workItem) } }
        let found = await engine.landings.refresh(inputs, force: force)
        for (k, v) in found where landings[k] != v { landings[k] = v }
    }

    // MARK: The board

    /// Whether the task waits on the user, and why: a factory question, a tool it was refused, or a question its
    /// session ended with.
    func waits(_ t: FactoryTask, in f: Factory) -> JSONValue? {
        if let q = f.run?.openQuestions.first(where: { $0.sessionID == t.sessionID }) {
            return ["kind": "question", "question": .string(q.id.uuidString), "text": .string(q.text),
                    "options": .array(q.options.map(JSONValue.string))]
        }
        guard t.isActive, let s = sessions.session(t.sessionID), !sessions.isArchived(s) else { return nil }
        switch s.crewState {
        case .blocked:
            let tools = s.chat.denials.prefix(3).joined(separator: ", ")
            return ["kind": "blocked", "text": .string("It was refused something it needs (\(tools)). Open the session to allow it, or tell it what to do instead."),
                    "options": []]
        case .waiting:
            let last = s.chat.items.last { $0.role == .assistant }?.text ?? ""
            let options = MarkdownBlocks.trailingChoices(last)?.options ?? []
            return ["kind": "session", "text": .string(s.lastReply), "options": .array(options.map(JSONValue.string))]
        default:
            return nil
        }
    }

    func nowLine(_ t: FactoryTask, in f: Factory) -> String? {
        if !t.isActive { return t.outcome }
        let s = sessions.session(t.sessionID)
        if let q = f.run?.openQuestions.first(where: { $0.sessionID == t.sessionID }) { return "Asks: \(q.text)" }
        if let s, s.chat.isBusy, let a = s.chat.activity { return a }
        if let o = t.outcome { return "Done: \(o)" }
        if let m = f.run?.lastMilestone(for: t.workItem) { return m.text }
        let reply = s?.lastReply ?? ""
        return reply.isEmpty ? nil : reply
    }

    /// Each task's lane, newest first.
    func lanes(_ f: Factory) -> [(task: FactoryTask, lane: FactoryLane)] {
        (f.run?.tasks ?? []).reversed().map { t in
            let waitsOnUser = waits(t, in: f) != nil
            return (t, FactoryLane.of(t, occupiesSlot: occupiesSlot(t, in: f), waitsOnUser: waitsOnUser, landing: landing(t)))
        }
    }

    public func mainSummary(_ f: Factory) -> FactoryMainSummary {
        FactoryMainSummary((f.run?.tasks ?? []).compactMap { t in landing(t).map { (t.workItem, $0) } })
    }

    /// `factories.status`'s entry, with how many items are in each lane and what's in main.
    public func statusJSON(_ f: Factory) -> JSONValue {
        guard case .object(var o) = RemotePayloads.factory(f) else { return RemotePayloads.factory(f) }
        var counts: [String: Int] = [:]
        for lane in FactoryLane.allCases where lane != .upNext { counts[lane.rawValue] = 0 }
        for (_, lane) in lanes(f) { counts[lane.rawValue, default: 0] += 1 }
        o["lanes"] = .object(counts.mapValues { .number(Double($0)) })
        let main = mainSummary(f)
        if !main.isEmpty { o["mainText"] = .string(main.text(completesPRs: f.rules.completePRs, opensPRs: f.rules.openPRs, mergesToMain: f.rules.mergeToMain)) }
        return .object(o)
    }

    /// The whole board, per docs/remote-api.md.
    public func boardJSON(_ f: Factory) -> JSONValue {
        let run = f.run
        let backlog = tracker.backlog
        func card(_ t: FactoryTask, _ lane: FactoryLane) -> JSONValue {
            let s = sessions.session(t.sessionID)
            let item = backlog?.items.first { $0.id == t.workItem }
            var o: [String: JSONValue] = [
                "workItem": .number(Double(t.workItem)), "title": .string(t.title), "scope": .string(t.scope), "kind": "task",
                "lane": .string(lane.rawValue), "bug": .bool(item?.isBug ?? false), "started": .number(t.started.timeIntervalSince1970),
                "busy": .bool(s?.chat.isBusy ?? false), "active": .bool(t.isActive),
                "questions": .number(Double(run?.openQuestions.filter { $0.workItem == t.workItem }.count ?? 0)),
                "answeredForYou": .number(Double(run?.answeredForYou.filter { $0.workItem == t.workItem }.count ?? 0)),
            ]
            if let u = item?.url, !u.isEmpty { o["url"] = .string(u) }
            if let d = t.finished { o["finished"] = .number(d.timeIntervalSince1970) }
            if let x = t.outcome { o["outcome"] = .string(x) }
            if let x = nowLine(t, in: f) { o["now"] = .string(x) }
            if let s {
                o["session"] = .string(s.id)
                o["sessionTitle"] = .string(s.title)
                let n = sessions.members(of: s).count
                if n > 0 { o["helpers"] = .number(Double(n)) }
            }
            if !t.strategy.isEmpty { o["strategy"] = .string(t.strategy) }
            if let w = waits(t, in: f) { o["waits"] = w }
            if let l = landing(t) { o["landing"] = Self.landingJSON(l) }
            return .object(o)
        }
        func next(_ i: TrackerBacklog.Item) -> JSONValue {
            var o: [String: JSONValue] = [
                "workItem": .number(Double(i.id)), "title": .string(i.title), "scope": .string(i.scope), "kind": "next",
                "lane": "upNext", "bug": .bool(i.isBug), "unassigned": .bool(i.isUnassigned), "continues": .bool(i.stage == .inProgress),
            ]
            if !i.url.isEmpty { o["url"] = .string(i.url) }
            let slug = f.rules.strategy(for: i)
            if !slug.isEmpty { o["strategy"] = .string(sessions.strategies.first { $0.slug == slug }?.title ?? slug) }
            return .object(o)
        }
        var cards: [FactoryLane: [JSONValue]] = [:]
        var working = 0
        for (t, lane) in lanes(f) {
            if lane == .working { working += 1 }
            cards[lane, default: []].append(card(t, lane))
        }
        var more = 0
        if let backlog {
            let items = nextItems(f, backlog: backlog)
            cards[.upNext] = items.prefix(20).map(next)
            more = max(0, items.count - 20)
        }
        let lanes: [JSONValue] = FactoryLane.allCases.map { lane in
            let list = cards[lane] ?? []
            var o: [String: JSONValue] = [
                "id": .string(lane.rawValue), "title": .string(lane == .upNext && !f.isRunning ? "It would take" : lane.title),
                "caption": .string(lane.caption), "count": .number(Double(list.count + (lane == .upNext ? more : 0))),
                "cards": .array(list), "empty": .string(emptyText(lane, f, trackerMissing: backlog == nil)),
            ]
            if lane == .upNext, more > 0 { o["more"] = .number(Double(more)) }
            return .object(o)
        }
        let main = mainSummary(f)
        var out: [String: JSONValue] = [
            "factory": statusJSON(f), "lanes": .array(lanes), "summary": .string(summary(f, working: working, cards: cards)),
            "rules": ["openPRs": .bool(f.rules.openPRs), "completePRs": .bool(f.rules.completePRs), "mergeToMain": .bool(f.rules.mergeToMain), "maxParallel": .number(Double(f.rules.maxParallel)),
                      "delivers": .string(f.rules.deliverSummary)],
            "main": ["branch": .string(main.main), "inMain": .array(main.inMain.map { .number(Double($0)) }),
                     "waiting": .array(main.waiting.map { .number(Double($0)) }), "branchOnly": .array(main.branchOnly.map { .number(Double($0)) }),
                     "text": .string(main.text(completesPRs: f.rules.completePRs, opensPRs: f.rules.openPRs, mergesToMain: f.rules.mergeToMain))],
        ]
        if let at = landingsChecked[f.id] { out["checked"] = .number(at.timeIntervalSince1970) }
        return .object(out)
    }

    static func landingJSON(_ l: WorkLanding) -> JSONValue { LandingTracker.json(l) }

    /// What it does now, in a sentence.
    func summary(_ f: Factory, working: Int, cards: [FactoryLane: [JSONValue]]) -> String {
        guard let run = f.run else { return "It hasn't run yet. Start it and it takes the items in Up next, \(f.rules.maxParallel) at a time." }
        func n(_ lane: FactoryLane) -> Int { cards[lane]?.count ?? 0 }
        var parts: [String] = []
        let state = run.isPaused ? "Paused" : run.status == .running ? "Running" : run.status == .windingDown ? "Finishing the steps it's on" : "Stopped"
        parts.append(run.status == .running || run.isPaused ? "\(state): \(working) of \(f.rules.maxParallel) places in use" : state)
        if n(.needsYou) > 0 { parts.append("\(n(.needsYou)) wait\(n(.needsYou) == 1 ? "s" : "") for you") }
        if n(.review) > 0 { parts.append("\(n(.review)) in review") }
        if n(.done) > 0 { parts.append("\(n(.done)) done") }
        var s = parts.joined(separator: ", ") + "."
        if run.isPaused { s += " It takes no new items, and its sessions stopped where they were." }
        return s
    }

    func emptyText(_ lane: FactoryLane, _ f: Factory, trackerMissing: Bool) -> String {
        switch lane {
        case .upNext: return trackerMissing ? "Work items aren't loaded yet." : "Nothing matches the rules right now."
        case .working: return f.run?.status == .running ? "Nothing right now. It starts the next item within a few seconds." : "Nothing."
        case .needsYou: return "Nothing waits for you."
        case .review: return "No open pull requests."
        case .done: return "Nothing yet."
        }
    }
}

/// One repository as git and its host's pull requests show it.
struct RepoGit: Sendable {
    var root: String
    /// The default branch's name, and the ref to compare with (`origin/main`, else `main`).
    var main: String
    var mainRef: String
    var checkouts: [TestSources.Checkout]
    /// Local branches with their last commit's time.
    var local: [String: Double]
    var remote: Set<String>
    var prs: [WorkPR]

    struct TaskInput: Sendable {
        var sessionID: String
        /// 0 when it isn't about one.
        var workItem: Int
        var folders: [String]
        var texts: [String]
        /// Its branch and that branch's last own commit, as seen before (`LandingTracker`).
        var remembered: LandingTracker.Memory?
    }

    static func q(_ s: String) -> String { ProjectDetector.shellQuote(s) }

    static func git(_ dir: String, _ args: String, environment: [String: String], timeout: TimeInterval = 20) async -> String? {
        await TestShell.output("git -C \(q(dir)) \(args)", environment: environment, timeout: timeout)
    }

    static func read(_ folder: String, fetch: Bool, environment env: [String: String]) async -> RepoGit? {
        guard let porcelain = await git(folder, "worktree list --porcelain", environment: env) else { return nil }
        let checkouts = TestSources.checkouts(porcelain: porcelain)
        let root = checkouts.first?.path ?? folder
        let origin = await git(root, "remote get-url origin", environment: env)
        if fetch, origin != nil { _ = await git(root, "fetch --quiet --prune origin", environment: env, timeout: 45) }
        let head = await git(root, "symbolic-ref --short refs/remotes/origin/HEAD", environment: env)
        var refs: [String: Double] = [:]
        var remote = Set<String>()
        for line in (await git(root, "for-each-ref --format='%(refname)%09%(committerdate:unix)' refs/heads refs/remotes/origin", environment: env) ?? "")
            .split(separator: "\n") {
            let parts = line.split(separator: "\t")
            guard let name = parts.first.map(String.init) else { continue }
            let time = parts.count > 1 ? Double(parts[1]) ?? 0 : 0
            if name.hasPrefix("refs/heads/") { refs[String(name.dropFirst(11))] = time }
            else if name.hasPrefix("refs/remotes/origin/"), !name.hasSuffix("/HEAD") { remote.insert(String(name.dropFirst(20))) }
        }
        var main = head.map { $0.hasPrefix("origin/") ? String($0.dropFirst(7)) : $0 } ?? ""
        if main.isEmpty { main = ["main", "master"].first { remote.contains($0) || refs[$0] != nil } ?? "main" }
        let mainRef = remote.contains(main) ? "origin/\(main)" : main
        var prs: [WorkPR] = []
        if let origin, origin.contains("github.com") {
            let r = await TestShell.run("gh pr list --state all --limit 100 --json number,state,isDraft,headRefName,baseRefName,url,title,author",
                                        cwd: URL(fileURLWithPath: root), environment: env, timeout: 25)
            if r.code == 0 { prs = WorkPR.gitHub(r.output) }
        }
        return RepoGit(root: root, main: main, mainRef: mainRef, checkouts: checkouts, local: refs, remote: remote, prs: prs)
    }

    /// Each task's branch and what git says about it.
    func facts(_ tasks: [TaskInput], prs all: [WorkPR], environment env: [String: String]) async -> [(String, WorkLanding.Facts)] {
        let branches = Array(Set(local.keys).union(remote)).filter { $0 != main && $0 != "HEAD" }
        return await withTaskGroup(of: (String, WorkLanding.Facts).self) { group in
            for t in tasks {
                group.addTask {
                    let copy = TestSources.sessionCopy(checkouts, reported: t.folders, texts: t.texts)
                    let itemPRs = all.filter { $0.workItems.contains(t.workItem) }
                    let named = copy?.branch ?? WorkLanding.mentionedBranch(branches, in: t.texts)
                    let own = named == main ? nil : named
                    var branch = named
                        ?? itemPRs.first(where: \.isOpen)?.head.nilIfEmpty ?? itemPRs.first?.head.nilIfEmpty
                    // A branch merged into main and then deleted: still the session's, by what was seen before.
                    if branch == nil, let r = t.remembered, !r.branch.isEmpty, copy == nil || copy?.branch == main { branch = r.branch }
                    var f = WorkLanding.Facts(main: main, branch: branch, all: all)
                    f.onMain = branch == main && t.workItem == 0
                    f.ownBranch = own != nil
                    f.prs = WorkLanding.sessionPRs(branch: branch, own: own != nil, itemPRs: itemPRs, all: all)
                    if f.prs.isEmpty, let r = t.remembered, branch == nil || branch == r.branch,
                       let p = WorkPR.remembered(r.pr, branch: r.branch, in: all) { f.prs = [p] }
                    if let branch {
                        let isLocal = local[branch] != nil
                        f.pushed = remote.contains(branch)
                        let ref = isLocal ? "refs/heads/\(branch)" : f.pushed ? "refs/remotes/origin/\(branch)" : nil
                        if let ref {
                            f.ahead = Int(await Self.git(root, "rev-list --count \(Self.q(mainRef))..\(Self.q(ref))", environment: env) ?? "") ?? 0
                            if f.ahead == 0, let tip = await Self.git(root, "rev-parse \(Self.q(ref))", environment: env) {
                                let merges = await Self.git(root, "rev-list --merges --parents --max-count=500 \(Self.q(ref))..\(Self.q(mainRef))", environment: env) ?? ""
                                f.mergedByGit = merges.split(separator: "\n").contains { $0.split(separator: " ").dropFirst(2).contains(Substring(tip)) }
                            }
                            if f.ahead > 0 { f.tip = await Self.git(root, "rev-parse \(Self.q(ref))", environment: env) }
                        }
                        if isLocal && f.pushed {
                            f.unpushed = Int(await Self.git(root, "rev-list --count \(Self.q("refs/remotes/origin/" + branch))..\(Self.q("refs/heads/" + branch))", environment: env) ?? "") ?? 0
                        } else if isLocal {
                            f.unpushed = f.ahead
                        }
                    }
                    if f.ahead == 0, let r = t.remembered, !r.tip.isEmpty, r.branch == branch {
                        f.tipInMain = await Self.git(root, "merge-base --is-ancestor \(Self.q(r.tip)) \(Self.q(mainRef)) && echo yes", environment: env) == "yes"
                    }
                    if let copy {
                        f.uncommitted = await Self.git(copy.path, "status --porcelain --untracked-files=no", environment: env) != nil
                    }
                    return (t.sessionID, f)
                }
            }
            var out: [(String, WorkLanding.Facts)] = []
            for await r in group { out.append(r) }
            return out
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: Sessions about a factory

extension FactoryLoop {
    /// `about` of a session the user started about a factory.
    public static func about(_ factoryID: String) -> String { "factory:\(factoryID)" }

    public static func factoryID(about: String?) -> String? {
        guard let about, about.hasPrefix("factory:") else { return nil }
        let id = String(about.dropFirst("factory:".count))
        return id.isEmpty ? nil : id
    }

    /// The factories that work in the chosen project or scope (or in a scope it includes); every one for nil or All.
    public func relevant(to scope: String?) -> [Factory] {
        loadIfNeeded()
        guard let visible = engine.index.visibleScopes(scope) else { return list }
        return list.filter { !visible.isDisjoint(with: $0.rules.scopes) }
    }

    /// The sessions the user started about this factory, newest first.
    public func sessions(about id: String) -> [WorkSession] {
        let key = Self.about(id)
        return sessions.buildSessions.filter { $0.about == key && $0.role != .overseer && !sessions.isArchived($0) }
            .sorted { $0.updated > $1.updated }
    }

    /// A Build session about the factory, in its scope unless another is given, that knows what the factory is doing.
    @discardableResult
    public func newSession(about id: String, scope: String? = nil, message: String? = nil, spoken: Bool = false,
                           incognito: Bool = false, show: Bool = false) -> WorkSession {
        let f = factory(id)
        let project = scope ?? f?.rules.scopes.first
        let subject = f.map { AskSubject.text(context($0), title: $0.name, project: project) }
        let s = sessions.newSession(title: f.map { "About \($0.name)" }, project: project, subject: subject,
                                   message: message, about: Self.about(id), show: show, space: .build, incognito: incognito,
                                   spoken: spoken)
        // Nothing is kept of one left before anything is written in it.
        if message == nil, s.keeping == nil { s.keeping = .undecided }
        return s
    }

    /// What a session about the factory is told about it, in front of the first message.
    func context(_ f: Factory) -> String {
        var lines = ["This session is about the software factory “\(f.name)”, which works on \(f.rules.scopes.joined(separator: ", "))."]
        if let run = f.run {
            let board = boardJSON(f)
            if let summary = board["summary"]?.string, !summary.isEmpty { lines.append("Now: \(summary)") }
            let tasks = run.activeTasks
            if !tasks.isEmpty {
                lines.append("Working on: " + tasks.map { "#\($0.workItem) \($0.title)" }.joined(separator: "; ") + ".")
            }
            let questions = run.openQuestions
            if !questions.isEmpty {
                lines.append("Open questions: " + questions.map { q in q.workItem.map { "#\($0): \(q.text)" } ?? q.text }.joined(separator: " | "))
            }
            let recent = run.events.suffix(10).map { "- \($0.text)" }
            if !recent.isEmpty { lines.append("Its latest log:\n" + recent.joined(separator: "\n")) }
        } else {
            lines.append("It hasn't run yet.")
        }
        lines.append("The user starts, pauses and stops it, and changes its rules, in the Mindmill app; tell them what to do there when that is what they need.")
        return lines.joined(separator: "\n")
    }
}
