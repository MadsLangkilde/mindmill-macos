import Foundation
import KBCore

/// Build sessions' pull requests once they merge or close: the session's conversation says so, and the session offers
/// to be archived (and cleaned up after, for the user's own pull request merged into main). The engine looks them up
/// by itself, whether or not a window shows Build.
extension SessionHub {
    /// Looks the sessions' pull requests up now and then (`refreshLandings` decides how often), from the start,
    /// without waiting for Build to be opened.
    public func startWatchingPRs(every interval: TimeInterval = 60) {
        guard prWatchTask == nil else { return }
        let nanos = UInt64(interval * 1_000_000_000)
        prWatchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                self?.loadIfNeeded()
                self?.refreshLandings()
                try? await Task.sleep(nanoseconds: nanos)
            }
        }
    }

    public func stopWatchingPRs() {
        prWatchTask?.cancel()
        prWatchTask = nil
    }

    /// Notes each session whose pull request merged or closed since it was last noted, once per pull request.
    func notePROutcomes(_ found: [String: WorkLanding], follows: [String: LandingTracker.PRFollow] = [:]) {
        var noted: [(WorkSession, PROutcome)] = []
        for (id, l) in found {
            guard let s = session(id), s.space == .build, s.role != .overseer, !isArchived(s), let pr = l.pr else { continue }
            let mine = s.about?.hasPrefix("pr:") != true && engine.landings.isMine(pr)
            let follow = follows[id]
            guard let o = PROutcome.detect(l, noted: s.prOutcome, mine: mine, seenOpen: follow?.seenOpen ?? true,
                                           ownBranch: follow?.ownBranch ?? true) else { continue }
            s.prOutcome = o
            s.chat.items.append(.init(role: .status, text: o.text, at: o.at))
            remoteChanged(s)
            noted.append((s, o))
        }
        guard !noted.isEmpty else { return }
        save()
        crewChanged()
        let asking = noted.filter { prOffer($0.0) != nil }
        if asking.count == 1, let (s, o) = asking.first {
            engine.report("\(o.text) “\(SessionTitle.split(s.title).text)” asks whether to archive it.")
        } else if asking.count > 1 {
            engine.report("\(asking.count) pull requests were merged or closed. Their sessions ask whether to archive them.")
        }
    }

    /// The session's merged or closed pull request, while it waits for the user to archive or keep the session.
    public func prOffer(_ s: WorkSession) -> PROutcome? {
        guard let o = s.prOutcome, o.asks, s.space == .build, s.role != .overseer, s.role != .member, !isArchived(s),
              landing(s)?.waitsToMerge != true else { return nil }
        return o
    }

    /// Archive, archive and clean up, or keep, as the user answered the session's offer. Returns what was done, in
    /// a sentence or two.
    @discardableResult
    public func answerPROutcome(_ s: WorkSession, _ answer: PROutcome.Answer) async -> String {
        guard var o = s.prOutcome else { return "" }
        o.answer = answer
        // Cleaning up takes a moment: the offer stays, saying so, until it's done.
        if answer != .cleanUp { s.prOutcome = o }
        defer { remoteChanged(s) }
        let title = SessionTitle.split(s.title).text
        switch answer {
        case .keep:
            s.archived = false
            save()
            crewChanged()
            return "Kept “\(title)”."
        case .archive:
            setArchived(s, true)
            return "Archived “\(title)”."
        case .cleanUp:
            let (done, left) = o.offersCleanup ? await cleanUpAfter(o, in: s) : ([], [])
            var parts: [String] = []
            parts.append(done.isEmpty ? "Nothing of #\(o.number) was left to remove." : "Cleaned up after #\(o.number): " + done.joined(separator: ", ") + ".")
            if !left.isEmpty { parts.append("Left as it is: " + left.joined(separator: " ")) }
            let text = parts.joined(separator: " ")
            s.prOutcome = o
            s.chat.note(text)
            setArchived(s, true)
            return "Archived “\(title)”. " + text
        }
    }

    /// Removes what the merged pull request left behind where nothing is lost: through `kb pr cleanup` for Azure
    /// DevOps, else the session's copy and local branch with git. Returns what was done and what was left, and why.
    func cleanUpAfter(_ o: PROutcome, in s: WorkSession) async -> (done: [String], left: [String]) {
        if engine.tracker.pullRequests?.closed.contains(where: { $0.id == o.number }) == true {
            return await azureCleanUp(o.number)
        }
        guard let branch = engine.landings.bySession[s.id]?.branch, !branch.isEmpty else { return ([], []) }
        return await gitCleanUp(branch: branch, pr: o.number, folder: s.workingDirectory.path)
    }

    private func azureCleanUp(_ id: Int) async -> (done: [String], left: [String]) {
        let cli = engine.cli
        guard let out = try? await cli.run(["pr", "done", "--json"]), let list = try? CompletedPRs.decode(out) else {
            return ([], ["Couldn't look up what !\(id) left behind."])
        }
        guard let pr = list.prs.first(where: { $0.id == id }) else { return ([], []) }
        var done: [String] = []
        if let args = pr.safeCleanupArgs(worktrees: true, localBranch: true, remote: true) {
            do {
                done = try await cli.run(args).split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            } catch {
                let e = error as? KBCLIError
                return ([], [e?.stderr.trimmingCharacters(in: .whitespacesAndNewlines) ?? error.localizedDescription])
            }
        }
        let left = pr.needsDecision.isEmpty ? [] : ["\(pr.needsDecision.joined(separator: ", ")) (under My Work → In PR)."]
        return (done, left)
    }

    private func gitCleanUp(branch: String, pr: Int, folder: String) async -> (done: [String], left: [String]) {
        var env = engine.tests.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        func git(_ dir: String, _ args: String) async -> String? { await RepoGit.git(dir, args, environment: env) }
        func q(_ s: String) -> String { RepoGit.q(s) }
        guard let porcelain = await git(folder, "worktree list --porcelain") else { return ([], []) }
        let checkouts = TestSources.checkouts(porcelain: porcelain)
        guard let root = checkouts.first?.path else { return ([], []) }
        var copies: [BranchCleanup.Copy] = []
        for c in checkouts {
            let dirty = c.branch == branch ? await git(c.path, "status --porcelain") != nil : false
            copies.append(.init(path: c.path, branch: c.branch, dirty: dirty))
        }
        let main = await git(root, "symbolic-ref --short refs/remotes/origin/HEAD").map { $0.hasPrefix("origin/") ? String($0.dropFirst(7)) : $0 } ?? "main"
        let tip = await git(root, "rev-parse --verify --quiet \(q("refs/heads/" + branch))")
        var merged = false
        if let tip {
            let mainRef = await git(root, "rev-parse --verify --quiet \(q("refs/remotes/origin/" + main))") != nil ? "origin/\(main)" : main
            let head = await TestShell.output("gh pr view \(pr) --json headRefOid --jq .headRefOid", environment: env)
            if let head, head == tip { merged = true }
            else if let head, await git(root, "merge-base --is-ancestor \(q(tip)) \(q(head)) && echo yes") == "yes" { merged = true }
            else { merged = await git(root, "merge-base --is-ancestor \(q(tip)) \(q(mainRef)) && echo yes") == "yes" }
        }
        let plan = BranchCleanup.plan(branch: branch, main: main, copies: copies, branchTip: tip, merged: merged)
        var done: [String] = []
        var left = plan.left
        for step in plan.steps {
            switch step {
            case .removeWorktree(let path):
                let r = await TestShell.run("git -C \(q(root)) worktree remove \(q(path))", cwd: URL(fileURLWithPath: root), environment: env, timeout: 30)
                if r.code == 0 { done.append("removed the copy in \(path)") } else { left.append("The copy in \(path) couldn't be removed.") }
            case .deleteBranch(let b):
                let r = await TestShell.run("git -C \(q(root)) branch -D \(q(b))", cwd: URL(fileURLWithPath: root), environment: env, timeout: 30)
                if r.code == 0 { done.append("deleted the branch \(b)") } else { left.append("The branch \(b) couldn't be deleted.") }
            }
        }
        return (done, left)
    }
}
