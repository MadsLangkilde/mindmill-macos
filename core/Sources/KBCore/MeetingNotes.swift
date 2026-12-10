import Foundation

/// What kind of meeting it is, read from its title. Titles that match none are `other`.
public enum MeetingKind: String, CaseIterable, Sendable, Codable {
    case standup, refinement, planning, retrospective, review, alignment, oneOnOne, other

    public var title: String {
        switch self {
        case .standup: "Stand-up"
        case .refinement: "Refinement"
        case .planning: "Planning"
        case .retrospective: "Retrospective"
        case .review: "Review"
        case .alignment: "Alignment"
        case .oneOnOne: "1:1"
        case .other: "Other"
        }
    }

    private var words: [String] {
        switch self {
        case .standup: ["stand-up", "standup", "stand up", "daily scrum", "daily sync", "morning sync"]
        case .refinement: ["refinement", "refining", "grooming", "backlog review"]
        case .planning: ["sprint planning", "planning", "pi planning"]
        case .retrospective: ["retrospective", "retro"]
        case .review: ["sprint review", "demo", "review", "walkthrough"]
        case .alignment: ["alignment", "allingment", "alignement", "sync"]
        case .oneOnOne: ["1:1", "1-1", "one-on-one", "one on one", "1on1"]
        case .other: []
        }
    }

    /// The first kind whose words are in the title, as whole words.
    public static func of(_ title: String) -> MeetingKind {
        let t = " \(plain(title)) "
        return allCases.first { kind in kind.words.contains { t.contains(" \(plain($0)) ") } } ?? .other
    }

    static func plain(_ text: String) -> String {
        text.lowercased().map { $0.isLetter || $0.isNumber || $0 == ":" ? String($0) : " " }.joined()
            .split(separator: " ").joined(separator: " ")
    }
}

/// A meeting's notes as people read and write them: the summary written after it and the notes taken during it.
public struct MeetingNote: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let date: String
    public let start: String?
    public let scope: String
    public let kind: MeetingKind
    public let summary: String
    public let notes: String

    public init(id: String, title: String, date: String, start: String?, scope: String, kind: MeetingKind, summary: String, notes: String) {
        self.id = id
        self.title = title
        self.date = date
        self.start = start
        self.scope = scope
        self.kind = kind
        self.summary = summary
        self.notes = notes
    }

    public var isEmpty: Bool { summary.isEmpty && notes.isEmpty }

    /// The first lines of what was written, without Markdown marks, for a list row.
    public var preview: String {
        let text = summary.isEmpty ? notes : summary
        let lines = text.components(separatedBy: "\n").map { line in
            line.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: #"^(#+|[-*+]|\d+\.|- \[[ xX]\])\s+"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "**", with: "")
        }.filter { !$0.isEmpty }
        return String(lines.prefix(3).joined(separator: " · ").prefix(240))
    }
}

public enum MeetingNotes {
    /// The summary and the notes of a meeting's body. A body without any of the known sections is all notes.
    public static func split(_ body: String) -> (summary: String, notes: String) {
        let lines = body.components(separatedBy: "\n")
        guard !MeetingBody.spans(lines).isEmpty else { return ("", body.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let summary = MeetingBody.section(.summary, in: body) ?? ""
        let notes = MeetingBody.section(.rawNotes, in: body) ?? ""
        return (summary.trimmingCharacters(in: .whitespacesAndNewlines), notes.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The body with new summary and notes. Every other section stays as it was; `nil` leaves that part alone.
    public static func setting(summary: String?, notes: String?, in body: String) -> String {
        let unsectioned = MeetingBody.spans(body.components(separatedBy: "\n")).isEmpty
        var out = unsectioned ? "" : body
        // A body without sections is all notes: saving only the summary keeps them as the notes.
        let keptNotes = unsectioned ? body.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        if let notes = notes ?? keptNotes.flatMap({ $0.isEmpty ? nil : $0 }) { out = MeetingBody.setting(.rawNotes, to: notes, in: out) }
        if let summary {
            let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            out = trimmed.isEmpty && MeetingBody.section(.summary, in: out) == nil ? out : MeetingBody.setting(.summary, to: summary, in: out)
        }
        return out
    }

    public static func note(_ e: KBEntry) -> MeetingNote {
        let (summary, notes) = split(e.body)
        let calendarTitle = e.field("calendar_title") ?? ""
        let kind = MeetingKind.of(e.title) == .other && !calendarTitle.isEmpty ? MeetingKind.of(calendarTitle) : MeetingKind.of(e.title)
        return MeetingNote(id: e.id.rawValue, title: e.title, date: e.date, start: e.field("start"), scope: e.project,
                           kind: kind, summary: summary, notes: notes)
    }

    /// The meetings with something written, newest first, of `kind` (all when `nil`) within `range`.
    public static func list(_ entries: [KBEntry], kind: MeetingKind? = nil, range: DayRange? = nil, query: String = "") -> [MeetingNote] {
        entries.filter { !$0.isDraft && (range?.contains($0.date) ?? true) }
            .map(note)
            .filter { !$0.isEmpty && (kind == nil || $0.kind == kind) }
            .filter { query.isEmpty || matches($0, query) }
            .sorted { ($0.date, $0.start ?? "") > ($1.date, $1.start ?? "") }
    }

    /// The kinds that have notes, in a fixed order with Other last, each with how many.
    public static func kinds(_ notes: [MeetingNote]) -> [(kind: MeetingKind, count: Int)] {
        let counts = Dictionary(grouping: notes, by: \.kind).mapValues(\.count)
        return MeetingKind.allCases.compactMap { k in counts[k].map { (k, $0) } }
    }

    static func matches(_ n: MeetingNote, _ query: String) -> Bool {
        query.lowercased().split(separator: " ").allSatisfy { w in
            [n.title, n.summary, n.notes].contains { $0.lowercased().contains(w) }
        }
    }
}

/// A day or a run of days, picked on a calendar: the first click picks a day, a click on another day makes the
/// run from one to the other, and the next click starts again.
public struct DayRange: Equatable, Sendable, Codable {
    public var from: String
    public var to: String

    public init(from: String, to: String) {
        self.from = min(from, to)
        self.to = max(from, to)
    }

    public init(day: String) { self.init(from: day, to: day) }

    public var isDay: Bool { from == to }

    public func contains(_ date: String) -> Bool {
        let day = String(date.prefix(10))
        return KBDate.isISODate(day) && day >= from && day <= to
    }

    public static func tapping(_ day: String, current: DayRange?) -> DayRange {
        guard let current, current.isDay, current.from != day else { return DayRange(day: day) }
        return DayRange(from: current.from, to: day)
    }

    /// "Mon 7 Dec" or "Mon 7 Dec – Fri 11 Dec".
    public var title: String {
        isDay ? Self.label(from) : "\(Self.label(from)) – \(Self.label(to))"
    }

    static func label(_ iso: String) -> String {
        guard let d = KBDate.parse(iso) else { return iso }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = iso.prefix(4) == KBDate.today().prefix(4) ? "EEE d MMM" : "EEE d MMM yyyy"
        return f.string(from: d)
    }
}
