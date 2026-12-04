import Foundation
import KBCore
import KBEngine

/// Meetings run from the phone: it hears the room and shows its screen; the Mac keeps the notes and writes the
/// summary, the same as a meeting started on the Mac.
extension AppModel {
    func remoteMeeting(_ method: String, _ p: JSONValue) async throws -> JSONValue? {
        switch method {
        case "meeting.start":
            guard let scope = p["scope"]?.string ?? meetingScope ?? projectID else { throw RemoteError.badParams("scope") }
            let now = Date()
            let title = (p["title"]?.string).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
                ?? "Meeting \(MeetingController.clock(now))"
            let doc = try MeetingFile.create(project: scope, title: title, date: KBDate.today(now), start: MeetingController.clock(now),
                                             attendees: p["attendees"]?.strings ?? [], root: rootURL)
            reload()
            let c = meetingController(for: doc.id)
            c.load()
            c.startMeeting()
            broadcastMeeting(c)
            return ["meeting": .string(doc.id.rawValue)]

        case "meeting.line":
            let c = try liveMeeting(p)
            c.addRemoteLine(speaker: p["speaker"]?.string ?? "Room", text: p["text"]?.string ?? "", language: p["language"]?.string ?? "")
            return ["added": true]

        case "meeting.note":
            let c = try liveMeeting(p)
            c.appendRemoteNote(p["text"]?.string ?? "")
            return ["added": true]

        case "meeting.stop":
            let c = try liveMeeting(p)
            c.finishMeeting()
            broadcastMeeting(c)
            return ["stopped": true]

        case "meeting.get":
            guard let raw = p["meeting"]?.string, let id = EntryID(raw) else { throw RemoteError.badParams("meeting") }
            let doc = try KBStore.load(id, root: rootURL)
            let c = meetingControllers[id]
            let lines: [(time: String, speaker: String, text: String)] = c.map { $0.transcript.map { ($0.time, $0.speaker, $0.text) } }
                ?? MeetingTranscriptFile.lines(doc).map { ($0.time, $0.speaker, $0.text) }
            let transcript = lines.map { l -> JSONValue in ["time": .string(l.time), "speaker": .string(l.speaker), "text": .string(l.text)] }
            let state = c?.remoteState ?? (MeetingFile.status(of: doc) == .live ? "live" : "done")
            let stage: String = c.map { Self.stageName($0.stage) } ?? {
                switch MeetingFile.status(of: doc) {
                case .scheduled, .prepared, .cancelled: return "prepare"
                case .live: return (doc.frontmatter.string("summarizing") ?? "").isEmpty ? "live" : "summarizing"
                case .review: return "review"
                case .filed: return "filed"
                }
            }()
            var reviewing: MeetingController?
            if MeetingFile.status(of: doc) == .review {
                reviewing = c ?? meetingController(for: id)
                if reviewing?.stage != .review { reviewing?.load() }
            }
            return [
                "meeting": .string(raw), "title": .string(doc.frontmatter.string("title") ?? raw),
                "notes": .string(c?.notes ?? doc.meetingSection(.rawNotes) ?? ""),
                "transcript": .array(transcript),
                "summary": doc.meetingSection(.summary).map(JSONValue.string) ?? .null,
                "state": .string(state),
                "stage": .string(reviewing?.stage == .review ? "review" : stage),
                "review": reviewing?.reviewPayload ?? .null,
            ]

        case "meeting.review.set":
            let c = try reviewingMeeting(p)
            guard let raw = p["item"]?.string, let item = MeetingReview.Item(raw) else { throw RemoteError.badParams("item") }
            let on = p["accept"]?.bool ?? true
            c.setAccepted(item, on)
            broadcastMeeting(c)
            return ["accepted": .bool(on)]

        case "meeting.review.edit":
            let c = try reviewingMeeting(p)
            guard let raw = p["item"]?.string, let item = MeetingReview.Item(raw) else { throw RemoteError.badParams("item") }
            switch item {
            case .summary:
                c.summary = p["text"]?.string ?? c.summary
                c.summaryDirty = true
                c.saveSummary()
            case .part(let n):
                guard let part = c.transcriptParts.first(where: { $0.id == n }) else { throw RemoteError(code: "not_found", message: "That part is gone.") }
                c.editPart(n, title: p["title"]?.string ?? part.title, body: p["text"]?.string ?? part.body)
            case .entry(let e):
                var d = try KBStore.load(e, root: rootURL)
                if let t = p["title"]?.string, !t.trimmingCharacters(in: .whitespaces).isEmpty { d.frontmatter.setString("title", KBEntry.oneLine(t)) }
                if let s = p["summary"]?.string { d.frontmatter.setString("summary", s) }
                if let b = p["text"]?.string { d.body = b }
                try KBStore.save(&d, root: rootURL)
                reload()
            }
            if let n = c.notice { c.notice = nil; throw RemoteError(code: "failed", message: n) }
            broadcastMeeting(c)
            return ["saved": true]

        case "meeting.review.ask":
            let c = try reviewingMeeting(p)
            let text = p["text"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { throw RemoteError.badParams("text") }
            guard !c.lookingAgain else { throw RemoteError(code: "failed", message: "\(Brain.name) is still looking.") }
            c.lookAgainInput = text
            c.lookAgain()
            guard c.lookingAgain else { throw RemoteError(code: "failed", message: c.lookAgainReply ?? "\(Brain.name) is not available.") }
            return ["asked": true]

        case "meeting.file":
            let c = try reviewingMeeting(p)
            if let keep = p["keepTranscript"]?.bool { c.keepTranscript = keep }
            c.fileSelected()
            if !c.fileErrors.isEmpty { throw RemoteError(code: "failed", message: c.fileErrors.joined(separator: " ")) }
            return ["filing": true]

        default:
            return nil
        }
    }

    /// The meeting waiting for review, with the user's choices so far.
    private func reviewingMeeting(_ p: JSONValue) throws -> MeetingController {
        guard let raw = p["meeting"]?.string, let id = EntryID(raw) else { throw RemoteError.badParams("meeting") }
        let c = meetingController(for: id)
        if c.stage != .review { c.load() }
        guard c.stage == .review else {
            throw RemoteError(code: "failed", message: c.stage == .summarizing ? "The summary is still being written." : "That meeting isn't waiting for review.")
        }
        return c
    }

    private func liveMeeting(_ p: JSONValue) throws -> MeetingController {
        guard let raw = p["meeting"]?.string, let id = EntryID(raw) else { throw RemoteError.badParams("meeting") }
        let c = meetingController(for: id)
        if c.stage != .live, c.title.isEmpty { c.load() }
        guard c.stage == .live || c.stage == .prepare else { throw RemoteError(code: "failed", message: "That meeting has ended.") }
        if c.stage == .prepare { c.startMeeting() }
        return c
    }

    func broadcastMeeting(_ c: MeetingController) {
        guard remote.isRunning else { return }
        remote.broadcast("meeting.changed", ["meeting": .string(c.id.rawValue), "state": .string(c.remoteState)])
    }
}
