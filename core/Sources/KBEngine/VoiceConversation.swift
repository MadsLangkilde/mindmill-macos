import Foundation
import KBCore
import Observation

/// What a voice conversation tells whoever listens (the Mac's voice window, a phone).
public enum VoiceOutput: Equatable {
    case userSaid(String)
    case sentence(turn: String, index: Int, text: String)
    case done(turn: String, text: String)
    case action(name: String, status: String, speech: String, data: JSONValue)
    case error(String)
    case state(VoiceState)
    case transcript(role: String, text: String, final: Bool)
    /// The API engine: drop queued audio now.
    case clear
    /// `message`: why, and what to do, for the screen.
    case fallback(reason: VoiceFailure, speech: String, message: String)
    /// Live voice for a new session started it, with the first thing the user asked.
    case sessionStarted(String)
}

/// The session live voice starts when the user first asks for something (`voice.start` with `newSession`).
public struct NewSessionPlan: Equatable, Sendable {
    public var space: SessionSpace
    public var project: String?
    /// Plan's assistant, which can do what the app can.
    public var assistant: Bool
    /// Started with Ask Mindmill: listed under Questions.
    public var ask: Bool
    /// Kept nowhere.
    public var incognito: Bool
    /// A Build session about this software factory.
    public var factory: String?

    public init(space: SessionSpace, project: String?, assistant: Bool, ask: Bool = false, incognito: Bool = false,
                factory: String? = nil) {
        self.space = space
        self.project = project
        self.factory = factory
        self.assistant = assistant && space == .plan
        self.ask = ask
        self.incognito = incognito
    }
}

public enum VoiceState: String, Equatable {
    case idle, listening, thinking, speaking
}

/// One spoken conversation: a persistent Claude session, so a turn costs no start-up, with the action tools.
@MainActor
@Observable
public final class VoiceConversation: Identifiable {
    public struct Line: Identifiable, Equatable {
        public enum Role: String { case user, assistant, action, error, status }
        public let id = UUID()
        public let role: Role
        public var text: String

        public init(role: Role, text: String) {
            self.role = role
            self.text = text
        }
    }

    public let id = UUID().uuidString.lowercased()
    public let scope: String?
    public let chat = ClaudeChat()
    public private(set) var lines: [Line] = []
    public private(set) var turn: String?
    public var engine: VoiceEngineKind = .keyless
    /// The API engine failed once; it stays keyless from then on.
    public var apiFailed = false
    private var chunker = SpeechChunker()
    private var replyText = ""
    @ObservationIgnored private var sinks: [UUID: (VoiceOutput) -> Void] = [:]
    @ObservationIgnored public var started = false
    /// The phone connection that started it, if any.
    @ObservationIgnored public var owner: ObjectIdentifier?
    /// Live voice in this work session: the realtime model talks, the session does the work.
    @ObservationIgnored public var sessionID: String?
    /// The session to start once the user asks for something, until it exists.
    @ObservationIgnored public var newSession: NewSessionPlan?
    @ObservationIgnored public var sessionFollower = SessionVoiceFollower()
    /// What was said in live voice before its new session existed; it goes into the session once it starts.
    @ObservationIgnored public var spokenBeforeSession: [ClaudeChat.Item] = []
    /// What the user said while the brain answered: it goes as one turn once the answer is done.
    @ObservationIgnored private var waiting: [String] = []
    @ObservationIgnored private var waitingTurn: String?
    /// The turn Claude is running now, from `turnStarted`: text of any other turn isn't spoken.
    @ObservationIgnored private var runningTag: String?

    public init(scope: String?) {
        self.scope = scope
    }

    @discardableResult
    public func listen(_ sink: @escaping (VoiceOutput) -> Void) -> UUID {
        let key = UUID()
        sinks[key] = sink
        return key
    }

    public func stopListening(_ key: UUID) { sinks.removeValue(forKey: key) }

    public var hasListeners: Bool { !sinks.isEmpty }

    public func emit(_ out: VoiceOutput) {
        switch out {
        case .userSaid(let t): lines.append(Line(role: .user, text: t))
        case .done(_, let t) where !t.isEmpty: lines.append(Line(role: .assistant, text: t))
        case .action(_, let status, let speech, _) where status == "done": lines.append(Line(role: .action, text: speech))
        case .error(let m): lines.append(Line(role: .error, text: m))
        case .fallback(_, _, let message): lines.append(Line(role: .status, text: message))
        case .transcript(let role, let text, true):
            lines.append(Line(role: role == "user" ? .user : .assistant, text: text))
        default: break
        }
        for sink in sinks.values { sink(out) }
    }

    public var isBusy: Bool { turn != nil }

    /// Sends what the user said; the reply comes back as sentences while it is written. While an answer is under way
    /// it waits (`queued`), with anything else said meanwhile, and goes as one turn when that answer is done.
    public func say(_ text: String) -> (turn: String, queued: Bool) {
        emit(.userSaid(text))
        if turn != nil {
            let t = waitingTurn ?? Self.newTurn()
            waitingTurn = t
            waiting.append(text)
            return (t, true)
        }
        let t = Self.newTurn()
        start(text, turn: t)
        return (t, false)
    }

    private static func newTurn() -> String { "v-" + UUID().uuidString.prefix(8).lowercased() }

    private func start(_ text: String, turn t: String) {
        turn = t
        chunker = SpeechChunker()
        replyText = ""
        emit(.state(.thinking))
        chat.send(text, tag: t)
    }

    /// What was said during the last answer, now that it's done.
    private func sendWaiting() {
        guard turn == nil, let t = waitingTurn, !waiting.isEmpty else { return }
        let text = QueuedMessages.combine(waiting.map { .init(text: $0) })
        waiting = []
        waitingTurn = nil
        start(text, turn: t)
    }

    @ObservationIgnored private var asks: [String: CheckedContinuation<String, Never>] = [:]

    /// One turn whose answer comes back as text instead of speech: the real-time model's `ask_brain`.
    public func ask(_ text: String) async -> String {
        let tag = "b-" + UUID().uuidString.prefix(8).lowercased()
        return await withCheckedContinuation { c in
            asks[tag] = c
            chat.send(text, tag: tag, show: false)
        }
    }

    public func interrupt() {
        guard let t = turn else { return }
        chat.interrupt(tag: t)
        turn = nil
        if waiting.isEmpty { emit(.state(.listening)) } else { sendWaiting() }
    }

    public func handle(_ event: ClaudeEvent) {
        switch event {
        case .turnStarted(let tag):
            runningTag = tag
        case .textDelta(let piece):
            guard let t = turn, runningTag == nil || runningTag == t else { return }
            replyText += piece
            for s in chunker.add(piece) { emit(.sentence(turn: t, index: chunker.count - 1, text: s)) }
        case .turnResult(let text, let isError, let tag):
            if let tag, let waiting = asks.removeValue(forKey: tag) {
                waiting.resume(returning: isError ? "The brain couldn't answer: \(text)" : text)
                return
            }
            guard let t = turn, tag == t else { return }
            if isError {
                emit(.error(text.isEmpty ? "Something went wrong." : SpeechChunker.plain(String(text.prefix(200)))))
            } else {
                for s in chunker.finish() { emit(.sentence(turn: t, index: chunker.count - 1, text: s)) }
                if chunker.count == 0, !text.isEmpty {
                    var c = SpeechChunker()
                    for s in c.add(text) + c.finish() { emit(.sentence(turn: t, index: 0, text: s)) }
                }
                emit(.done(turn: t, text: SpeechChunker.plain(text.isEmpty ? replyText : text)))
            }
            turn = nil
            sendWaiting()
        case .exited:
            for (_, waiting) in asks { waiting.resume(returning: "The brain stopped.") }
            asks = [:]
            if turn != nil || !waiting.isEmpty { emit(.error("The voice brain stopped. Say something to start it again.")) }
            turn = nil
            waiting = []
            waitingTurn = nil
        default:
            break
        }
    }
}
