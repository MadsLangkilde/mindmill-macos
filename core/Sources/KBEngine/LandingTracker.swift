import Foundation
import KBCore
import Observation

/// Where each Build session's code is (in the default branch, in a pull request, only on a branch), from git and the
/// pull requests, for the factory's board and every session's row. It remembers each branch's last own commit, so
/// work merged into main still shows there after its branch was deleted.
@MainActor
@Observable
public final class LandingTracker {
    public struct Memory: Codable, Equatable, Sendable {
        public var branch: String
        /// Empty when the branch had no commit of its own when it was seen.
        public var tip: String
        /// The session's pull request, so it is still found once its branch is gone, and whether it was open.
        public var pr: Int?
        public var prOpen: Bool?

        public init(branch: String, tip: String, pr: Int? = nil, prOpen: Bool? = nil) {
            self.branch = branch
            self.tip = tip
            self.pr = pr
            self.prOpen = prOpen
        }
    }

    /// One session to look up.
    public struct Input: Sendable {
        public var sessionID: String
        /// The session's working directory.
        public var folder: String
        /// 0 when it isn't about one.
        public var workItem: Int
        public var folders: [String]
        public var texts: [String]
    }

    public private(set) var bySession: [String: WorkLanding] = [:]

    @ObservationIgnored unowned let engine: MindmillEngine
    /// The engine once a look has finished: it may be gone by then (a test's).
    @ObservationIgnored private weak var owner: MindmillEngine?
    @ObservationIgnored var storeURL: URL
    @ObservationIgnored private var memory: [String: Memory]?
    /// When each repository was last fetched.
    @ObservationIgnored private var fetched: [String: Date] = [:]
    /// The GitHub login of the user, to tell their own pull requests from others'; nil until looked up.
    @ObservationIgnored public private(set) var gitHubLogin: String?
    @ObservationIgnored private var gitHubLoginTried = false

    init(engine: MindmillEngine, storeURL: URL) {
        self.engine = engine
        self.owner = engine
        self.storeURL = storeURL
    }

    private var remembered: [String: Memory] {
        if let memory { return memory }
        let m = (try? Data(contentsOf: storeURL)).flatMap { try? JSONDecoder().decode([String: Memory].self, from: $0) } ?? [:]
        memory = m
        return m
    }

    /// Looks the sessions up; fetches a repository from its remote when `force`, else at most every two minutes.
    @discardableResult
    public func refresh(_ inputs: [Input], force: Bool = false) async -> [String: WorkLanding] {
        var env = engine.tests.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        let azure = engine.tracker.pullRequests
        var memory = remembered
        let before = memory
        var found: [String: WorkLanding] = [:]
        var follows: [String: PRFollow] = [:]
        for (folder, list) in Dictionary(grouping: inputs, by: \.folder) {
            let due = force || fetched[folder].map { Date().timeIntervalSince($0) > 120 } ?? true
            if due { fetched[folder] = Date() }
            guard let repo = await RepoGit.read(folder, fetch: due, environment: env) else {
                for t in list {
                    let prs = azure.map { WorkPR.azure($0, main: "main") } ?? []
                    found[t.sessionID] = WorkLanding.decide(.init(repoFound: false, prs: t.workItem == 0 ? [] : prs.filter { $0.workItems.contains(t.workItem) }))
                }
                continue
            }
            let all = repo.prs + (azure.map { WorkPR.azure($0, main: repo.main) } ?? [])
            let tasks = list.map {
                RepoGit.TaskInput(sessionID: $0.sessionID, workItem: $0.workItem, folders: $0.folders, texts: $0.texts,
                                  remembered: memory[$0.sessionID])
            }
            for (id, facts) in await repo.facts(tasks, prs: all, environment: env) {
                let l = WorkLanding.decide(facts)
                let was = before[id]
                follows[id] = PRFollow(seenOpen: l.pr.map { was?.pr == $0.number && was?.prOpen == true } ?? false,
                                       ownBranch: facts.ownBranch)
                memory[id] = Self.remember(memory[id], facts: facts, landing: l)
                found[id] = l
            }
            if !gitHubLoginTried, repo.prs.contains(where: { $0.author != nil }) {
                gitHubLoginTried = true
                let login = await TestShell.output("gh api user --jq .login", environment: env, timeout: 20)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                gitHubLogin = login?.isEmpty == false ? login : nil
            }
        }
        if memory != before {
            self.memory = memory
            if let data = try? JSONEncoder().encode(memory) {
                try? FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: storeURL, options: .atomic)
            }
        }
        for (k, v) in found where bySession[k] != v { bySession[k] = v }
        owner?.sessions.notePROutcomes(found, follows: follows)
        return found
    }

    /// How a session came by its pull request: seen open by it before, and on a branch of its own.
    public struct PRFollow: Sendable {
        public var seenOpen: Bool
        public var ownBranch: Bool
    }

    /// What to remember of a session after a look: its branch's last own commit, and its pull request.
    static func remember(_ old: Memory?, facts: WorkLanding.Facts, landing: WorkLanding) -> Memory? {
        var m = old
        if let b = facts.branch, let tip = facts.tip {
            let same = m?.branch == b
            m = Memory(branch: b, tip: tip, pr: same ? m?.pr : nil, prOpen: same ? m?.prOpen : nil)
        }
        if let pr = landing.pr {
            m = Memory(branch: m?.branch ?? landing.branch ?? pr.head, tip: m?.tip ?? "", pr: pr.number, prOpen: pr.isOpen)
        }
        return m
    }

    /// The session's pull request was open when last seen: keep looking it up until it merges or closes, however
    /// long the session has been quiet.
    public func waitsOnPR(_ sessionID: String) -> Bool { remembered[sessionID]?.prOpen == true }

    /// Whether the pull request is the user's own.
    public func isMine(_ pr: WorkPR) -> Bool { pr.isMine(login: gitHubLogin) }

    /// The session's input, from what it said and the folders it reported.
    static func input(_ s: WorkSession, workItem: Int) -> Input {
        let texts = s.chat.items.filter { $0.role == .tool || $0.role == .assistant }.suffix(400).map(\.text)
        return Input(sessionID: s.id, folder: s.workingDirectory.path, workItem: workItem, folders: s.folders, texts: texts)
    }

    /// The `landing` object of `factory.board` cards and `sessions.list` items, per docs/remote-api.md.
    public static func json(_ l: WorkLanding) -> JSONValue {
        var o: [String: JSONValue] = ["state": .string(l.state.rawValue), "title": .string(l.title), "detail": .string(l.detail),
                                      "main": .string(l.main), "inMain": .bool(l.inMain)]
        if let b = l.branch { o["branch"] = .string(b) }
        if let pr = l.pr {
            o["pr"] = ["number": .number(Double(pr.number)), "url": .string(pr.url), "state": .string(pr.state.rawValue), "base": .string(pr.base)]
        }
        if let a = l.after { o["after"] = ["number": .number(Double(a.number)), "branch": .string(a.head)] }
        if l.unpushed > 0 { o["unpushed"] = .number(Double(l.unpushed)) }
        if l.uncommitted { o["uncommitted"] = true }
        return .object(o)
    }
}

extension SessionHub {
    /// Build sessions whose code is worth looking up: those listed that changed files, said where they work, or
    /// are about a work item.
    var landingCandidates: [WorkSession] {
        let top = topLevelBuildSessions
        let shown = top + top.filter(\.isLead).flatMap { members(of: $0) }
        let listed = Set(shown.map(\.id))
        let waiting = buildSessions.filter { !listed.contains($0.id) && !isArchived($0) && engine.landings.waitsOnPR($0.id) }
        return shown.filter { $0.role != .overseer && ($0.editedFiles || !$0.folders.isEmpty || $0.about?.hasPrefix("wi:") == true) }
            + waiting
    }

    /// Where each listed Build session's code is, at most every two minutes unless `force`.
    public func refreshLandings(force: Bool = false) {
        guard !landingsRunning else { return }
        if !force, let at = landingsChecked, Date().timeIntervalSince(at) < 120 { return }
        landingsChecked = Date()
        let inputs = landingCandidates.map { LandingTracker.input($0, workItem: Self.number($0.about ?? "", "wi:") ?? 0) }
        guard !inputs.isEmpty else { return }
        landingsRunning = true
        Task { [weak self] in
            guard let self else { return }
            await engine.landings.refresh(inputs, force: force)
            landingsRunning = false
        }
    }

    /// Where the session's code is, once looked up; nil where that can't be known (no copy of a repository).
    public func landing(_ s: WorkSession) -> WorkLanding? {
        engine.landings.bySession[s.id].flatMap { $0.state == .unknown ? nil : $0 }
    }
}
