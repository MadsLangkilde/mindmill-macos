import Foundation
import KBCore
import Testing
@testable import KBEngine

/// Test builds from the latest main, previews of options to choose between, facts waiting for a yes, tasks by voice
/// and when a session really waits on the user.
@MainActor
@Suite struct ReviewAndSourceEngineTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-review-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-review-\(UUID().uuidString)")!

    func write(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func makeEngine() throws -> MindmillEngine {
        try write("kb.json", #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": []}, {"id": "beta", "title": "Beta"}]}"#)
        try write("projects/alpha/facts/one.md", "---\ntitle: One\n---\nFirst.\n")
        defaults.set("Me", forKey: "myName")
        let platform = EnginePlatform(name: "Windows", machineWord: "PC", secrets: MemorySecretStore(), transport: FakeTransport(),
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        let engine = MindmillEngine(rootPath: root.path, platform: platform, remoteFolder: root.appendingPathComponent("remote"))
        engine.isolate(in: root.appendingPathComponent("data"))
        engine.reload()
        return engine
    }

    func sh(_ command: String, in dir: URL) async -> String {
        let env = ProcessInfo.processInfo.environment.merging(
            ["GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@example.com"]) { $1 }
        let r = await TestShell.run(command, cwd: dir, environment: env, timeout: 60)
        #expect(r.code == 0, "\(command): \(r.output)")
        return r.output
    }

    @Test func theLatestMainIsBuiltWithoutTouchingTheProjectsFolder() async throws {
        let engine = try makeEngine()
        let git = root.appendingPathComponent("git")
        try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
        _ = await sh("git init -q --bare -b main origin.git && git clone -q origin.git repo 2>/dev/null && git clone -q origin.git other 2>/dev/null", in: git)
        let repo = git.appendingPathComponent("repo")
        _ = await sh("git checkout -q -b main && echo one > a && printf 'local.properties\\n' > .gitignore && git add a .gitignore && git commit -qm one && git push -q -u origin main", in: repo)
        _ = await sh("echo sdk.dir=/x > local.properties && git checkout -q -b feature && echo wip > a", in: repo)
        let other = git.appendingPathComponent("other")
        _ = await sh("git pull -q origin main && git checkout -q main && echo two > b && git add b && git commit -qm two && git push -q origin main", in: other)

        let copy = try #require(await engine.tests.mainSnapshot(repo: repo.path))
        #expect(copy.branch == "main")
        #expect(copy.path.contains(TestSources.snapshotFolder))
        #expect(FileManager.default.fileExists(atPath: copy.path + "/b"), "the commit pushed since is there")
        #expect((try? String(contentsOfFile: copy.path + "/a", encoding: .utf8))?.contains("one") == true)
        #expect(FileManager.default.fileExists(atPath: copy.path + "/local.properties"), "the local file a build needs came along")
        #expect(await sh("git branch --show-current", in: repo).contains("feature"), "the project's folder stays on its branch")
        #expect((try? String(contentsOf: repo.appendingPathComponent("a"), encoding: .utf8))?.contains("wip") == true, "and keeps its work")
        #expect(!(await sh("git worktree list --porcelain", in: repo)).isEmpty)
        let listed = TestSources.checkouts(porcelain: await sh("git worktree list --porcelain", in: repo))
        #expect(!listed.contains { $0.path.contains(TestSources.snapshotFolder) }, "no session takes it for its copy")

        _ = await sh("echo three > c && git add c && git commit -qm three && git push -q origin main", in: other)
        let again = try #require(await engine.tests.mainSnapshot(repo: repo.path))
        #expect(again.path == copy.path)
        #expect(FileManager.default.fileExists(atPath: again.path + "/c"), "the next build fetches again")

        let plain = root.appendingPathComponent("plain")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        #expect(await engine.tests.mainSnapshot(repo: plain.path) == nil, "a folder without git builds as it is")
    }

    @Test func aReplysPreviewsBecomeASlideshowThePhonesCanOpen() async throws {
        let engine = try makeEngine()
        let designs = root.appendingPathComponent("designs")
        try FileManager.default.createDirectory(at: designs.appendingPathComponent("img"), withIntermediateDirectories: true)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: designs.appendingPathComponent("a.png"))
        try Data([1, 2, 3]).write(to: designs.appendingPathComponent("img/logo.png"))
        try #"<html><body><img src="img/logo.png"><img src="../secret.png"></body></html>"#.write(
            to: designs.appendingPathComponent("b.html"), atomically: true, encoding: .utf8)
        let s = engine.sessions.newSession(title: "Buttons", project: "alpha", show: false, space: .build)
        s.chat.items.append(.init(role: .user, text: "Which style?"))
        s.chat.items.append(.init(role: .assistant, text: """
        **Which style?**

        ```previews
        Rounded | \(designs.path)/a.png
        Square | \(designs.path)/b.html
        Missing | \(designs.path)/nope.png
        ```

        ```choices
        Rounded (Recommended)
        Square
        ```
        """))
        let c = RemoteClient(FakeConnection())
        let got = try await engine.call("session.get", ["id": .string(s.id)], from: c)
        let previews = try #require(got["items"]?.array?.last?["previews"])
        #expect(previews["titles"]?.strings == ["Rounded", "Square", "Missing"])
        let id = try #require(previews["id"]?.string)
        let folder = engine.previewFolder(id)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("slide1.png").path))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("slide2/index.html").path))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("slide2/img/logo.png").path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("secret.png").path))
        let page = try String(contentsOf: folder.appendingPathComponent("index.html"), encoding: .utf8)
        #expect(page.contains("Couldn't find nope.png"))
        #expect(got["items"]?.array?.first?["previews"] == nil)
        #expect(s.crewState == .waiting, "previews before the choices still leave it waiting")
    }

    @Test func factsWaitingForAYesAreListedFromEveryScope() async throws {
        let engine = try makeEngine()
        try write("projects/alpha/inbox/new-fact.md", "---\ntitle: The API uses OAuth\nproposed_section: facts\nproposed_by: session:x\nreason: Seen in the code\n---\nThe API uses OAuth 2.\n")
        try write("projects/beta/inbox/change.md", "---\ntitle: One is two now\nupdates: alpha/facts/one\nquestion: Is it two?\n---\nTwo.\n")
        try write("projects/beta/inbox/idea.md", "---\ntitle: Not a fact\nproposed_section: ideas\n---\nX.\n")
        engine.reload()
        let c = RemoteClient(FakeConnection())
        let list = try #require(try await engine.call("facts.pending", [:], from: c)["entries"]?.array)
        #expect(list.count == 2)
        let new = try #require(list.first { $0["kind"]?.string == "new" })
        #expect(new["scope"]?.string == "alpha" && new["reason"]?.string == "Seen in the code")
        let change = try #require(list.first { $0["kind"]?.string == "change" })
        #expect(change["updatesTitle"]?.string == "One" && change["question"]?.string == "Is it two?")
        await #expect(throws: (any Error).self) { _ = try await engine.call("facts.decide", ["id": "alpha/facts/one", "decision": "approve"], from: c) }
    }

    @Test func tasksAreKeptInMindmillsOwnTrackerByVoice() async throws {
        let engine = try makeEngine()
        let made = try await engine.actions.run("task.create", ["title": "Write the release notes", "scope": "alpha", "description": "For 2.0"], channel: .ui)
        guard case .done(let r) = made else { Issue.record("not done: \(made)"); return }
        let id = try #require(r.data["id"]?.int)
        let listed = try await engine.actions.run("tasks.list", ["scope": "alpha"], channel: .ui)
        guard case .done(let l) = listed else { Issue.record("not listed"); return }
        #expect(l.data["items"]?.array?.first?["title"]?.string == "Write the release notes")
        let done = try await engine.actions.run("task.update", ["id": .number(Double(id)), "scope": "alpha", "state": "done"], channel: .ui)
        guard case .done = done else { Issue.record("not updated: \(done)"); return }
        #expect(LocalTracker.load(scope: "alpha", root: root).item(id)?.state == "Done")
        #expect(LocalTracker.load(scope: "alpha", root: root).item(id)?.description == "For 2.0")
    }

    @Test func aQuestionFollowedByAnErrorIsntWaitingAnyMore() throws {
        let engine = try makeEngine()
        let s = engine.sessions.newSession(title: "Q", project: "alpha", show: false, space: .build)
        s.chat.items.append(.init(role: .assistant, text: "**Go?**\n\n```choices\nYes (Recommended)\nNo\n```"))
        #expect(s.crewState == .waiting)
        s.chat.items.append(.init(role: .tool, text: "Bash\tls"))
        #expect(s.crewState == .waiting, "a tool line after it doesn't change that")
        s.chat.items.append(.init(role: .error, text: "Claude stopped."))
        #expect(s.crewState != .waiting)
        #expect(s.waitingChoices == nil)
    }

    @Test func meetingNotesAreListedByKindAndDaysAndEditedFromThePhone() async throws {
        let engine = try makeEngine()
        try write("projects/alpha/meetings/2026-12-07-stand-up.md", "---\ntitle: Team stand-up\ndate: 2026-12-07\nstart: \"09:00\"\n---\n\n## Prep\n\nGoal.\n\n## Raw notes\n\n- a\n\n## Transcript\n\n[09:00] Room: hi\n")
        try write("projects/beta/meetings/2026-12-08-refinement.md", "---\ntitle: Weekly refinement\ndate: 2026-12-08\n---\n\n## Summary\n\nDone.\n")
        try write("projects/beta/meetings/2026-12-09-empty.md", "---\ntitle: Empty\ndate: 2026-12-09\n---\n\n## Raw notes\n")
        engine.reload()
        let c = RemoteClient(FakeConnection())
        let all = try await engine.call("meetings.notes", [:], from: c)
        #expect(all["notes"]?.array?.compactMap { $0["title"]?.string } == ["Weekly refinement", "Team stand-up"])
        #expect(all["kinds"]?.array?.compactMap { $0["key"]?.string } == ["standup", "refinement"])
        let standups = try await engine.call("meetings.notes", ["kind": "standup"], from: c)
        #expect(standups["notes"]?.array?.count == 1)
        #expect(standups["kinds"]?.array?.count == 2, "the kinds don't shrink with the one picked")
        let day = try await engine.call("meetings.notes", ["from": "2026-12-08", "to": "2026-12-08"], from: c)
        #expect(day["notes"]?.array?.first?["summary"]?.string == "Done.")
        #expect(try await engine.call("meetings.notes", ["scope": "alpha"], from: c)["notes"]?.array?.count == 1)

        let saved = try await engine.call("meeting.notes.save", ["id": "alpha/meetings/2026-12-07-stand-up", "notes": "- a\n- b",
                                                                  "summary": "We met."], from: c)
        #expect(saved["note"]?["summary"]?.string == "We met.")
        let text = try String(contentsOf: root.appendingPathComponent("projects/alpha/meetings/2026-12-07-stand-up.md"), encoding: .utf8)
        #expect(text.contains("- a\n- b") && text.contains("## Summary") && text.contains("[09:00] Room: hi") && text.contains("Goal."))
        await #expect(throws: (any Error).self) { _ = try await engine.call("meeting.notes.save", ["id": "alpha/facts/one", "notes": "x"], from: c) }
    }
}
