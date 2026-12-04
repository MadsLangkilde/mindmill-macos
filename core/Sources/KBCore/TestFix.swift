import Foundation

/// A Build session asked to fix a test build that failed or wouldn't install. When the session's turn ends without a
/// question for the user, Mindmill builds that version again and delivers it as it delivered the broken one.
public struct TestFix: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        /// The session is on it.
        case working
        /// The session asks the user something first; once they answer and it finishes, the build follows.
        case needsYou
        /// The session stopped before it finished (stopped, or its turn failed): nothing gets built until it goes on.
        case stopped
        /// The fixed version is building (`next`).
        case building
        /// The fixed version was built and delivered (`next`).
        case fixed
        /// The fixed version failed too (`next`).
        case failed
    }

    public var session: String
    public var asked: Date
    public var state: State
    /// The build made after the fix.
    public var next: String?
    /// What the user added when asking.
    public var note: String?

    public init(session: String, asked: Date = Date(), state: State = .working, next: String? = nil, note: String? = nil) {
        self.session = session
        self.asked = asked
        self.state = state
        self.next = next
        self.note = note
    }

    /// Still waiting for the session: no build of the fix has started.
    public var pending: Bool { state == .working || state == .needsYou || state == .stopped }

    public var json: JSONValue {
        var o: [String: JSONValue] = ["session": .string(session), "state": .string(state.rawValue), "asked": .number(asked.timeIntervalSince1970)]
        if let next { o["next"] = .string(next) }
        return .object(o)
    }

    /// How a pending fix goes now, from its session: `busy` while it works or waits for a usage limit, `needsUser`
    /// when its last reply asks the user. A session that is neither, and gone or idle, stopped before it finished.
    public static func live(_ state: State, sessionExists: Bool, busy: Bool, needsUser: Bool) -> State {
        guard [.working, .needsYou, .stopped].contains(state) else { return state }
        guard sessionExists else { return .stopped }
        if busy { return .working }
        if needsUser { return .needsYou }
        return .stopped
    }

    public enum AfterTurn: Equatable, Sendable {
        /// Build the fixed version now.
        case build
        /// The session asked the user something: build once it finishes after their answer.
        case waitForUser
        case nothing
    }

    /// What to do when the fixing session's turn ends.
    public static func afterTurn(_ fix: TestFix?, needsUser: Bool) -> AfterTurn {
        guard let fix, fix.pending else { return .nothing }
        return needsUser ? .waitForUser : .build
    }

    /// The command the log ran last: the one that failed, since a build stops at its first failing step.
    public static func failingCommand(_ log: String) -> String? {
        log.components(separatedBy: "\n").last { $0.hasPrefix("$ ") }.map { String($0.dropFirst(2)) }
    }

    /// The end of a log, to quote: its last `lines` lines, at most `limit` characters.
    public static func tail(_ log: String, lines: Int = 80, limit: Int = 6000) -> String {
        let kept = log.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").suffix(lines).joined(separator: "\n")
        return String(kept.suffix(limit))
    }

    /// A new fixing session's title.
    public static func title(target: String, installing: Bool) -> String {
        installing ? "Fix installing \(target)" : "Fix the \(target) build"
    }

    /// What the session is asked: what went wrong, where, and that Mindmill builds and delivers it again afterwards.
    public static func prompt(target: String, delivery d: TestDelivery, log: String?, folder: String?, note: String?) -> String {
        let note = note?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let installing = d.state != .failed && d.wentWrong
        var parts: [String] = []
        if d.state == .failed {
            parts.append("The test build of \(target) failed. Fix it so it builds again.")
        } else if installing {
            parts.append("The test build of \(target) built, but the phone couldn't install it. Fix what can be fixed in the project (its version code, minimum SDK, signing or package name) so the next build installs.")
        } else {
            parts.append("The user tried the test build of \(target) and something is wrong. Fix it.")
        }
        if let message = d.message?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty { parts.append("What Mindmill said: \(message)") }
        if let note { parts.append("The user says: \(note)") }
        let log = log ?? ""
        if d.state == .failed {
            if let first = XcodeSchemes.firstError(log) { parts.append("The first error: \(first)") }
            if let command = failingCommand(log) {
                parts.append("It ran `\(command)`" + (folder.map { " in \($0)" } ?? "") + ".")
            } else if let folder {
                parts.append("It was built in \(folder).")
            }
            let end = tail(log)
            if !end.isEmpty { parts.append("The end of the log:\n```\n\(end)\n```") }
        } else if let folder {
            parts.append("It was built in \(folder).")
        }
        parts.append(
            "Find the cause and fix it in this code. Run the build yourself to check it works, and its tests if it has any. "
                + "Don't install it, send it or run `kb test deliver`: when you finish, Mindmill builds this version again and delivers it to the user by itself. "
                + "If only the user can fix it (a tool missing on this computer, signing, an account, something on the phone), say exactly what they have to do and ask them.")
        return parts.joined(separator: "\n\n")
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
