import Foundation
import KBCore
import Observation

/// One Claude session: a task the user works on with Claude (Plan) or an implementation session with its crew
/// (Build). What a window shows of it (the input box, offers on screen) is the host's; this is the session itself.
@MainActor
@Observable
public final class WorkSession: Identifiable {
    nonisolated public let id: String
    public var title: String
    public let project: String?
    public let workingDirectory: URL
    public var claudeSessionID: String?
    public var extraTools: [String]
    public let created: Date
    public var updated: Date
    public let chat = ClaudeChat()
    /// Context from "Work on it with Claude", sent with the first message and shown as a chip until then.
    public var subject: AskSubject?
    public var role: SessionRole
    public var parentID: String?
    public var strategy: String?
    public var model: String?
    public var about: String?
    public var strategyOffered: Bool
    public var space: SessionSpace
    public var archived: Bool?
    /// When it was archived, for cleaning up the archive.
    public var archivedAt: Date?
    /// Shown with the item it is about rather than with the Plan sessions, until the user saves it there.
    public var attached = false
    /// A question asked at or before this was left behind: the user wrote in its lead, a member or the session the
    /// overview session asked about, and that work has moved on.
    public var questionSettledAt: Date?
    /// When each question the user dismissed was asked.
    public var dismissedQuestions: [Date] = []
    /// It asked to be archived without the user saying so: the app asks the user, with Archive and Keep It Open.
    public var archiveAsk = false
    public var researchOffered: Bool
    /// What the user asked for when starting it, pinned at the top of the session instead of shown as a message.
    public var brief: String?
    /// Separate copies of the code it said it works in, newest last.
    public var folders: [String] = []
    /// Started with Quick Start: unlisted and not kept until something is written in it.
    public var quickDraft = false
    /// Nothing was ever written in it: it isn't listed or kept, and leaving it drops it.
    public var isEmptyDraft: Bool {
        (quickDraft || keeping == .undecided) && !chat.items.contains { $0.role == .user } && !chat.isBusy
    }
    /// Messages from other sessions that arrived during a turn; each is sent when the turn ends.
    public var inbox: [(text: String, display: String)] = []
    /// How to work (a strategy, sessions to start), sent in front of the first message.
    public var pendingSetup: String?
    /// A message the user took back after Claude had read it; the next message says so.
    public var withdrawn: String?
    /// Whether the user keeps it: nil is saved.
    public var keeping: SessionKeeping?
    /// Goes in front of the next message: the user went incognito, or saved it after all.
    public var keepingNote: String?
    public var isIncognito: Bool { keeping == .incognito }
    /// Claude kept no transcript of its last process (it ran incognito), so it can't be resumed.
    @ObservationIgnored public var transcriptMissing = false
    /// When the current state began, for "working 3m" in the overview.
    public var stateSince = Date()
    @ObservationIgnored public var createdItemsCache: (count: Int, ids: [Int]) = (-1, [])
    /// Archived during its turn: the process stops once the turn ends.
    public var stopAfterTurn = false
    /// Stopped by the user or a factory's pause: messages from the factory wait in the inbox instead of waking it,
    /// until the next message sent to it.
    public var held = false
    /// A usage limit stopped its work: it carries on by itself once the limit resets.
    public var limitStopped = false
    /// A question it sent the overview session for the user; it shows here too until answered in either place.
    public var overviewAsk: OverviewAsk?
    /// What became of its pull request once it was merged or closed; its line stays in the conversation.
    public var prOutcome: PROutcome?
    /// Started with Ask Mindmill or a question: kept, but listed under Questions, apart from the work sessions.
    public var ask = false
    /// Claude Code runs it in the background (`claude --bg`, started by a project's skill): Mindmill only shows it.
    public var background: BackgroundRun?
    /// It asked the user to trust folders in Claude Code (`kb crew trust`) and waits for the answer.
    public var trustAsk: TrustAsk?
    /// Its state in `claude agents`, while it is a background session.
    public var backgroundState: CrewSessionState = .stopped
    /// What it waits for in Claude Code while blocked, read from `claude logs`.
    public var backgroundPrompt: BackgroundPrompt?
    @ObservationIgnored var promptReading = false
    /// How far its transcript has been read.
    @ObservationIgnored public var transcriptRead: UInt64 = 0
    /// Messages the user sent while it worked: shown already, sent together when the turn ends (`QueuedMessages`).
    public var queued: [Queued] = []

    public struct Queued {
        public var itemID: UUID
        public var message: QueuedMessages.Message
        public var display: String
        public var attachments: [Attachment]
        public var from: String?
    }
    /// The reply that ended with a bare question the engine already asked the session to put as options.
    @ObservationIgnored var openQuestionAsked: UUID?

    public init(record: SessionRecord) {
        id = record.id
        title = record.title
        project = record.project
        workingDirectory = URL(fileURLWithPath: record.workingDirectory)
        claudeSessionID = record.claudeSessionID
        extraTools = record.extraTools
        created = record.created
        updated = record.updated
        role = record.role
        parentID = record.parentID
        strategy = record.strategy
        model = record.model
        about = record.about
        strategyOffered = record.strategyOffered
        space = record.space
        archived = record.archived
        archivedAt = record.archivedAt
        attached = record.attached ?? false
        questionSettledAt = record.questionSettledAt
        dismissedQuestions = record.dismissedQuestions ?? []
        archiveAsk = record.archiveAsk ?? false
        researchOffered = record.researchOffered ?? false
        brief = record.brief
        folders = record.folders ?? []
        limitStopped = record.limitStopped ?? false
        keeping = record.keeping
        transcriptMissing = record.claudeSessionID == nil && !record.messages.isEmpty
        ask = record.ask ?? false
        background = record.background
        trustAsk = record.trustAsk
        chat.showsTools = true
        chat.items = record.messages.map {
            ClaudeChat.Item(role: ClaudeChat.Role(rawValue: $0.role) ?? .status, text: $0.text, attachments: $0.attachments ?? [], at: $0.at,
                            from: $0.from, spoken: $0.spoken ?? false)
        }
        prOutcome = record.prOutcome
        if let o = prOutcome {
            chat.items.insert(.init(role: .status, text: o.text, at: o.at), at: PROutcome.insertionIndex(chat.items.map(\.at), at: o.at))
        }
    }

    public var record: SessionRecord {
        var r = baseRecord
        r.prOutcome = prOutcome
        r.trustAsk = trustAsk
        return r
    }

    private var baseRecord: SessionRecord {
        SessionRecord(id: id, title: title, project: project, claudeSessionID: transcriptMissing ? nil : claudeSessionID,
                      workingDirectory: workingDirectory.path, created: created, updated: updated, extraTools: extraTools,
                      messages: background != nil ? [] : chat.items.filter { $0.role != .status }.map {
                          .init(role: $0.role.rawValue, text: $0.text, attachments: $0.attachments.isEmpty ? nil : $0.attachments, at: $0.at,
                                from: $0.from, spoken: $0.spoken ? true : nil)
                      },
                      role: role, parentID: parentID, strategy: strategy, model: model, about: about,
                      strategyOffered: strategyOffered, space: space, archived: archived,
                      researchOffered: researchOffered ? true : nil, brief: brief,
                      folders: folders.isEmpty ? nil : folders, limitStopped: limitStopped ? true : nil, keeping: keeping,
                      ask: ask ? true : nil, archivedAt: archivedAt, attached: attached ? true : nil,
                      questionSettledAt: questionSettledAt, dismissedQuestions: dismissedQuestions.isEmpty ? nil : dismissedQuestions,
                      archiveAsk: archiveAsk ? true : nil, background: background)
    }

    /// A question the user dismissed: shown small and greyed out, with what they did.
    public func isDismissed(_ item: ClaudeChat.Item) -> Bool {
        guard item.role == .assistant, let at = item.at else { return false }
        return dismissedQuestions.contains { abs($0.timeIntervalSince(at)) < 0.001 }
    }

    func isSettled(_ item: ClaudeChat.Item) -> Bool {
        guard let settled = questionSettledAt else { return false }
        return (item.at ?? .distantPast) <= settled
    }

    /// Its last message is a question the user has left behind in a session of the same work: not one to answer.
    public var questionLeftBehind: Bool {
        guard let last = chat.items.last(where: { $0.role != .tool && $0.role != .status }), last.role == .assistant else { return false }
        return isSettled(last)
    }

    /// The last question it asks, while it waits for the answer: the last message, from Claude, and not left behind.
    public var openQuestion: ClaudeChat.Item? {
        guard let last = chat.items.last(where: { $0.role != .tool && $0.role != .status }), last.role == .assistant,
              !isSettled(last), OpenQuestion.waitsOnUser(last.text) else { return nil }
        return last
    }

    /// The last assistant message, when the conversation is waiting on the user.
    public var waitingChoices: (itemID: UUID, multi: Bool, options: [String])? {
        guard !chat.isBusy, let last = chat.items.last(where: { $0.role != .tool && $0.role != .status }),
              last.role == .assistant, !isSettled(last), let c = MarkdownBlocks.trailingChoices(last.text) else { return nil }
        return (last.id, c.multi, c.options)
    }

    /// What the overview shows: working, waiting on the user, refused a tool, idle or not running.
    public var crewState: CrewSessionState {
        if background != nil { return backgroundState }
        if chat.isBusy { return .working }
        if !chat.denials.isEmpty { return .blocked }
        if overviewAsk != nil || archiveAsk || trustAsk != nil { return .waiting }
        // The same rule as `waitingChoices` and the phones: an error or a note after the question means it isn't the
        // thing on screen to answer any more.
        if let last = chat.items.last(where: { $0.role != .tool && $0.role != .status }), last.role == .assistant,
           !isSettled(last), OpenQuestion.waitsOnUser(last.text) {
            return .waiting
        }
        return chat.isRunning ? .idle : .stopped
    }

    /// The start of the last reply, one line.
    public var lastReply: String {
        guard let last = chat.items.last(where: { $0.role == .assistant }) else { return "" }
        let blocks = MarkdownBlocks.parse(last.text)
        for b in blocks.reversed() {
            switch b {
            case .paragraph(let t), .heading(_, let t), .quote(let t): return Self.plain(t)
            case .listItem(_, _, _, let t): return Self.plain(t)
            default: continue
            }
        }
        return Self.plain(last.text)
    }

    private static func plain(_ t: String) -> String {
        t.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }

    public var isLead: Bool { role == .lead }

    /// The general assistant: a Plan session with every Mindmill action as a tool.
    public var isAssistant: Bool { about == SessionRecord.assistantAbout }

    /// The work items this session created, worked out again only when the conversation grows.
    public var createdItems: [Int] {
        if createdItemsCache.count == chat.items.count { return createdItemsCache.ids }
        let ids = PlanSessions.createdItems(chat.items.filter { $0.role != .user }.map(\.text))
        createdItemsCache = (chat.items.count, ids)
        return ids
    }

    public var isResearchSession: Bool { about?.hasPrefix("research:") == true }
    /// Research and notes keep their session as long as they exist.
    public var keptWithItsEntry: Bool { isResearchSession || about?.hasPrefix("note:") == true }

    public var planKind: PlanSessionKind {
        if ask { return .questions }
        return PlanSessions.kind(title: title, about: about, firstMessage: chat.items.first { $0.role == .user }?.text ?? "")
    }

    public func matches(_ query: String) -> Bool {
        KBSearch.matches(query, in: [title, about ?? "", project ?? "", strategy ?? "", subject?.title ?? ""]
            .joined(separator: "\n").lowercased())
    }

    /// Whether the session changed files: an Edit or Write tool ran.
    public var editedFiles: Bool {
        chat.items.contains { $0.role == .tool && ($0.text.hasPrefix("Edit\t") || $0.text.hasPrefix("Write\t") || $0.text.hasPrefix("MultiEdit\t")) }
    }
}
