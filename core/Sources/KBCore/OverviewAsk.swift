import Foundation

/// A question a session sent the overview session for the user (`kb crew send overseer "NEEDS: …"`). The session
/// shows it too, so the user can answer it in either place.
public struct OverviewAsk: Equatable, Sendable {
    public var question: String
    public var options: [String]
    public var at: Date

    public init(question: String, options: [String], at: Date = Date()) {
        self.question = question
        self.options = options
        self.at = at
    }

    /// `NEEDS: <question>. Options: (1) <recommended> (2) …`; nil for any other report.
    public static func parse(_ text: String, at: Date = Date()) -> OverviewAsk? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.uppercased().hasPrefix("NEEDS:") else { return nil }
        var body = String(t.dropFirst("NEEDS:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        var options: [String] = []
        if let r = body.range(of: "Options:", options: [.caseInsensitive, .backwards]) {
            let list = String(body[r.upperBound...])
            body = String(body[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            options = Self.numbered(list)
        }
        guard !body.isEmpty else { return nil }
        return OverviewAsk(question: body, options: options, at: at)
    }

    /// "(1) A (2) B", "1. A 2. B" or "A / B" → ["A", "B"].
    static func numbered(_ list: String) -> [String] {
        let pattern = #"\(?\d+[\).]\s*"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = list as NSString
        let marks = re.matches(in: list, range: NSRange(location: 0, length: ns.length))
        let parts: [String]
        if marks.isEmpty {
            parts = list.components(separatedBy: " / ")
        } else {
            parts = marks.enumerated().map { i, m in
                let start = m.range.location + m.range.length
                let end = i + 1 < marks.count ? marks[i + 1].range.location : ns.length
                return ns.substring(with: NSRange(location: start, length: end - start))
            }
        }
        return parts.map { $0.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;."))) }
            .filter { !$0.isEmpty }
    }

    /// What the overview session is told when the user wrote in the session after it asked: an answer, or a later
    /// turn that leaves the question behind.
    public func answeredNote(sessionTitle: String, answer: String) -> String {
        "The user has replied in “\(sessionTitle)” since it asked “\(question)”: \(answer). That settles it there: drop your question about it, in one line and without a choices block."
    }
}
