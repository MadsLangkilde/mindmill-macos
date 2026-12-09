import Foundation

/// Which copy of the code a test builds: the project's own folder on this Mac, or the separate copy a session works
/// in (a git worktree; the app calls it the session's version). A session's copy is the folder it reported
/// (`kb crew folder`), else the copy its conversation names last.
public enum TestSources {
    public struct Checkout: Equatable, Sendable {
        public var path: String
        public var branch: String?

        public init(path: String, branch: String? = nil) {
            self.path = path
            self.branch = branch
        }
    }

    /// `git worktree list --porcelain`: the main folder first, then each separate copy. Mindmill's own copies of the
    /// latest main (`snapshotFolder`) are left out: they are nobody's work.
    public static func checkouts(porcelain: String) -> [Checkout] {
        var out: [Checkout] = []
        for block in porcelain.components(separatedBy: "\n\n") {
            var c: Checkout?
            for line in block.components(separatedBy: "\n") {
                if line.hasPrefix("worktree ") { c = Checkout(path: String(line.dropFirst(9))) }
                if line.hasPrefix("branch "), c != nil {
                    c?.branch = String(line.dropFirst(7)).replacingOccurrences(of: "refs/heads/", with: "")
                }
            }
            if let c, !c.path.contains("/\(snapshotFolder)/") { out.append(c) }
        }
        return out
    }

    // MARK: The latest main

    /// Where Mindmill keeps its own copy of each repository's latest main branch to build from, outside the
    /// repository, so the project's own folder (its branch, its uncommitted work) is never touched.
    public static let snapshotFolder = "mindmill-test-checkouts"

    /// The folder name of a repository's copy: readable, and unique per path.
    public static func snapshotName(repo: String) -> String {
        let name = URL(fileURLWithPath: repo).lastPathComponent.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        var hash: UInt64 = 0xcbf29ce484222325
        for b in repo.utf8 { hash = (hash ^ UInt64(b)) &* 0x100000001b3 }
        return (name.isEmpty ? "repo" : name) + "-" + String(hash % 0xFFFFFF, radix: 16)
    }

    /// The remote's default branch: what `origin/HEAD` points at, else `main` or `master` when the remote has it.
    public static func defaultBranch(originHead: String?, remoteBranches: [String]) -> String? {
        if let head = originHead?.trimmingCharacters(in: .whitespacesAndNewlines), head.hasPrefix("origin/"), head.count > 7 {
            return String(head.dropFirst(7))
        }
        let names = Set(remoteBranches.map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "origin/", with: "") })
        return ["main", "master"].first(where: names.contains)
    }

    /// Of `git ls-files --others --ignored --exclude-standard --directory`, the small local files a fresh copy lacks
    /// to build (`local.properties`, `.env`, `google-services.json`…): single files, not build output or folders.
    public static func carriedFiles(_ listing: String) -> [String] {
        let skip = ["build/", ".gradle/", "node_modules/", ".idea/", "DerivedData/", "Pods/", ".build/", "dist/", ".next/", "out/", ".git/"]
        return listing.split(separator: "\n").map(String.init)
            .filter { path in
                !path.isEmpty && !path.hasSuffix("/") && !path.hasSuffix(".log")
                    && !skip.contains { path.hasPrefix($0) || path.contains("/" + $0) }
            }
            .prefix(80).map { $0 }
    }

    /// The copy of `checkouts` (main folder first) a session works in, or nil when it works in the main folder.
    /// `reported` are folders the session named with `kb crew folder`; `texts` its conversation, oldest first.
    public static func sessionCopy(_ checkouts: [Checkout], reported: [String], texts: [String]) -> Checkout? {
        let copies = Array(checkouts.dropFirst())
        guard !copies.isEmpty else { return nil }
        func norm(_ p: String) -> String { URL(fileURLWithPath: p).standardizedFileURL.path }
        for r in reported.reversed() {
            let p = norm(r)
            if let c = copies.first(where: { p == norm($0.path) || p.hasPrefix(norm($0.path) + "/") }) { return c }
        }
        let main = checkouts.first.map { URL(fileURLWithPath: $0.path).lastPathComponent }
        for text in texts.reversed() {
            if let c = copies.first(where: { text.contains($0.path) }) { return c }
            if let c = copies.first(where: { c in
                let name = URL(fileURLWithPath: c.path).lastPathComponent
                return name != main && name.count >= 6 && text.contains("worktree") && text.contains(name)
            }) { return c }
        }
        return nil
    }
}
