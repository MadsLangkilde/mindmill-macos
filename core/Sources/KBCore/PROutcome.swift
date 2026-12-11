import Foundation

/// What became of a Build session's pull request once it stopped being open: merged (into the default branch or
/// another one) or closed without merging. Noticed once per pull request; the session's conversation says so and the
/// session offers to be archived, or archived and cleaned up when it was the user's own pull request merged into main.
public struct PROutcome: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case merged, closed }
    public enum Answer: String, Codable, Sendable, CaseIterable {
        case archive
        /// Archive, and remove the worktree and branches it left where nothing is lost.
        case cleanUp
        /// Keep the session in the list: it doesn't ask again.
        case keep
    }

    public var number: Int
    public var url: String
    public var kind: Kind
    /// The branch it targeted.
    public var base: String
    /// The default branch.
    public var main: String
    /// Its code is in the default branch.
    public var inMain: Bool
    /// The user's own pull request, not someone else's that the session worked on.
    public var mine: Bool
    /// When Mindmill noticed.
    public var at: Date
    public var answer: Answer?

    public init(number: Int, url: String = "", kind: Kind, base: String = "", main: String = "main", inMain: Bool = false,
                mine: Bool = true, at: Date = Date(), answer: Answer? = nil) {
        self.number = number
        self.url = url
        self.kind = kind
        self.base = base
        self.main = main
        self.inMain = inMain
        self.mine = mine
        self.at = at
        self.answer = answer
    }

    /// The outcome to note when the landing's pull request is merged or closed and that isn't noted yet; nil while
    /// it is open, or when it was noted already. One the session never saw open, found through its work item rather
    /// than on a branch of its own (`ownBranch`), was finished before the session took the work up again: nil.
    public static func detect(_ landing: WorkLanding, noted: PROutcome?, mine: Bool, seenOpen: Bool = true,
                              ownBranch: Bool = true, now: Date = Date()) -> PROutcome? {
        guard let pr = landing.pr, [.main, .mergedElsewhere, .closed].contains(landing.state) else { return nil }
        guard seenOpen || ownBranch else { return nil }
        let kind: Kind
        switch pr.state {
        case .merged: kind = .merged
        case .closed: kind = .closed
        case .open, .draft: return nil
        }
        if let noted, noted.number == pr.number, noted.kind == kind { return nil }
        return PROutcome(number: pr.number, url: pr.url, kind: kind, base: pr.base.isEmpty ? landing.main : pr.base,
                         main: landing.main, inMain: landing.inMain, mine: mine, at: now)
    }

    /// Archive and Clean Up is offered: the user's own pull request, merged into the default branch.
    public var offersCleanup: Bool { kind == .merged && inMain && mine }

    /// Still waits for the user's answer.
    public var asks: Bool { answer == nil }

    /// The line in the session's conversation.
    public var text: String {
        switch kind {
        case .merged where inMain: return "Pull request #\(number) was merged into \(main)."
        case .merged: return "Pull request #\(number) was merged into \(base), which isn't in \(main) yet."
        case .closed where inMain: return "Pull request #\(number) was closed without merging; its commits are in \(main) anyway."
        case .closed: return "Pull request #\(number) was closed without merging."
        }
    }

    /// The offer's question.
    public var question: String {
        offersCleanup ? "Archive this session and clean up?" : "Archive this session?"
    }

    /// What the offer's buttons do, in a line.
    public var offerDetail: String {
        let archived = "Archived sessions stay under Archived and can be moved back."
        return offersCleanup ? "Clean Up also removes its worktree and branches where nothing would be lost. " + archived : archived
    }

    /// Where a line noted at `at` goes among items with these times: after every item from before it. Items without
    /// a time are older than any with one.
    public static func insertionIndex(_ times: [Date?], at: Date) -> Int {
        if let i = times.firstIndex(where: { ($0 ?? .distantPast) > at }) { return i }
        return times.count
    }
}

/// What to remove after a merged pull request when no tracker does it (GitHub): the session's separate copy and the
/// local branch, each only when nothing would be lost.
public struct BranchCleanup: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case removeWorktree(String)
        case deleteBranch(String)
    }

    public var steps: [Step] = []
    /// What stays, and why, in a sentence each.
    public var left: [String] = []

    public init(steps: [Step] = [], left: [String] = []) {
        self.steps = steps
        self.left = left
    }

    public struct Copy: Equatable, Sendable {
        public var path: String
        public var branch: String?
        public var dirty: Bool

        public init(path: String, branch: String?, dirty: Bool) {
            self.path = path
            self.branch = branch
            self.dirty = dirty
        }
    }

    /// - Parameters:
    ///   - copies: the repository's checkouts, the main folder first.
    ///   - branchTip: the local branch's last commit; nil when there is no local branch.
    ///   - merged: the branch's last commit is in what was merged (the pull request's last commit, or the default branch).
    public static func plan(branch: String, main: String, copies: [Copy], branchTip: String?, merged: Bool) -> BranchCleanup {
        var out = BranchCleanup()
        guard !branch.isEmpty, branch != main else { return out }
        let own = copies.dropFirst().filter { $0.branch == branch }
        var branchFree = true
        for c in own {
            if c.dirty {
                out.left.append("The copy in \(c.path) has uncommitted changes.")
                branchFree = false
            } else {
                out.steps.append(.removeWorktree(c.path))
            }
        }
        if let first = copies.first, first.branch == branch {
            out.left.append("The branch \(branch) is checked out in \(first.path).")
            branchFree = false
        }
        guard branchTip != nil else { return out }
        if !merged {
            out.left.append("The branch \(branch) has commits the pull request didn't take.")
        } else if branchFree {
            out.steps.append(.deleteBranch(branch))
        }
        return out
    }
}
