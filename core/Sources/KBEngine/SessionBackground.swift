import Foundation
import KBCore

/// Claude Code background sessions a Mindmill session started itself (a project's skill running `claude --bg`): they
/// show under it as its crew, with their transcripts and state, while Claude Code runs them. Mindmill doesn't write
/// to them: their lead does, and the user can open one in a terminal.
extension SessionHub {
    /// A session's command started background sessions: look for them for a few minutes.
    func expectBackground(from lead: String, names: [String], resumes: [String] = []) {
        guard let s = session(lead) else { return }
        backgroundSpawns.append(BackgroundSpawn(lead: s.id, names: names, at: Date(), resumes: resumes))
        backgroundChecked = .distantPast
    }

    var backgroundMembers: [WorkSession] { list.filter { $0.background != nil } }

    /// On the crew tick: every few seconds while one is expected or one is still alive, read `claude agents` and the
    /// transcripts.
    func followBackground(now: Date = Date()) {
        guard engine.claudeExecutable != nil else { return }
        loadIfNeeded()
        backgroundSpawns.removeAll { !$0.anyTime && now.timeIntervalSince($0.at) > BackgroundSpawn.window }
        noteBackgroundCommands(now: now)
        let alive = backgroundMembers.contains { $0.backgroundState != .stopped }
        let unread = backgroundChecked == .distantPast && !backgroundMembers.isEmpty
        let expected = backgroundSpawns.contains { !$0.anyTime }
        guard expected || alive || unread || backgroundSpawns.contains(where: \.anyTime), !backgroundChecking,
              now.timeIntervalSince(backgroundChecked) > (expected ? 3 : 8) else { return }
        backgroundChecking = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let r = await engine.runClaudeCLI(["agents", "--json", "--all"])
            backgroundChecking = false
            guard let r, r.status == 0 else { return }
            backgroundChecked = Date()
            update(with: BackgroundSession.parse(Data(r.stdout.utf8)))
        }
    }

    /// The `claude --bg` commands Build sessions ran (whether or not the hook saw them, and before Mindmill last
    /// started): the sessions they started or woke are theirs whenever they show up. Sessions quiet for a day are let go.
    func noteBackgroundCommands(now: Date) {
        backgroundSpawns.removeAll { sp in sp.anyTime && (session(sp.lead).map { now.timeIntervalSince($0.updated) > 86_400 } ?? true) }
        for s in list where s.background == nil && s.space == .build && now.timeIntervalSince(s.updated) < 86_400 {
            let seen = backgroundScanned[s.id] ?? 0
            guard s.chat.items.count != seen else { continue }
            backgroundScanned[s.id] = s.chat.items.count
            let fresh = s.chat.items.count > seen ? Array(s.chat.items[seen...]) : s.chat.items
            let commands = fresh.filter { $0.role == .tool && $0.text.hasPrefix("Bash\t") }.map(\.text)
            guard var sp = BackgroundSpawn.fromCommands(commands, lead: s.id) else { continue }
            if let i = backgroundSpawns.firstIndex(where: { $0.anyTime && $0.lead == s.id }) {
                sp.names = Array(Set(sp.names + backgroundSpawns[i].names)).sorted()
                sp.resumes = Array(Set(sp.resumes + backgroundSpawns[i].resumes)).sorted()
                backgroundSpawns[i] = sp
            } else {
                backgroundSpawns.append(sp)
            }
        }
    }

    func update(with running: [BackgroundSession]) {
        var changed = false
        let known = Set(list.compactMap { $0.background == nil ? nil : $0.claudeSessionID })
        for (leadID, b) in BackgroundSpawn.adopt(backgroundSpawns, sessions: running, known: known) {
            guard let lead = session(leadID) else { continue }
            adoptBackground(b, under: lead)
            changed = true
        }
        for s in backgroundMembers {
            let b = running.first { $0.sessionID == s.claudeSessionID }
            let state = b.map { BackgroundSession.crewState($0.state) } ?? .stopped
            if state != s.backgroundState {
                s.backgroundState = state
                s.stateSince = Date()
                changed = true
            }
            if readTranscript(s) { changed = true }
            if state == .blocked { readPrompt(s) } else if s.backgroundPrompt != nil {
                s.backgroundPrompt = nil
                changed = true
            }
        }
        if changed {
            save()
            crewChanged()
            for s in backgroundMembers { remoteChanged(s) }
        }
    }

    private func adoptBackground(_ b: BackgroundSession, under lead: WorkSession) {
        if lead.role == .solo {
            lead.role = .lead
            lead.space = .build
        }
        let title = b.name.isEmpty ? "Background session \(b.id)" : b.name
        let record = SessionRecord(title: title, project: lead.project, claudeSessionID: b.sessionID,
                                   workingDirectory: b.cwd.isEmpty ? lead.workingDirectory.path : b.cwd,
                                   created: b.startedAt, role: .member, parentID: lead.id, about: lead.about, space: .build,
                                   background: BackgroundRun(id: b.id, name: b.name))
        let s = WorkSession(record: record)
        s.backgroundState = BackgroundSession.crewState(b.state)
        list.insert(s, at: 0)
        _ = readTranscript(s)
        engine.report("“\(lead.title)” started “\(title)” in Claude Code; it shows under it.")
    }

    /// Reads what was added to its transcript since the last read; true when there was something.
    @discardableResult
    func readTranscript(_ s: WorkSession) -> Bool {
        guard let file = transcriptFile(s), let h = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        if size < s.transcriptRead { s.transcriptRead = 0 }
        guard size > s.transcriptRead else { return false }
        try? h.seek(toOffset: s.transcriptRead)
        guard let data = try? h.readToEnd(), let lastNewline = data.lastIndex(of: UInt8(ascii: "\n")) else { return false }
        let whole = data[data.startIndex...lastNewline]
        s.transcriptRead += UInt64(whole.count)
        let lines = String(decoding: whole, as: UTF8.self).split(separator: "\n").map(String.init)
        let entries = ClaudeTranscript.entries(lines)
        guard !entries.isEmpty else { return false }
        for e in entries {
            let role: ClaudeChat.Role = e.role == .user ? .user : e.role == .assistant ? .assistant : .tool
            s.chat.items.append(.init(role: role, text: e.text, at: e.at))
        }
        s.updated = entries.last?.at ?? Date()
        return true
    }

    /// What a blocked background session asks, from the end of `claude logs`.
    func readPrompt(_ s: WorkSession) {
        guard let b = s.background, !s.promptReading else { return }
        s.promptReading = true
        Task { @MainActor [weak self] in
            let r = await self?.engine.runClaudeCLI(["logs", b.id])
            s.promptReading = false
            guard let self, let r, r.status == 0 else { return }
            let prompt = BackgroundPrompt.parse(logs: r.stdout)
            guard prompt != s.backgroundPrompt, s.backgroundState == .blocked else { return }
            s.backgroundPrompt = prompt
            crewChanged()
            remoteChanged(s)
        }
    }

    /// Answers what a background session waits for with one of its choices: Mindmill presses the keys in it.
    public func answerBackground(_ s: WorkSession, option: Int) async throws {
        guard let b = s.background, let p = s.backgroundPrompt, p.options.indices.contains(option) else { return }
        var args = ["crew", "press", b.id] + p.keys(for: option)
        if let exe = engine.claudeExecutable { args += ["--claude", exe.path] }
        s.backgroundPrompt = nil
        remoteChanged(s)
        s.chat.items.append(.init(role: .status, text: "Answered in Claude Code: \(p.options[option])"))
        _ = try await engine.cli.run(args)
        backgroundChecked = .distantPast
    }

    /// Stops a background session in Claude Code; its conversation stays.
    func stopBackground(_ s: WorkSession) {
        guard let b = s.background else { return }
        Task { @MainActor [weak self] in
            _ = await self?.engine.runClaudeCLI(["stop", b.id])
            self?.backgroundChecked = .distantPast
        }
    }

    static func backgroundNote(_ s: WorkSession) -> String {
        "Claude Code runs this session in the background, and its lead talks to it. To write to it yourself, open it in a terminal with `\(s.background?.attachCommand ?? "claude attach")`."
    }
}

extension SessionHub {
    /// The user's answer to a session's `kb crew trust`: trusted, the session hears it and goes on.
    public func answerTrust(_ s: WorkSession, trust: Bool) throws {
        guard let ask = s.trustAsk else { return }
        if trust { try trustFolders(ask.folders) }
        s.trustAsk = nil
        save()
        crewChanged()
        remoteChanged(s)
        deliver(trust
                ? "The user trusted these folders in Claude Code: \(ask.folders.joined(separator: ", ")). `claude --bg` works there now; go on."
                : "The user didn't trust \(ask.folders.joined(separator: ", ")) in Claude Code. Don't start sessions there; say what that leaves undone.",
                to: s, from: ChatSender.app)
    }
}
