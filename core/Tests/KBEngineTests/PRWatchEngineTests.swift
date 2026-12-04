import Foundation
import KBCore
import Testing
@testable import KBEngine

/// A Build session's pull request merging or closing: noted once in its conversation, offered for archiving, and
/// answered from the Mac or a phone.
@MainActor
@Suite struct PRWatchEngineTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-prwatch-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-prwatch-\(UUID().uuidString)")!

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

    func landing(_ state: WorkPR.State, number: Int = 12) -> WorkLanding {
        let pr = WorkPR(number: number, url: "https://github.com/o/r/pull/\(number)", state: state, head: "feature/x", base: "main")
        return WorkLanding.decide(.init(branch: "feature/x", ahead: state == .closed ? 2 : 0, pushed: true, prs: [pr], all: [pr]))
    }

    @Test func aMergedPullRequestIsNotedOnceAndTheSessionOffersToArchive() throws {
        let engine = try makeEngine()
        var reports: [String] = []
        engine.onReport = { text, _ in reports.append(text) }
        let hub = engine.sessions
        let s = hub.newSession(title: "Fix the login", show: false, space: .build)

        hub.notePROutcomes([s.id: landing(.open)])
        #expect(s.prOutcome == nil && hub.prOffer(s) == nil)

        hub.notePROutcomes([s.id: landing(.merged)])
        #expect(s.chat.items.filter { $0.role == .status }.map(\.text) == ["Pull request #12 was merged into main."])
        #expect(hub.prOffer(s)?.offersCleanup == true)
        #expect(hub.asksToArchive(s))
        #expect(hub.status(s) == .done)
        #expect(hub.doneReason(s) == "Pull request #12 was merged into main.")
        #expect(reports.last == "Pull request #12 was merged into main. “Fix the login” asks whether to archive it.")

        hub.notePROutcomes([s.id: landing(.merged)])
        #expect(s.chat.items.filter { $0.role == .status }.count == 1)
    }

    @Test func keepIsNotAskedAgainButANewPullRequestIs() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.newSession(title: "Closed one", show: false, space: .build)
        hub.notePROutcomes([s.id: landing(.closed)])
        #expect(hub.prOffer(s)?.offersCleanup == false)

        let text = await hub.answerPROutcome(s, .keep)
        #expect(text == "Kept “Closed one”.")
        #expect(hub.prOffer(s) == nil && !hub.asksToArchive(s) && !hub.isArchived(s))
        hub.notePROutcomes([s.id: landing(.closed)])
        #expect(hub.prOffer(s) == nil)

        hub.notePROutcomes([s.id: landing(.merged, number: 13)])
        #expect(hub.prOffer(s)?.number == 13)
        await hub.answerPROutcome(s, .archive)
        #expect(hub.isArchived(s) && hub.prOffer(s) == nil)
        #expect(s.prOutcome?.answer == .archive)
    }

    @Test func archivedOverviewAndOthersSessionsAreLeftAlone() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let archived = hub.newSession(title: "Old", show: false, space: .build)
        hub.setArchived(archived, true)
        let review = hub.newSession(title: "Review !4", about: "pr:4", show: false, space: .build)
        hub.notePROutcomes([archived.id: landing(.merged), review.id: landing(.merged)])
        #expect(archived.prOutcome == nil)
        #expect(review.prOutcome?.mine == false && review.prOutcome?.offersCleanup == false)
    }

    @Test func theLineSurvivesARestartAndPhonesSeeTheOffer() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.newSession(title: "Ship it", show: false, space: .build)
        s.chat.items.append(.init(role: .user, text: "Open the PR", at: Date(timeIntervalSinceNow: -60)))
        hub.notePROutcomes([s.id: landing(.merged)])
        let restored = WorkSession(record: s.record)
        #expect(restored.prOutcome == s.prOutcome)
        #expect(restored.chat.items.map(\.text) == ["Open the PR", "Pull request #12 was merged into main."])

        let c = RemoteClient(FakeConnection())
        let got = try await engine.call("session.get", ["id": .string(s.id)], from: c)
        let o = try #require(got["session"]?["prOutcome"])
        #expect(o["state"]?.string == "merged" && o["asks"]?.bool == true && o["cleanUp"]?.bool == true)
        #expect(o["number"]?.int == 12 && o["question"]?.string == "Archive this session and clean up?")
        #expect(got["items"]?.array?.last?["role"]?.string == "status")

        await #expect(throws: RemoteError.self) {
            _ = try await engine.call("session.prAnswer", ["id": .string(s.id), "answer": "later"], from: c)
        }
        let answered = try await engine.call("session.prAnswer", ["id": .string(s.id), "answer": "keep"], from: c)
        #expect(answered["archived"]?.bool == false)
        let after = try await engine.call("session.get", ["id": .string(s.id)], from: c)
        #expect(after["session"]?["prOutcome"]?["asks"]?.bool == false)
        #expect(after["session"]?["prOutcome"]?["answer"]?.string == "keep")
    }

    @Test func theTrackerRemembersASessionsPullRequestUntilItCloses() {
        let open = WorkLanding(state: .pullRequest, branch: "feature/x", pr: WorkPR(number: 5, state: .open, head: "feature/x"))
        var facts = WorkLanding.Facts(branch: "feature/x")
        let m = LandingTracker.remember(nil, facts: facts, landing: open)
        #expect(m == LandingTracker.Memory(branch: "feature/x", tip: "", pr: 5, prOpen: true))
        let merged = WorkLanding(state: .main, branch: "feature/x", pr: WorkPR(number: 5, state: .merged, head: "feature/x"))
        #expect(LandingTracker.remember(m, facts: facts, landing: merged)?.prOpen == false)
        facts.branch = "feature/y"
        facts.tip = "abc"
        #expect(LandingTracker.remember(m, facts: facts, landing: WorkLanding(state: .local, branch: "feature/y"))
                == LandingTracker.Memory(branch: "feature/y", tip: "abc"))
    }
}
