import Foundation

/// How Implement starts: look at the project and ask the user how first, ask along the way, or straight to a PR.
public enum ImplementPace: String, CaseIterable, Sendable {
    case ask, guided, fast

    /// From `workitem.implement`'s `mode`; nil when it isn't given, so the project decides.
    public init?(param: String?) {
        guard let param, let p = ImplementPace(rawValue: param) else { return nil }
        self = p
    }
}

/// The ways a repository says work starts in it: its instruction files, its own skills and commands, and whether it
/// coordinates work by starting sessions elsewhere. Starting a task reads these to decide between going straight to
/// work and asking the user how to start.
public struct ProjectEntryPoints: Equatable, Sendable {
    public struct Skill: Equatable, Sendable {
        public var name: String
        public var description: String

        public init(name: String, description: String) {
            self.name = name
            self.description = description
        }
    }

    /// Instruction files found, relative to the repository (`CLAUDE.md`, `.claude/CLAUDE.md`, `AGENTS.md`, `README.md`).
    public var instructions: [String]
    public var skills: [Skill]
    /// Slash commands in `.claude/commands`.
    public var commands: [String]
    /// Its instructions say it starts sessions of its own (one per platform repository, say): a coordinator.
    public var startsSessions: Bool

    public init(instructions: [String] = [], skills: [Skill] = [], commands: [String] = [], startsSessions: Bool = false) {
        self.instructions = instructions
        self.skills = skills
        self.commands = commands
        self.startsSessions = startsSessions
    }

    static let instructionFiles = ["CLAUDE.md", ".claude/CLAUDE.md", "AGENTS.md", "README.md"]
    /// Skills that start an implementation the way the app's Implement does.
    public static let implementSkills: Set<String> = ["implement", "implement-fast"]

    /// Reads a repository's entry points; an empty result for a folder that isn't there.
    public static func scan(_ repo: URL) -> ProjectEntryPoints {
        let fm = FileManager.default
        var found = ProjectEntryPoints()
        var text = ""
        for f in instructionFiles {
            let url = repo.appendingPathComponent(f)
            guard let body = try? String(contentsOf: url, encoding: .utf8) else { continue }
            found.instructions.append(f)
            text += body + "\n"
        }
        let skillsDir = repo.appendingPathComponent(".claude/skills")
        for name in ((try? fm.contentsOfDirectory(atPath: skillsDir.path)) ?? []).sorted() {
            guard let body = try? String(contentsOf: skillsDir.appendingPathComponent(name).appendingPathComponent("SKILL.md"), encoding: .utf8)
            else { continue }
            let front = frontMatter(body)
            found.skills.append(Skill(name: front["name"] ?? name, description: front["description"] ?? ""))
        }
        let commandsDir = repo.appendingPathComponent(".claude/commands")
        found.commands = ((try? fm.contentsOfDirectory(atPath: commandsDir.path)) ?? [])
            .filter { $0.hasSuffix(".md") }.map { String($0.dropLast(3)) }.sorted()
        found.startsSessions = mentionsStartingSessions(text)
        return found
    }

    /// "starts one Claude session in each platform repo", "spawns sessions", "coordinates one session per repo".
    public static func mentionsStartingSessions(_ text: String) -> Bool {
        text.range(of: #"\b(start|starts|starting|spawn|spawns|spawning|launch|launches|coordinat\w*)\b[^.\n]{0,60}\bsessions?\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// `key: value` lines between the leading `---` lines of a skill file.
    static func frontMatter(_ text: String) -> [String: String] {
        let lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return [:] }
        var out: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.trimmingCharacters(in: .whitespaces) == "---" { break }
            guard let colon = line.firstIndex(of: ":"), !line.hasPrefix(" ") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let q = value.first, q == "\"" || q == "'", value.last == q { value = String(value.dropFirst().dropLast()) }
            out[key] = value
        }
        return out
    }

    public var hasImplementSkill: Bool { skills.contains { Self.implementSkills.contains($0.name) } }

    /// Whether starting a task should ask the user how first: the project has its own ways to start work (skills or
    /// commands other than an implement skill) or coordinates other sessions, and no implement skill says how.
    public var asksHowToStart: Bool {
        if hasImplementSkill { return false }
        return startsSessions || !skills.isEmpty || !commands.isEmpty
    }

    /// The first message of a session that looks at the project before starting `ref`, then asks the user how.
    public func orientMessage(ref: String, read: String) -> String {
        var lines = ["Before doing anything for \(ref), find out how this project starts work like this, then ask me where to start."]
        var look: [String] = []
        if !instructions.isEmpty { look.append("its instructions (\(instructions.map { "`\($0)`" }.joined(separator: ", ")))") }
        if !skills.isEmpty {
            look.append("its skills: " + skills.map { s in "`\(s.name)`" + (s.description.isEmpty ? "" : " (\(s.description))") }.joined(separator: "; "))
        }
        if !commands.isEmpty { look.append("its commands: " + commands.map { "`/\($0)`" }.joined(separator: ", ")) }
        look.append("any other docs, scripts or folders they point to")
        look.append("and the task itself (\(read))")
        lines.append("Read " + look.joined(separator: ", ") + ".")
        if startsSessions {
            lines.append("Its instructions say it starts sessions of its own, for example in other repositories.")
        }
        lines.append("Then tell me in a few lines what this project is for and the ways you could start this task, and ask me with a choices block which to take: one option per way you found (a skill, a command, a plan or spec to write first, sessions to start in other repositories, …), the best fit first marked (Recommended), and `Just implement it here` last. Don't change files, branches or the work item until I choose.")
        lines.append("When the way I pick starts other sessions, start each with `kb crew start --under me --repo <its folder> [--project <scope>] --title \"<repository or part>: <what>\" \"<brief>\"`, never by running `claude` yourself: they show under you, you lead them, and their reports come to you as messages.")
        return lines.joined(separator: "\n\n")
    }

    /// Added to every Implement: when the project says otherwise, or Claude is in doubt, it asks before starting.
    public static let doubtRule = "If this project's instructions or skills say work like this starts another way (another skill, a plan or spec first, sessions in other repositories), or you are in doubt how to start, don't guess: tell me in a line what you found and ask me with a choices block of the ways to start, the best fit first marked (Recommended)."
}
