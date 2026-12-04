import Foundation
import KBCore
import Observation

/// One connection to someone else's Mindmill, as a guest (docs/remote-api.md, "Other people's Mindmills"): it joins
/// with this Mindmill's key, keeps the factories shared with it, and reconnects while it is wanted.
@MainActor
@Observable
public final class RemoteMindmill {
    public enum State: Equatable, Sendable {
        case idle, connecting
        /// Waiting for the owner to let us in; the words to compare.
        case pending(String)
        case admitted
        case denied(String)
        case failed(String)

        public var title: String {
            switch self {
            case .idle: "Not connected"
            case .connecting: "Connecting…"
            case .pending(let w): "Waiting for the owner to let you in. Your words: \(w)"
            case .admitted: "Connected"
            case .denied(let m): m
            case .failed(let m): m
            }
        }
    }

    public var id: String { link.id }
    public private(set) var link: MindmillLink
    public private(set) var state: State = .idle
    public private(set) var ownerName = ""
    public private(set) var ownerEmail = ""
    public private(set) var ownerWords = ""
    /// The owner marked this key as their own: everything is allowed.
    public private(set) var youAreOwner = false
    public private(set) var factories: [SharedFactory] = []
    /// `factory.board` data by factory id.
    public private(set) var boards: [String: JSONValue] = [:]
    /// The owner's own Mindmill only: its projects and scopes, without entries.
    public private(set) var remoteIndex: KBIndex?
    /// The owner's own Mindmill only: its sessions, archived ones left out.
    public private(set) var sessions: [RemoteSession] = []
    /// Counts `session.changed` events by session, so an open transcript loads what's new at once.
    public private(set) var sessionChanges: [String: Int] = [:]

    @ObservationIgnored unowned let links: NetworkLinks
    @ObservationIgnored private var connection: CompanionConnection?
    @ObservationIgnored private var waiting: [String: CheckedContinuation<JSONValue, Error>] = [:]
    @ObservationIgnored private var nextID = 0
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var retry = RemoteRetry()
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var polling: Task<Void, Never>?
    /// How often the owner's own Mindmill is asked again: one from before 2026-12-03 sends it no events.
    static let pollSeconds = 8.0

    init(link: MindmillLink, links: NetworkLinks) {
        self.link = link
        self.links = links
    }

    func update(_ l: MindmillLink) { link = l }

    public var displayOwner: String { ownerName.isEmpty ? link.owner : ownerName }

    // MARK: Connecting

    public func connect() {
        wanted = true
        guard state != .connecting, state != .admitted, !isPending else { return }
        attempt += 1
        let mine = attempt
        state = .connecting
        Task { await self.open(mine) }
    }

    private var isPending: Bool { if case .pending = state { return true } else { return false } }

    public func disconnect() {
        wanted = false
        polling?.cancel()
        polling = nil
        attempt += 1
        connection?.close()
        connection = nil
        failWaiting("Disconnected.")
        state = .idle
    }

    private func targets() -> [DialTarget] {
        var out: [DialTarget] = []
        if let s = link.service, links.nearby.contains(where: { $0.service == s }) { out.append(.service(s)) }
        out += link.hosts.map { .host($0, port: link.port) }
        if out.isEmpty, let s = link.service { out.append(.service(s)) }
        return out
    }

    private func open(_ mine: Int) async {
        guard let dialer = links.engine.platform.dialer else {
            state = .failed("This computer can't connect to other Mindmills yet.")
            return
        }
        for target in targets() {
            guard mine == attempt else { return }
            let c = dialer.dial(target, fingerprint: link.fingerprint)
            start(c)
            do {
                let challenge = try await call("join.challenge", [:], timeout: 6)
                guard mine == attempt else { c.close(); return }
                try await join(challenge)
                retry.reset()
                return
            } catch let e as RemoteError where e.code == "unauthorized" || e.code == "forbidden" {
                state = .failed(e.message)
                return
            } catch {
                if connection === c { connection = nil }
                c.close()
            }
        }
        guard mine == attempt else { return }
        state = .failed("Couldn't reach \(link.name). It may be off, asleep or on another network.")
        scheduleReconnect()
    }

    private func start(_ c: CompanionConnection) {
        connection = c
        c.start(
            onText: { [weak self, weak c] text in
                Task { @MainActor in
                    guard let self, let c, self.connection === c else { return }
                    self.received(text)
                }
            },
            onBinary: { _ in },
            onClose: { [weak self, weak c] in
                Task { @MainActor in
                    guard let self, let c, self.connection === c else { return }
                    self.closed()
                }
            })
    }

    private func join(_ challenge: JSONValue) async throws {
        #if canImport(CryptoKit)
        guard let me = links.engine.network.me else { throw RemoteError.unavailable("This Mindmill has no key yet.") }
        guard challenge["joining"]?.bool != false else {
            wanted = false
            state = .denied("\(challenge["owner"]?["name"]?.string ?? link.name) doesn't take other people's Mindmills now.")
            return
        }
        let nonce = challenge["nonce"]?.string ?? ""
        var p: [String: JSONValue] = [
            "person": ["name": .string(me.name), "email": .string(me.email), "key": .string(me.publicKey)],
            "device": .string(links.engine.platform.transport.machineName), "platform": "mac",
            "signature": .string(me.sign(PersonKey.joinMessage(nonce: nonce, fingerprint: link.fingerprint))),
        ]
        if let i = link.invite { p["invite"] = .string(i) }
        let answer = try await call("join", .object(p), timeout: 15)
        apply(answer)
        #else
        throw RemoteError.unavailable("This computer can't make a Mindmill key yet.")
        #endif
    }

    /// A `join` answer or `join.decided` event.
    private func apply(_ answer: JSONValue) {
        switch answer["status"]?.string {
        case "admitted":
            ownerName = answer["owner"]?["name"]?.string ?? ""
            ownerEmail = answer["owner"]?["email"]?.string ?? ""
            ownerWords = answer["owner"]?["words"]?.string ?? ""
            youAreOwner = answer["you"]?["owner"]?.bool ?? false
            state = .admitted
            if link.invite != nil || (!ownerName.isEmpty && link.owner != ownerName) {
                link.invite = nil
                link.owner = ownerName.isEmpty ? link.owner : ownerName
                links.save(link)
            }
            refresh()
        case "pending":
            state = .pending(answer["words"]?.string ?? "")
        default:
            wanted = false
            state = .denied(answer["message"]?.string ?? "\(link.name) didn't let you in.")
        }
    }

    private func closed() {
        connection = nil
        polling?.cancel()
        polling = nil
        failWaiting("The connection closed.")
        switch state {
        case .denied, .idle: return
        default: break
        }
        state = .failed("Lost the connection to \(link.name).")
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard wanted else { return }
        let delay = retry.next()
        let mine = attempt
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, self.wanted, mine == self.attempt else { return }
            if case .failed = self.state { self.connect() }
        }
    }

    // MARK: Messages

    private func received(_ text: String) {
        switch RemoteMessage.decode(text) {
        case .response(let id, let result)?:
            waiting.removeValue(forKey: id)?.resume(returning: result)
        case .failure(let id, let code, let message)?:
            waiting.removeValue(forKey: id)?.resume(throwing: RemoteError(code: code, message: message))
        case .event(let name, let data)?:
            switch name {
            case "join.decided": apply(data)
            case "factory.changed", "factories.changed": refreshSoon()
            case "session.changed":
                if let id = data["id"]?.string { sessionChanges[id, default: 0] += 1 }
                refreshSoon()
            case "projects.changed": remoteIndex = nil; refreshSoon()
            default: break
            }
        default: break
        }
    }

    private func failWaiting(_ why: String) {
        let w = waiting
        waiting = [:]
        for c in w.values { c.resume(throwing: RemoteError.unavailable(why)) }
    }

    public func call(_ method: String, _ params: JSONValue = [:], timeout: TimeInterval = 30) async throws -> JSONValue {
        guard let c = connection else { throw RemoteError.unavailable("Not connected to \(link.name).") }
        nextID += 1
        let id = "g\(nextID)"
        return try await withCheckedThrowingContinuation { (k: CheckedContinuation<JSONValue, Error>) in
            waiting[id] = k
            c.sendText(RemoteMessage.request(id: id, method: method, params: params).encoded())
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                guard let self, let w = self.waiting.removeValue(forKey: id) else { return }
                w.resume(throwing: RemoteError.unavailable("\(self.link.name) didn't answer."))
            }
        }
    }

    /// Runs one of the owner's actions; a refused or failed one throws its sentence. Returns `data`, or the
    /// confirmation question's token.
    @discardableResult
    public func run(_ action: String, _ params: JSONValue = [:], confirm: Bool = true) async throws -> JSONValue {
        var r = try await call("action.run", ["name": .string(action), "params": params])
        if r["status"]?.string == "needs_confirmation", confirm, let token = r["token"]?.string {
            r = try await call("action.confirm", ["token": .string(token)])
        }
        if r["status"]?.string == "failed" { throw RemoteError(code: "failed", message: r["speech"]?.string ?? "It didn't work.") }
        if !["factory.board", "factory.get", "factories.status"].contains(action) { refreshSoon() }
        return r["data"] ?? .null
    }

    public func refresh() {
        guard state == .admitted else { return }
        Task {
            if let r = try? await call("factories.shared") {
                factories = (r["factories"]?.array ?? []).compactMap(SharedFactory.decode)
                for id in boards.keys where !factories.contains(where: { $0.id == id }) { boards[id] = nil }
            }
            guard youAreOwner else { return }
            if remoteIndex == nil, let c = try? await call("projects.config.get") { remoteIndex = KBIndex.remote(c) }
            if let r = try? await call("sessions.list") {
                sessions = (r["sessions"]?.array ?? []).compactMap(RemoteSession.decode)
            }
        }
        if youAreOwner, polling == nil {
            polling = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(Self.pollSeconds))
                    guard let self, !Task.isCancelled, self.state == .admitted else { return }
                    self.refresh()
                }
            }
        }
    }

    public func session(_ id: String) -> RemoteSession? { sessions.first { $0.id == id } }

    /// Starts a session there and returns its id.
    public func newSession(space: String, scope: String?, message: String) async throws -> String {
        var p: [String: JSONValue] = ["space": .string(space)]
        if let scope { p["scope"] = .string(scope) }
        if !message.isEmpty { p["message"] = .string(message) }
        let r = try await call("session.new", .object(p))
        refreshSoon()
        guard let id = r["id"]?.string else { throw RemoteError.unavailable("No session came back.") }
        return id
    }

    private func refreshSoon() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            self.refresh()
            for id in self.boards.keys { self.loadBoard(id) }
        }
    }

    public func loadBoard(_ factory: String, refresh: Bool = false) {
        guard state == .admitted else { return }
        Task {
            guard let data = try? await run("factory.board", ["factory": .string(factory), "refresh": .bool(refresh)]) else { return }
            boards[factory] = data
        }
    }

    public func factory(_ id: String) -> SharedFactory? { factories.first { $0.id == id } }
}

/// Other people's Mindmills this one knows: found nearby or from an invite link, the connections to them, and the
/// couplings between my factories and theirs.
@MainActor
@Observable
public final class NetworkLinks {
    /// Announced nearby (Bonjour) or found on the tailnet; one entry per Mindmill.
    public private(set) var nearby: [MindmillLink] = []
    /// The ones found on the tailnet, by asking each computer there.
    public private(set) var tailnet: [MindmillLink] = []
    /// Whether each found Mindmill says it takes other Mindmills, by id; missing when it didn't say.
    public private(set) var takesOthers: [String: Bool] = [:]
    /// The computers online on the tailnet at the last look (this one left out), for phones to ask themselves.
    public private(set) var tailnetComputers: [TailnetPeer] = []
    /// The phones that took this Mac's pairing offer while its code shows, by the name they go by.
    public private(set) var offeredTo: [String] = []
    @ObservationIgnored private var offering: Task<Void, Never>?
    @ObservationIgnored private var bonjour: [MindmillLink] = []
    @ObservationIgnored private var tailnetScannedAt: Date?
    @ObservationIgnored private var scanning: Task<Void, Never>?
    public private(set) var saved: [MindmillLink]
    public private(set) var mindmills: [String: RemoteMindmill] = [:]
    /// What each coupling's partner factory works on now, by coupling id.
    public private(set) var partnerTaken: [String: Set<Int>] = [:]
    /// When each coupling's partner was last heard from.
    public private(set) var partnerSeen: [String: Date] = [:]

    @ObservationIgnored unowned let engine: MindmillEngine
    @ObservationIgnored let url: URL
    @ObservationIgnored private var started = false
    @ObservationIgnored private var lastCouplingSync: Date?

    init(engine: MindmillEngine, folder: URL) {
        self.engine = engine
        url = folder.appendingPathComponent("links.json")
        saved = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([MindmillLink].self, from: $0) } ?? []
    }

    /// Starts looking for Mindmills nearby and reconnects to the ones joined before.
    public func start() {
        guard !started, let dialer = engine.platform.dialer else { return }
        started = true
        dialer.browse { [weak self] found in self?.found(found) }
        for l in saved { mindmill(l).connect() }
        engine.sessions.onTick.append { [weak self] in
            self?.syncCouplings()
            Task { await self?.scanTailnet(maxAge: 300) }
        }
        Task { await scanTailnet() }
        if engine.remote.takesPairing { offerPairing() }
    }

    private func found(_ services: [NearbyService]) {
        let own = engine.remote.fingerprint.lowercased()
        bonjour = services.compactMap { s -> MindmillLink? in
            guard let l = MindmillLink.nearby(service: s.name, txt: s.txt), l.fingerprint != own else { return nil }
            if let j = s.txt["joining"] { takesOthers[l.id] = j != NetworkJoining.off.rawValue }
            return l
        }
        updateNearby()
    }

    /// Asks every computer on the tailnet whether a Mindmill runs there, unless that was done within `maxAge` seconds.
    public func scanTailnet(maxAge: TimeInterval = 30) async {
        if let t = scanning { return await t.value }
        if let at = tailnetScannedAt, Date().timeIntervalSince(at) < maxAge { return }
        guard let dialer = engine.platform.dialer else { return }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let json = await tailscaleStatus()
            let peers = json.map { TailnetPeer.computers(statusJSON: $0) } ?? []
            tailnetComputers = peers
            var found: [(MindmillLink, Bool?)] = []
            await withTaskGroup(of: (MindmillLink, Bool?)?.self) { g in
                for p in peers.prefix(32) { g.addTask { @MainActor in await Self.ask(p, dialer) } }
                for await r in g { if let r { found.append(r) } }
            }
            let own = engine.remote.fingerprint.lowercased()
            tailnet = found.map(\.0).filter { $0.fingerprint != own }.sorted { $0.name.lowercased() < $1.name.lowercased() }
            for (l, takes) in found { if let takes { takesOthers[l.id] = takes } }
            tailnetScannedAt = Date()
            updateNearby()
        }
        scanning = task
        await task.value
        scanning = nil
    }

    private func tailscaleStatus() async -> String? {
        await TestShell.output("tailscale status --json 2>/dev/null", environment: engine.tests.environment, timeout: 8)
    }

    /// While a phone may pair (a code shows, or pairing is open): tells the phones on the tailnet every few seconds
    /// that this Mac wants to pair, so their pairing screen lists it without a QR code. A code itself is never sent.
    public func offerPairing() {
        offering?.cancel()
        offering = nil
        offeredTo = []
        guard engine.remote.takesPairing, let dialer = engine.platform.dialer else { return }
        offering = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, engine.remote.takesPairing {
                let remote = engine.remote
                let phones = await tailscaleStatus().map { TailnetPeer.phones(statusJSON: $0) } ?? []
                if let invite = remote.pairingInvite(), !phones.isEmpty {
                    let left = remote.pairing.map { Int($0.expires.timeIntervalSinceNow) }
                    let offer = PairingOffer(name: invite.name, owner: engine.network.ownerName, hosts: invite.hosts, port: invite.port,
                                             fingerprint: invite.fingerprint, expiresIn: remote.openPairing ? 60 : max(0, left ?? 0),
                                             open: remote.openPairing)
                    let line = offer.line
                    await withTaskGroup(of: String?.self) { g in
                        for p in phones.prefix(16) {
                            g.addTask { @MainActor in
                                for h in p.hosts {
                                    if let reply = await dialer.send(line: line, host: h, port: PairingOffer.port),
                                       let device = PairingOffer.device(fromReply: reply) { return device.isEmpty ? p.name : device }
                                }
                                return nil
                            }
                        }
                        for await d in g { if let d, !self.offeredTo.contains(d) { self.offeredTo.append(d) } }
                    }
                }
                try? await Task.sleep(for: .seconds(remote.pairing == nil ? 20 : 6))
                if remote.pairing.map({ Date() >= $0.expires }) == true, !remote.openPairing { break }
            }
        }
    }

    /// One tailnet computer: its certificate and `join.challenge`, or nil when no Mindmill answers there.
    private static func ask(_ peer: TailnetPeer, _ dialer: CompanionDialing) async -> (MindmillLink, Bool?)? {
        let port = RemoteServer.defaultPort
        for host in peer.hosts {
            guard let fp = await dialer.fingerprint(host: host, port: port) else { continue }
            let challenge = await oneCall(dialer, .host(host, port: port), fingerprint: fp, method: "join.challenge")
            let l = MindmillLink.asked(fingerprint: fp, challenge: challenge, hosts: peer.hosts, port: port, fallbackName: peer.name)
            return (l, challenge?["joining"]?.bool)
        }
        return nil
    }

    /// Opens a connection, asks one method without joining, and closes it; nil on any failure or after `timeout`.
    static func oneCall(_ dialer: CompanionDialing, _ target: DialTarget, fingerprint: String, method: String,
                        timeout: TimeInterval = 5) async -> JSONValue? {
        let c = dialer.dial(target, fingerprint: fingerprint)
        let answer = OneAnswer()
        let result: JSONValue? = await withCheckedContinuation { k in
            answer.set(k)
            c.start(onText: { text in
                switch RemoteMessage.decode(text) {
                case .response("ask", let r)?: answer.finish(r)
                case .failure("ask", _, _)?: answer.finish(nil)
                default: break
                }
            }, onBinary: { _ in }, onClose: { answer.finish(nil) })
            c.sendText(RemoteMessage.request(id: "ask", method: method, params: [:]).encoded())
            Task {
                try? await Task.sleep(for: .seconds(timeout))
                answer.finish(nil)
            }
        }
        c.close()
        return result
    }

    /// Bonjour finds and tailnet finds as one list: an announced Mindmill also found on the tailnet gets its addresses.
    private func updateNearby() {
        var list = bonjour.map { b -> MindmillLink in
            guard let t = tailnet.first(where: { $0.id == b.id }) else { return b }
            var x = b
            x.hosts = t.hosts
            x.port = t.port
            return x
        }
        list += tailnet.filter { t in !bonjour.contains { $0.id == t.id } }
        nearby = list
        for n in nearby {
            if let i = saved.firstIndex(where: { $0.id == n.id }), saved[i].service != n.service || saved[i].name != n.name
                || (!n.hosts.isEmpty && saved[i].hosts != n.hosts) {
                saved[i] = saved[i].merged(with: n)
                persist()
                mindmills[n.id]?.update(saved[i])
            }
        }
    }

    /// Every Mindmill to list: the ones joined before, then new ones nearby.
    public var all: [MindmillLink] {
        saved + nearby.filter { n in !saved.contains { $0.id == n.id } }
    }

    public func isSaved(_ id: String) -> Bool { saved.contains { $0.id == id } }

    public func mindmill(_ link: MindmillLink) -> RemoteMindmill {
        if let m = mindmills[link.id] { return m }
        let m = RemoteMindmill(link: link, links: self)
        mindmills[link.id] = m
        return m
    }

    public func mindmill(id: String) -> RemoteMindmill? {
        if let m = mindmills[id] { return m }
        return all.first { $0.id == id }.map(mindmill)
    }

    public func connect(_ link: MindmillLink) {
        save(link)
        mindmill(saved.first { $0.id == link.id } ?? link).connect()
    }

    /// An invite link pasted or opened: kept and connected.
    @discardableResult
    public func open(invite: String) throws -> MindmillLink {
        guard let link = MindmillLink.parse(invite: invite) else {
            throw RemoteError.badParams("That isn't a Mindmill invite link. It starts with mindmill://join.")
        }
        let merged = saved.first { $0.id == link.id }.map { $0.merged(with: link) } ?? link
        mindmills[merged.id]?.update(merged)
        connect(merged)
        return merged
    }

    func save(_ link: MindmillLink) {
        if let i = saved.firstIndex(where: { $0.id == link.id }) { saved[i] = saved[i].merged(with: link); saved[i].invite = link.invite } else { saved.append(link) }
        mindmills[link.id]?.update(saved.first { $0.id == link.id } ?? link)
        persist()
    }

    public func forget(_ id: String) {
        mindmills.removeValue(forKey: id)?.disconnect()
        saved.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? e.encode(saved) { try? data.write(to: url, options: .atomic) }
    }

    // MARK: Coupling

    /// Factories shared with me that I may couple mine with, by Mindmill.
    public func couplable() -> [(RemoteMindmill, SharedFactory)] {
        mindmills.values.filter { $0.state == .admitted }.flatMap { m in
            m.factories.filter { $0.can.contains(.couple) }.map { (m, $0) }
        }
    }

    public func couple(_ factoryID: String, _ c: FactoryCoupling) {
        engine.factories.editCouplings(factoryID) { list in
            list.removeAll { $0.id == c.id || ($0.mindmill == c.mindmill && $0.factory == c.factory) }
            list.append(c)
        }
        lastCouplingSync = nil
        syncCouplings()
    }

    public func uncouple(_ factoryID: String, _ couplingID: String) {
        guard let f = engine.factories.factory(factoryID), let c = f.couplings.first(where: { $0.id == couplingID }) else { return }
        engine.factories.editCouplings(factoryID) { $0.removeAll { $0.id == couplingID } }
        partnerTaken[couplingID] = nil
        if let m = mindmills[c.mindmill], m.state == .admitted {
            Task { _ = try? await m.call("factory.uncouple", ["factory": .string(c.factory), "partnerFactory": .string(f.id)]) }
        }
    }

    /// Once a minute: each coupling's partner board (what it works on), and my factory's claims sent to it.
    public func syncCouplings(force: Bool = false) {
        if !force, let at = lastCouplingSync, Date().timeIntervalSince(at) < 60 { return }
        lastCouplingSync = Date()
        engine.factories.loadIfNeeded()
        for f in engine.factories.list where !f.couplings.isEmpty {
            let mine = (f.run?.activeTasks ?? []).map(\.workItem)
            for c in f.couplings {
                guard let link = saved.first(where: { $0.id == c.mindmill }) else { continue }
                let m = mindmill(link)
                guard m.state == .admitted else {
                    if m.state == .idle { m.connect() }
                    continue
                }
                Task {
                    if let board = try? await m.run("factory.board", ["factory": .string(c.factory)]) {
                        partnerTaken[c.id] = CouplingDecisions.taken(board: board)
                        partnerSeen[c.id] = Date()
                    }
                    _ = try? await m.call("factory.couple", ["factory": .string(c.factory), "partnerFactory": .string(f.id),
                                                             "partnerName": .string(f.name),
                                                             "items": .array(mine.map { .number(Double($0)) })])
                }
            }
        }
    }
}

/// One answer handed over once, whichever comes first: the reply, the connection closing or the timeout.
private final class OneAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var k: CheckedContinuation<JSONValue?, Never>?
    private var done = false

    func set(_ k: CheckedContinuation<JSONValue?, Never>) {
        lock.lock()
        self.k = k
        lock.unlock()
    }

    func finish(_ v: JSONValue?) {
        lock.lock()
        let k = done ? nil : self.k
        done = true
        lock.unlock()
        k?.resume(returning: v)
    }
}
