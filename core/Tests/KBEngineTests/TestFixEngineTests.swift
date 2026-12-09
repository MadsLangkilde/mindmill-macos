import Foundation
import KBCore
import Testing
@testable import KBEngine

/// A build that failed says why, a session is asked to fix it, and the fixed version is built and delivered by itself.
@MainActor
@Suite struct TestFixEngineTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-testfix-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-testfix-\(UUID().uuidString)")!

    func makeEngine() throws -> MindmillEngine {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": []}]}"#
            .write(to: root.appendingPathComponent("kb.json"), atomically: true, encoding: .utf8)
        let platform = EnginePlatform(name: "Windows", machineWord: "PC", secrets: MemorySecretStore(), transport: FakeTransport(),
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        let engine = MindmillEngine(rootPath: root.path, platform: platform, remoteFolder: root.appendingPathComponent("remote"))
        engine.isolate(in: root.appendingPathComponent("data"))
        engine.reload()
        engine.tests.center.facts.gathered = Date()
        return engine
    }

    func client() -> RemoteClient { RemoteClient(FakeConnection()) }

    /// An Android app whose build command is `build`, in a folder of its own.
    func app(_ engine: MindmillEngine, build: String) throws -> TestTarget {
        let repo = root.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        var t = TestTarget(id: "app", type: .android, repo: repo.path, path: "", title: "App")
        t.method = "companion"
        t.buildCommand = build
        engine.tests.center.edit("alpha") { $0.targets = [t] }
        return t
    }

    static let broken = "printf 'e: file:///r/app/Foo.kt:3:1 Unresolved reference: bar\\n'; exit 1"
    static let fixed = "mkdir -p build/outputs/apk/debug && echo apk > build/outputs/apk/debug/app-debug.apk"

    @Test func aFailedBuildSaysWhyAndAFixIsBuiltAndDeliveredAgain() async throws {
        let engine = try makeEngine()
        _ = try app(engine, build: Self.broken)
        let tests = engine.tests

        let failed = try #require(await tests.deliver(scope: "alpha", targetID: "app"))
        #expect(failed.state == .failed && failed.number == 1)
        #expect(failed.message == "The build failed. Foo.kt:3:1: Unresolved reference: bar")

        tests.brainAvailable = { false }
        #expect(throws: ActionError.self) { try tests.fix(failed.id) }
        tests.brainAvailable = { true }

        let (s, continued) = try tests.fix(failed.id, note: "It broke after the login change")
        #expect(!continued && s.space == .build && s.project == "alpha" && s.title == "Fix the App build")
        let asked = try #require(tests.center.deliveries.first { $0.id == failed.id })
        #expect(asked.fix?.session == s.id && asked.fix?.note == "It broke after the login change")

        let status = try await engine.call("test.status", ["scope": "alpha"], from: client())
        let listed = try #require(status["deliveries"]?.array?.first { $0["id"]?.string == failed.id })
        #expect(listed["fix"]?["session"]?.string == s.id && listed["fix"]?["title"]?.string == "Fix the App build")

        tests.center.editTarget("alpha", "app") { $0.buildCommand = Self.fixed }
        #expect(tests.fixTurnEnded(s))
        var next: TestDelivery?
        for _ in 0..<100 {
            next = tests.center.deliveries.first { $0.fixes == failed.id && $0.state != .building }
            if next != nil, tests.center.working["app"] == nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let fixedBuild = try #require(next)
        #expect(fixedBuild.state == .sent && fixedBuild.session == s.id && fixedBuild.number == 2)
        #expect(!tests.center.deliveries.contains { $0.id == failed.id }, "the fix takes the failed build's place")
        #expect(!tests.fixTurnEnded(s), "a fix is built once")
    }

    @Test func buildingAgainReplacesAFailedBuildAndBuildsCanBeRemoved() async throws {
        let engine = try makeEngine()
        _ = try app(engine, build: Self.broken)
        let tests = engine.tests
        let first = try #require(await tests.deliver(scope: "alpha", targetID: "app"))
        #expect(first.state == .failed)
        let second = try #require(await tests.deliver(scope: "alpha", targetID: "app"))
        #expect(tests.center.deliveries.map(\.id) == [second.id], "the failed build made way for the new one")

        tests.center.editTarget("alpha", "app") { $0.buildCommand = Self.fixed }
        let good = try #require(await tests.deliver(scope: "alpha", targetID: "app"))
        #expect(good.state == .sent && good.number == 3)
        #expect(tests.center.deliveries.map(\.id) == [good.id])

        var building = TestDelivery(scope: "alpha", target: "app", kind: .apk, title: "App")
        building = tests.center.update(building)
        await #expect(throws: RemoteError.self) { try await engine.call("test.remove", ["delivery": .string(building.id)], from: client()) }
        let removed = try await engine.call("test.remove", ["delivery": .string(good.id)], from: client())
        #expect(removed["removed"]?.bool == true)
        #expect(tests.center.deliveries.map(\.id) == [building.id])
        #expect(!FileManager.default.fileExists(atPath: tests.center.root.appendingPathComponent(good.id).path))
    }

    @Test func theBuildsOwnSessionGoesOnUnlessANewOneIsWanted() throws {
        let engine = try makeEngine()
        engine.tests.brainAvailable = { true }
        let own = engine.sessions.newSession(title: "Login flow", project: "alpha", show: false, space: .build)
        var d = TestDelivery(scope: "alpha", target: "app", kind: .apk, title: "App")
        d.state = .failed
        d.session = own.id
        engine.tests.center.update(d)

        let first = try engine.tests.fix(d.id)
        #expect(first.continued && first.session.id == own.id)
        let second = try engine.tests.fix(d.id, newSession: true)
        #expect(!second.continued && second.session.id != own.id)
        #expect(engine.tests.center.deliveries.first?.fix?.session == second.session.id)

        var fine = TestDelivery(scope: "alpha", target: "app", kind: .apk, title: "App")
        fine.state = .installed
        engine.tests.center.update(fine)
        #expect(throws: ActionError.self) { try engine.tests.fix(fine.id) }
        #expect(try engine.tests.fix(fine.id, note: "It crashes when I log in").continued == false)
    }

    @Test func askingForABuildThatIsBuildingSaysSo() async throws {
        let engine = try makeEngine()
        _ = try app(engine, build: Self.fixed)
        engine.tests.center.working["app"] = "Building the APK…"
        let busy = await engine.actions.run("test.deliver", ["target": "app", "scope": "alpha"], channel: .remote)
        guard case .failed(let why) = busy else { Issue.record("\(busy)"); return }
        #expect(why.hasPrefix("App is already building (building the apk, started just now)"))
        let missing = await engine.actions.run("test.deliver", ["target": "nope", "scope": "alpha"], channel: .remote)
        guard case .failed(let none) = missing else { Issue.record("\(missing)"); return }
        #expect(none.contains("has no test target nope"))
    }
}

/// A project's repository can be cloned from the phone or the Mac, and a session can start incognito.
@MainActor
@Suite struct CloneAndIncognitoEngineTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-clone-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-clone-\(UUID().uuidString)")!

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

    @Test func clonesARepositoryIntoTheFolderPicked() async throws {
        let engine = try makeEngine()
        let home = root.appendingPathComponent("home")
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("code"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let made = await TestShell.run("git init -q && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m first", cwd: source,
                                       environment: ProcessInfo.processInfo.environment)
        #expect(made.code == 0)
        let folder = try await engine.cloneRepository(url: "file://" + source.path, into: "~/code", name: "app", home: home.path)
        #expect(folder["path"]?.string == "~/code/app" && folder["repository"]?.bool == true)
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent("code/app/.git").path))
        await #expect(throws: (any Error).self) {
            try await engine.cloneRepository(url: "file://" + root.appendingPathComponent("missing").path, into: "~/code", name: "gone", home: home.path)
        }
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("code/gone").path))
    }

    @Test func aSessionStartedIncognitoIsNeverSaved() throws {
        let engine = try makeEngine()
        let s = engine.sessions.newSession(title: "Secret", project: "alpha", show: true, space: .build, incognito: true)
        #expect(s.keeping == .incognito && s.keepingNote == SessionKeeping.incognitoNote)
        let plain = engine.sessions.newSession(title: "Normal", project: "alpha", show: true, space: .build)
        #expect(plain.keeping == .undecided)
    }
}

@Suite struct GitCredentialHelperTests {
    @Test func theTokenHelperAnswersFromTheEnvironmentOnly() async {
        var env = ProcessInfo.processInfo.environment
        env["MINDMILL_GIT_USER"] = "me"
        env["MINDMILL_GIT_SECRET"] = "s3cret"
        let r = await TestShell.run("printf 'protocol=https\\nhost=example.com\\n\\n' | git -c credential.helper= -c credential.helper=\(TestShell.quote(GitCredentialHelper.fromEnvironment)) credential fill",
                                    environment: env, timeout: 20)
        #expect(r.code == 0)
        #expect(r.output.contains("username=me") && r.output.contains("password=s3cret"))
        #expect(!GitCredentialHelper.fromEnvironment.contains("s3cret"))
    }
}
