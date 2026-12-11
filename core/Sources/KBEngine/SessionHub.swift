import Foundation
import KBCore
import Observation

/// Every Claude session the user works with: Plan sessions, Build sessions with their leads and members, the overview
/// session and the assistant. It starts and wires their Claude Code processes, saves them, carries out the crew's
/// orders (`kb crew …`) and works out each Build session's status from the tracker. The host shows them; what a
/// window keeps of a session (its input box, which one is open, offers on screen) stays the host's, reached through
/// the hooks below.
@MainActor
@Observable
public final class SessionHub {
    public static let sessionTools = ClaudeLaunch.bridgeTools + [
        "Skill", "TodoWrite", "WebFetch", "WebSearch", "Bash(git status:*)", "Bash(git diff:*)", "Bash(git branch:*)",
        "Bash(git show:*)", "Bash(ls:*)", "Bash(open:*)",
    ]

    /// Build sessions implement: subagents and notebooks on top of the session tools. Anything else (builds,
    /// tests) is the permission mode's call, and a refusal shows "Allow for This Session".
    public static let buildTools = sessionTools + ["Agent", "Task", "NotebookEdit", "Bash(grep:*)", "Bash(find:*)", "Bash(cat:*)"]

    public static let doneSinceKey = "sessionsDoneSince"
    public static let finishedAskedKey = "finishedChecksAsked"
    public static let stuckPRsReportedKey = "stuckPRsReported"

    /// Newest first; saved to the data folder.
    public var list: [WorkSession] = []
    /// The Build strategies: built in, from the plugin, and the user's own.
    public var strategies: [Strategy] = []
    /// When each Build session was first seen done; nil until it has been worked out once (see `DoneArchive`).
    public var doneSince: [String: Date]?
    /// Background sessions a session's command started, still to show up in `claude agents` (`SessionBackground`).
    @ObservationIgnored var backgroundSpawns: [BackgroundSpawn] = []
    @ObservationIgnored var backgroundChecked = Date.distantPast
    @ObservationIgnored var backgroundChecking = false
    /// How many of each session's conversation lines were looked through for `claude --bg` commands.
    @ObservationIgnored var backgroundScanned: [String: Int] = [:]
    /// Claude Code's settings file with folder trust; tests point it elsewhere.
    @ObservationIgnored var trustConfig = ClaudeTrust.configFile
    func trustCheck(_ folder: String) -> Bool { ClaudeTrust.isTrusted(folder, config: trustConfig) }
    func trustFolders(_ folders: [String]) throws { try ClaudeTrust.trust(folders, config: trustConfig) }
    /// Where Claude Code keeps conversations; tests point it elsewhere.
    @ObservationIgnored var claudeProjects = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")

    // MARK: Hooks for the host

    /// Show this session: the Mac opens it in its window; default: the platform's presenter (`desktop.show`).
    @ObservationIgnored public var onShow: ((WorkSession) -> Void)?
    /// A message went out: the host clears its input box and the files it sent.
    @ObservationIgnored public var onSent: ((WorkSession, [Attachment]) -> Void)?
    /// A turn ended without an error and nothing is queued: the host may offer things (research, testing). Default:
    /// testing delivers when its plan says every checkpoint.
    @ObservationIgnored public var afterTurn: ((WorkSession) -> Void)?
    /// A session was deleted.
    @ObservationIgnored public var onDeleted: ((WorkSession) -> Void)?
    /// Runs on every crew tick, after the orders and the factories (the Mac's scans).
    @ObservationIgnored public var onTick: [() -> Void] = []
    /// A crew order `CrewOrder` doesn't parse; true when the host took it. Default: `kb test suggest`.
    @ObservationIgnored public var orderHook: ((Data) -> Bool)?
    /// `kb sync` from a session (calendar, email, tracker, PRs): the host syncs and writes the result.
    @ObservationIgnored public var onSync: ((CrewOrder.SyncRequest) -> Void)?
    /// Conversations that live elsewhere but list with the Plan sessions (the Mac's meeting chats, goal coaches, Ask).
    @ObservationIgnored public var linkedItems: (String?) -> [LinkedItem] = { _ in [] }
    /// Archives a linked conversation by id; false when the id isn't one.
    @ObservationIgnored public var archiveLinked: (String, Bool) -> Bool = { _, _ in false }
    /// The `--mcp-config` for the assistant's sessions right now; default: the last one the action endpoint gave.
    @ObservationIgnored public lazy var mcpConfig: () -> String? = { [unowned self] in lastMCPConfig }
    /// Whether the background checks (asking quiet sessions whether they're done, stuck PRs) may run yet.
    @ObservationIgnored public var backgroundChecks = true

    /// A conversation from `linkedItems`: when it changed, whether it's archived, its `sessions.list` item.
    public struct LinkedItem {
        public var updated: Date
        public var archived: Bool
        public var json: JSONValue
        public init(updated: Date, archived: Bool, json: JSONValue) {
            self.updated = updated
            self.archived = archived
            self.json = json
        }
    }

    @ObservationIgnored unowned let engine: MindmillEngine
    @ObservationIgnored public private(set) var loaded = false
    /// When each session last sent the overview session a message.
    @ObservationIgnored public var reportedToOverseer: [String: Date] = [:]
    @ObservationIgnored var crewDirty = true
    @ObservationIgnored var crewWritten = Date.distantPast
    @ObservationIgnored var crewLastState: CrewState?
    @ObservationIgnored var tickTask: Task<Void, Never>?
    @ObservationIgnored var lastMCPConfig: String?
    /// Sessions the platform's notifier was told about while they wait on the user.
    @ObservationIgnored var waitingNotified: Set<String> = []
    @ObservationIgnored var landingsChecked: Date?
    @ObservationIgnored var landingsRunning = false
    @ObservationIgnored var archiveCleaned = Date.distantPast
    @ObservationIgnored var prWatchTask: Task<Void, Never>?
    /// Where the sessions are saved; tests point it elsewhere.
    @ObservationIgnored public var storeURL = AppPaths.instanceFile("sessions.json")
    @ObservationIgnored public var crewDirectory: URL = CrewDir.url()

    init(engine: MindmillEngine) {
        self.engine = engine
        doneSince = (engine.platform.defaults.dictionary(forKey: Self.doneSinceKey) as? [String: Double])?
            .mapValues(Date.init(timeIntervalSince1970:))
    }

    var defaults: UserDefaults { engine.platform.defaults }

    // MARK: Loading and saving

    public func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        let fresh = SessionStore.load(from: storeURL).map(WorkSession.init(record:))
        let known = Set(list.map(\.id))
        list += fresh.filter { !known.contains($0.id) }
        for s in fresh where !known.contains(s.id) {
            // Saved by an earlier version while the user was still to choose: what was written in it keeps it.
            if s.keeping == .undecided { s.keeping = .saved }
            wire(s)
        }
        if strategies.isEmpty { reloadStrategies() }
        groupSessionsByWork()
    }

    public func save() {
        do { try SessionStore.save(list.filter { !$0.isEmptyDraft && SessionKeeping.persisted($0.keeping) }.map(\.record), to: storeURL) } catch {
            ClaudeChat.log("sessions: save failed: \(error.localizedDescription)")
        }
    }

    public func session(_ id: String?) -> WorkSession? {
        guard let id else { return nil }
        return list.first { $0.id == id }
    }

    /// Asks the action endpoint for its MCP config once it listens, for the assistant's sessions.
    public func prepareActionEndpoint() async {
        if let c = await engine.platform.actionEndpoint?.mcpConfig() { lastMCPConfig = c }
    }

    // MARK: Starting and sending

    /// Where a session in `scope` starts: the scope's own checkout, else the first repository it works on, else the KB.
    public func directory(scope: String?) -> URL {
        let root = engine.rootURL
        guard let scope, let p = engine.index.project(scope) else { return root }
        let own = ClaudeLaunch.workingDirectory(project: p, root: root)
        if own != root || p.wide { return own }
        return ScopeRepositories.of(scope, in: engine.index).workingDirectory ?? root
    }

    /// Opens a new session. With `message`, it starts at once (for example `/mindmill:create-pbi <id>`).
    @discardableResult
    public func newSession(title: String? = nil, project: String? = nil, subject: AskSubject? = nil,
                           message: String? = nil, display: String? = nil, role: SessionRole = .solo, parentID: String? = nil,
                           model: String? = nil, strategy: Strategy? = nil, about: String? = nil, show: Bool = true,
                           space: SessionSpace? = nil, workingDirectory: URL? = nil, ask: Bool = false, incognito: Bool = false,
                           spoken: Bool = false, from: String? = nil, attached: Bool = false) -> WorkSession {
        loadIfNeeded()
        var role = role, parentID = parentID
        // More work on something that already has a session goes under it.
        if role == .solo, parentID == nil, space == .build, let key = workKey(about), let main = mainSession(forWork: key) {
            promoteToLead(main)
            role = .member
            parentID = main.id
        }
        let index = engine.index
        let p = role == .overseer ? project.flatMap { index.project($0) != nil ? $0 : nil }
            : (project ?? subject?.project ?? engine.scope).flatMap { index.project($0) != nil ? $0 : nil }
        let cwd = role == .overseer ? engine.rootURL : workingDirectory ?? directory(scope: p)
        var aboutID = about
        if aboutID == nil, case .entry(let id, _) = subject { aboutID = id.rawValue }
        let s = WorkSession(record: SessionRecord(title: title ?? subject?.title ?? "New session", project: p,
                                                  workingDirectory: cwd.path, role: role, parentID: parentID,
                                                  model: model, about: aboutID, space: space))
        s.subject = subject
        s.attached = attached && s.space == .plan
        s.keeping = SessionKeeping.initial(role: s.role, parentID: s.parentID, shown: show || s.attached, about: aboutID)
        if incognito, s.parentID == nil, s.role != .overseer {
            s.keeping = .incognito
            s.keepingNote = SessionKeeping.incognitoNote
        }
        s.ask = ask
        wire(s)
        list.insert(s, at: 0)
        if show { self.show(s) }
        if let strategy {
            s.strategy = strategy.slug
            s.strategyOffered = true
            if strategy.spawns, s.role == .solo {
                s.role = .lead
                s.space = .build
            }
            let first = message ?? ""
            send(strategy.message + (first.isEmpty ? "" : "\n\n## The task\n\n" + first), in: s,
                 display: (display ?? (first.isEmpty ? nil : first)).map { "\($0)\n\nStrategy: \(strategy.title)" } ?? "Strategy: \(strategy.title)")
        } else if let message {
            send(message, in: s, display: display, spoken: spoken, from: from)
        }
        return s
    }

    public func show(_ s: WorkSession) {
        if let onShow { onShow(s) } else { try? engine.platform.presenter?.show(screen: "session", id: s.id) }
    }

    /// `attachments` go with the message as pictures (images) and paths; `listed: true` means `text` already
    /// lists them (sending a message again). `spoken`: said out loud, and the reply is read aloud. `from`: who sent
    /// it when it isn't the user (`ChatSender`'s labels). While the session works, the message shows at once and
    /// waits: everything sent meanwhile goes to Claude together when the turn ends, so nothing runs in parallel.
    public func send(_ text: String, in s: WorkSession, display: String? = nil, attachments files: [Attachment] = [],
                     listed: Bool = false, spoken: Bool = false, from: String? = nil) {
        send(text, in: s, display: display, attachments: files, listed: listed, spoken: spoken, from: from, shown: false)
    }

    private func send(_ text: String, in s: WorkSession, display: String?, attachments files: [Attachment], listed: Bool,
                      spoken: Bool, from: String?, shown alreadyShown: Bool) {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !files.isEmpty else { return }
        if s.background != nil {
            s.chat.items.append(.init(role: .status, text: Self.backgroundNote(s)))
            onSent?(s, [])
            remoteChanged(s)
            return
        }
        if ChatSender.isTheUser(from), !trimmed.hasPrefix("[From ") {
            settleOverviewAsk(s, answer: display ?? trimmed)
            settleQuestions(around: s)
        }
        if let limit = engine.usage.limit {
            // Nothing gets through until the limit resets; then it goes out after the session carries on.
            s.inbox.append((spoken ? SpokenReply.message(text) : text, display ?? trimmed))
            s.limitStopped = true
            s.chat.note("Waits for \(Brain.name)'s limit to reset at \(ClaudeLimit.when(limit.resetsAt ?? limit.resumeAt)), then goes out by itself: \(display ?? trimmed)")
            save()
            remoteChanged(s)
            return
        }
        if !alreadyShown, s.chat.isRunning, s.chat.isBusy {
            let shown = display ?? trimmed
            let item = ClaudeChat.Item(role: .user, text: shown, attachments: files, from: from, spoken: spoken)
            s.chat.items.append(item)
            s.queued.append(.init(itemID: item.id, message: .init(text: text, spoken: spoken), display: shown, attachments: files, from: from))
            s.updated = Date()
            onSent?(s, files)
            save()
            remoteChanged(s)
            return
        }
        s.limitStopped = false
        s.held = false
        if s.space == .plan, s.archived == true {
            s.archived = nil
            s.archivedAt = nil
        }
        let fresh = !s.chat.isRunning
        // Claude keeps no transcript of a session that ran incognito: a new process is told what was said.
        let forgotten = fresh && s.transcriptMissing
        let earlier = s.chat.items.map { (role: $0.role.rawValue, text: $0.text) }
        if fresh, !startProcess(for: s) { return }
        var message = spoken ? SpokenReply.message(trimmed) : trimmed
        if !s.queued.isEmpty, !alreadyShown {
            // Claude stopped before it got to them: they go now, with this one.
            let waiting = s.queued
            s.queued = []
            message = QueuedMessages.combine(waiting.map(\.message) + [.init(text: trimmed, spoken: spoken)])
        }
        if forgotten, let recap = IncognitoRecap.text(earlier) { message = recap + message }
        if let subject = s.subject {
            let context = subject.context.replacingOccurrences(of: "This question is about", with: "This session is about")
            message = "\(context)\n\n\(message)"
            s.subject = nil
        }
        if let setup = s.pendingSetup {
            message = "\(setup)\n\n## The task\n\n\(message)"
            s.pendingSetup = nil
        }
        if let note = s.keepingNote {
            message = "(\(note))\n\n\(message)"
            s.keepingNote = nil
        }
        if let old = s.withdrawn {
            let quoted = old.count > 200 ? String(old.prefix(197)) + "…" : old
            message = "(I stopped you and took back my previous message, “\(quoted)”. Don't act on it.)\n\n\(message)"
            s.withdrawn = nil
        }
        var images: [ImageBlock] = []
        var inline: Set<String> = []
        for a in files where a.isImage && images.count < AttachmentPrompt.maxInlineImages {
            if let block = ImageBlock.make(from: a.url) {
                images.append(block)
                inline.insert(a.path)
            }
        }
        if !files.isEmpty, !listed { message = AttachmentPrompt.text(message, attachments: files, inline: inline) }
        if trimmed.isEmpty { trimmed = files.count == 1 ? files[0].name : "\(files.count) files" }
        if s.chat.items.filter({ $0.role == .user }).isEmpty, s.title == "New session" {
            let first = (display ?? trimmed).components(separatedBy: "\n")[0]
            s.title = first.count > 60 ? String(first.prefix(57)) + "…" : first
        }
        if !alreadyShown { onSent?(s, files) }
        s.keeping = SessionKeeping.afterMessage(s.keeping)
        s.updated = Date()
        let shown = display ?? (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !files.isEmpty ? "" : trimmed)
        if alreadyShown {
            s.chat.send(message, tag: UUID().uuidString, show: false, hideReply: false, images: images)
        } else {
            s.chat.send(message, tag: UUID().uuidString, display: shown, attachments: files, images: images, from: from, spoken: spoken)
        }
        save()
        remoteChanged(s)
    }

    /// The turn ended: what the user sent meanwhile goes now, as one turn.
    private func sendQueued(_ s: WorkSession) {
        let waiting = s.queued
        s.queued = []
        guard !waiting.isEmpty else { return }
        let files = waiting.flatMap(\.attachments)
        send(QueuedMessages.combine(waiting.map(\.message)), in: s, display: nil, attachments: files, listed: false, spoken: false,
             from: nil, shown: true)
    }

    @discardableResult
    private func startProcess(for s: WorkSession) -> Bool {
        let resume = s.claudeSessionID != nil && !s.transcriptMissing
        let sid = resume ? s.claudeSessionID ?? "" : UUID().uuidString.lowercased()
        let root = engine.rootURL
        let title = s.project.flatMap { engine.index.project($0)?.title }
        let lead = s.parentID.flatMap { id in list.first { $0.id == id } }
        let prompt = s.role == .overseer
            ? ClaudeModes.overseer(kbRoot: root.path, project: s.project, projectTitle: title)
            : ClaudeModes.session(project: s.project, projectTitle: title, kbRoot: root.path) + "\n"
                + ClaudeModes.crew(role: s.role, sessionID: s.id, leadTitle: lead?.title, leadID: lead?.id, project: s.project,
                                   about: s.about)
                + (s.space == .build ? engine.testingNote(s.project) : "")
                + (s.isAssistant ? "\n" + ClaudeModes.assistant : "")
        let tools = (s.role == .overseer ? Self.sessionTools : Self.buildTools) + s.extraTools
            + (s.isAssistant ? MCPActions.allowedTools : [])
        let model = s.model.flatMap { $0.isEmpty ? nil : $0 } ?? engine.model(for: .work)
        guard var launch = engine.launch(prompt: prompt, sessionID: sid, resume: resume, model: model, cwd: s.workingDirectory,
                                         tools: tools) else {
            engine.report(engine.claudeMissingExplanation, error: true)
            return false
        }
        launch.disallowedTools = ["AskUserQuestion"]
        if s.isIncognito { launch.persist = false }
        if s.isAssistant { launch.mcpConfig = mcpConfig() }
        if s.role != .overseer, let scope = s.project, engine.index.project(scope) != nil {
            launch.environment["KB_SCOPE"] = scope
            let start = s.workingDirectory.standardizedFileURL
            launch.additionalDirectories = ScopeRepositories.of(scope, in: engine.index).all.compactMap(\.checkout)
                .filter { start != $0.standardizedFileURL && !start.path.hasPrefix($0.standardizedFileURL.path + "/") }
        }
        launch.environment["KB_SESSION_ID"] = s.id
        launch.environment["KB_CREW_DIR"] = crewDirectory.path
        do { try s.chat.start(launch, mode: "session") } catch {
            engine.report("Could not start claude: \(error.localizedDescription)", error: true)
            return false
        }
        s.claudeSessionID = sid
        s.transcriptMissing = s.isIncognito
        s.chat.send(ClaudeModes.warmup, tag: "connect", show: false)
        return true
    }

    func wire(_ s: WorkSession) {
        s.chat.onEvent = { [weak self, weak s] event in
            guard let self, let s else { return }
            self.remoteChanged(s)
            switch event {
            case .sessionStarted(let id):
                s.claudeSessionID = id
            case .limited:
                s.limitStopped = true
            case .turnResult(_, let isError, let tag):
                s.updated = Date()
                s.stateSince = Date()
                self.save()
                self.crewChanged()
                if s.limitStopped, isError {
                    // It carries on, with what waits in its inbox, once the limit resets (`resumeAfterLimit`).
                } else if !s.queued.isEmpty, !s.chat.isBusy {
                    self.sendQueued(s)
                } else if !s.inbox.isEmpty, !s.chat.isBusy {
                    let next = s.inbox.removeFirst()
                    self.send(next.text, in: s, display: next.display)
                } else if s.stopAfterTurn, !s.chat.isBusy {
                    s.stopAfterTurn = false
                    s.chat.stop()
                } else if !isError, !s.chat.isBusy {
                    self.askForOptions(in: s, turnTag: tag)
                    if let afterTurn = self.afterTurn { afterTurn(s) } else { self.engine.tests.afterTurn(s) }
                }
            case .turnStarted:
                s.stateSince = Date()
                self.crewChanged()
            case .exited:
                if !s.queued.isEmpty {
                    s.chat.note("\(Brain.name) stopped before it got to the messages that were waiting; they go with your next message.")
                }
                self.crewChanged()
            default:
                break
            }
        }
    }

    /// A reply that ends with a bare question doesn't count as waiting on the user; the session is asked once to put
    /// the question as options when it is for the user.
    private func askForOptions(in s: WorkSession, turnTag: String?) {
        guard let last = s.chat.items.last(where: { $0.role == .assistant || $0.role == .user }), last.role == .assistant,
              OpenQuestion.shouldAsk(reply: last.text, turnTag: turnTag, alreadyAsked: s.openQuestionAsked == last.id),
              let question = OpenQuestion.of(last.text) else { return }
        s.openQuestionAsked = last.id
        s.chat.note(OpenQuestion.status)
        s.chat.send(OpenQuestion.request(question), tag: "\(OpenQuestion.tagPrefix)-\(UUID().uuidString)", show: false,
                    hideReply: false)
    }

    /// Tells the phones and desktop shells a session changed, so they fetch what's new with `session.get` and `since`.
    func remoteChanged(_ s: WorkSession) {
        engine.sessionVoiceChanged(s)
        let remote = engine.remote
        if remote.isRunning { remote.sessionStateChanged(id: s.id, title: s.title, state: s.crewState.rawValue) }
        if !remote.connected.isEmpty || !remote.desktops.isEmpty {
            remote.broadcast("session.changed", ["id": .string(s.id), "count": .number(Double(s.chat.items.count)),
                                                 "busy": .bool(s.chat.isBusy), "state": .string(s.crewState.rawValue)])
        }
        if !remote.desktops.isEmpty { engine.needsYouChanged() }
        let state = s.crewState
        if state.needsUser, !waitingNotified.contains(s.id) {
            waitingNotified.insert(s.id)
            engine.platform.notifier?.notify(title: s.title, body: state == .blocked ? "It needs your permission to go on." : "It's waiting for your answer.",
                                             action: "session:\(s.id)")
        } else if !state.needsUser {
            waitingNotified.remove(s.id)
        }
    }

    /// After a usage limit resets: every session it stopped carries on where it was, with its last message when that
    /// never got an answer. A session a factory's pause holds waits for the factory to resume it.
    public func resumeAfterLimit() {
        loadIfNeeded()
        var resumed = false
        for s in list where s.limitStopped && !s.held && !sessionArchived(s) {
            s.limitStopped = false
            resumed = true
            if s.chat.isBusy { continue }
            let last = s.chat.lastShown.map { $0.display.count > 300 ? String($0.display.prefix(297)) + "…" : $0.display }
            send(ClaudeModes.limitReset(lastMessage: last), in: s, display: "Carry on: \(Brain.name)'s limit has reset", from: ChatSender.app)
        }
        if resumed {
            save()
            crewChanged()
        }
    }

    /// Takes back a message: Claude stops if it had started on it. Returns the text and files to put back in the
    /// input box.
    public func cancelMessage(_ item: ClaudeChat.Item, in s: WorkSession) -> (text: String, attachments: [Attachment])? {
        if let i = s.queued.firstIndex(where: { $0.itemID == item.id }) {
            let q = s.queued.remove(at: i)
            s.chat.items.removeAll { $0.id == item.id }
            save()
            remoteChanged(s)
            return (q.display, q.attachments)
        }
        guard let taken = s.chat.cancel(item) else { return nil }
        if taken.reachedClaude { s.withdrawn = taken.text }
        save()
        return (taken.text, item.attachments)
    }

    /// The last message the user can still take back: waiting for the turn to end, or sent and not started on yet.
    public func lastTakeBack(in s: WorkSession) -> ClaudeChat.Item? {
        s.chat.items.last { item in
            item.role == .user && item.sender == nil
                && (s.queued.contains { $0.itemID == item.id } || item.tag.map(s.chat.pendingTags.contains) == true)
        }
    }

    /// Sends the message whose turn failed again, exactly as it went the first time.
    public func retryLast(in s: WorkSession) {
        guard let last = s.chat.takeRetry() else { return }
        send(last.text, in: s, display: last.display, attachments: last.attachments, listed: true)
    }

    /// Allows what Claude was refused in the last turn, for this session, and asks it to try again.
    public func allowDenied(in s: WorkSession) {
        let patterns = s.chat.denials.map(Self.allowPattern)
        guard !patterns.isEmpty else { return }
        s.extraTools = Array(Set(s.extraTools + patterns)).sorted()
        s.chat.stop()
        send("I allowed \(patterns.joined(separator: ", ")) for this session. Try again.", in: s)
    }

    /// `Bash(npm run build)` → `Bash(npm:*)`; any other tool → the tool itself.
    public static func allowPattern(_ denial: String) -> String {
        guard let open = denial.firstIndex(of: "(") else { return denial }
        let name = String(denial[..<open])
        guard name == "Bash" else { return name }
        let inner = denial[denial.index(after: open)...].dropLast()
        let first = inner.split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty ? "Bash" : "Bash(\(first):*)"
    }

    public func stop(_ s: WorkSession) {
        if s.background != nil { return stopBackground(s) }
        s.chat.stop()
        s.inbox = []
        s.held = true
        let dropped = s.queued.count
        s.queued = []
        s.chat.items.append(.init(role: .status, text: "Stopped. Send a message to continue where it left off."
            + (dropped == 0 ? "" : dropped == 1 ? " The message that was waiting wasn't sent." : " The \(dropped) messages that were waiting weren't sent.")))
        crewChanged()
        remoteChanged(s)
    }

    /// Stops a session where it is for a factory's pause, keeping the messages waiting for it. Returns whether it
    /// was in the middle of a turn.
    @discardableResult
    public func hold(_ s: WorkSession, note: String) -> Bool {
        let working = s.chat.isBusy
        if working || s.chat.isRunning { s.chat.stop() }
        s.held = true
        if working { s.chat.items.append(.init(role: .status, text: note)) }
        crewChanged()
        return working
    }

    /// Lets a held session take messages again; the first waiting one is sent now.
    public func release(_ s: WorkSession) {
        guard s.held else { return }
        s.held = false
        if !s.chat.isBusy, !s.inbox.isEmpty {
            let next = s.inbox.removeFirst()
            send(next.text, in: s, display: next.display)
        }
    }

    /// Starts Claude again on the same conversation, so tools that dropped out (a claude.ai connector such as Claude
    /// Docs or Microsoft 365) connect again, and tells it so it can carry on.
    public func reconnect(_ s: WorkSession) {
        guard !s.chat.isBusy else { return }
        s.chat.stop()
        send("I restarted you so your tools connect again, the claude.ai connectors included. Check that the ones you were missing are there now (load them with ToolSearch), then carry on with what you were waiting for.",
             in: s, display: "Reconnect tools")
    }

    /// The user turns incognito on or off, or saves an incognito session after all. Before anything is written the
    /// switch goes either way and the session is told nothing; after, it hears of the change with the next message.
    public func setKeeping(_ s: WorkSession, _ k: SessionKeeping) {
        guard s.keeping != k else { return }
        let was = s.keeping
        let written = s.chat.items.contains { $0.role == .user }
        s.keeping = !written && k == .saved ? .undecided : k
        if k == .incognito {
            s.keepingNote = SessionKeeping.incognitoNote
        } else if was == .incognito {
            s.keepingNote = written ? SessionKeeping.savedNote : nil
        }
        save()
        crewChanged()
    }

    /// Where pages shared from the app's browsers are saved for sessions to read.
    public static var capturesFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("KB/captures")
    }

    /// Saves a page the user opened where they are signed in (`browser` says where) and tells the session where its
    /// text is. Returns the file.
    @discardableResult
    public func share(_ page: PageCapture, in s: WorkSession, browser: String) throws -> URL {
        let folder = Self.capturesFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(page.fileName)
        try page.fileBody.write(to: file, atomically: true, encoding: .utf8)
        let message = page.message(path: file.path, browser: browser)
        if s.role == .overseer { askOverseer(message, to: s) } else { send(message, in: s, display: page.display) }
        return file
    }

    /// A conversation from Ask Mindmill the user keeps: it leaves Questions and lists with the work in `space`.
    public func file(_ s: WorkSession, in space: SessionSpace) {
        s.ask = false
        if s.space != space {
            s.space = space
            if space == .build, s.isAssistant { s.about = nil }
        }
        s.updated = Date()
        save()
        crewChanged()
        remoteChanged(s)
    }

    /// Where a conversation from Ask Mindmill most likely belongs (`AskFiling`).
    public func filingGuess(_ s: WorkSession) -> SessionSpace {
        let items = s.chat.items
        return AskFiling.guess(said: items.filter { $0.role == .user }.map(\.text),
                               replies: items.filter { $0.role == .assistant }.map(\.text),
                               tools: items.filter { $0.role == .tool }.map { String($0.text.prefix { $0 != "\t" }) })
    }

    /// The user doesn't want the session they just started: it goes, with what Claude Code kept of it.
    public func abandon(_ s: WorkSession) {
        s.chat.stop()
        forgetTranscript(s)
        delete(s)
    }

    public func delete(_ s: WorkSession) {
        s.chat.stop()
        if s.isIncognito { forgetTranscript(s) }
        for m in list where m.parentID == s.id {
            m.parentID = nil
            m.role = .solo
        }
        list.removeAll { $0.id == s.id }
        onDeleted?(s)
        save()
        crewChanged()
    }

    // MARK: The assistant

    /// The most recent assistant session (in `scope` when given), or a new one when there is none or `new` is set.
    public func assistant(scope: String? = nil, new: Bool = false) async -> (session: WorkSession, created: Bool) {
        loadIfNeeded()
        await prepareActionEndpoint()
        let wanted = scope.flatMap { engine.index.project($0) != nil ? $0 : nil }
        if !new, let r = SessionRecord.latestAssistant(list.map(\.record), scope: wanted), let s = session(r.id) {
            return (s, false)
        }
        let s = newSession(title: "Assistant", project: wanted ?? engine.scope, about: SessionRecord.assistantAbout, show: false,
                           space: .plan)
        return (s, true)
    }

    // MARK: Lists

    /// The overview session of the project chosen in the app (each project has its own, and one covers every project).
    public var overseer: WorkSession? { overseer(scope: overviewScope(engine.scope)) }

    public func overseer(scope: String?) -> WorkSession? { list.first { $0.role == .overseer && $0.project == scope } }

    /// The project an overview session covers when `scope` is chosen: none when the scope shows every project.
    public func overviewScope(_ scope: String?) -> String? {
        guard let scope, engine.index.project(scope) != nil, engine.index.visibleScopes(scope) != nil else { return nil }
        return scope
    }

    /// Whether the overview session `o` follows `s`: it is in `o`'s project, or `o` covers every project.
    public func covers(_ o: WorkSession, _ s: WorkSession) -> Bool {
        guard let p = o.project, let visible = engine.index.visibleScopes(p) else { return true }
        return s.project.map(visible.contains) ?? false
    }

    /// The overview session `s` reports to: its project's (the closest one), else the one over every project.
    public func overseer(of s: WorkSession) -> WorkSession? {
        let mine = list.filter { $0.role == .overseer && $0.project != nil && covers($0, s) }
        return mine.first { $0.project == s.project } ?? mine.first ?? overseer(scope: nil)
    }
    /// Build mode's sessions.
    public var buildSessions: [WorkSession] { list.filter { $0.space == .build && !$0.isEmptyDraft } }

    /// Quick Start: a session in Build with no title, brief or strategy. It shows in the list once something is written
    /// in it, titled from its first message, and goes away if nothing is (`discardIfEmpty`).
    @discardableResult
    public func startQuick(project: String?, incognito: Bool = false) -> WorkSession {
        let s = newSession(project: project, role: .solo, space: .build, incognito: incognito)
        s.quickDraft = true
        crewChanged()
        return s
    }

    /// A Quick Start session left without anything written in it.
    public func discardIfEmpty(_ s: WorkSession) {
        guard s.isEmptyDraft else { return }
        delete(s)
    }
    /// Plan → Sessions: Plan sessions that something was written in, without those kept with their item.
    public var planSessions: [WorkSession] {
        list.filter { $0.space == .plan && $0.role != .overseer && !$0.attached && !$0.isEmptyDraft }.sorted { $0.updated > $1.updated }
    }

    /// The conversation kept with an item (`about`), the latest when there are several.
    public func attachedSession(about: String) -> WorkSession? {
        list.filter { $0.attached && $0.about == about }.max { $0.updated < $1.updated }
    }

    /// A conversation kept with its item also lists with the Plan sessions from now on.
    public func addToPlanSessions(_ s: WorkSession) {
        guard s.attached else { return }
        s.attached = false
        save()
        crewChanged()
    }
    public var buildSessionsNeedingUser: [WorkSession] {
        buildSessions.filter { $0.role != .overseer && $0.crewState.needsUser }
    }

    /// Whether `s` belongs to the project chosen in the app (every session when it shows every project).
    public func inChosenScope(_ s: WorkSession) -> Bool {
        guard let visible = engine.index.visibleScopes(engine.scope) else { return true }
        return s.project.map(visible.contains) ?? false
    }
    public var leads: [WorkSession] { buildSessions.filter { $0.role == .lead && !isArchived($0) }.sorted { $0.created < $1.created } }

    /// Build's list: leads and single sessions together, newest first; members sit under their lead. Questions
    /// (sessions started with Ask Mindmill or a question) have their own list.
    public var topLevelBuildSessions: [WorkSession] {
        let leadIDs = Set(leads.map(\.id))
        let cutoff = Date().addingTimeInterval(-14 * 86_400)
        return buildSessions.filter { s in
            !s.ask && !isArchived(s) && (s.role == .lead || ((s.role == .solo || (s.role == .member && !leadIDs.contains(s.parentID ?? "")))
                                && (s.chat.isRunning || s.updated > cutoff)))
        }.sorted { $0.created > $1.created }
    }

    /// Build's questions: sessions started with Ask Mindmill or a question, most recently used first.
    public var questionBuildSessions: [WorkSession] {
        buildSessions.filter { $0.ask && $0.role != .overseer && !isArchived($0) }.sorted { $0.updated > $1.updated }
    }

    public func members(of lead: WorkSession) -> [WorkSession] {
        list.filter { $0.role == .member && $0.parentID == lead.id }.sorted { $0.created < $1.created }
    }

    /// Sessions in no crew: recent ones, and any that are running.
    public var otherSessions: [WorkSession] {
        let leadIDs = Set(leads.map(\.id))
        let cutoff = Date().addingTimeInterval(-3 * 86_400)
        return buildSessions.filter { s in
            !s.ask && !isArchived(s) && (s.role == .solo || (s.role == .member && !leadIDs.contains(s.parentID ?? "")))
                && (s.chat.isRunning || s.updated > cutoff)
        }.sorted { $0.updated > $1.updated }
    }

    /// Sessions working on a KB entry, for Plan mode's "in Build" marks.
    public func sessions(about id: EntryID) -> [WorkSession] {
        buildSessions.filter { $0.about == id.rawValue && $0.role != .overseer }
    }

    public func sessions(forKey key: String) -> [WorkSession] {
        buildSessions.filter { $0.about == key }.sorted { $0.updated > $1.updated }
    }

    /// The Plan session that created this work item, for "Planned in" on its Build session.
    public func planSession(creating item: Int) -> WorkSession? {
        planSessions.first { $0.createdItems.contains(item) }
    }
}

extension SessionHub {
    /// Incognito sessions leave nothing behind when Mindmill closes: they were never saved, and this deletes what
    /// Claude Code kept of their conversations.
    public func forgetIncognito() {
        for s in list where s.isIncognito {
            s.chat.stop()
            forgetTranscript(s)
        }
    }

    /// Where Claude Code keeps the session's conversation, when it still does.
    func transcriptFile(_ s: WorkSession) -> URL? {
        guard let sid = s.claudeSessionID, !sid.isEmpty, !sid.contains("/") else { return nil }
        let fm = FileManager.default
        let projects = claudeProjects
        for dir in (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? [] {
            let file = dir.appendingPathComponent(sid + ".jsonl")
            if fm.fileExists(atPath: file.path) { return file }
        }
        return nil
    }

    /// How an archived session would come back (`SessionRestore`).
    public func restoreWay(_ s: WorkSession) -> SessionRestore {
        if s.chat.isRunning { return .resume }
        let messages = s.chat.items.filter { $0.role == .user || $0.role == .assistant }.count
        return SessionRestore.of(hasTranscript: transcriptFile(s) != nil, claudeSessionID: s.claudeSessionID, messages: messages)
    }

    /// Brings an archived session back, to carry on with: false when nothing of it is left, and then it is deleted.
    /// When Claude Code no longer has its conversation, the next message starts a new one with what was said.
    @discardableResult
    public func restore(_ s: WorkSession) -> Bool {
        switch restoreWay(s) {
        case .gone:
            delete(s)
            return false
        case .reseed:
            let said = s.chat.items.filter { $0.role == .user || $0.role == .assistant }.map { (role: $0.role.rawValue, text: $0.text) }
            s.claudeSessionID = nil
            s.pendingSetup = [SessionRestore.recap(said), s.pendingSetup].compactMap { $0 }.joined(separator: "\n\n")
        case .resume:
            break
        }
        setArchived(s, false)
        crewChanged()
        return true
    }

    /// Deletes archived sessions kept longer than the user's setting, and archived ones that can't come back.
    /// Sessions that live with their entry (research, notes) stay as long as it does.
    public func cleanUpArchive(now: Date = Date()) {
        loadIfNeeded()
        let days = ArchiveCleanup.days(defaults)
        var removed = false
        for s in list where s.role != .overseer && !s.keptWithItsEntry && !s.chat.isRunning && sessionArchived(s) {
            if s.role == .member, let lead = s.parentID.flatMap({ session($0) }), sessionArchived(lead) { continue }
            let since = s.archivedAt ?? doneSince?[s.id] ?? s.updated
            if ArchiveCleanup.expired(since: since, days: days, now: now) || restoreWay(s) == .gone {
                for m in members(of: s) { list.removeAll { $0.id == m.id } }
                list.removeAll { $0.id == s.id }
                onDeleted?(s)
                removed = true
            }
        }
        if removed {
            save()
            crewChanged()
        }
    }

    func forgetTranscript(_ s: WorkSession) {
        guard let sid = s.claudeSessionID, !sid.isEmpty, !sid.contains("/") else { return }
        let fm = FileManager.default
        let projects = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        for dir in (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? [] {
            let file = dir.appendingPathComponent(sid + ".jsonl")
            if fm.fileExists(atPath: file.path) { try? fm.removeItem(at: file) }
        }
    }
}
