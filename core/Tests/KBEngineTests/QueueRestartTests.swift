import Foundation
import KBCore
import Testing
@testable import KBEngine

/// A Claude that answers when the test says so.
final class ScriptedClaude: ClaudeProcess, @unchecked Sendable {
    private let lock = NSLock()
    private var _written: [String] = []
    private var onLine: (@Sendable (String) -> Void)?
    var written: [String] { lock.withLock { _written } }
    /// The text of each user message written to Claude, in order.
    var messages: [String] {
        written.compactMap { line in
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], o["type"] as? String == "user",
                  let m = o["message"] as? [String: Any] else { return nil }
            if let s = m["content"] as? String { return s }
            return (m["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined()
        }
    }

    func start(onLine: @escaping @Sendable (String) -> Void, onStderr: @escaping @Sendable (String) -> Void,
               onExit: @escaping @Sendable (Int32) -> Void) throws {
        lock.withLock { self.onLine = onLine }
    }
    func write(_ line: String) throws { lock.withLock { _written.append(line) } }
    func terminate() {}
    func finishTurn(_ text: String = "done") {
        let line = #"{"type":"result","subtype":"success","is_error":false,"result":"\#(text)"}"#
        lock.withLock { onLine }?(line)
    }
}

@MainActor
@Suite(.serialized) struct QueueRestartTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-queue-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-queue-\(UUID().uuidString)")!

    func makeEngine() throws -> MindmillEngine {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": []}]}"#
            .write(to: root.appendingPathComponent("kb.json"), atomically: true, encoding: .utf8)
        let platform = EnginePlatform(name: "Windows", machineWord: "PC", secrets: MemorySecretStore(), transport: FakeTransport(),
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        let engine = MindmillEngine(rootPath: root.path, platform: platform, remoteFolder: root.appendingPathComponent("remote"))
        engine.isolate(in: root.appendingPathComponent("data"))
        engine.reload()
        return engine
    }

    func client() -> RemoteClient { RemoteClient(FakeConnection()) }

    /// A session whose Claude runs on `claude`, with its warm-up answered.
    func running(_ engine: MindmillEngine, _ claude: ScriptedClaude, space: SessionSpace = .plan) async throws -> WorkSession {
        let s = engine.sessions.newSession(title: "Work", project: "alpha", show: false, space: space)
        try s.chat.start(process: claude, mode: "session")
        s.claudeSessionID = "c1"
        return s
    }

    func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func messagesSentWhileItWorksWaitAndGoTogether() async throws {
        let engine = try makeEngine()
        let claude = ScriptedClaude()
        let s = try await running(engine, claude)
        engine.sessions.send("Make the button blue", in: s)
        #expect(claude.messages == ["Make the button blue"])
        engine.sessions.send("Also add a title", in: s)
        engine.sessions.send("and the date under it", in: s, spoken: true)
        #expect(claude.messages.count == 1, "nothing runs in parallel")
        #expect(s.queued.count == 2)
        #expect(s.chat.items.filter { $0.role == .user }.map(\.text) == ["Make the button blue", "Also add a title", "and the date under it"])
        #expect(engine.sessionJSON(s)["queued"]?.int == 2)

        claude.finishTurn()
        await waitUntil { claude.messages.count == 2 }
        let together = try #require(claude.messages.last)
        #expect(together.contains("1. Also add a title") && together.contains("2. and the date under it"))
        #expect(together.contains(SpokenReply.note))
        #expect(s.queued.isEmpty)
        #expect(s.chat.items.filter { $0.role == .user }.count == 3, "the combined turn isn't shown again")
    }

    @Test func aWaitingMessageCanBeTakenBackAndStoppingSaysWhatWasntSent() async throws {
        let engine = try makeEngine()
        let claude = ScriptedClaude()
        let s = try await running(engine, claude)
        engine.sessions.send("First", in: s)
        engine.sessions.send("Second", in: s)
        engine.sessions.send("Third", in: s)
        let second = try #require(s.chat.items.first { $0.text == "Second" })
        #expect(engine.sessions.cancelMessage(second, in: s)?.text == "Second")
        #expect(s.queued.count == 1 && !s.chat.items.contains { $0.text == "Second" })
        engine.sessions.stop(s)
        #expect(s.queued.isEmpty)
        #expect(s.chat.items.last?.text.contains("The message that was waiting wasn't sent.") == true)
    }

    @Test func incognitoSessionsAreNeverSavedAndArchivingDeletesThem() async throws {
        let engine = try makeEngine()
        let secret = engine.sessions.newSession(title: "Secret", project: "alpha", show: false, space: .plan, ask: true, incognito: true)
        let kept = engine.sessions.newSession(title: "Kept", project: "alpha", show: false, space: .build, ask: true)
        secret.chat.items.append(.init(role: .user, text: "hush"))
        kept.chat.items.append(.init(role: .user, text: "hello"))
        engine.sessions.save()
        let saved = SessionStore.load(from: engine.sessions.storeURL)
        #expect(saved.map(\.id) == [kept.id])
        #expect(saved.first?.ask == true)
        #expect(engine.sessionJSON(secret)["keeping"]?.string == "incognito")
        let build = engine.sessionJSON(kept)
        #expect(build["ask"]?.bool == true && build["kind"]?.string == "questions" && build["kindTitle"]?.string == "Questions")
        #expect(!engine.sessions.crewSnapshot().sessions.contains { $0.id == secret.id })
        engine.sessions.setArchived(secret, true)
        #expect(engine.sessions.session(secret.id) == nil)
    }

    @Test func aSessionStartedIncognitoAndSavedLaterStartsAgainWithARecap() throws {
        let engine = try makeEngine()
        let s = engine.sessions.newSession(title: "Secret", project: "alpha", show: false, space: .plan, incognito: true)
        s.chat.items.append(.init(role: .user, text: "hush"))
        s.claudeSessionID = "c1"
        s.transcriptMissing = true
        engine.sessions.setKeeping(s, .saved)
        let r = try #require(SessionStore.load(from: engine.sessions.storeURL).first { $0.id == s.id })
        #expect(r.claudeSessionID == nil && r.keeping == .saved)
        #expect(WorkSession(record: r).transcriptMissing)
    }

    @Test func itemsSayWhoTheyAreFrom() {
        let crew = MindmillEngine.itemJSON(.init(role: .user, text: "✉ Login (lead)\nAdd tests"))
        #expect(crew["from"]?["kind"]?.string == "session" && crew["from"]?["name"]?.string == "Session “Login” (lead)")
        #expect(crew["body"]?.string == "Add tests" && crew["text"]?.string == "✉ Login (lead)\nAdd tests")
        let voice = MindmillEngine.itemJSON(.init(role: .voice, text: "On it.", spoken: true))
        #expect(voice["role"]?.string == "assistant" && voice["from"]?["kind"]?.string == "voice" && voice["spoken"]?.bool == true)
        let handed = MindmillEngine.itemJSON(.init(role: .user, text: "Fix login", from: ChatSender.voice, spoken: true))
        #expect(handed["from"]?["name"]?.string == "Voice")
        let mine = MindmillEngine.itemJSON(.init(role: .user, text: "Hi"))
        #expect(mine["from"] == nil && mine["spoken"] == nil)
    }

    @Test func liveVoiceKeepsWhatWasSaidInTheSession() async throws {
        let engine = try makeEngine()
        let c = VoiceConversation(scope: "alpha")
        c.newSession = NewSessionPlan(space: .plan, project: "alpha", assistant: false, ask: true, incognito: true)
        engine.recordSpoken(role: "user", text: "Can you fix the login bug?", in: c)
        _ = await engine.runSessionVoiceTool(SessionVoice.send, ["message": "Fix the login bug"], conversation: c)
        let s = try #require(engine.sessions.session(c.sessionID))
        #expect(s.ask && s.isIncognito)
        #expect(s.chat.items.first?.text == "Can you fix the login bug?" && s.chat.items.first?.spoken == true)
        engine.recordSpoken(role: "assistant", text: "I'm on it.", in: c)
        #expect(s.chat.items.last?.role == .voice)
    }

    @Test func theFollowerKeepsEarlierRequestsWhenAnotherIsHandedOver() {
        var f = SessionVoiceFollower()
        f.begin(count: 0, request: "Fix login")
        f.markSent()
        _ = f.update(items: [.init(role: "user", text: "Fix login"), .init(role: "assistant", text: "Looking")], busy: true)
        f.begin(count: 5, request: "Add a test")
        f.markSent()
        #expect(f.requests == ["Fix login", "Add a test"])
        let items: [SessionVoiceFollower.Item] = [.init(role: "user", text: "Fix login"), .init(role: "assistant", text: "Looking"),
                                                  .init(role: "assistant", text: "Fixed it, and added the test.")]
        #expect(f.update(items: items, busy: false) == [.progress("Looking"), .answer("Fixed it, and added the test.")])
        #expect(SessionVoice.prompt(.answer("x"), requests: ["a", "b"]) == "[Answer] (for these requests: “a”; “b”) x")
    }

    @Test func whatIsSaidMeanwhileDoesntTurnTheAnswerIntoProgress() {
        var f = SessionVoiceFollower()
        f.begin(count: 0, request: "Fix login")
        f.markSent()
        var items: [SessionVoiceFollower.Item] = [.init(role: "user", text: "Fix login"), .init(role: "assistant", text: "Fixed it.")]
        items.append(.init(role: "voice", text: "Still on it."))
        items.append(.init(role: "user", text: "Thanks"))
        #expect(f.update(items: items, busy: true) == [])
        #expect(f.update(items: items, busy: false) == [.answer("Fixed it.")])
    }

    @Test func aBuildCanBeStoppedAndSaysSo() async throws {
        let engine = try makeEngine()
        let repo = root.appendingPathComponent("app")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        var t = TestTarget(id: "t-app", type: .android, repo: repo.path, path: "", title: "App")
        t.buildCommand = "sleep 30"
        engine.tests.center.edit("alpha") { $0.targets = [t] }
        engine.tests.center.facts.gathered = Date()
        let started = Date()
        let run = Task { await engine.tests.deliver(scope: "alpha", targetID: "t-app") }
        await waitUntil { engine.tests.center.working["t-app"] == "Building the APK…" }
        #expect(engine.tests.busy("t-app")?.hasPrefix("App is already building (building the apk") == true)
        let status = try await engine.call("test.status", ["scope": "alpha"], from: client())
        #expect(status["targets"]?.array?.first?["working"]?["step"]?.string == "Building the APK…")
        let building = try #require(engine.tests.center.deliveries.first)
        let live = try await engine.call("test.log", ["delivery": .string(building.id)], from: client())
        #expect(live["live"]?.bool == true && live["log"]?.string?.contains("$ sleep 30") == true)

        #expect(engine.tests.stop("t-app"))
        let d = try #require(await run.value)
        #expect(Date().timeIntervalSince(started) < 10)
        #expect(d.state == .failed && d.message == TestDiagnosis.stoppedMessage && d.diagnosis?.fixes == [.retry])
        #expect(engine.tests.center.working["t-app"] == nil && engine.tests.busy("t-app") == nil)
        #expect(!engine.tests.stop("t-app"))
    }

    @Test func stoppingEndsWhatTheCommandStartedToo() async throws {
        let pidFile = root.appendingPathComponent("child.pid")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let control = TestShell.Control()
        let run = Task.detached {
            await TestShell.run("sleep 30 & echo $! > '\(pidFile.path)'; wait", environment: ProcessInfo.processInfo.environment,
                                timeout: 60, control: control)
        }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: pidFile.path) { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(100))
        control.stop()
        let r = await run.value
        #expect(r.code == TestShell.stopped)
        let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        try await Task.sleep(for: .milliseconds(300))
        #expect(kill(pid, 0) != 0, "the background child is gone")
    }

    @Test func aBuildThatWasCutOffIsFailedWhenMindmillStartsAgain() throws {
        let folder = root.appendingPathComponent("deliveries")
        let first = TestCenter(root: folder, storeURL: root.appendingPathComponent("testing.json"))
        first.update(TestDelivery(scope: "alpha", target: "t", kind: .apk, title: "App"))
        let again = TestCenter(root: folder, storeURL: root.appendingPathComponent("testing.json"))
        #expect(again.deliveries.first?.state == .failed)
        #expect(again.deliveries.first?.diagnosis?.title == "Mindmill closed during the build")
    }

    @Test func restartingAsksTheHostAndSaysWhyNot() async throws {
        let engine = try makeEngine()
        await #expect(throws: RemoteError.self) { _ = try await engine.call("app.restart", [:], from: client()) }
        var forced: [Bool] = []
        engine.onRestart = { force in
            forced.append(force)
            return force ? nil : "“Plan” has unsaved changes on the Mac."
        }
        let refused = try await engine.call("app.restart", [:], from: client())
        #expect(refused["restarting"]?.bool == false && refused["reason"]?.string?.contains("unsaved") == true)
        let done = try await engine.call("app.restart", ["force": true], from: client())
        #expect(done["restarting"]?.bool == true && forced == [false, true])
    }
}
