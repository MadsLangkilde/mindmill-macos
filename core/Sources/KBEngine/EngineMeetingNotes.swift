import Foundation
import KBCore

/// Meeting notes on their own: every meeting with a summary or notes, by kind and date, and editing them.
extension MindmillEngine {
    func registerMeetingNoteMethods() {
        let m = methods
        m.register("meetings.notes") { [unowned self] _, p in
            let scopes = p["scope"]?.string.map { [$0] } ?? index.projects.map(\.id)
            var seen = Set<String>()
            let entries = scopes.flatMap { index.entries(project: $0, section: .meetings) }.filter { seen.insert($0.id.rawValue).inserted }
            var range: DayRange?
            if let from = p["from"]?.string, KBDate.isISODate(from) {
                let to = p["to"]?.string.flatMap { KBDate.isISODate($0) ? $0 : nil } ?? from
                range = DayRange(from: from, to: to)
            }
            let query = p["query"]?.string ?? ""
            let all = MeetingNotes.list(entries, range: range, query: query)
            let kind = p["kind"]?.string.flatMap(MeetingKind.init(rawValue:))
            let shown = kind.map { k in all.filter { $0.kind == k } } ?? all
            let limit = p["limit"]?.int ?? 300
            return ["kinds": .array(MeetingNotes.kinds(all).map { ["key": .string($0.kind.rawValue), "title": .string($0.kind.title),
                                                                    "count": .number(Double($0.count))] }),
                    "notes": .array(shown.prefix(limit).map(Self.meetingNoteJSON)),
                    "total": .number(Double(shown.count))]
        }

        m.register("meeting.notes.save") { [unowned self] _, p in
            guard let raw = p["id"]?.string, let id = EntryID(raw), id.section == .meetings else { throw RemoteError.badParams("id") }
            let summary = p["summary"]?.string
            let notes = p["notes"]?.string
            guard summary != nil || notes != nil else { throw RemoteError.badParams("summary or notes") }
            var doc = try KBStore.load(id, root: rootURL)
            doc.body = MeetingNotes.setting(summary: summary, notes: notes, in: doc.body)
            _ = try KBStore.save(&doc, root: rootURL)
            reload()
            let saved = index.entry(id).map(MeetingNotes.note)
            return ["saved": true, "note": saved.map(Self.meetingNoteJSON) ?? .null]
        }
    }

    static func meetingNoteJSON(_ n: MeetingNote) -> JSONValue {
        var o: [String: JSONValue] = ["id": .string(n.id), "title": .string(n.title), "date": .string(n.date), "scope": .string(n.scope),
                                      "kind": .string(n.kind.rawValue), "kindTitle": .string(n.kind.title),
                                      "summary": .string(n.summary), "notes": .string(n.notes), "preview": .string(n.preview)]
        if let s = n.start { o["start"] = .string(s) }
        return .object(o)
    }
}
