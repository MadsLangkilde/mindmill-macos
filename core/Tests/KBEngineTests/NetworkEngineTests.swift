import Foundation
import KBCore
import Testing
@testable import KBEngine

#if canImport(CryptoKit)
/// Someone else's Mindmill joining this one: the challenge, the owner's decision, and only what is shared.
@MainActor
@Suite struct NetworkEngineTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-net-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-net-\(UUID().uuidString)")!

    func makeEngine(_ name: String = "host", dialer: CompanionDialing? = nil) throws -> (MindmillEngine, FakeTransport) {
        let root = self.root.appendingPathComponent(name)
        let defaults = UserDefaults(suiteName: "kb-net-\(UUID().uuidString)")!
        let url = root.appendingPathComponent("kb.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": []}]}"#.write(to: url, atomically: true, encoding: .utf8)
        let transport = FakeTransport()
        var platform = EnginePlatform(name: "Mac", machineWord: "Mac", secrets: MemorySecretStore(), transport: transport,
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        platform.dialer = dialer
        let engine = MindmillEngine(rootPath: root.path, platform: platform, remoteFolder: root.appendingPathComponent("remote"))
        engine.isolate(in: root.appendingPathComponent("data"))
        engine.reload()
        return (engine, transport)
    }

    func waitFor(_ c: FakeConnection, count: Int) async {
        for _ in 0..<200 where c.sent.count < count { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @discardableResult
    func ask(_ c: FakeConnection, _ method: String, _ params: JSONValue = [:]) async -> JSONValue {
        let id = UUID().uuidString
        let before = c.sent.count
        c.onText?(JSONValue.object(["id": .string(id), "method": .string(method), "params": params]).jsonString)
        await waitFor(c, count: before + 1)
        return c.sent.last { $0["id"]?.string == id } ?? .null
    }

    func join(_ c: FakeConnection, _ key: PersonKey, fingerprint: String, invite: String? = nil) async -> JSONValue {
        let nonce = await ask(c, "join.challenge")["result"]?["nonce"]?.string ?? ""
        var p: [String: JSONValue] = [
            "person": ["name": .string(key.name), "email": .string(key.email), "key": .string(key.publicKey)],
            "device": "Anna's MacBook", "platform": "mac",
            "signature": .string(key.sign(PersonKey.joinMessage(nonce: nonce, fingerprint: fingerprint))),
        ]
        if let invite { p["invite"] = .string(invite) }
        return await ask(c, "join", .object(p))
    }

    @Test func aGuestAsksIsLetInAndOnlyReachesWhatIsShared() async throws {
        let (engine, transport) = try makeEngine()
        var s = NetworkSettings()
        s.joining = .ask
        engine.network.save(s)
        engine.remote.start()
        let listener = try #require(transport.listener)
        #expect(listener.advertised?.txt["joining"] == "ask")
        #expect(listener.advertised?.txt["fp"] == listener.fingerprint)

        var rules = FactoryRules()
        rules.scopes = ["alpha"]
        let id = engine.factories.save(id: nil, name: "Billing", rules: rules)
        let hidden = engine.factories.save(id: nil, name: "Secret", rules: FactoryRules())

        let anna = PersonKey.make(name: "Anna", email: "anna@x.dk")
        let c = FakeConnection()
        listener.onConnection?(c)
        let bad = await ask(c, "join", ["person": ["key": .string(anna.publicKey)], "signature": "AAAA"])
        #expect(bad["error"]?["code"]?.string == "bad_params")
        let pending = await join(c, anna, fingerprint: listener.fingerprint)
        #expect(pending["result"]?["status"]?.string == "pending")
        #expect(await ask(c, "factories.shared")["error"]?["code"]?.string == "unauthorized")
        let request = try #require(engine.network.requests.first)
        #expect(request.name == "Anna" && request.waiting)

        let before = c.sent.count
        engine.network.decide(request.id, .allow)
        await waitFor(c, count: before + 1)
        #expect(c.sent.last?["event"]?.string == "join.decided")
        #expect(c.sent.last?["data"]?["status"]?.string == "admitted")
        #expect(c.sent.last?["data"]?["owner"]?["name"]?.string == engine.network.ownerName)

        // Nothing of the owner's reaches a guest.
        for m in ["entries.list", "kb.run", "sessions.list", "network.get", "factory.config.delete", "projects.config.get"] {
            #expect(await ask(c, m)["error"]?["code"]?.string == "forbidden", "\(m)")
        }
        #expect(await ask(c, "factories.shared")["result"]?["factories"]?.array?.isEmpty == true)
        #expect(await ask(c, "factory.config.get", ["id": .string(id)])["error"]?["code"]?.string == "not_found")

        engine.factories.editSharing(id) { $0.visibility = .network }
        let list = await ask(c, "factories.shared")["result"]?["factories"]?.array ?? []
        #expect(list.map { $0["id"]?.string } == [id])
        #expect(list.first?["can"]?.strings == ["see", "view"])
        #expect(await ask(c, "action.run", ["name": "factory.start", "params": ["factory": .string(id)]])["error"]?["code"]?.string == "forbidden")
        #expect(await ask(c, "action.run", ["name": "factory.board", "params": ["factory": .string(hidden)]])["error"]?["code"]?.string == "not_found")
        #expect(await ask(c, "action.run", ["name": "factory.delete", "params": ["factory": .string(id)]])["error"]?["code"]?.string == "forbidden")
        let status = await ask(c, "action.run", ["name": "factories.status"])
        #expect(status["result"]?["data"]?["factories"]?.array?.count == 1)

        // An editor changes only what the owner allows.
        let key = try #require(engine.network.people.people.first?.id)
        engine.factories.editSharing(id) { $0.rules = [AccessRule(who: .person(key), role: .editor)] }
        let ok = await ask(c, "factory.config.save", ["id": .string(id), "rules": ["maxParallel": 2]])
        #expect(ok["result"]?["id"]?.string == id, "\(ok)")
        #expect(engine.factories.factory(id)?.rules.maxParallel == 2)
        let refused = await ask(c, "factory.config.save", ["id": .string(id), "rules": ["scopes": ["alpha"]]])
        #expect(refused["error"]?["code"]?.string == "forbidden")
        let config = await ask(c, "factory.config.get", ["id": .string(id)])
        #expect(config["result"]?["editable"]?.strings == FactoryEditable.defaults)

        // Blocking closes their connection, and they can't come back.
        engine.network.setStatus(key, .blocked)
        #expect(c.closed)
        let again = FakeConnection()
        listener.onConnection?(again)
        #expect(await join(again, anna, fingerprint: listener.fingerprint)["result"]?["status"]?.string == "denied")
    }

    @Test func invitesLetPeopleInWithARole() async throws {
        let (engine, transport) = try makeEngine()
        var s = NetworkSettings()
        s.joining = .teamOnly
        engine.network.save(s)
        engine.remote.start()
        let listener = try #require(transport.listener)
        let id = engine.factories.save(id: nil, name: "Billing", rules: FactoryRules())
        let invite = engine.network.createInvite(note: "Anna", factories: [id: .operator], days: 1, uses: 1)
        #expect(engine.network.inviteLink(invite).contains("invite=\(invite.code)"))

        let anna = PersonKey.make(name: "Anna", email: "anna@x.dk")
        let c = FakeConnection()
        listener.onConnection?(c)
        // A signature for another certificate doesn't count.
        #expect(await join(c, anna, fingerprint: "00", invite: invite.code)["error"]?["code"]?.string == "unauthorized")
        let joined = await join(c, anna, fingerprint: listener.fingerprint, invite: invite.code)
        #expect(joined["result"]?["status"]?.string == "admitted")
        #expect(joined["result"]?["you"]?["via"]?.string == "invite")
        let list = await ask(c, "factories.shared")["result"]?["factories"]?.array ?? []
        #expect(list.first?["can"]?.strings == ["see", "view", "answer", "control"])
        #expect(engine.network.invites.isEmpty)

        let bo = FakeConnection()
        listener.onConnection?(bo)
        let denied = await join(bo, PersonKey.make(name: "Bo", email: ""), fingerprint: listener.fingerprint, invite: invite.code)
        #expect(denied["result"]?["status"]?.string == "denied")
    }

    @Test func aMacJoinsByInviteSeesWhatIsSharedAndCouples() async throws {
        let (host, transport) = try makeEngine("host")
        var s = NetworkSettings()
        s.joining = .teamOnly
        host.network.save(s)
        host.remote.start()
        let listener = try #require(transport.listener)
        var rules = FactoryRules()
        rules.scopes = ["alpha"]
        let shared = host.factories.save(id: nil, name: "API", rules: rules)
        let invite = host.network.createInvite(note: "", factories: [shared: .partner], days: 1, uses: 1)
        for _ in 0..<200 where host.remote.addresses.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        let link = host.network.inviteLink(invite)

        let dialer = PipeDialer { conn in listener.onConnection?(conn) }
        let (guest, _) = try makeEngine("guest", dialer: dialer)
        let opened = try guest.links.open(invite: link)
        let remote = try #require(guest.links.mindmills[opened.id])
        for _ in 0..<300 where remote.factories.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(remote.state == .admitted)
        #expect(remote.ownerName == host.network.ownerName)
        #expect(remote.factories.map(\.name) == ["API"])
        #expect(remote.factories.first?.can.contains(.couple) == true)
        #expect(guest.links.saved.first?.invite == nil)
        #expect(guest.links.couplable().count == 1)

        // Pausing a factory that isn't running is refused with the owner's sentence.
        await #expect(throws: RemoteError.self) { try await remote.run("factory.pause", ["factory": .string(shared)]) }
        await #expect(throws: RemoteError.self) { try await remote.call("entries.list") }

        let mine = guest.factories.save(id: nil, name: "UI", rules: rules)
        guest.links.couple(mine, FactoryCoupling(mindmill: opened.id, mindmillName: opened.name, owner: remote.ownerName,
                                                 factory: shared, factoryName: "API", theirTags: ["api"]))
        for _ in 0..<300 where host.factories.factory(shared)?.partnerClaims.isEmpty != false { try? await Task.sleep(for: .milliseconds(10)) }
        let claim = try #require(host.factories.factory(shared)?.partnerClaims.first)
        #expect(claim.factoryName == "UI" && claim.owner == guest.network.ownerName)
        #expect(guest.links.partnerTaken.values.first == [])

        guest.links.uncouple(mine, guest.factories.factory(mine)?.couplings.first?.id ?? "")
        for _ in 0..<300 where host.factories.factory(shared)?.partnerClaims.isEmpty == false { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(host.factories.factory(shared)?.partnerClaims.isEmpty == true)
    }

    @Test func aTailnetMindmillIsAskedWithoutJoining() async throws {
        let (host, transport) = try makeEngine("host")
        var s = NetworkSettings()
        s.joining = .ask
        host.network.save(s)
        host.remote.start()
        let listener = try #require(transport.listener)
        let dialer = PipeDialer { conn in listener.onConnection?(conn) }
        let challenge = await NetworkLinks.oneCall(dialer, .host("100.64.0.9", port: 7878), fingerprint: "ab", method: "join.challenge")
        #expect(challenge?["joining"]?.bool == true)
        let l = MindmillLink.asked(fingerprint: String(repeating: "AB", count: 32), challenge: challenge, hosts: ["100.64.0.9", "studio.tail.ts.net"],
                                   port: 7878, fallbackName: "studio")
        #expect(l.owner == host.network.ownerName)
        #expect(l.name == challenge?["name"]?.string)
        #expect(l.fingerprint == String(repeating: "ab", count: 32))
        #expect(host.network.requests.isEmpty)
        #expect(await NetworkLinks.oneCall(dialer, .host("x", port: 1), fingerprint: "ab", method: "no.such", timeout: 1) == nil)
    }

    @Test func helloTellsPhonesTheyAreTheOwner() throws {
        let (engine, _) = try makeEngine()
        let hello = engine.helloResult()
        #expect(hello["you"]?["owner"]?.bool == true)
        #expect(hello["owner"]?["name"]?.string?.isEmpty == false)
    }
}

/// Two in-memory ends of one WebSocket: what one sends, the other receives.
final class PipeEnd: CompanionConnection, @unchecked Sendable {
    weak var other: PipeEnd?
    var onText: (@Sendable (String) -> Void)?
    var onClose: (@Sendable () -> Void)?
    var closed = false

    func start(onText: @escaping @Sendable (String) -> Void, onBinary: @escaping @Sendable (Data) -> Void,
               onClose: @escaping @Sendable () -> Void) {
        self.onText = onText
        self.onClose = onClose
    }

    func sendText(_ text: String) {
        let o = other
        DispatchQueue.main.async { o?.onText?(text) }
    }

    func sendBinary(_ data: Data) {}

    func close() {
        guard !closed else { return }
        closed = true
        let o = other
        DispatchQueue.main.async { o?.close(); self.onClose?() }
    }
}

@MainActor
final class PipeDialer: CompanionDialing {
    let accept: (CompanionConnection) -> Void
    var ends: [PipeEnd] = []
    init(accept: @escaping (CompanionConnection) -> Void) { self.accept = accept }
    func browse(_ changed: @escaping @MainActor ([NearbyService]) -> Void) {}
    func stopBrowsing() {}
    func dial(_ target: DialTarget, fingerprint: String) -> CompanionConnection {
        let a = PipeEnd(), b = PipeEnd()
        a.other = b
        b.other = a
        ends += [a, b]
        accept(b)
        return a
    }
}
#endif
