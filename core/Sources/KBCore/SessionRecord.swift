import Foundation

/// A Claude session window's conversation, saved so it survives quitting the app and can be resumed.
public struct SessionRecord: Codable, Identifiable, Equatable, Sendable {
    public struct Message: Codable, Equatable, Sendable {
        public var role: String
        public var text: String
        public var attachments: [Attachment]?
        /// When it was sent or arrived; nil for messages saved before times were kept.
        public var at: Date?
        /// Who sent it when it wasn't the user (`ChatSender`'s labels).
        public var from: String?
        /// Said out loud.
        public var spoken: Bool?
        public init(role: String, text: String, attachments: [Attachment]? = nil, at: Date? = nil, from: String? = nil, spoken: Bool? = nil) {
            self.role = role
            self.text = text
            self.attachments = attachments
            self.at = at
            self.from = from
            self.spoken = spoken
        }
    }

    public var id: String
    public var title: String
    public var project: String?
    /// Claude's own session id, for `--resume`.
    public var claudeSessionID: String?
    public var workingDirectory: String
    public var created: Date
    public var updated: Date
    /// Tools the user allowed on top of the defaults, after Claude was refused them.
    public var extraTools: [String]
    public var messages: [Message]
    /// Where the session sits in Build mode: alone, the overview session, a lead, or a session under a lead.
    public var role: SessionRole
    /// The lead a member reports to.
    public var parentID: String?
    /// The slug of the strategy the session follows.
    public var strategy: String?
    /// Empty or nil means the user's default model.
    public var model: String?
    /// The KB entry the session works on, so Plan mode can show it is in progress.
    public var about: String?
    /// A strategy was picked for this session at some point. Kept for sessions saved by older versions.
    public var strategyOffered: Bool
    /// Plan sessions live in the Claude window; Build sessions in Build mode. Neither shows the other's.
    public var space: SessionSpace
    /// nil: archived once its work is done; true: archived by the user; false: kept out of the archive.
    public var archived: Bool?
    /// The app asked once whether this Build session is research and should move to Plan.
    public var researchOffered: Bool?
    /// What the user asked for when starting it: shown pinned at the top, not as a message.
    public var brief: String?
    /// Separate copies of the code the session said it works in (`kb crew folder`), for testing what it built.
    public var folders: [String]?
    /// A usage limit stopped its work: it carries on by itself once the limit resets.
    public var limitStopped: Bool?
    /// What became of its pull request once it was merged or closed, and what the user answered.
    public var prOutcome: PROutcome?
    /// Whether the user keeps it; nil (sessions from before the choice existed, and ones started by Mindmill) is saved.
    public var keeping: SessionKeeping?
    /// Started with Ask Mindmill or a question: listed under Questions, apart from the work sessions.
    public var ask: Bool?
    /// When it was archived, for cleaning the archive up; nil for sessions archived before this was kept.
    public var archivedAt: Date?
    /// Belongs to the item it is about (a follow-up, an idea…) and shows only there, not with the Plan sessions.
    public var attached: Bool?
    /// Its last question was left behind: the user has written in a session of the same work since.
    public var questionSettledAt: Date?
    /// When each question the user dismissed was asked: shown small and greyed out in the conversation.
    public var dismissedQuestions: [Date]?
    /// It asked to be archived without the user saying so: it waits for the user's yes or no.
    public var archiveAsk: Bool?
    /// Claude Code runs it in the background, started by a project's own skill; Mindmill shows its transcript.
    public var background: BackgroundRun?
    /// It asked the user to trust folders in Claude Code and waits for the answer.
    public var trustAsk: TrustAsk?

    public init(id: String = UUID().uuidString.lowercased(), title: String, project: String?, claudeSessionID: String? = nil,
                workingDirectory: String, created: Date = Date(), updated: Date = Date(), extraTools: [String] = [],
                messages: [Message] = [], role: SessionRole = .solo, parentID: String? = nil, strategy: String? = nil,
                model: String? = nil, about: String? = nil, strategyOffered: Bool = false, space: SessionSpace? = nil,
                archived: Bool? = nil, researchOffered: Bool? = nil, brief: String? = nil, folders: [String]? = nil,
                limitStopped: Bool? = nil, keeping: SessionKeeping? = nil, ask: Bool? = nil, archivedAt: Date? = nil, attached: Bool? = nil,
                questionSettledAt: Date? = nil, dismissedQuestions: [Date]? = nil, archiveAsk: Bool? = nil,
                background: BackgroundRun? = nil) {
        self.background = background
        self.keeping = keeping
        self.archivedAt = archivedAt
        self.attached = attached
        self.questionSettledAt = questionSettledAt
        self.dismissedQuestions = dismissedQuestions
        self.archiveAsk = archiveAsk
        self.limitStopped = limitStopped
        self.ask = ask
        self.brief = brief
        self.folders = folders
        self.archived = archived
        self.researchOffered = researchOffered
        self.id = id
        self.title = title
        self.project = project
        self.claudeSessionID = claudeSessionID
        self.workingDirectory = workingDirectory
        self.created = created
        self.updated = updated
        self.extraTools = extraTools
        self.messages = messages
        self.role = role
        self.parentID = parentID
        self.strategy = strategy
        self.model = model
        self.about = about
        self.strategyOffered = strategyOffered
        self.space = space ?? (role == .solo ? .plan : .build)
    }

    enum CodingKeys: String, CodingKey {
        case id, title, project, claudeSessionID, workingDirectory, created, updated, extraTools, messages
        case role, parentID, strategy, model, about, strategyOffered, space, archived, researchOffered, brief, folders
        case prOutcome
        case limitStopped, keeping, ask, archivedAt, attached, questionSettledAt, dismissedQuestions, archiveAsk
        case background, trustAsk
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        project = try c.decodeIfPresent(String.self, forKey: .project)
        claudeSessionID = try c.decodeIfPresent(String.self, forKey: .claudeSessionID)
        workingDirectory = try c.decode(String.self, forKey: .workingDirectory)
        created = try c.decode(Date.self, forKey: .created)
        updated = try c.decode(Date.self, forKey: .updated)
        extraTools = try c.decodeIfPresent([String].self, forKey: .extraTools) ?? []
        messages = try c.decodeIfPresent([Message].self, forKey: .messages) ?? []
        role = (try? c.decodeIfPresent(SessionRole.self, forKey: .role)) ?? .solo
        parentID = try c.decodeIfPresent(String.self, forKey: .parentID)
        strategy = try c.decodeIfPresent(String.self, forKey: .strategy)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        about = try c.decodeIfPresent(String.self, forKey: .about)
        strategyOffered = try c.decodeIfPresent(Bool.self, forKey: .strategyOffered) ?? false
        space = (try? c.decodeIfPresent(SessionSpace.self, forKey: .space)) ?? (role == .solo ? .plan : .build)
        archived = try c.decodeIfPresent(Bool.self, forKey: .archived)
        researchOffered = try c.decodeIfPresent(Bool.self, forKey: .researchOffered)
        brief = try c.decodeIfPresent(String.self, forKey: .brief)
        folders = try c.decodeIfPresent([String].self, forKey: .folders)
        limitStopped = try c.decodeIfPresent(Bool.self, forKey: .limitStopped)
        prOutcome = (try? c.decodeIfPresent(PROutcome.self, forKey: .prOutcome)) ?? nil
        keeping = try? c.decodeIfPresent(SessionKeeping.self, forKey: .keeping)
        ask = try c.decodeIfPresent(Bool.self, forKey: .ask)
        archivedAt = try c.decodeIfPresent(Date.self, forKey: .archivedAt)
        attached = try c.decodeIfPresent(Bool.self, forKey: .attached)
        questionSettledAt = try c.decodeIfPresent(Date.self, forKey: .questionSettledAt)
        dismissedQuestions = try c.decodeIfPresent([Date].self, forKey: .dismissedQuestions)
        archiveAsk = try c.decodeIfPresent(Bool.self, forKey: .archiveAsk)
        background = try? c.decodeIfPresent(BackgroundRun.self, forKey: .background)
        trustAsk = try? c.decodeIfPresent(TrustAsk.self, forKey: .trustAsk)
    }

    /// A research's session: kept as long as the research is, whatever its age.
    public var isResearch: Bool { about?.hasPrefix("research:") == true }
    /// Research and notes keep their session as long as they exist.
    public var keptWithItsEntry: Bool { isResearch || about?.hasPrefix("note:") == true }

    /// `about` of the general assistant: a Plan session that can do anything in Mindmill through its actions.
    public static let assistantAbout = "assistant"
    public var isAssistant: Bool { about == Self.assistantAbout }

    /// The most recent assistant session that isn't archived, in a scope when one is given.
    public static func latestAssistant(_ records: [SessionRecord], scope: String?) -> SessionRecord? {
        records.filter { $0.isAssistant && $0.archived != true && (scope == nil || $0.project == scope) }
            .max { $0.updated < $1.updated }
    }
}

/// Whether a session the user started is kept. Until something is written in it, it is undecided: nothing is saved,
/// leaving it empty drops it, and the user may turn incognito on or off. The first message saves it, unless it is
/// incognito: never written to disk, nothing from it goes into the knowledge base, and gone when Mindmill closes
/// (archiving deletes it sooner).
public enum SessionKeeping: String, Codable, Sendable, CaseIterable {
    case undecided, saved, incognito

    /// Sessions the user starts and sees start undecided; the overview, crew members, the assistant and sessions
    /// Mindmill starts in the background (factories) are saved from the start.
    public static func initial(role: SessionRole, parentID: String?, shown: Bool, about: String?) -> SessionKeeping? {
        guard shown, parentID == nil, role == .solo || role == .lead, about != SessionRecord.assistantAbout else { return nil }
        return .undecided
    }

    /// What a message sent in the session makes of the choice: an undecided session is saved by it.
    public static func afterMessage(_ k: SessionKeeping?) -> SessionKeeping? { k == .undecided ? .saved : k }

    /// Whether a session with this choice is written to the session store.
    public static func persisted(_ k: SessionKeeping?) -> Bool { k != .incognito }

    /// Put in front of the next message once the user goes incognito.
    public static let incognitoNote = "This conversation is now incognito: don't write anything from it to the knowledge base, notes, facts, memory or any other file meant to keep it, unless I ask you to in this conversation."
    /// Put in front of the next message once the user saves it after going incognito.
    public static let savedNote = "This conversation isn't incognito any more: you may keep things from it as usual."
}

/// How long archived sessions stay before they are deleted, as the user set it.
public enum ArchiveCleanup {
    public static let key = "archivedSessionDays"
    public static let defaultDays = 30
    /// The choices in Settings; 0 keeps them until the user deletes them.
    public static let choices = [7, 14, 30, 60, 90, 0]

    public static func days(_ defaults: UserDefaults) -> Int {
        (defaults.object(forKey: key) as? Int).map { max(0, $0) } ?? defaultDays
    }

    /// Archived since `since` and kept for `days` (0: for ever): whether its time is up.
    public static func expired(since: Date, days: Int, now: Date = Date()) -> Bool {
        days > 0 && now.timeIntervalSince(since) > Double(days) * 86_400
    }

    public static func title(_ days: Int) -> String {
        switch days {
        case 0: return "Never"
        case 7: return "After a week"
        case 14: return "After two weeks"
        case 30: return "After a month"
        case 60: return "After two months"
        case 90: return "After three months"
        default: return "After \(days) days"
        }
    }
}

/// Bringing an archived session back: Claude Code goes on with the conversation it kept, or, once that is gone (it
/// deletes old ones), a new conversation starts from the messages Mindmill kept. With neither, it is gone for good.
public enum SessionRestore: Equatable, Sendable {
    case resume, reseed, gone

    public static func of(hasTranscript: Bool, claudeSessionID: String?, messages: Int) -> SessionRestore {
        if claudeSessionID == nil { return messages > 0 ? .reseed : .gone }
        if hasTranscript { return .resume }
        return messages > 0 ? .reseed : .gone
    }

    /// The conversation so far, put in front of the next message of a session that starts over: the latest
    /// messages, each cut to a length, newest kept when there are too many.
    public static func recap(_ messages: [(role: String, text: String)], limit: Int = 12_000) -> String {
        var lines: [String] = []
        var used = 0
        for m in messages.reversed() where m.role == "user" || m.role == "assistant" {
            let text = m.text.count > 2_000 ? String(m.text.prefix(1_997)) + "…" : m.text
            let line = (m.role == "user" ? "**Me:** " : "**You:** ") + text
            if used + line.count > limit { break }
            lines.append(line)
            used += line.count
        }
        return "(This conversation was archived and its history is gone from your side. Here is what we said, oldest first, so you can carry on from it:)\n\n"
            + lines.reversed().joined(separator: "\n\n")
    }
}

public enum SessionSpace: String, Codable, Sendable {
    case plan, build
}

public enum SessionRole: String, Codable, Sendable, CaseIterable {
    case solo, overseer, lead, member
}

public enum SessionStore {
    /// Sessions older than this are dropped when the list is saved; the archive is cleaned up by its own setting
    /// (`ArchiveCleanup`), so sessions the user archived stay until then.
    public static let keepDays = 90
    public static let maxSessions = 300

    public static func load(from url: URL) -> [SessionRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return ((try? decoder.decode([SessionRecord].self, from: data)) ?? []).sorted { $0.updated > $1.updated }
    }

    public static func save(_ records: [SessionRecord], to url: URL, now: Date = Date()) throws {
        let cutoff = now.addingTimeInterval(-Double(keepDays) * 86_400)
        let research = records.filter { $0.keptWithItsEntry && !$0.messages.isEmpty }
        let rest = records.filter { !$0.keptWithItsEntry && ($0.updated >= cutoff || $0.role == .overseer || $0.archived == true)
            && (!$0.messages.isEmpty || $0.role == .overseer || $0.background != nil) }
            .sorted { $0.updated > $1.updated }
            .prefix(maxSessions)
        let kept = (research + rest).sorted { $0.updated > $1.updated }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(Array(kept)).write(to: url, options: .atomic)
    }
}
