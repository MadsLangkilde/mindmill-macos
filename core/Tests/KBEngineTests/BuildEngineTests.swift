import Foundation
import KBCore
import Testing
@testable import KBEngine

/// Build mode in the engine: sessions and their crew, the factory loop over a fake tracker, and the remote methods.
/// No Claude Code here: `claude` isn't found, so a message to a session fails to start it and the session waits.
@MainActor
@Suite struct BuildEngineTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-build-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-build-\(UUID().uuidString)")!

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

    var crew: URL { root.appendingPathComponent("data/crew") }

    func order(_ json: String, _ n: Int) throws {
        let dir = crew.appendingPathComponent("orders")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try json.write(to: dir.appendingPathComponent(String(format: "%04d.json", n)), atomically: true, encoding: .utf8)
    }

    @Test func kbNewOutputGivesTheIDOnEitherLayout() {
        #expect(MindmillEngine.newEntryID("alpha/facts/x\n/Users/me/kb/projects/alpha/facts/x.md\n") == "alpha/facts/x")
        #expect(MindmillEngine.newEntryID("alpha/facts/x /Users/me/kb/x.md") == "alpha/facts/x")
        #expect(MindmillEngine.newEntryID("") == "")
    }

    @Test func newSessionsAreSavedShownAndReportWhenClaudeIsMissing() throws {
        let engine = try makeEngine()
        var shown: [String] = []
        var reported: [(String, Bool)] = []
        engine.sessions.onShow = { shown.append($0.id) }
        engine.onReport = { reported.append(($0, $1)) }
        let s = engine.sessions.newSession(title: "Try it", message: "Hello", space: .build)
        #expect(s.project == "alpha")
        #expect(shown == [s.id])
        #expect(reported.last?.1 == true)
        #expect(s.chat.items.isEmpty)
        let overseer = engine.sessions.ensureOverseer(scope: nil)
        #expect(overseer.project == nil && overseer.workingDirectory.standardizedFileURL == root.standardizedFileURL)
        engine.sessions.save()
        let saved = SessionStore.load(from: engine.sessions.storeURL)
        #expect(saved.map(\.id) == [overseer.id])
    }

    @Test func aKeptQuestionMovesToTheWorkOfTheSpaceChosen() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.newSession(title: "Ask", about: SessionRecord.assistantAbout, show: false, space: .plan, ask: true)
        #expect(hub.filingGuess(s) == .plan)
        s.chat.items.append(.init(role: .user, text: "Why does the login test fail on my branch?"))
        #expect(hub.filingGuess(s) == .build)
        hub.file(s, in: .build)
        #expect(!s.ask && s.space == .build && !s.isAssistant)
    }

    @Test func eachProjectHasItsOwnOverview() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        engine.scope = nil
        let all = hub.ensureOverseer()
        #expect(all.project == nil)
        engine.scope = "alpha"
        let alpha = hub.ensureOverseer()
        #expect(alpha !== all && alpha.project == "alpha" && hub.overseer === alpha)
        let a = hub.newSession(title: "A", project: "alpha", role: .lead, show: false, space: .build)
        let b = hub.newSession(title: "B", project: "beta", role: .lead, show: false, space: .build)
        #expect(hub.covers(alpha, a) && !hub.covers(alpha, b) && hub.covers(all, b))
        #expect(hub.overseer(of: a) === alpha && hub.overseer(of: b) === all)
        #expect(hub.ensureOverseer(for: b).project == "beta")
        engine.scope = nil
        #expect(hub.overseer === all)
        let listed = engine.sessionItems(scope: "alpha", archived: false).filter { $0["role"]?.string == "overseer" }
        #expect(listed.map { $0["id"]?.string } == [alpha.id])
    }

    @Test func backgroundSessionsASkillStartsShowUnderTheSessionThatStartedThem() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        hub.claudeProjects = root.appendingPathComponent("claude-projects")
        let lead = hub.newSession(title: "Overwatch", show: false, space: .build)
        try order(#"{"kind": "background", "from": "\#(lead.id)", "names": ["twin-*-400123"]}"#, 1)
        hub.processOrders()
        try write("claude-projects/-x/bg-ios.jsonl", [
            #"{"type":"user","message":{"role":"user","content":"Review the plan"},"timestamp":"2026-12-11T16:00:00.000Z"}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Reviewed."},{"type":"tool_use","name":"Bash","input":{"command":"ls","description":"List"}}]}}"#,
        ].joined(separator: "\n") + "\n")
        let now = Date()
        hub.update(with: [
            BackgroundSession(id: "a1", sessionID: "bg-ios", cwd: "/tmp", name: "twin-ios-400123", state: "working", startedAt: now),
            BackgroundSession(id: "b2", sessionID: "other", cwd: "/tmp", name: "something else", state: "working", startedAt: now),
        ])
        let members = hub.members(of: lead)
        #expect(members.map(\.title) == ["twin-ios-400123"])
        #expect(lead.role == .lead)
        let m = try #require(members.first)
        #expect(m.crewState == .working)
        #expect(m.chat.items.map(\.role) == [.user, .assistant, .tool])
        hub.send("Hello", in: m)
        #expect(m.chat.items.last?.role == .status)
        hub.update(with: [])
        #expect(m.crewState == .stopped)
        #expect(m.record.background == BackgroundRun(id: "a1", name: "twin-ios-400123"))
        hub.save()
        #expect(SessionStore.load(from: hub.storeURL).contains { $0.background?.id == "a1" && $0.parentID == lead.id })

        let old = BackgroundSession(id: "c3", sessionID: "c3c3c3c3-0000", cwd: "/tmp", name: "twin-old", state: "blocked",
                                    startedAt: now.addingTimeInterval(-7_200))
        try order(#"{"kind": "background", "from": "\#(lead.id)", "resumes": ["c3c3c3c3-0000"]}"#, 2)
        hub.processOrders()
        hub.update(with: [old])
        #expect(hub.members(of: lead).map(\.title).contains("twin-old"))
    }

    @Test func aSessionAsksToTrustFoldersAndTheUsersYesWritesClaudeCodesSetting() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        hub.trustConfig = root.appendingPathComponent("claude.json")
        try write("claude.json", #"{"numStartups": 3, "projects": {"/r/android": {"hasTrustDialogAccepted": true, "x": 1}}}"#)
        let s = hub.newSession(title: "Overwatch", show: false, space: .build)
        try order(#"{"kind": "trust", "from": "\#(s.id)", "folders": ["/r/ios", "/r/android/sub"], "why": "twin run"}"#, 1)
        hub.processOrders()
        #expect(s.trustAsk == TrustAsk(folders: ["/r/ios", "/r/android/sub"], why: "twin run"))
        #expect(s.crewState == .waiting)
        try hub.answerTrust(s, trust: true)
        #expect(s.trustAsk == nil)
        #expect(ClaudeTrust.isTrusted("/r/ios", config: hub.trustConfig))
        #expect(!ClaudeTrust.isTrusted("/r/ios/worktree", config: hub.trustConfig))
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: hub.trustConfig)) as? [String: Any]
        #expect(saved?["numStartups"] as? Int == 3)
        #expect((saved?["projects"] as? [String: Any])?["/r/android"] as? [String: AnyHashable] == ["hasTrustDialogAccepted": true, "x": 1])
    }

    @Test func moreWorkOnTheSameItemGoesUnderItsLead() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let first = hub.newSession(title: "#7 Do it", about: "wi:7", show: false, space: .build)
        let second = hub.newSession(title: "#7 tests", about: "wi:7", show: false, space: .build)
        #expect(first.role == .lead)
        #expect(second.role == .member)
        #expect(second.parentID == first.id)
        #expect(hub.members(of: first).map(\.id) == [second.id])
        #expect(first.pendingSetup?.contains("You now lead this work") == true)
        hub.setArchived(first, true)
        #expect(hub.isArchived(second))
        #expect(hub.archivedBuildSessions.map(\.id) == [first.id])
        hub.detach(second)
        #expect(second.role == .solo && second.parentID == nil)
    }

    @Test func openingAWorkItemSendsNothingAndReusesItsSession() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let item = MyWork.Item(id: 9, type: "pbi", title: "Do it", state: "New", sprint: "", project: "alpha", url: "",
                               stage: .notStarted, prs: [])
        let s = hub.openItem(item, show: false)
        #expect(s.about == "wi:9" && s.space == .build && s.project == "alpha" && s.title == "#9 Do it")
        #expect(s.chat.items.isEmpty && !s.chat.isBusy)
        #expect(hub.openItem(item, show: false).id == s.id)
    }

    @Test func aProjectWithItsOwnWaysToStartAsksHowFirst() throws {
        let engine = try makeEngine()
        let item = MyWork.Item(id: 4, type: "pbi", title: "Debug row", state: "New", project: "alpha", stage: .notStarted)
        #expect(engine.sessions.defaultPace(item) == .guided)
        try write(".claude/skills/overwatch/SKILL.md", "---\nname: overwatch\ndescription: Plan a task and start the platform sessions\n---\nBody\n")
        #expect(engine.sessions.defaultPace(item) == .ask)
        try write(".claude/skills/implement/SKILL.md", "---\nname: implement\n---\n")
        #expect(engine.sessions.defaultPace(item) == .guided)
    }

    @Test func crewOrdersStartArchiveAndWriteTheState() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let lead = hub.newSession(title: "Feature", show: false, space: .build)
        try order(#"{"kind": "start", "title": "Part A", "parent": "\#(lead.id)", "text": "Do A", "from": "\#(lead.id)"}"#, 1)
        hub.tick()
        let member = try #require(hub.list.first { $0.title == "Part A" })
        #expect(lead.role == .lead)
        #expect(lead.pendingSetup?.contains("You now lead this work") == true)
        #expect(member.role == .member && member.parentID == lead.id && member.space == .build)
        let state = try JSONDecoder().decode(CrewState.self, from: Data(contentsOf: crew.appendingPathComponent("state.json")))
        #expect(Set(state.sessions.map(\.id)) == [lead.id, member.id])
        try order(#"{"kind": "archive", "to": "\#(lead.id)"}"#, 2)
        hub.tick()
        #expect(lead.archived == true && member.archived == true)
        #expect(hub.topLevelBuildSessions.isEmpty)
    }

    @Test func leadsGetTheirSetUpAndStrategiesMoveSessionsToBuild() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.startLead(NewLeadRequest(title: "Big job", project: "alpha", helpers: .fixed, helperCount: 2))
        #expect(s.role == .lead)
        #expect(s.pendingSetup?.contains("exactly 2 sessions") == true)
        let plan = hub.newSession(title: "Thinking", show: false, space: .plan)
        var st = Strategy(slug: "crew", title: "Crew")
        st.spawns = true
        var reported: [String] = []
        engine.onReport = { text, _ in reported.append(text) }
        hub.applyStrategy(st, to: plan)
        #expect(plan.role == .lead && plan.space == .build && plan.strategy == "crew")
        #expect(reported.contains { $0.contains("moved to Build") })
        #expect(SessionHub.allowPattern("Bash(npm run build)") == "Bash(npm:*)")
    }

    @Test func remoteMethodsListSessionsWithLinkedOnesAndArchive() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let build = hub.newSession(title: "Build one", show: false, space: .build)
        let plan = hub.newSession(title: "Plan one", show: false, space: .plan)
        var linkedArchived = false
        hub.linkedItems = { _ in
            [SessionHub.LinkedItem(updated: Date(), archived: linkedArchived,
                                   json: ["id": "link:ask:alpha", "space": "plan", "title": "Ask: what?", "needsYou": false])]
        }
        hub.archiveLinked = { id, on in
            guard id == "link:ask:alpha" else { return false }
            linkedArchived = on
            return true
        }
        let c = RemoteClient(FakeConnection())
        let list = try await engine.call("sessions.list", ["scope": "alpha"], from: c)
        let ids = Set(list["sessions"]?.array?.compactMap { $0["id"]?.string } ?? [])
        #expect(ids == [build.id, plan.id, "link:ask:alpha"])
        _ = try await engine.call("session.archive", ["id": "link:ask:alpha", "archived": true], from: c)
        _ = try await engine.call("session.archive", ["id": .string(plan.id), "archived": true], from: c)
        let after = try await engine.call("sessions.list", [:], from: c)
        #expect(after["sessions"]?.array?.compactMap { $0["id"]?.string } == [build.id])
        let got = try await engine.call("session.get", ["id": .string(build.id)], from: c)
        #expect(got["session"]?["space"]?.string == "build")
        #expect(got["denials"]?.array?.isEmpty == true)
        await #expect(throws: RemoteError.self) { _ = try await engine.call("session.get", ["id": "nope"], from: c) }
        let structure = engine.buildStructureExtras(scope: "alpha")
        #expect(structure.buildScopes.first?.count == 1)
        let asked = try await engine.call("session.new", ["space": "plan", "scope": "alpha", "message": "Hi", "assistant": true, "spoken": true], from: c)
        #expect(hub.session(asked["id"]?.string)?.isAssistant == true)
        let built = try await engine.call("session.new", ["space": "build", "scope": "alpha", "assistant": true], from: c)
        #expect(hub.session(built["id"]?.string)?.isAssistant == false)
        #expect(hub.session(built["id"]?.string)?.space == .build)
        _ = try await engine.call("session.send", ["id": .string(build.id), "text": "Hello", "spoken": true], from: c)
        let stopped = try await engine.call("session.stop", ["id": .string(build.id)], from: c)
        #expect(stopped["stopped"]?.bool == true)
        #expect(hub.session(build.id)?.chat.isBusy == false)
        await #expect(throws: RemoteError.self) { _ = try await engine.call("session.stop", ["id": "nope"], from: c) }
        let items = try await engine.call("tracker.items", ["scope": "alpha"], from: c)
        #expect(items["items"]?.array?.isEmpty == true)
    }

    // MARK: The factory

    func factoryEngine(items: [TrackerBacklog.Item], parallel: Int = 1) throws -> (MindmillEngine, String) {
        let engine = try makeEngine()
        engine.tracker.backlog = TrackerBacklog(me: "Me", items: items)
        engine.tracker.backlogFetched = Date()
        var rules = FactoryRules()
        rules.scopes = ["alpha"]
        rules.maxParallel = parallel
        let id = engine.factories.save(id: nil, name: "Line", rules: rules)
        #expect(rules.problems.isEmpty)
        let i = try #require(engine.factories.list.firstIndex { $0.id == id })
        engine.factories.list[i].run = FactoryRun(endsAt: nil)
        return (engine, id)
    }

    func tick(_ engine: MindmillEngine) {
        engine.factories.lastTick = .distantPast
        engine.factories.tick()
    }

    @Test func theFactoryPicksMyItemsOneAtATimeAndFollowsThem() throws {
        let (engine, id) = try factoryEngine(items: [
            TrackerBacklog.Item(id: 7, title: "Do it", scope: "alpha", assignee: "Me", mine: true),
            TrackerBacklog.Item(id: 8, title: "Elsewhere", scope: "beta", assignee: "Me", mine: true),
            TrackerBacklog.Item(id: 9, title: "Next", scope: "alpha", assignee: "Me", mine: true),
            TrackerBacklog.Item(id: 10, title: "Someone else's", scope: "alpha", assignee: "Ann"),
        ])
        tick(engine)
        var run = try #require(engine.factories.factory(id)?.run)
        #expect(run.tasks.map(\.workItem) == [7])
        let s = try #require(engine.sessions.session(run.tasks[0].sessionID))
        #expect(s.about == "wi:7" && s.space == .build && s.title == "#7 Do it")
        tick(engine)
        #expect(engine.factories.factory(id)?.run?.tasks.count == 1)

        var checkpoints: [String?] = []
        engine.factories.onCheckpoint = { _, c in checkpoints.append(c) }
        engine.sessions.execute(.factoryAsk(from: s.id, text: "Which database?", options: ["A", "B"], checkpoint: "before-pr"))
        #expect(engine.factories.questionCount == 1)
        #expect(checkpoints == ["before-pr"])
        let q = try #require(engine.factories.allOpenQuestions().first)
        #expect(q.workItem == 7)
        engine.factories.answer(id, q.id, answer: "A")
        #expect(engine.factories.questionCount == 0)

        engine.sessions.delete(s)
        tick(engine)
        run = try #require(engine.factories.factory(id)?.run)
        #expect(run.tasks.first { $0.workItem == 7 }?.outcome == "Session deleted")
        #expect(run.tasks.map(\.workItem) == [7, 9])
    }

    @Test func aPauseOrAStopHoldsWhatTheFactoryTellsASessionAndPuttingAnItemBackStartsItAfresh() async throws {
        let (engine, id) = try factoryEngine(items: [TrackerBacklog.Item(id: 7, title: "Do it", scope: "alpha", assignee: "Me", mine: true)])
        tick(engine)
        var run = try #require(engine.factories.factory(id)?.run)
        let s = try #require(engine.sessions.session(run.tasks.first?.sessionID))

        #expect(engine.factories.pause(id) == 0)
        #expect(s.held && engine.factories.factory(id)?.run?.heldSessions == [s.id])
        try write("projects/alpha/facts/two.md", "---\ntitle: Two\n---\nSecond.\n")
        engine.reload()
        tick(engine)
        #expect(s.inbox.count == 1 && s.inbox.first?.text.contains("“Two”") == true)
        engine.factories.resume(id)
        #expect(!s.held && s.inbox.isEmpty && engine.factories.factory(id)?.run?.heldSessions == nil)

        engine.sessions.stop(s)
        try write("projects/alpha/facts/three.md", "---\ntitle: Three\n---\nThird.\n")
        engine.reload()
        tick(engine)
        #expect(s.held && s.inbox.count == 1)

        let outcome = await engine.actions.run("factory.item.requeue", ["factory": "Line", "all": true, "note": "Use PixelLab"], channel: .ui)
        guard case .done(let r) = outcome else { Issue.record("\(outcome)"); return }
        #expect(r.speech == "Put #7 back in Up next in Line; its session is archived, and the factory starts it again by its rules.")
        #expect(engine.sessions.isArchived(s))
        #expect(engine.factories.factory(id)?.run?.restarts?.first?.note == "Use PixelLab")
        tick(engine)
        run = try #require(engine.factories.factory(id)?.run)
        #expect(run.tasks.map(\.workItem) == [7] && run.tasks[0].sessionID != s.id)
        #expect(run.restarts == nil)

        guard case .confirm(let token, _) = await engine.actions.run("factory.item.requeue", ["factory": "Line", "work_items": "#7, 8"], channel: .voice) else {
            Issue.record("putting items back asks first"); return
        }
        guard case .done(let again) = await engine.actions.confirm(token, channel: .voice) else { Issue.record("confirmed"); return }
        #expect(again.speech.hasPrefix("Put #7 and #8 back in Up next in Line; their sessions are archived"))
    }

    @Test func theRequeueReplyNamesWhatIsLeftOpen() {
        var r = FactoryRequeue()
        r.items = [1, 2, 3]
        r.openPRs = [1: [12], 2: [], 3: [13, 14]]
        r.elsewhere = [3: "Jira"]
        r.busyElsewhere = [2]
        #expect(FactoryRequeueText.reply(r, factory: "Line", paused: true) == "Put #1, #2 and #3 back in Up next in Line; their sessions are archived, and the factory starts them again once you resume it. Pull requests still open: 12 for #1 and 13 and 14 for #3. Close them if the work starts over. #3 still shows as started in Jira. #2 has another session on it, so the factory leaves it until that session is archived.")
        #expect(FactoryRequeueText.reply(FactoryRequeue(), factory: "Line", state: .stopped).hasSuffix("archived. Start the factory to pick them up."))
    }

    @Test func aFactoryWhoseTimeIsUpStopsOnceNothingIsBusy() throws {
        let (engine, id) = try factoryEngine(items: [])
        let i = try #require(engine.factories.list.firstIndex { $0.id == id })
        engine.factories.list[i].run?.endsAt = Date().addingTimeInterval(-60)
        tick(engine)
        #expect(engine.factories.factory(id)?.run?.status == .stopped)
        let status = engine.factoryStatus()
        #expect(status.first?["status"]?.string == "stopped")
    }

    @Test func factoryEditorMethodsSaveAndDelete() async throws {
        let engine = try makeEngine()
        let c = RemoteClient(FakeConnection())
        let empty = try await engine.call("factory.config.get", [:], from: c)
        #expect(empty["name"]?.string == "Software Factory")
        await #expect(throws: RemoteError.self) {
            _ = try await engine.call("factory.config.save", ["name": "No scopes", "rules": ["scopes": []]], from: c)
        }
        let saved = try await engine.call("factory.config.save", ["name": "Line", "rules": ["scopes": ["alpha"]]], from: c)
        let id = try #require(saved["id"]?.string)
        #expect(engine.factories.factory(id)?.rules.scopes == ["alpha"])
        let stored = try Data(contentsOf: engine.factories.storeURL)
        #expect(Factory.decodeList(stored).map(\.id) == [id])
        var deleted: [String] = []
        engine.factories.onDeleted = { deleted.append($0) }
        _ = try await engine.call("factory.config.delete", ["id": .string(id)], from: c)
        #expect(engine.factories.list.isEmpty && deleted == [id])
        let outcome = await engine.actions.run("factories.status", [:], channel: .remote)
        #expect(outcome.text == "There are no factories yet.")
    }

    // MARK: Testing

    @Test func iPhoneBuildsNeedAMacAndSayWhyFromTheCheck() {
        let check = CompatibilityResult(checked: Date(), findings: [
            .init(title: "No Xcode", detail: "Windows has no Xcode.", canStill: "Run the unit tests.", cannot: "Build the iOS app."),
        ], fingerprint: "x")
        let why = TestRunner.unsupported(kind: .testflight, own: [], machine: "PC", compatibility: check)
        #expect(why?.contains("need a Mac") == true)
        #expect(why?.contains("Build the iOS app.") == true && why?.contains("Run the unit tests.") == true)
        #expect(TestRunner.unsupported(kind: .iosDevice, own: [.iosDevice], machine: "Mac", compatibility: nil) == nil)
        for kind in [DeliveryKind.apk, .url, .preview] {
            #expect(TestRunner.unsupported(kind: kind, own: [], machine: "PC", compatibility: nil) == nil)
        }
    }

    @Test func portableFactsReadAdbAndTailscale() {
        let devices = TestRunner.androidDevices("List of devices attached\nemulator-5554 device product:x model:Pixel_8 device:y\nR5CT unauthorized usb:1\n")
        #expect(devices.map(\.kind) == [.androidEmulator, .android])
        #expect(devices.first?.name == "Pixel_8" && devices.first?.booted == true && devices.last?.paired == false)
        var f = TestEnvironmentFacts()
        TestRunner.readTailscale(#"{"BackendState": "Running", "Self": {"DNSName": "pc.tail.ts.net.", "TailscaleIPs": ["100.1.2.3", "fd7a::1"]}, "CertDomains": ["pc.tail.ts.net"]}"#, into: &f)
        #expect(f.tailscaleRunning && f.tailscaleName == "pc.tail.ts.net" && f.tailscaleIP == "100.1.2.3" && f.tailscaleHTTPS)
    }

    @Test func testingMethodsAnswerOnTheEngineAndMarkIPhoneTargetsUnavailable() async throws {
        let engine = try makeEngine()
        var plan = ScopeTestPlan()
        var t = TestTarget(type: .ios, repo: root.path, path: "", title: "App")
        t.method = "testflight"
        plan.targets = [t]
        engine.tests.center.store["alpha"] = plan
        engine.tests.center.facts.gathered = Date()
        let c = RemoteClient(FakeConnection())
        let status = try await engine.call("test.status", ["scope": "alpha"], from: c)
        let target = try #require(status["targets"]?.array?.first)
        #expect(target["ready"]?.bool == false)
        #expect(target["unavailable"]?.string?.contains("need a Mac") == true)
        let delivered = await engine.tests.deliver(scope: "alpha", targetID: t.id)
        #expect(delivered?.state == .failed)
        #expect(delivered?.message?.contains("need a Mac") == true)
        await #expect(throws: RemoteError.self) { _ = try await engine.call("test.send", ["delivery": "nope"], from: c) }
        let cards = try await engine.call("review.list", [:], from: c)
        #expect(cards["cards"]?.array?.isEmpty == true, "review cards are gone; older phones get none")
    }

    /// A git command for the test's own repository, off the main actor so other tests' timing isn't held up.
    func sh(_ command: String, in dir: URL) async {
        let env = ProcessInfo.processInfo.environment.merging(
            ["GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@example.com"]) { $1 }
        let r = await TestShell.run(command, cwd: dir, environment: env, timeout: 60)
        #expect(r.code == 0, "\(command): \(r.output)")
    }

    @Test func theBoardSaysWhetherAnItemsCodeIsInMainYet() async throws {
        let git = root.appendingPathComponent("git")
        try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
        await sh("git init -q --bare -b main origin.git && git clone -q origin.git repo 2>/dev/null; cd repo && git checkout -q -b main && echo a > a && git add a && git commit -qm one && git push -q -u origin main && git remote set-head origin main", in: git)
        let repo = git.appendingPathComponent("repo")
        let (engine, id) = try factoryEngine(items: [TrackerBacklog.Item(id: 7, title: "Do it", scope: "alpha", assignee: "Me", mine: true)])
        try write("kb.json", #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": ["\#(repo.path)"]}]}"#)
        engine.reload()
        tick(engine)
        let s = try #require(engine.sessions.session(engine.factories.factory(id)?.run?.tasks.first?.sessionID))
        #expect(s.workingDirectory.standardizedFileURL.path == repo.standardizedFileURL.path)

        await sh("git worktree add -q -b feature/7-do-it ../repo-wt-7 && cd ../repo-wt-7 && echo b > b && git add b && git commit -qm two", in: repo)
        s.folders = [git.appendingPathComponent("repo-wt-7").path]
        await engine.factories.refreshLandings(id, force: true)
        let t = try #require(engine.factories.factory(id)?.run?.tasks.first)
        var l = try #require(engine.factories.landing(t))
        #expect(l.state == .local && l.branch == "feature/7-do-it" && l.unpushed == 1 && l.main == "main")

        await sh("git push -q -u origin feature/7-do-it", in: git.appendingPathComponent("repo-wt-7"))
        await engine.factories.refreshLandings(id, force: true)
        l = try #require(engine.factories.landing(t))
        #expect(l.state == .pushed && l.unpushed == 0)

        await sh("git merge -q --no-ff feature/7-do-it -m merge && git push -q origin main", in: repo)
        await engine.factories.refreshLandings(id, force: true)
        #expect(engine.factories.landing(t)?.state == .main)

        let outcome = await engine.actions.run("factory.board", ["factory": "Line"], channel: .ui)
        guard case .done(let r) = outcome else { Issue.record("\(outcome)"); return }
        let lanes: [JSONValue] = r.data["lanes"]?.array ?? []
        let ids: [String] = lanes.map { $0["id"]?.string ?? "" }
        #expect(ids == ["upNext", "working", "needsYou", "review", "done"])
        let cards: [JSONValue] = lanes.flatMap { $0["cards"]?.array ?? [] }
        let landing = cards.first { $0["workItem"]?.int == 7 }?["landing"]
        #expect(landing?["state"]?.string == "main")
        #expect(landing?["branch"]?.string == "feature/7-do-it")
        let inMain: [Int] = r.data["main"]?["inMain"]?.array?.compactMap(\.int) ?? []
        #expect(inMain == [7])
        #expect(r.speech.contains("In main: #7."))
        #expect(engine.factoryStatus().first?["mainText"]?.string == "In main: #7.")
        #expect(engine.sessionJSON(s)["factory"]?["name"]?.string == "Line")
    }

    // MARK: Finishing up, sessions about a factory, the archive

    @Test func aFactoryFinishingUpKeepsRunningOrStopsAtOnce() async throws {
        let (engine, id) = try factoryEngine(items: [TrackerBacklog.Item(id: 7, title: "Do it", scope: "alpha", assignee: "Me", mine: true)])
        tick(engine)
        let i = try #require(engine.factories.list.firstIndex { $0.id == id })
        engine.factories.list[i].run?.status = .windingDown
        let kept = await engine.actions.run("factory.start", ["factory": "Line"], channel: .ui)
        guard case .done(let r) = kept else { Issue.record("\(kept)"); return }
        #expect(r.speech == "Line keeps running.")
        #expect(engine.factories.factory(id)?.run?.status == .running)
        #expect(engine.factories.factory(id)?.run?.tasks.count == 1)

        engine.factories.list[i].run?.status = .windingDown
        let stopped = await engine.actions.run("factory.stop", ["factory": "Line"], channel: .ui)
        guard case .done = stopped else { Issue.record("\(stopped)"); return }
        #expect(engine.factories.factory(id)?.run?.status == .stopped)
        #expect(engine.factories.factory(id)?.run?.stopped != nil)
    }

    @Test func factoriesListOnlyForTheirProjectAndSessionsAboutOneSayWhichFactory() async throws {
        let (engine, id) = try factoryEngine(items: [])
        var rules = FactoryRules()
        rules.scopes = ["beta"]
        let other = engine.factories.save(id: nil, name: "Other", rules: rules)
        #expect(engine.factories.relevant(to: "alpha").map(\.id) == [id])
        #expect(Set(engine.factories.relevant(to: nil).map(\.id)) == [id, other])
        let status = await engine.actions.run("factories.status", ["scope": "beta"], channel: .ui)
        guard case .done(let r) = status else { Issue.record("\(status)"); return }
        #expect(r.data["factories"]?.array?.compactMap { $0["id"]?.string } == [other])
        #expect(r.data["factories"]?.array?.first?["scopes"]?.array?.compactMap(\.string) == ["beta"])

        let c = RemoteClient(FakeConnection())
        let made = try await engine.call("session.new", ["space": "build", "factory": .string(id), "message": "Why is it slow?"], from: c)
        let s = try #require(engine.sessions.session(made["id"]?.string))
        #expect(s.space == .build && s.project == "alpha" && s.about == "factory:\(id)")
        #expect(engine.factories.sessions(about: id).map(\.id) == [s.id])
        let list = try await engine.call("sessions.list", [:], from: c)
        let item = list["sessions"]?.array?.first { $0["id"]?.string == s.id }
        #expect(item?["aboutFactory"]?["name"]?.string == "Line")
        await #expect(throws: RemoteError.self) {
            _ = try await engine.call("session.new", ["space": "build", "factory": "nope"], from: c)
        }
    }

    @Test func anEmptyNewSessionIsNeitherListedNorKeptAndTheFirstMessageSavesIt() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.newSession(project: "alpha", show: true, space: .plan)
        #expect(s.keeping == .undecided && s.isEmptyDraft)
        #expect(!hub.planSessions.contains { $0.id == s.id })
        hub.setKeeping(s, .incognito)
        #expect(s.isIncognito && s.keepingNote != nil)
        hub.setKeeping(s, .saved)
        #expect(s.keeping == .undecided && s.keepingNote == nil)
        s.chat.items.append(.init(role: .user, text: "Hello"))
        #expect(!s.isEmptyDraft && hub.planSessions.contains { $0.id == s.id })
        hub.discardIfEmpty(s)
        #expect(hub.session(s.id) != nil)

        let empty = hub.newSession(project: "alpha", show: true, space: .plan)
        hub.discardIfEmpty(empty)
        #expect(hub.session(empty.id) == nil)

        let attached = hub.newSession(project: "alpha", subject: .text("A follow-up", title: "Follow-up", project: "alpha"),
                                      about: "alpha/followups/x", show: false, space: .plan, attached: true)
        attached.chat.items.append(.init(role: .user, text: "What next?"))
        #expect(attached.keeping == .undecided)
        #expect(!hub.planSessions.contains { $0.id == attached.id })
        #expect(hub.attachedSession(about: "alpha/followups/x")?.id == attached.id)
        hub.addToPlanSessions(attached)
        #expect(hub.planSessions.contains { $0.id == attached.id })
    }

    @Test func archivedSessionsComeBackWhenSomethingIsLeftAndTheArchiveIsCleanedUp() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let c = RemoteClient(FakeConnection())

        let kept = hub.newSession(title: "Kept", project: "alpha", show: false, space: .plan)
        kept.chat.items.append(.init(role: .user, text: "Plan the release"))
        kept.chat.items.append(.init(role: .assistant, text: "Here is a plan."))
        kept.claudeSessionID = "gone-\(UUID().uuidString)"
        hub.setArchived(kept, true)
        #expect(kept.archivedAt != nil)
        let back = try await engine.call("session.restore", ["id": .string(kept.id)], from: c)
        #expect(back["restored"]?.bool == true && kept.archived == false)
        #expect(kept.claudeSessionID == nil)
        #expect(kept.pendingSetup?.contains("**Me:** Plan the release") == true)

        let empty = hub.newSession(title: "Empty", project: "alpha", show: false, space: .plan)
        hub.setArchived(empty, true)
        let gone = try await engine.call("session.restore", ["id": .string(empty.id)], from: c)
        #expect(gone["gone"]?.bool == true && hub.session(empty.id) == nil)

        let old = hub.newSession(title: "Old", project: "alpha", show: false, space: .plan)
        old.chat.items.append(.init(role: .user, text: "Hi"))
        hub.setArchived(old, true)
        old.archivedAt = Date().addingTimeInterval(-40 * 86_400)
        hub.setArchived(kept, true)
        hub.cleanUpArchive()
        #expect(hub.session(old.id) == nil && hub.session(kept.id) != nil)
        defaults.set(0, forKey: ArchiveCleanup.key)
        kept.archivedAt = Date().addingTimeInterval(-400 * 86_400)
        hub.cleanUpArchive()
        #expect(hub.session(kept.id) != nil)
    }

    @Test func aQuestionSentToTheOverviewShowsInTheSessionAndIsAnsweredInEither() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let overseer = hub.ensureOverseer()
        let s = hub.newSession(title: "Spike", project: "alpha", show: false, space: .build)
        hub.execute(.send(to: overseer.id, text: "NEEDS: Which SDK? Options: (1) Mapbox (2) Google", from: s.id))
        #expect(s.overviewAsk?.options == ["Mapbox", "Google"])
        #expect(s.crewState == .waiting)
        let c = RemoteClient(FakeConnection())
        let list = try await engine.call("sessions.list", [:], from: c)
        #expect(list["sessions"]?.array?.first { $0["id"]?.string == s.id }?["asks"]?["question"]?.string == "Which SDK?")
        hub.answerOverviewAsk(s, "Mapbox")
        #expect(s.overviewAsk == nil)

        hub.execute(.send(to: overseer.id, text: "NEEDS: Go on?", from: s.id))
        hub.execute(.send(to: s.id, text: "Yes, go on.", from: overseer.id))
        #expect(s.overviewAsk == nil)
        hub.execute(.send(to: overseer.id, text: "Part 1 done.", from: s.id))
        #expect(s.overviewAsk == nil)
    }

    @Test func writingInTheSessionSettlesWhatItAskedTheOverview() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let overseer = hub.ensureOverseer()
        let s = hub.newSession(title: "Buttons", project: "alpha", show: false, space: .build)
        hub.execute(.send(to: overseer.id, text: "NEEDS: Which style? Options: (1) A (2) B (3) C", from: s.id))
        hub.send("Neither: make them rounder", in: s, from: ChatSender.app)
        #expect(s.overviewAsk != nil)
        hub.send("Neither: make them rounder", in: s)
        #expect(s.overviewAsk == nil)
        #expect(s.crewState != .waiting)

        hub.execute(.send(to: overseer.id, text: "NEEDS: Rounder still?", from: s.id))
        hub.deliver("Carry on with the icons.", to: s, from: "the factory")
        #expect(s.overviewAsk != nil)

        hub.execute(.send(to: overseer.id, text: "NEEDS: Ship it?", from: s.id))
        hub.send("yes", in: s, from: ChatSender.voice)
        #expect(s.overviewAsk == nil)
    }

    @Test func aQuestionLeftBehindInTheLeadNoLongerWaits() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let lead = hub.newSession(title: "Icons", project: "alpha", role: .lead, show: false, space: .build)
        let member = hub.newSession(title: "Icons: buttons", project: "alpha", role: .member, parentID: lead.id, show: false, space: .build)
        lead.chat.items.append(.init(role: .assistant, text: "Which style?\n\n```choices\nA\nB\nC\n```", at: Date().addingTimeInterval(-60)))
        #expect(lead.crewState == .waiting)
        #expect(lead.waitingChoices != nil)

        hub.send("Neither: rounder, like the sketch", in: member)
        #expect(lead.crewState != .waiting)
        #expect(lead.waitingChoices == nil)
        #expect(lead.questionLeftBehind)
        #expect(WorkSession(record: lead.record).questionSettledAt == lead.questionSettledAt)

        lead.chat.items.append(.init(role: .assistant, text: "Ship it?\n\n```choices\nYes\nNo\n```"))
        #expect(lead.crewState == .waiting)
        #expect(!lead.questionLeftBehind)
    }

    @Test func theOverviewsQuestionAboutASessionIsLeftBehindWhenTheUserWritesThere() throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let overseer = hub.ensureOverseer()
        let s = hub.newSession(title: "Icons", project: "alpha", show: false, space: .build)
        let other = hub.newSession(title: "Docs", project: "alpha", show: false, space: .build)
        let past = Date().addingTimeInterval(-60)
        overseer.chat.items.append(.init(role: .user, text: "✉ Icons\nDone the drafts.", at: past))
        overseer.chat.items.append(.init(role: .assistant, text: "Icons asks: A, B or C?\n\n```choices\nA\nB\nC\n```", at: past))
        hub.send("hello", in: other)
        #expect(overseer.crewState == .waiting)
        hub.send("B, but rounder", in: s)
        #expect(overseer.crewState != .waiting)
    }

    @Test func aStuckQuestionCanBeDismissed() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.newSession(title: "Icons", project: "alpha", show: false, space: .build)
        s.chat.items.append(.init(role: .assistant, text: "Which?\n\n```choices\nA\nB\n```", at: Date().addingTimeInterval(-60)))
        #expect(s.crewState == .waiting)
        let c = RemoteClient(FakeConnection())
        let r = try await engine.call("session.dismissQuestion", ["id": .string(s.id)], from: c)
        #expect(r["dismissed"]?.bool == true)
        #expect(s.crewState != .waiting && s.waitingChoices == nil && s.questionLeftBehind)
        #expect(try await engine.call("session.dismissQuestion", ["id": .string(s.id)], from: c)["dismissed"]?.bool == false)

        let overseer = hub.ensureOverseer()
        hub.execute(.send(to: overseer.id, text: "NEEDS: Go on?", from: s.id))
        #expect(s.crewState == .waiting)
        #expect(hub.dismissQuestion(s))
        #expect(s.overviewAsk == nil && s.crewState != .waiting)
    }

    @Test func aSessionArchivesOnlyOnTheUsersWord() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.newSession(title: "Done work", project: "alpha", show: false, space: .build)
        s.chat.items.append(.init(role: .user, text: "great then we are done"))
        hub.execute(.archive(to: s.id, from: s.id))
        #expect(!hub.isArchived(s))
        #expect(s.archiveAsk && s.crewState == .waiting)
        let c = RemoteClient(FakeConnection())
        let list = try await engine.call("sessions.list", [:], from: c)
        #expect(list["sessions"]?.array?.first { $0["id"]?.string == s.id }?["asksArchive"]?.bool == true)

        _ = try await engine.call("session.archiveAnswer", ["id": .string(s.id), "archive": false], from: c)
        #expect(!s.archiveAsk && !hub.isArchived(s))

        hub.execute(.archive(to: s.id, from: s.id))
        #expect(s.archiveAsk)
        let r = try await engine.call("session.archiveAnswer", ["id": .string(s.id), "archive": true], from: c)
        #expect(r["archived"]?.bool == true && hub.isArchived(s))

        let t = hub.newSession(title: "Picked", project: "alpha", show: false, space: .build)
        t.chat.items.append(.init(role: .user, text: "Archive this session"))
        hub.execute(.archive(to: t.id, from: t.id))
        #expect(hub.isArchived(t) && !t.archiveAsk)
    }

    @Test func aDismissedQuestionIsMarkedInTheConversation() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.newSession(title: "Icons", project: "alpha", show: false, space: .build)
        let asked = Date().addingTimeInterval(-30)
        s.chat.items.append(.init(role: .assistant, text: "Which?\n\n```choices\nA\nB\n```", at: asked))
        #expect(hub.dismissQuestion(s))
        #expect(s.isDismissed(s.chat.items[s.chat.items.count - 1]))
        #expect(WorkSession(record: s.record).dismissedQuestions.count == 1)
        let c = RemoteClient(FakeConnection())
        let got = try await engine.call("session.get", ["id": .string(s.id)], from: c)
        #expect(got["items"]?.array?.last { $0["role"]?.string == "assistant" }?["dismissed"]?.bool == true)

        s.archiveAsk = true
        #expect(hub.dismissQuestion(s))
        #expect(!s.archiveAsk && !hub.isArchived(s))
    }

    @Test func theLastQueuedMessageCanBeTakenBackRemotely() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let s = hub.newSession(title: "Busy", project: "alpha", show: false, space: .build)
        let item = ClaudeChat.Item(role: .user, text: "Also do the icons")
        s.chat.items.append(item)
        s.queued.append(.init(itemID: item.id, message: .init(text: "Also do the icons", spoken: false), display: "Also do the icons", attachments: [], from: nil))
        let c = RemoteClient(FakeConnection())
        let list = try await engine.call("sessions.list", [:], from: c)
        #expect(list["sessions"]?.array?.first { $0["id"]?.string == s.id }?["canTakeBack"]?.bool == true)
        let r = try await engine.call("session.cancelMessage", ["id": .string(s.id)], from: c)
        #expect(r["taken"]?.bool == true && r["text"]?.string == "Also do the icons")
        #expect(s.queued.isEmpty && !s.chat.items.contains { $0.id == item.id })
        #expect(try await engine.call("session.cancelMessage", ["id": .string(s.id)], from: c)["taken"]?.bool == false)
    }
}
