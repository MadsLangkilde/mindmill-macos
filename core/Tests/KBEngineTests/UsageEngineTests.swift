import Foundation
import KBCore
import Testing
@testable import KBEngine

/// Usage limits in the engine: what's shown, what can't be sent while one holds, and carrying on once it resets.
@MainActor
@Suite struct UsageEngineTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-usage-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-usage-\(UUID().uuidString)")!

    func makeEngine() throws -> MindmillEngine {
        let url = root.appendingPathComponent("kb.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": []}]}"#.write(to: url, atomically: true, encoding: .utf8)
        let platform = EnginePlatform(name: "Windows", machineWord: "PC", secrets: MemorySecretStore(), transport: FakeTransport(),
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        let engine = MindmillEngine(rootPath: root.path, platform: platform, remoteFolder: root.appendingPathComponent("remote"))
        engine.isolate(in: root.appendingPathComponent("data"))
        engine.reload()
        return engine
    }

    @Test func usageIsKeptAndShownToThePhones() throws {
        let engine = try makeEngine()
        let now = Date(timeIntervalSince1970: 1796100000)
        engine.usage.record(ClaudeUsage(status: "allowed", windows: [
            .init(id: "five_hour", utilization: 0.34, resetsAt: now.addingTimeInterval(3600), status: "allowed"),
        ], at: now))
        let json = engine.usage.json(now: now)
        #expect(json["limited"]?.bool == false)
        #expect(json["windows"]?.array?.first?["percent"]?.int == 34)
        #expect(json["windows"]?.array?.first?["title"]?.string == "5-hour")

        let again = try makeEngine()
        #expect(again.usage.usage?.windows.first?.utilization == 0.34)
    }

    @Test func whileTheLimitHoldsNothingIsSentAndStoppedSessionsCarryOnAfter() async throws {
        let engine = try makeEngine()
        let c = RemoteClient(FakeConnection())
        let s = engine.sessions.newSession(title: "Work", show: false, space: .build)
        let resets = Date().addingTimeInterval(3600)
        engine.usage.reached(ClaudeLimit(kind: "five_hour", resetsAt: resets))
        #expect(engine.usage.isLimited)
        #expect(engine.usage.json()["limit"]?["resetsAt"]?.int == Int(resets.timeIntervalSince1970))

        engine.sessions.send("Carry on with the tests", in: s)
        #expect(s.inbox.map(\.display) == ["Carry on with the tests"])
        #expect(s.limitStopped)
        #expect(s.chat.items.last?.role == .status)
        await #expect(throws: RemoteError.self) {
            _ = try await engine.call("session.send", ["id": .string(s.id), "text": "more"], from: c)
        }
        let listed = try await engine.call("sessions.list", [:], from: c)
        let item = listed["sessions"]?.array?.first { $0["id"]?.string == s.id }
        #expect(item?["limitStopped"]?.bool == true)
        #expect(item?["resumesAt"] != nil)
        // A turn that went through before the reset doesn't lift it.
        engine.usage.record(ClaudeUsage(status: "allowed", at: Date()))
        #expect(engine.usage.isLimited)

        engine.usage.tick(now: resets.addingTimeInterval(ClaudeLimit.margin + 1))
        #expect(!engine.usage.isLimited)
        // It carries on: with no Claude here, the message fails to start it, but it's no longer waiting on the limit.
        #expect(!s.limitStopped)
    }

    @Test func workMissingFromTheUsersListIsntDoneWhileItsSessionWorksOrWaits() throws {
        let engine = try makeEngine()
        engine.tracker.myWork = MyWork(fetched: "2026-11-24T10:00:00Z", me: "Me", items: [], reviews: [])
        engine.tracker.pullRequests = PullRequestList(prs: [], closed: [])
        // A factory just assigned #42: the user's list doesn't have it yet.
        let s = engine.sessions.newSession(title: "Work", about: "wi:42", show: false, space: .build)
        #expect(engine.sessions.badges(s).work != .done)
        s.updated = Date().addingTimeInterval(-7200)
        #expect(engine.sessions.badges(s).work == .done)
        s.limitStopped = true
        #expect(!engine.sessions.isWorkDone(s))
        #expect(engine.sessions.badges(s).work != .done)
        s.chat.items.append(.init(role: .limit, text: "Stopped: Claude's 5-hour limit is reached."))
        s.updated = Date()
        engine.sessions.save()
        #expect(SessionStore.load(from: engine.sessions.storeURL).first { $0.id == s.id }?.limitStopped == true)
    }
}
