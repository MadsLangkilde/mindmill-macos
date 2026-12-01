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
        public var tip: String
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
    @ObservationIgnored var storeURL: URL
    @ObservationIgnored private var memory: [String: Memory]?
    /// When each repository was last fetched.
    @ObservationIgnored private var fetched: [String: Date] = [:]

    init(engine: MindmillEngine, storeURL: URL) {
        self.engine = engine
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
                if let b = facts.branch, let tip = facts.tip { memory[id] = Memory(branch: b, tip: tip) }
                found[id] = WorkLanding.decide(facts)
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
        return found
    }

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
        return shown.filter { $0.role != .overseer && ($0.editedFiles || !$0.folders.isEmpty || $0.about?.hasPrefix("wi:") == true) }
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
