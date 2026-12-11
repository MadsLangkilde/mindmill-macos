import Foundation

/// A Claude Code background session (`claude --bg`), as `claude agents --json --all` lists it. A project's own skill
/// can start these from a Mindmill session (a twin run starting its platform sessions); Mindmill shows them under
/// that session, as its crew, without running them itself.
public struct BackgroundSession: Equatable, Sendable {
    /// The short id `claude attach`, `logs` and `stop` take.
    public var id: String
    public var sessionID: String
    public var cwd: String
    public var name: String
    public var state: String
    public var startedAt: Date

    public init(id: String, sessionID: String, cwd: String, name: String, state: String, startedAt: Date) {
        self.id = id
        self.sessionID = sessionID
        self.cwd = cwd
        self.name = name
        self.state = state
        self.startedAt = startedAt
    }

    /// The background sessions in `claude agents --json --all`'s output; interactive ones are left out.
    public static func parse(_ data: Data) -> [BackgroundSession] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { o in
            guard (o["kind"] as? String) == "background", let id = o["id"] as? String, let sid = o["sessionId"] as? String else { return nil }
            let started = (o["startedAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } ?? .distantPast
            return BackgroundSession(id: id, sessionID: sid, cwd: o["cwd"] as? String ?? "", name: o["name"] as? String ?? "",
                                     state: (o["state"] as? String) ?? (o["status"] as? String) ?? "", startedAt: started)
        }
    }

    /// What Mindmill shows for its state. `blocked` waits for the user in Claude Code (a permission, a question).
    public static func crewState(_ raw: String) -> CrewSessionState {
        switch raw.lowercased() {
        case "working", "running", "busy", "starting": return .working
        case "blocked", "waiting", "needs_input", "permission": return .blocked
        case "idle": return .idle
        default: return .stopped
        }
    }
}

/// A session Mindmill shows but Claude Code runs in the background: the short id its commands take, and its name.
public struct BackgroundRun: Codable, Equatable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// Opens it in a terminal, where the user can answer what it waits for and write to it.
    public var attachCommand: String { "claude attach \(id)" }
}

/// What a Mindmill session's command started: `claude --bg`, with the names it gave (`-n`), when.
public struct BackgroundSpawn: Equatable, Sendable {
    public var lead: String
    public var names: [String]
    public var at: Date
    /// Sessions the command woke with `claude --bg --resume <id>`: theirs whenever they started.
    public var resumes: [String]

    public init(lead: String, names: [String], at: Date, resumes: [String] = []) {
        self.lead = lead
        self.names = names
        self.at = at
        self.resumes = resumes
    }

    /// Found again from the session's own earlier commands (after Mindmill restarted): theirs whenever they started.
    public var anyTime = false

    /// What `claude --bg` commands a session ran started: the names they gave and the sessions they woke.
    public static func fromCommands(_ commands: [String], lead: String) -> BackgroundSpawn? {
        var names: [String] = [], resumes: [String] = []
        func values(_ pattern: String, in text: String) -> [String] {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
            return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
                Range($0.range(at: 1), in: text).map { String(text[$0]) }
            }
        }
        for c in commands where c.contains("claude --bg") || c.contains("claude --background") {
            names += values(#"(?:-n|--name)[ =]+["']?([^"'\s]+)"#, in: c).map {
                $0.replacingOccurrences(of: #"\$\{?[A-Za-z_][A-Za-z0-9_]*\}?"#, with: "*", options: .regularExpression)
            }
            resumes += values(#"(?:-r|--resume)[ =]+([0-9a-fA-F-]{8,})"#, in: c)
        }
        guard !names.isEmpty || !resumes.isEmpty else { return nil }
        var s = BackgroundSpawn(lead: lead, names: Array(Set(names)).sorted(), at: .distantPast, resumes: Array(Set(resumes)).sorted())
        s.anyTime = true
        return s
    }

    /// How long after the command a session it started can still show up.
    public static let window: TimeInterval = 300

    /// A name as the command gave it, with `*` where a shell variable stood.
    public static func matches(_ pattern: String, _ name: String) -> Bool {
        let parts = pattern.lowercased().components(separatedBy: "*")
        var rest = Substring(name.lowercased())
        for (i, part) in parts.enumerated() {
            if i == 0 {
                guard rest.hasPrefix(part) else { return false }
                rest = rest.dropFirst(part.count)
            } else if i == parts.count - 1 {
                return part.isEmpty || rest.hasSuffix(part)
            } else if let r = rest.range(of: part) {
                rest = rest[r.upperBound...]
            } else {
                return false
            }
        }
        return rest.isEmpty
    }

    /// Which of `sessions` belong to which spawn: started within the window after it (a few seconds before, for
    /// clocks), and named as the command named them when it did. Each session goes to one spawn, the latest that fits.
    public static func adopt(_ spawns: [BackgroundSpawn], sessions: [BackgroundSession], known: Set<String>) -> [(lead: String, session: BackgroundSession)] {
        var out: [(lead: String, session: BackgroundSession)] = []
        for s in sessions where !known.contains(s.sessionID) {
            if let sp = spawns.last(where: { sp in sp.resumes.contains { s.id == $0 || s.sessionID.hasPrefix($0) } }) {
                out.append((sp.lead, s))
                continue
            }
            let fits = spawns.filter { sp in
                guard sp.resumes.isEmpty || !sp.names.isEmpty else { return false }
                let dt = s.startedAt.timeIntervalSince(sp.at)
                guard sp.anyTime || (dt > -10 && dt < window) else { return false }
                if sp.anyTime, sp.names.isEmpty { return false }
                return sp.names.isEmpty || sp.names.contains { matches($0, s.name) }
            }
            if let sp = fits.max(by: { $0.at < $1.at }) { out.append((sp.lead, s)) }
        }
        return out
    }
}

/// A Claude Code transcript (`~/.claude/projects/<folder>/<session id>.jsonl`) as the lines a Mindmill conversation
/// shows: what was asked, the replies, and each tool call.
public enum ClaudeTranscript {
    public struct Entry: Equatable, Sendable {
        public enum Role: String, Sendable { case user, assistant, tool }
        public var role: Role
        public var text: String
        public var at: Date?
    }

    public static func entries(_ lines: [String]) -> [Entry] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var out: [Entry] = []
        for line in lines {
            guard let data = line.data(using: .utf8),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (o["isSidechain"] as? Bool) != true, (o["isMeta"] as? Bool) != true,
                  let message = o["message"] as? [String: Any] else { continue }
            let at = (o["timestamp"] as? String).flatMap { iso.date(from: $0) }
            switch o["type"] as? String {
            case "user":
                let text: String
                if let s = message["content"] as? String {
                    text = s
                } else if let blocks = message["content"] as? [[String: Any]] {
                    text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
                } else { continue }
                if let shown = userText(text) { out.append(Entry(role: .user, text: shown, at: at)) }
            case "assistant":
                for b in message["content"] as? [[String: Any]] ?? [] {
                    switch b["type"] as? String {
                    case "text":
                        let t = (b["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if !t.isEmpty { out.append(Entry(role: .assistant, text: t, at: at)) }
                    case "tool_use":
                        let name = b["name"] as? String ?? "Tool"
                        let input = b["input"] as? [String: Any] ?? [:]
                        out.append(Entry(role: .tool, text: name + "\t" + ToolSummary.line(name: name, input: input), at: at))
                    default:
                        break
                    }
                }
            default:
                continue
            }
        }
        return out
    }

    /// A user line as said: a slash command as typed; Claude Code's own notes left out.
    static func userText(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if t.hasPrefix("<command-message>") || t.hasPrefix("<command-name>") {
            let name = tag("command-name", in: t) ?? ""
            let args = tag("command-args", in: t) ?? ""
            return [name, args].filter { !$0.isEmpty }.joined(separator: " ")
        }
        if t.hasPrefix("<local-command") || t.hasPrefix("<system-reminder>") || t.hasPrefix("Caveat:") || t.hasPrefix("<task-notification>") {
            return nil
        }
        return t
    }

    static func tag(_ name: String, in text: String) -> String? {
        guard let a = text.range(of: "<\(name)>"), let b = text.range(of: "</\(name)>", range: a.upperBound..<text.endIndex) else { return nil }
        return text[a.upperBound..<b.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// What a background session waits for in Claude Code (a permission, a new MCP server, a question), read from
/// `claude logs`: its question and the choices in its selector, answered from the app by moving to one and pressing
/// Enter in `claude attach`.
public struct BackgroundPrompt: Codable, Equatable, Sendable {
    public var title: String
    public var detail: String
    public var options: [String]
    /// The choice the selector is on.
    public var selected: Int

    public init(title: String, detail: String, options: [String], selected: Int) {
        self.title = title
        self.detail = detail
        self.options = options
        self.selected = selected
    }

    /// The prompt at the end of `claude logs` output, if it ends in one.
    public static func parse(logs: String) -> BackgroundPrompt? {
        let lines = render(logs).filter { !$0.text.isEmpty }
        guard let start = lines.lastIndex(where: { $0.text.allSatisfy { $0 == "─" || $0 == "━" } }) else { return nil }
        let block = Array(lines[(start + 1)...])
        guard let cursor = block.lastIndex(where: { $0.text.hasPrefix("❯") }) else { return nil }
        let indent = block[cursor].indent + 2
        var first = cursor, last = cursor
        while first > 0, block[first - 1].indent == indent { first -= 1 }
        while last + 1 < block.count, block[last + 1].indent == indent { last += 1 }
        let options = block[first...last].map { line -> String in
            var t = line.text
            if t.hasPrefix("❯") { t = String(t.dropFirst()).trimmingCharacters(in: .whitespaces) }
            if let r = t.range(of: #"^\d+\.\s+"#, options: .regularExpression) { t.removeSubrange(r) }
            return t
        }
        let head = block[..<first].map(\.text)
        guard let title = head.first, options.count > 1 else { return nil }
        return BackgroundPrompt(title: title, detail: head.dropFirst().joined(separator: "\n"), options: options,
                                selected: cursor - first)
    }

    /// The keys that pick `option`: arrows from the selected one, then Enter.
    public func keys(for option: Int) -> [String] {
        let d = option - selected
        return Array(repeating: d > 0 ? "down" : "up", count: abs(d)) + ["enter"]
    }

    /// A terminal's output as lines of text, each with the column it starts at: colours dropped, cursor columns kept.
    static func render(_ output: String) -> [(indent: Int, text: String)] {
        output.components(separatedBy: "\n").map { raw in
            var row: [Character] = []
            var col = 0
            var chars = Array(raw.replacingOccurrences(of: "\r", with: ""))[...]
            func put(_ c: Character) {
                while row.count < col { row.append(" ") }
                if col < row.count { row[col] = c } else { row.append(c) }
                col += 1
            }
            while let c = chars.first {
                chars = chars.dropFirst()
                guard c == "\u{1B}" else { put(c); continue }
                guard chars.first == "[" else { chars = chars.dropFirst(); continue }
                chars = chars.dropFirst()
                var param = ""
                while let p = chars.first, !p.isLetter { param.append(p); chars = chars.dropFirst() }
                guard let cmd = chars.first else { break }
                chars = chars.dropFirst()
                let n = Int(param.split(separator: ";").first ?? "") ?? 1
                if cmd == "G" { col = max(0, n - 1) } else if cmd == "C" { col += n }
            }
            let text = String(row)
            let indent = text.prefix { $0 == " " }.count
            return (indent, text.trimmingCharacters(in: .whitespaces))
        }
    }
}
