import Foundation

/// What starting a work item means: implementing it (code, through to a pull request), or investigating it, as a
/// spike, a research or an analysis is: finding out, writing down what was found, and proposing what comes next,
/// without a pull request. Told from the item's type, tags and title.
public enum WorkStart: String, Sendable {
    case implement, investigate

    static let investigating = ["spike", "research", "investigation", "investigate", "analysis", "analyse", "analyze",
                                "proof of concept", "poc", "undersøg", "undersøgelse", "afklaring", "discovery"]

    public static func of(type: String, title: String, tags: [String] = []) -> WorkStart {
        let words = [type] + tags
        if words.contains(where: { w in investigating.contains(w.lowercased().trimmingCharacters(in: .whitespaces)) }) { return .investigate }
        let lead = title.lowercased().trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[](){}"))
        for w in investigating {
            guard lead.hasPrefix(w) else { continue }
            let rest = lead.dropFirst(w.count)
            if rest.isEmpty || rest.first.map({ !$0.isLetter }) == true { return .investigate }
        }
        return .implement
    }

    /// The button that starts it.
    public var button: String { self == .implement ? "Implement…" : "Start…" }
    /// The sheet's title and what the session shows it was asked.
    public var verb: String { self == .implement ? "Implement" : "Start" }

    /// The task for a session investigating `ref`; `brief` is the item itself when Mindmill keeps the tracker.
    public static func investigateMessage(ref: String, id: Int, scope: String, local: Bool, brief: String?) -> String {
        let read = brief == nil ? "Read it (`kb tracker item \(id)`), then tell" : "Tell"
        let note = "`kb tracker note \(id) --text \"<findings>\" --project \(scope) " + (local ? "--heading Findings`" : "--comment`")
        var s = "Work on \(ref). It is a spike: an investigation, not an implementation. \(read) me in a few lines what you will find out and how, and ask me to approve with choices. Then investigate: read the code, try things out (a throwaway branch or worktree is fine, but no pull request), and keep notes of what you learn. When you have the answer, write the findings on the work item with \(note), propose what was learnt as facts, and suggest the work items that should follow, each with a title and a line on why; create them only when I say so."
        if let brief { s += "\n\n" + brief }
        return s
    }
}
