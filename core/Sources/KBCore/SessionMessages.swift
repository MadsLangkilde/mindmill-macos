import Foundation

/// Who sent a message in a session's transcript when it wasn't the user: Claude reads it as a user turn, but the
/// screens show it apart, on the other side, with the sender's name (docs/remote-api.md, "Who a message is from").
public struct ChatSender: Equatable, Sendable {
    public enum Kind: String, Sendable { case session, overview, app, factory, voice, cli, person }

    public var name: String
    public var kind: Kind
    /// The message without its `✉ <sender>` line.
    public var body: String

    public init(name: String, kind: Kind, body: String) {
        self.name = name
        self.kind = kind
        self.body = body
    }

    /// The label for messages Mindmill itself sends.
    public static let app = "the Mindmill app"
    /// The label for what live voice's voice model hands to a session or says out loud.
    public static let voice = "the voice assistant"

    /// A message with this `from` label is the user's own: typed, said out loud, or sent by someone they share with.
    public static func isTheUser(_ from: String?) -> Bool {
        guard let from, !from.isEmpty else { return true }
        return from == voice || from.hasPrefix("person:")
    }

    /// The label for someone the user shares a factory with, answering one of its sessions.
    public static func person(_ name: String) -> String { "person:" + name }

    /// `from`: the label the engine recorded with the item; otherwise a `✉ <label>` or `[From <label>]` line at the
    /// start of a user message names it.
    public static func of(role: String, text: String, from: String?) -> ChatSender? {
        if let from, !from.isEmpty {
            return ChatSender(name: name(from), kind: kind(from), body: CrewMessage.split(text)?.text ?? text)
        }
        guard role == "user", let (label, body) = CrewMessage.split(text) else { return nil }
        return ChatSender(name: name(label), kind: kind(label), body: body)
    }

    static func kind(_ label: String) -> Kind {
        if label.hasPrefix("person:") { return .person }
        let l = label.lowercased()
        if l == "the overview session" { return .overview }
        if l == app.lowercased() || l == "mindmill" { return .app }
        if l == "the command line" { return .cli }
        if l == voice || l == "voice" { return .voice }
        if l.contains("factory") { return .factory }
        return .session
    }

    static func name(_ label: String) -> String {
        switch kind(label) {
        case .voice: return "Voice"
        case .person: return String(label.dropFirst("person:".count))
        default: return CrewMessage.sender(label)
        }
    }
}

/// Messages sent to a session while it works don't start work of their own: they wait for the turn, and go to
/// Claude together when it ends.
public enum QueuedMessages {
    public struct Message: Equatable, Sendable {
        public var text: String
        /// Said out loud, and the reply is read aloud.
        public var spoken: Bool

        public init(text: String, spoken: Bool = false) {
            self.text = text
            self.spoken = spoken
        }
    }

    /// What Claude gets: one message as it is, several as one turn that asks it to answer each and say which is which.
    public static func combine(_ messages: [Message]) -> String {
        let texts = messages.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let spoken = messages.contains(where: \.spoken)
        guard texts.count > 1 else {
            let one = texts.first ?? ""
            return spoken ? SpokenReply.message(one) : one
        }
        let list = texts.enumerated().map { "\($0.offset + 1). \($0.element.replacingOccurrences(of: "\n", with: "\n   "))" }
            .joined(separator: "\n\n")
        var out = """
        While you were working on my last request, I sent these too, in this order:

        \(list)

        Take them together: answer each one. If what you just did already covers one, or a later one replaces an \
        earlier one, say so in a line instead of doing it again. When you answer more than one, say which one each \
        part is about.
        """
        if spoken { out += "\n\n" + SpokenReply.note }
        return out
    }
}

/// Claude keeps no transcript of an incognito session, so when its process starts again (after a stop, an allowed
/// tool, a reconnect) it is told what was said so far, before the next message.
public enum IncognitoRecap {
    /// `items`: the transcript's user and assistant messages, oldest first. nil when there's nothing to recap.
    public static func text(_ items: [(role: String, text: String)], limit: Int = 12_000) -> String? {
        var lines: [String] = []
        var size = 0
        for item in items.reversed() where item.role == "user" || item.role == "assistant" {
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let line = (item.role == "user" ? "Me: " : "You: ") + text
            if size + line.count > limit {
                if lines.isEmpty { lines.append(String(line.prefix(limit)) + "…") }
                break
            }
            lines.append(line)
            size += line.count
        }
        guard !lines.isEmpty else { return nil }
        return "(You were restarted, and this conversation was kept nowhere, so you don't remember it. Here it is so far:)\n\n"
            + lines.reversed().joined(separator: "\n\n")
            + "\n\n(That was the conversation so far. My next message follows.)\n\n"
    }
}
