import Foundation

/// Where a conversation started from Ask Mindmill belongs once the user keeps it: Build when it was about code,
/// Plan otherwise. A guess the user confirms, so it only has to be a good first choice.
public enum AskFiling {
    /// Tools that change code.
    static let codeTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]

    static let buildWords = [
        "code", "bug", "fix", "crash", "test", "tests", "build", "branch", "commit", "pull request", "pr", "merge",
        "deploy", "refactor", "implement", "function", "class", "compile", "stack trace", "exception", "repo",
        "repository", "endpoint", "api", "worktree", "release", "feature",
    ]
    static let planWords = [
        "meeting", "meetings", "decide", "decision", "decided", "pbi", "backlog", "plan", "idea", "note", "notes",
        "follow-up", "followup", "goal", "goals", "calendar", "today", "summary", "summarise", "summarize", "research",
        "fact", "facts", "who", "people", "email", "agenda", "sprint", "priorit", "factory", "remind",
    ]
    static let codeFile = try! NSRegularExpression(pattern: #"\b[\w/.-]+\.(swift|kt|kts|java|py|ts|tsx|js|jsx|go|rs|cs|cpp|c|h|m|rb|php|gradle|xml|yml|yaml)\b"#)

    /// - Parameters:
    ///   - said: what the user wrote, oldest first.
    ///   - replies: what the AI answered.
    ///   - tools: the names of the tools it used.
    public static func guess(said: [String], replies: [String] = [], tools: [String] = []) -> SessionSpace {
        if tools.contains(where: codeTools.contains) { return .build }
        var build = 0, plan = 0
        func score(_ text: String, weight: Int) {
            let lower = text.lowercased()
            let tokens = lower.split { !$0.isLetter && $0 != "-" }.map(String.init)
            func hits(_ list: [String]) -> Int {
                list.reduce(0) { n, w in
                    if w.contains(" ") { return n + (lower.contains(w) ? 1 : 0) }
                    return n + (tokens.contains { $0 == w || (w.count >= 6 && $0.hasPrefix(w)) } ? 1 : 0)
                }
            }
            build += weight * (hits(buildWords) + min(3, codeFile.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))))
            plan += weight * hits(planWords)
        }
        for t in said { score(t, weight: 3) }
        for t in replies { score(t, weight: 1) }
        return build > plan ? .build : .plan
    }
}
