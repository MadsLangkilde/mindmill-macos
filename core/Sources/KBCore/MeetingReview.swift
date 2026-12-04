import Foundation

/// A meeting's transcript lives in its own file beside the meeting, `<meeting file name>.files/transcript.md`, in the
/// `MeetingTranscript` line format, never in the notes. Older meeting files kept it under `## Transcript`: that is
/// still read, and moved out the next time the transcript is written.
public enum MeetingTranscriptFile {
    public static let name = "transcript.md"

    public static func url(meetingFile: URL) -> URL {
        meetingFile.deletingLastPathComponent()
            .appendingPathComponent(meetingFile.deletingPathExtension().lastPathComponent + ".files", isDirectory: true)
            .appendingPathComponent(name)
    }

    public static func read(_ doc: EntryDocument) -> String? {
        if let text = try? String(contentsOf: url(meetingFile: doc.url), encoding: .utf8) {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        return doc.meetingSection(.transcript).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    public static func read(_ id: EntryID, root: URL) -> String? {
        (try? KBStore.load(id, root: root)).flatMap(read)
    }

    public static func lines(_ doc: EntryDocument) -> [MeetingTranscript.Line] {
        read(doc).map(MeetingTranscript.parse) ?? []
    }

    /// Writes the lines to the transcript's own file, and takes a `## Transcript` out of the meeting file once the
    /// file has every line of it.
    public static func write(_ markdown: String, id: EntryID, root: URL) throws {
        let doc = try KBStore.load(id, root: root)
        let text = markdown.trimmingCharacters(in: .newlines)
        let file = url(meetingFile: doc.url)
        if text.isEmpty {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        } else {
            try KBStore.write(text + "\n", to: file)
        }
        if let old = doc.meetingSection(.transcript) {
            let kept = Set(text.components(separatedBy: "\n"))
            let all = old.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            if all.allSatisfy(kept.contains) {
                try MeetingFile.update(id, root: root) { $0.body = MeetingBody.removing(.transcript, in: $0.body) }
            }
        }
    }

    /// Moves a `## Transcript` section out of the meeting file into the transcript's own file.
    public static func moveOut(id: EntryID, root: URL) throws {
        let doc = try KBStore.load(id, root: root)
        guard doc.meetingSection(.transcript) != nil, let text = read(doc) else { return }
        try write(text, id: id, root: root)
    }

    /// Deletes the transcript, from its own file and from the meeting file.
    public static func remove(id: EntryID, root: URL) throws {
        let doc = try KBStore.load(id, root: root)
        let file = url(meetingFile: doc.url)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        if doc.meetingSection(.transcript) != nil {
            try MeetingFile.update(id, root: root) { $0.body = MeetingBody.removing(.transcript, in: $0.body) }
        }
    }
}

extension MeetingBody {
    /// A meeting's notes as shown: without the transcript and the suggestions still waiting for review.
    public static func notes(_ body: String) -> String {
        [MeetingSection.transcript, .transcriptSummary, .suggestedSummary].reduce(body) { removing($1, in: $0) }
    }
}

extension TranscriptSummary {
    public static func render(_ parts: [Part]) -> String {
        parts.map(\.markdown).joined(separator: "\n\n")
    }
}

/// A meeting's review after Done. Claude suggests the notes (`## Suggested summary`), what the conversation added
/// (`## Transcript summary` parts), and entries (inbox and backlog proposals); the user accepts, edits or rejects
/// each, and filing writes only what was accepted.
public struct MeetingReview: Equatable, Sendable {
    /// `nil` when Claude suggested none: an older meeting, whose `## Summary` is edited in place.
    public var suggestedSummary: String?
    public var summaryAccepted = true
    public var parts: [TranscriptSummary.Part]
    public var rejectedParts: Set<Int> = []

    public init(body: String) {
        suggestedSummary = MeetingBody.section(.suggestedSummary, in: body)
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        parts = TranscriptSummary.parts(MeetingBody.section(.transcriptSummary, in: body) ?? "")
    }

    public var keptParts: [TranscriptSummary.Part] { parts.filter { !rejectedParts.contains($0.id) } }

    /// The meeting body once filed. `## Summary` is the accepted suggestion (or the summary it had), with the kept
    /// parts under `## From the conversation`. The suggestions and the transcript are gone from it.
    public func filedBody(_ body: String) -> String {
        var out = body
        let current = MeetingBody.section(.summary, in: body) ?? ""
        let base = summaryAccepted ? (suggestedSummary ?? current) : current
        let merged = TranscriptSummary.merged(summary: base, keeping: keptParts)
        if merged != current.trimmingCharacters(in: .whitespacesAndNewlines) {
            out = MeetingBody.setting(.summary, to: merged, in: out)
        }
        for s in [MeetingSection.suggestedSummary, .transcriptSummary, .suggested, .transcript] {
            out = MeetingBody.removing(s, in: out)
        }
        return out
    }

    /// The proposed entries to create and those to drop.
    public static func decide(_ proposals: [EntryID], rejected: Set<EntryID>) -> (create: [EntryID], drop: [EntryID]) {
        (proposals.filter { !rejected.contains($0) }, proposals.filter { rejected.contains($0) })
    }

    /// A proposal only the transcript supports (its reason says so).
    public static func fromTranscript(_ e: KBEntry) -> Bool {
        (e.reason ?? "").lowercased().hasPrefix("from the transcript")
    }

    /// One suggestion, as the phones name it: `summary`, `part:<n>`, or a proposed entry's id.
    public enum Item: Equatable, Sendable {
        case summary
        case part(Int)
        case entry(EntryID)

        public init?(_ raw: String) {
            if raw == "summary" { self = .summary }
            else if raw.hasPrefix("part:"), let n = Int(raw.dropFirst(5)) { self = .part(n) }
            else if let id = EntryID(raw) { self = .entry(id) }
            else { return nil }
        }

        public var raw: String {
            switch self {
            case .summary: return "summary"
            case .part(let n): return "part:\(n)"
            case .entry(let id): return id.rawValue
            }
        }
    }

    /// `meeting.get`'s `review`: every suggestion with whether it is accepted.
    public func payload(proposals: [KBEntry], rejected: Set<EntryID>, useTranscript: Bool, keepTranscript: Bool,
                        looking: Bool, reply: String?) -> JSONValue {
        let summary: JSONValue = suggestedSummary.map { ["id": "summary", "text": .string($0), "accepted": .bool(summaryAccepted)] } ?? .null
        let parts = parts.map { p -> JSONValue in
            ["id": .string(Item.part(p.id).raw), "title": .string(p.title), "text": .string(p.body),
             "accepted": .bool(useTranscript && !rejectedParts.contains(p.id))]
        }
        let entries = proposals.map { e -> JSONValue in
            let backlog = e.section == .backlog
            var o: [String: JSONValue] = [
                "id": .string(e.id.rawValue), "project": .string(e.project), "title": .string(e.title),
                "summary": .string(e.summary), "section": .string(backlog ? "backlog" : (e.proposedSection?.rawValue ?? "inbox")),
                "fromTranscript": .bool(Self.fromTranscript(e)), "accepted": .bool(!rejected.contains(e.id)),
            ]
            if backlog { o["kind"] = .string(e.backlogKind) }
            if let r = e.reason, !r.isEmpty { o["reason"] = .string(r) }
            return .object(o)
        }
        return [
            "summary": summary, "parts": .array(parts), "proposals": .array(entries),
            "keepTranscript": .bool(keepTranscript), "looking": .bool(looking), "reply": reply.map(JSONValue.string) ?? .null,
        ]
    }
}
