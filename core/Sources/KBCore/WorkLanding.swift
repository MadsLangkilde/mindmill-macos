import Foundation

/// A pull request as the board needs it, from GitHub (`gh pr list`) or Azure DevOps (`kb pr list`).
public struct WorkPR: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case open, draft, merged, closed }

    public var number: Int
    public var url: String
    public var state: State
    public var head: String
    public var base: String
    public var title: String
    public var workItems: [Int]
    /// Its author's login, where the host says (GitHub); nil for the user's own lists (Azure DevOps).
    public var author: String?

    public init(number: Int, url: String = "", state: State, head: String = "", base: String = "", title: String = "", workItems: [Int] = [],
                author: String? = nil) {
        self.author = author
        self.number = number
        self.url = url
        self.state = state
        self.head = head
        self.base = base
        self.title = title
        self.workItems = workItems
    }

    public var isOpen: Bool { state == .open || state == .draft }

    /// `gh pr list --json number,state,isDraft,headRefName,baseRefName,url,title,author`.
    public static func gitHub(_ json: String) -> [WorkPR] {
        guard case .array(let list)? = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) else { return [] }
        return list.compactMap { o in
            guard let n = o["number"]?.int else { return nil }
            let state: State = switch o["state"]?.string?.uppercased() {
            case "MERGED": .merged
            case "CLOSED": .closed
            default: o["isDraft"]?.bool == true ? .draft : .open
            }
            return WorkPR(number: n, url: o["url"]?.string ?? "", state: state, head: o["headRefName"]?.string ?? "",
                          base: o["baseRefName"]?.string ?? "", title: o["title"]?.string ?? "",
                          author: o["author"]?["login"]?.string.flatMap { $0.isEmpty ? nil : $0 })
        }
    }

    /// Azure DevOps: the open pull requests with their branches, and those completed or abandoned lately (which
    /// target the default branch as far as is known).
    public static func azure(_ list: PullRequestList, main: String) -> [WorkPR] {
        func branch(_ ref: String) -> String { ref.hasPrefix("refs/heads/") ? String(ref.dropFirst(11)) : ref }
        let open = list.prs.map { p in
            WorkPR(number: p.id, url: p.url, state: p.draft ? .draft : .open, head: branch(p.source), base: branch(p.target),
                   title: p.title, workItems: p.workItems)
        }
        let closed = list.closed.map { c in
            WorkPR(number: c.id, state: c.completed ? .merged : .closed, head: c.source.map(branch) ?? "",
                   base: c.target.map(branch) ?? main, title: c.title, workItems: c.workItems)
        }
        return open + closed
    }

    /// The user's own: no author known (the user's own lists), or the login the host knows the user by.
    public func isMine(login: String?) -> Bool {
        guard let author, let login, !login.isEmpty else { return true }
        return author.caseInsensitiveCompare(login) == .orderedSame
    }

    /// A session's pull request seen before, when its branch no longer finds it: the same number, on the same branch
    /// where the list says which.
    public static func remembered(_ number: Int?, branch: String?, in all: [WorkPR]) -> WorkPR? {
        guard let number else { return nil }
        return all.first { $0.number == number && ($0.head.isEmpty || branch == nil || branch!.isEmpty || $0.head == branch) }
    }
}

/// Where a work item's code is: in the default branch, waiting in a pull request, only on a branch, or not written
/// yet. The board shows it so the user knows what testing the default branch gives them.
public struct WorkLanding: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        /// Merged into the default branch.
        case main
        /// Merged into another branch that isn't in the default branch yet.
        case mergedElsewhere
        case pullRequest
        /// Its pull request was closed without merging.
        case closed
        /// A pushed branch without a pull request.
        case pushed
        /// A branch only on this computer.
        case local
        case nothing
        /// No copy of the repository here, and no pull request known.
        case unknown
    }

    public var state: State
    public var branch: String?
    /// The default branch, e.g. `main`.
    public var main: String
    public var pr: WorkPR?
    /// The pull request whose branch this one's pull request targets: it reaches main after that one.
    public var after: WorkPR?
    public var unpushed: Int = 0
    public var uncommitted = false

    public init(state: State, branch: String? = nil, main: String = "main", pr: WorkPR? = nil, after: WorkPR? = nil,
                unpushed: Int = 0, uncommitted: Bool = false) {
        self.state = state
        self.branch = branch
        self.main = main
        self.pr = pr
        self.after = after
        self.unpushed = unpushed
        self.uncommitted = uncommitted
    }

    public var inMain: Bool { state == .main }
    /// A pull request is open for it.
    public var waitsToMerge: Bool { state == .pullRequest }

    /// What git and the pull requests say about one task's branch.
    public struct Facts: Equatable, Sendable {
        public var repoFound = true
        public var main = "main"
        public var branch: String?
        /// Commits on the branch that the default branch doesn't have.
        public var ahead = 0
        /// A merge commit in the default branch has the branch's last commit as a parent: it was merged there.
        public var mergedByGit = false
        public var pushed = false
        public var unpushed = 0
        public var uncommitted = false
        /// The pull requests of the branch, or of the work item.
        public var prs: [WorkPR] = []
        /// Every pull request of the repository, to follow one that targets another branch.
        public var all: [WorkPR] = []
        /// The branch's last commit while it has commits of its own, to remember for `tipInMain`.
        public var tip: String?
        /// A commit the branch had (remembered from before) is in the default branch now: it was merged there, by a
        /// merge commit or a fast-forward, even if the branch is gone since.
        public var tipInMain = false
        /// The session works on the default branch itself, not on a branch of its own.
        public var onMain = false
        /// `branch` is the session's own (its copy's, or one it named), not taken from its work item's pull requests.
        public var ownBranch = false

        public init(repoFound: Bool = true, main: String = "main", branch: String? = nil, ahead: Int = 0, mergedByGit: Bool = false,
                    pushed: Bool = false, unpushed: Int = 0, uncommitted: Bool = false, prs: [WorkPR] = [], all: [WorkPR] = []) {
            self.repoFound = repoFound
            self.main = main
            self.branch = branch
            self.ahead = ahead
            self.mergedByGit = mergedByGit
            self.pushed = pushed
            self.unpushed = unpushed
            self.uncommitted = uncommitted
            self.prs = prs
            self.all = all
        }
    }

    /// A session's pull requests: its branch's, and its work item's. On a branch of its own, the work item's pull
    /// requests from other branches count only while open: finished ones are earlier work, as when a bug that came
    /// back is fixed again on a new branch.
    public static func sessionPRs(branch: String?, own: Bool, itemPRs: [WorkPR], all: [WorkPR]) -> [WorkPR] {
        var prs = branch.map { b in all.filter { $0.head == b } } ?? []
        prs += itemPRs.filter { p in !prs.contains(p) && (!own || p.isOpen || p.head == branch) }
        return prs
    }

    public static func decide(_ f: Facts) -> WorkLanding {
        var l = WorkLanding(state: .nothing, branch: f.branch, main: f.main, unpushed: f.unpushed, uncommitted: f.uncommitted)
        let pr = f.prs.filter(\.isOpen).max { $0.number < $1.number }
            ?? f.prs.filter { $0.state == .merged }.max { $0.number < $1.number }
            ?? f.prs.max { $0.number < $1.number }
        l.pr = pr
        if l.branch == nil, let head = pr?.head, !head.isEmpty { l.branch = head }
        if f.onMain, pr == nil, f.repoFound {
            // Its commits go straight to the default branch: there once pushed.
            l.state = f.uncommitted ? .nothing : f.ahead > 0 ? .local : .main
            return l
        }
        let mergedIntoMain = (f.branch != nil && f.ahead == 0 && f.mergedByGit) || f.tipInMain
        if let pr {
            switch pr.state {
            case .merged:
                l.state = pr.base == f.main || pr.base.isEmpty || mergedIntoMain || reachesMain(pr.base, f) ? .main : .mergedElsewhere
            case .open, .draft:
                l.state = .pullRequest
                if pr.base != f.main { l.after = f.all.filter { $0.head == pr.base && $0.isOpen }.max { $0.number < $1.number } }
            case .closed:
                l.state = mergedIntoMain ? .main : .closed
            }
            return l
        }
        guard f.repoFound else {
            l.state = .unknown
            return l
        }
        if mergedIntoMain { l.state = .main }
        else if f.branch == nil || f.ahead == 0 { l.state = .nothing }
        else { l.state = f.pushed ? .pushed : .local }
        return l
    }

    /// A branch merged into `branch` is in main when `branch`'s own pull request was merged into main.
    private static func reachesMain(_ branch: String, _ f: Facts, depth: Int = 0) -> Bool {
        guard depth < 4 else { return false }
        return f.all.contains { $0.head == branch && $0.state == .merged && ($0.base == f.main || reachesMain($0.base, f, depth: depth + 1)) }
    }

    /// The branch a session's conversation names last (it made it, pushed it, or opened a pull request from it);
    /// of names in the same message, the longest, since one may start another.
    public static func mentionedBranch(_ branches: [String], in texts: [String]) -> String? {
        let candidates = branches.filter { $0.count >= 4 }
        for text in texts.reversed() {
            if let b = candidates.filter({ text.contains($0) }).max(by: { $0.count < $1.count }) { return b }
        }
        return nil
    }

    /// A few words for a chip.
    public var title: String {
        switch state {
        case .main: return "In \(main)"
        case .mergedElsewhere: return "Merged into \(pr?.base ?? "another branch")"
        case .pullRequest: return (pr?.state == .draft ? "Draft PR #" : "PR #") + String(pr?.number ?? 0) + " open"
        case .closed: return "PR #\(pr?.number ?? 0) closed"
        case .pushed: return "Branch only"
        case .local: return "Not pushed"
        case .nothing: return uncommitted ? "Not committed" : "No commits yet"
        case .unknown: return "Not known"
        }
    }

    /// Where the work is and what testing the default branch gives, in a sentence or two.
    public var detail: String {
        let onBranch = branch.map { " on the branch \($0)" } ?? ""
        switch state {
        case .main:
            return "In \(main)" + (pr.map { ": pull request #\($0.number) was merged" } ?? "") + ". Testing \(main) includes it."
        case .mergedElsewhere:
            return "Merged into \(pr?.base ?? "another branch"), which isn't in \(main) yet, so testing \(main) doesn't include it."
        case .pullRequest:
            var s = "Pull request #\(pr?.number ?? 0)\(onBranch) waits to be merged, so \(main) doesn't have it yet. To try it, test this item's own version."
            if let after { s += " It builds on pull request #\(after.number) (\(after.head)): it reaches \(main) once both are merged." }
            else if let base = pr?.base, base != main { s += " It targets \(base), not \(main)." }
            return s
        case .closed:
            return "Pull request #\(pr?.number ?? 0) was closed without merging, so it isn't in \(main)."
        case .pushed:
            return "Pushed\(onBranch), with no pull request: \(main) doesn't have it. To try it, test this item's own version."
        case .local:
            return "Only on this computer\(onBranch), not pushed yet: \(main) doesn't have it."
        case .nothing:
            return uncommitted ? "Changes in its copy aren't committed yet." : "Nothing committed yet."
        case .unknown:
            return "This computer has no copy of the repository, so where the work is isn't known."
        }
    }
}

/// The factory's work against the default branch: what testing it gives, and what still waits.
public struct FactoryMainSummary: Equatable, Sendable {
    public var main = "main"
    public var inMain: [Int] = []
    public var waiting: [Int] = []
    /// On branches with no open pull request, or merged into a branch that isn't in main.
    public var branchOnly: [Int] = []
    public var notStarted: [Int] = []

    public init(_ landings: [(workItem: Int, landing: WorkLanding)]) {
        for (item, l) in landings.sorted(by: { $0.workItem < $1.workItem }) {
            main = l.main
            switch l.state {
            case .main: inMain.append(item)
            case .pullRequest: waiting.append(item)
            case .mergedElsewhere, .pushed, .local: branchOnly.append(item)
            case .nothing, .closed, .unknown: notStarted.append(item)
            }
        }
    }

    public var isEmpty: Bool { inMain.isEmpty && waiting.isEmpty && branchOnly.isEmpty }

    /// One short paragraph: what's in main, what waits, and how to try what waits.
    public func text(completesPRs: Bool, opensPRs: Bool, mergesToMain: Bool = false) -> String {
        guard !isEmpty else { return "Nothing it made has reached a branch yet." }
        func items(_ list: [Int]) -> String {
            let names = list.map { "#\($0)" }
            return names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
        var parts: [String] = []
        parts.append(inMain.isEmpty ? "Nothing this factory made is in \(main) yet." : "In \(main): \(items(inMain)).")
        if !waiting.isEmpty {
            let n = waiting.count
            parts.append("\(n == 1 ? "1 pull request waits" : "\(n) pull requests wait") to be merged: \(items(waiting)).")
        }
        if !branchOnly.isEmpty {
            parts.append("Only on a branch: \(items(branchOnly)).")
            if mergesToMain { parts.append("The factory merges each one into \(main) when it's done.") }
        }
        if !waiting.isEmpty || !branchOnly.isEmpty {
            parts.append("Testing \(main) gives you only what's in \(main); to try one that waits, open it and test its own version.")
        }
        if !waiting.isEmpty, opensPRs {
            parts.append(completesPRs ? "The factory merges a pull request once it's approved; until then it waits." : "You merge the pull requests; the factory doesn't.")
        }
        return parts.joined(separator: " ")
    }
}
