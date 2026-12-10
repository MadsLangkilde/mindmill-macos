import Foundation

/// A question the user dismissed, as the conversation keeps it: short and quiet, its text and the options it offered.
public enum DismissedQuestion {
    /// The reply's words with its options as plain lines; code, tables and previews left out.
    public static func condensed(_ markdown: String) -> String {
        var lines: [String] = []
        for block in MarkdownBlocks.parse(markdown) {
            switch block {
            case .heading(_, let t), .paragraph(let t), .quote(let t): lines.append(t)
            case .listItem(_, let marker, _, let t): lines.append("\(marker) \(t)")
            case .choices(_, let options), .strategies(let options):
                lines.append(contentsOf: options.map { "• " + ChoiceAnswer.label($0) })
            case .code, .table, .rule, .capture, .previews: continue
            }
        }
        return lines.joined(separator: "\n")
    }
}
