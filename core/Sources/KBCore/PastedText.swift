import Foundation

/// A long text pasted into a message box: shown as a chip ("Pasted text · 42 lines") instead of filling the box, and
/// sent after what was typed.
public struct PastedText: Equatable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public var text: String

    public init(_ text: String, id: UUID = UUID()) {
        self.id = id
        self.text = text
    }

    /// Pastes this long become a chip.
    public static let minLines = 8
    public static let minCharacters = 800

    public static func isLong(_ text: String) -> Bool {
        lineCount(text) >= minLines || text.count >= minCharacters
    }

    public static func lineCount(_ text: String) -> Int {
        let trimmed = text.trimmingCharacters(in: .newlines)
        return trimmed.isEmpty ? 0 : trimmed.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    public var lines: Int { Self.lineCount(text) }

    public var label: String { lines == 1 ? "Pasted text · 1 line" : "Pasted text · \(lines) lines" }

    /// The message to send: what was typed, then each pasted text.
    public static func message(typed: String, pastes: [PastedText]) -> String {
        ([typed.trimmingCharacters(in: .whitespacesAndNewlines)] + pastes.map { $0.text.trimmingCharacters(in: .newlines) })
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    /// What the conversation shows for it: what was typed, and a line per pasted text instead of its contents.
    public static func display(typed: String, pastes: [PastedText]) -> String {
        ([typed.trimmingCharacters(in: .whitespacesAndNewlines)] + pastes.map { "📋 \($0.label)" })
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// Text that just went into a box, found by comparing it before and after: the long run that came in, if any.
    /// Returns what the box keeps and the paste taken out of it.
    public static func takeLongInsert(old: String, new: String) -> (kept: String, pasted: String)? {
        guard new.count > old.count else { return nil }
        let o = Array(old), n = Array(new)
        var start = 0
        while start < o.count, o[start] == n[start] { start += 1 }
        var endO = o.count, endN = n.count
        while endO > start, endN > start, o[endO - 1] == n[endN - 1] { endO -= 1; endN -= 1 }
        guard endO == start else { return nil }
        let inserted = String(n[start..<endN])
        guard isLong(inserted) else { return nil }
        return (String(o), inserted)
    }
}
