import Foundation
import KBCore
import Observation

/// Other people's Mindmills: who may join this one, the people it knows, join requests waiting for the owner, invites,
/// and what a guest may ask (docs/remote-api.md, "Other people's Mindmills"). The owner's paired phones don't come
/// through here; they keep full access.
@MainActor
@Observable
public final class NetworkCenter {
    /// Someone waiting for the owner to let them in.
    public struct JoinRequest: Identifiable, Equatable {
        public var id: String
        public var keyID: String
        public var key: String
        public var name: String
        public var email: String
        public var device: String
        public var platform: String?
        public var words: String
        public var at: Date
        /// Their connection is still open, so they come in the moment the owner allows it.
        public var waiting: Bool
    }

    public enum Decision: String, Sendable {
        case allow, owner, deny, block
    }

    public private(set) var settings: NetworkSettings
    public private(set) var people: NetworkPeople
    public private(set) var invites: [NetworkInvite]
    public private(set) var requests: [JoinRequest] = []
    #if canImport(CryptoKit)
    public private(set) var me: PersonKey?
    #endif

    @ObservationIgnored unowned let engine: MindmillEngine
    @ObservationIgnored let folder: URL
    @ObservationIgnored private var teamCache: (at: Date, lists: [String: TeamList])?

    var settingsURL: URL { folder.appendingPathComponent("network.json") }
    var peopleURL: URL { folder.appendingPathComponent("network-people.json") }
    var invitesURL: URL { folder.appendingPathComponent("network-invites.json") }
    var keyURL: URL { folder.appendingPathComponent("person-key.json") }

    init(engine: MindmillEngine, folder: URL) {
        self.engine = engine
        self.folder = folder
        settings = NetworkSettings.load(folder.appendingPathComponent("network.json"))
        people = NetworkPeople.load(folder.appendingPathComponent("network-people.json"))
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        invites = (try? Data(contentsOf: folder.appendingPathComponent("network-invites.json")))
            .flatMap { try? d.decode([NetworkInvite].self, from: $0) } ?? []
        #if canImport(CryptoKit)
        me = try? PersonKey.load(keyURL, defaultName: Self.defaultName(), defaultEmail: Self.defaultEmail())
        #endif
        updateAdvert()
    }

    // MARK: The owner

    public var ownerName: String {
        #if canImport(CryptoKit)
        if let n = me?.name, !n.isEmpty { return n }
        #endif
        return Self.defaultName()
    }

    public var ownerEmail: String {
        #if canImport(CryptoKit)
        return me?.email ?? ""
        #else
        return ""
        #endif
    }

    public var ownerKeyID: String {
        #if canImport(CryptoKit)
        return me?.keyID ?? ""
        #else
        return ""
        #endif
    }

    public var ownerWords: String {
        #if canImport(CryptoKit)
        return me?.words ?? ""
        #else
        return ""
        #endif
    }

    /// The owner's name and email, as others see them.
    public func setIdentity(name: String, email: String) {
        #if canImport(CryptoKit)
        guard var k = me else { return }
        k.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        k.email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        try? k.save(keyURL)
        me = k
        updateAdvert()
        #endif
    }

    nonisolated static func defaultName() -> String {
        let n = NSFullUserName()
        return n.isEmpty ? NSUserName() : n
    }

    /// The email in the user's git config, which is what their commits (and team lists) say.
    nonisolated static func defaultEmail() -> String {
        let url = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".gitconfig")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        for line in text.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.lowercased().hasPrefix("email"), let eq = t.firstIndex(of: "=") else { continue }
            return t[t.index(after: eq)...].trimmingCharacters(in: .whitespaces).lowercased()
        }
        return ""
    }

    /// `owner` in `hello` and `join` answers.
    public var ownerJSON: JSONValue {
        ["name": .string(ownerName), "email": .string(ownerEmail), "words": .string(ownerWords)]
    }

    // MARK: Settings

    public func save(_ s: NetworkSettings) {
        let wasOn = settings.isOn
        settings = s
        s.save(settingsURL)
        updateAdvert()
        if wasOn && !s.isOn {
            for c in engine.remote.allClients where c.guest != nil || c.joinNonce != nil { c.close() }
            requests = []
        } else {
            refreshGuests()
        }
    }

    /// Announced while others may join, or while a phone may pair (so a phone on the same Wi-Fi finds it).
    func updateAdvert() {
        guard settings.isOn || engine.remote.takesPairing, settings.advertise else {
            engine.remote.advert = nil
            return
        }
        engine.remote.advert = CompanionAdvert(name: engine.platform.transport.machineName, txt: advertTXT())
    }

    func advertTXT() -> [String: String] {
        ["v": "1", "fp": engine.remote.fingerprint, "owner": ownerName, "key": String(ownerKeyID.prefix(16)),
         "joining": settings.joining.rawValue, "pair": engine.remote.openPairing ? "open" : (engine.remote.takesPairing ? "code" : "off")]
    }

    /// The certificate's fingerprint changes when the listener starts: announce the new one.
    public func listenerStarted() { updateAdvert() }

    // MARK: People

    private func savePeople() { people.save(peopleURL) }

    private func saveInvites() {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? e.encode(invites) { try? data.write(to: invitesURL, options: .atomic) }
    }

    /// Join requests kept at once, so a stranger on the network can't flood the owner.
    static let maxRequests = 20

    public func setStatus(_ id: String, _ status: NetworkPerson.Status) {
        guard let p = people.person(id) else { return }
        people.record(id: id, key: p.key, name: p.name, email: p.email, device: nil, status: status,
                      via: status != .blocked && p.via == .open ? .approved : nil)
        savePeople()
        refreshGuests()
    }

    /// Forgets someone: they ask again next time (or come in by a team list or the joining setting).
    public func forget(_ id: String) {
        people.remove(id)
        savePeople()
        for c in engine.remote.allClients where c.guest?.keyID == id { c.close() }
    }

    /// Whether someone is connected now, and from which devices.
    public func connectedDevices(_ id: String) -> [String] {
        engine.remote.guests.filter { $0.guest?.keyID == id }.map(\.guestDevice)
    }

    // MARK: Team lists

    /// Every project's team list, read from its repositories (cached for half a minute).
    public func teamLists(force: Bool = false) -> [String: TeamList] {
        if !force, let c = teamCache, Date().timeIntervalSince(c.at) < 30 { return c.lists }
        var out: [String: TeamList] = [:]
        let registry = (try? Registry.load(engine.registryURL)) ?? Registry()
        for p in registry.projects {
            var merged = TeamList()
            for loc in p.locations {
                let url = TeamList.url(repository: KBConfig.rootURL(for: loc.path))
                for m in TeamList.load(url)?.members ?? [] { merged.add(m) }
            }
            if !merged.members.isEmpty { out[p.id] = merged }
        }
        teamCache = (Date(), out)
        return out
    }

    public func teams(of keyID: String) -> Set<String> {
        Set(teamLists().filter { $0.value.contains(keyID: keyID) }.map(\.key))
    }

    /// The project's repositories and whether the owner is on each one's team list.
    public func teamPlaces(project: String) -> [(location: Registry.Location, url: URL, listed: Bool)] {
        let registry = (try? Registry.load(engine.registryURL)) ?? Registry()
        guard let p = registry.projects.first(where: { $0.id == project }) else { return [] }
        return p.locations.compactMap { loc in
            let repo = KBConfig.rootURL(for: loc.path)
            guard FileManager.default.fileExists(atPath: repo.appendingPathComponent(".git").path) else { return nil }
            let url = TeamList.url(repository: repo)
            return (loc, url, TeamList.load(url)?.contains(keyID: ownerKeyID) ?? false)
        }
    }

    /// Puts the owner on a repository's team list. The file is then committed and pushed like any shared change.
    public func joinTeam(at url: URL) throws {
        #if canImport(CryptoKit)
        guard let me else { throw RemoteError.unavailable("This Mindmill has no key yet.") }
        var list = TeamList.load(url) ?? TeamList()
        guard list.add(.init(name: me.name, email: me.email, key: me.publicKey)) else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try list.encoded()?.write(to: url, options: .atomic)
        teamCache = nil
        #else
        throw RemoteError.unavailable("Team lists need a Mindmill key, which this computer can't make yet.")
        #endif
    }

    // MARK: Invites

    public func createInvite(note: String, factories: [String: FactoryRole], days: Double, uses: Int) -> NetworkInvite {
        let i = NetworkInvite(note: note, factories: factories, expires: Date().addingTimeInterval(days * 86_400), uses: max(1, uses))
        invites.append(i)
        invites.removeAll { !$0.isValid() }
        saveInvites()
        return i
    }

    public func revokeInvite(_ code: String) {
        invites.removeAll { $0.code == code }
        saveInvites()
    }

    /// The link to send: where this Mindmill is, its certificate and the code.
    public func inviteLink(_ invite: NetworkInvite) -> String {
        var c = URLComponents()
        c.scheme = "mindmill"
        c.host = "join"
        c.queryItems = [
            .init(name: "v", value: "1"),
            .init(name: "hosts", value: engine.remote.addresses.joined(separator: ",")),
            .init(name: "port", value: String(engine.remote.port)),
            .init(name: "fp", value: engine.remote.fingerprint),
            .init(name: "invite", value: invite.code),
            .init(name: "name", value: engine.platform.transport.machineName),
            .init(name: "owner", value: ownerName),
        ]
        return c.string ?? ""
    }

    // MARK: Joining

    func challenge(_ client: RemoteClient) -> JSONValue {
        let nonce = (0..<2).map { _ in UUID().uuidString.replacingOccurrences(of: "-", with: "") }.joined().lowercased()
        client.joinNonce = nonce
        return ["nonce": .string(nonce), "name": .string(engine.platform.transport.machineName), "owner": ownerJSON,
                "joining": .bool(settings.isOn), "pairing": .string(engine.remote.openPairing ? "open" : "code")]
    }

    func join(_ client: RemoteClient, _ p: JSONValue) throws -> JSONValue {
        guard let nonce = client.joinNonce else { throw RemoteError.badParams("Ask join.challenge first.") }
        guard let key = p["person"]?["key"]?.string, let keyID = PersonKey.keyID(publicKey: key),
              let signature = p["signature"]?.string else { throw RemoteError.badParams("person.key and signature") }
        guard PersonKey.verify(publicKey: key, message: PersonKey.joinMessage(nonce: nonce, fingerprint: engine.remote.fingerprint),
                               signature: signature) else {
            throw RemoteError(code: "unauthorized", message: "The signature doesn't match the key. Connect again.")
        }
        let name = String((p["person"]?["name"]?.string ?? "").prefix(80))
        let email = String((p["person"]?["email"]?.string ?? "").prefix(120)).lowercased()
        let device = String((p["device"]?.string ?? "").prefix(80))
        let platform = p["platform"]?.string
        if keyID == ownerKeyID { throw RemoteError(code: "forbidden", message: "That is this Mindmill itself.") }
        let invite = p["invite"]?.string.flatMap { code in invites.first { $0.code == code && $0.isValid() } }
        let onTeam = !teams(of: keyID).isEmpty
        switch NetworkAccess.join(known: people.person(keyID), onTeam: onTeam, invite: invite, joining: settings.joining) {
        case .deny(let message):
            return ["status": "denied", "message": .string(message)]
        case .ask:
            let words = PersonKey.words(keyID: keyID)
            requests.removeAll { $0.keyID == keyID }
            guard requests.count < Self.maxRequests else {
                return ["status": "denied", "message": "Too many people are waiting to join this Mindmill. Try again later."]
            }
            requests.append(JoinRequest(id: UUID().uuidString.lowercased(), keyID: keyID, key: key, name: name, email: email,
                                        device: device, platform: platform, words: words, at: Date(), waiting: true))
            client.guestDevice = device
            client.guestPlatform = platform
            waitingClients[keyID, default: []].append(Weak(client))
            engine.remote.sendPush(PushNote(title: "\(name.isEmpty ? "Someone" : name) wants to join",
                                            body: "From \(device.isEmpty ? "another Mindmill" : device). Allow or deny it in Mindmill.",
                                            route: "network"))
            engine.remote.broadcast("network.changed")
            return ["status": "pending", "words": .string(words),
                    "message": .string("Waiting for \(ownerName) to let you in. Compare these words with theirs: \(words).")]
        case .admit(let via):
            people.record(id: keyID, key: key, name: name, email: email, device: device, via: via)
            if let invite { use(invite, by: keyID) }
            savePeople()
            admit(client, keyID: keyID, device: device, platform: platform)
            return admittedJSON(client)
        }
    }

    private struct Weak { weak var client: RemoteClient?; init(_ c: RemoteClient) { client = c } }
    @ObservationIgnored private var waitingClients: [String: [Weak]] = [:]

    private func use(_ invite: NetworkInvite, by keyID: String) {
        guard let i = invites.firstIndex(where: { $0.code == invite.code }) else { return }
        invites[i].usesLeft -= 1
        for (factory, role) in invite.factories where role != .none {
            engine.factories.editSharing(factory) { s in
                s.rules.removeAll { $0.who == .person(keyID) }
                s.rules.append(AccessRule(who: .person(keyID), role: role))
            }
        }
        invites.removeAll { !$0.isValid() }
        saveInvites()
    }

    private func admit(_ client: RemoteClient, keyID: String, device: String, platform: String?) {
        guard let person = people.person(keyID) else { return }
        client.guest = NetworkGuest(keyID: keyID, name: person.name, email: person.email, status: person.status, via: person.via,
                                    teams: teams(of: keyID))
        client.guestDevice = device
        client.guestPlatform = platform
        client.joinNonce = nil
        engine.remote.broadcast("network.changed")
    }

    private func admittedJSON(_ client: RemoteClient) -> JSONValue {
        var o: [String: JSONValue] = ["status": "admitted"]
        if case .object(let h) = guestHello(client) { o.merge(h) { a, _ in a } }
        return .object(o)
    }

    /// The owner's answer to a join request.
    public func decide(_ requestID: String, _ decision: Decision) {
        guard let r = requests.first(where: { $0.id == requestID }) else { return }
        requests.removeAll { $0.keyID == r.keyID }
        let waiting = (waitingClients.removeValue(forKey: r.keyID) ?? []).compactMap(\.client)
        switch decision {
        case .allow, .owner:
            people.record(id: r.keyID, key: r.key, name: r.name, email: r.email, device: r.device,
                          status: decision == .owner ? .owner : .approved, via: .approved)
            savePeople()
            for c in waiting {
                admit(c, keyID: r.keyID, device: c.guestDevice, platform: c.guestPlatform)
                c.send(.event(name: "join.decided", data: admittedJSON(c)))
            }
        case .deny, .block:
            if decision == .block {
                people.record(id: r.keyID, key: r.key, name: r.name, email: r.email, device: r.device, status: .blocked, via: .approved)
                savePeople()
            }
            for c in waiting {
                c.send(.event(name: "join.decided", data: ["status": "denied", "message": .string("\(ownerName) didn't let you in.")]))
                c.close()
            }
        }
        engine.remote.broadcast("network.changed")
    }

    func clientClosed(_ client: RemoteClient) {
        for (k, list) in waitingClients {
            let left = list.filter { $0.client != nil && $0.client !== client }
            waitingClients[k] = left.isEmpty ? nil : left
            if left.isEmpty, let i = requests.firstIndex(where: { $0.keyID == k }) { requests[i].waiting = false }
        }
        if client.guest != nil { engine.remote.broadcast("network.changed") }
    }

    /// People's statuses or team lists changed: connected guests get them now, and blocked ones leave.
    public func refreshGuests() {
        for c in engine.remote.guests {
            guard let g = c.guest, let person = people.person(g.keyID), person.status != .blocked else {
                c.close()
                continue
            }
            c.guest = NetworkGuest(keyID: g.keyID, name: person.name, email: person.email, status: person.status, via: person.via,
                                   teams: teams(of: g.keyID))
            c.send(.event(name: "factories.changed", data: [:]))
        }
    }

    // MARK: What guests may do

    public func permissions(_ guest: NetworkGuest, _ f: Factory) -> Set<FactoryPermission> {
        NetworkAccess.permissions(guest, sharing: f.sharing, settings: settings)
    }

    func guestHello(_ client: RemoteClient) -> JSONValue {
        guard let g = client.guest else { return .null }
        return [
            "name": .string(engine.platform.transport.machineName), "version": .number(Double(RemoteMessage.version)),
            "owner": ownerJSON,
            "you": ["owner": .bool(g.isOwner), "name": .string(g.name), "email": .string(g.email), "via": .string(g.via.rawValue),
                    "words": .string(PersonKey.words(keyID: g.keyID))],
        ]
    }

    /// The factories a guest may see, as `factories.status` gives them, with what they may do (`can[]`).
    func sharedFactories(_ g: NetworkGuest) -> [JSONValue] {
        engine.factories.loadIfNeeded()
        return engine.factories.list.compactMap { f in
            let can = permissions(g, f)
            guard can.contains(.see) else { return nil }
            var o: [String: JSONValue] = ["id": .string(f.id), "name": .string(f.name),
                                          "status": .string(f.run.map { $0.isPaused ? "paused" : $0.status.rawValue } ?? "never"),
                                          "running": .bool(f.isRunning), "owner": ownerJSON,
                                          "scopes": .array(f.rules.scopes.map { id in
                                              ["id": .string(id), "title": .string(engine.index.project(id)?.title ?? id)]
                                          }),
                                          "can": .array(FactoryPermission.allCases.filter(can.contains).map { .string($0.rawValue) })]
            if can.contains(.view), case .object(let full) = engine.factories.statusJSON(f) {
                o.merge(full) { mine, _ in mine }
            }
            return .object(o)
        }
    }

    private func forbidden() -> RemoteError {
        RemoteError(code: "forbidden", message: "\(ownerName) doesn't let you do that.")
    }

    /// A shared factory by its id, when `g` may do `need` with it. Anything else looks like no factory at all.
    private func factory(_ id: String?, _ g: NetworkGuest, _ need: FactoryPermission) throws -> Factory {
        engine.factories.loadIfNeeded()
        guard let f = engine.factories.factory(id), permissions(g, f).contains(.see) else {
            throw RemoteError.notFound("No such factory.")
        }
        guard permissions(g, f).contains(need) else { throw forbidden() }
        return f
    }

    /// The factory whose work a session is.
    private func factory(ofSession id: String?) -> Factory? {
        guard let id else { return nil }
        return engine.factories.list.first { $0.run?.tasks.contains { $0.sessionID == id } == true }
    }

    /// Everything a guest's Mindmill may ask. Nothing else reaches the engine.
    func guestCall(_ method: String, _ p: JSONValue, from client: RemoteClient) async throws -> JSONValue {
        guard let g = client.guest else { throw RemoteError(code: "unauthorized", message: "Join first.") }
        // The owner's own Mindmill on another computer is the owner, like a paired phone.
        if g.isOwner, !["hello", "state", "factories.shared", "factory.couple", "factory.uncouple"].contains(method) {
            return try await engine.call(method, p, from: client)
        }
        switch method {
        case "hello", "state":
            return guestHello(client)
        case "factories.shared":
            return ["factories": .array(sharedFactories(g))]
        case "factory.config.get":
            let f = try factory(p["id"]?.string, g, .view)
            let can = permissions(g, f)
            let editable = NetworkAccess.editable(can, sharing: f.sharing, settings: settings, owner: g.isOwner)
            var result = try await engine.call("factory.config.get", ["id": .string(f.id)], from: client)
            if case .object(var o) = result {
                o["can"] = .array(FactoryPermission.allCases.filter(can.contains).map { .string($0.rawValue) })
                o["editable"] = .array(editable.map(JSONValue.string))
                o["owner"] = ownerJSON
                if !g.isOwner, case .object(var opts)? = o["options"] {
                    opts["scopes"] = .array((f.rules.scopes).map { id in ["id": .string(id), "title": .string(engine.index.project(id)?.title ?? id)] })
                    o["options"] = .object(opts)
                }
                result = .object(o)
            }
            return result
        case "factory.config.save":
            let f = try factory(p["id"]?.string, g, .edit)
            let editable = NetworkAccess.editable(permissions(g, f), sharing: f.sharing, settings: settings, owner: g.isOwner)
            guard case .object(let patch)? = p["rules"] else { throw RemoteError.badParams("rules") }
            let (allowed, refused) = NetworkAccess.filterPatch(patch, editable: editable)
            guard refused.isEmpty else {
                throw RemoteError(code: "forbidden", message: "\(ownerName) doesn't let you change \(refused.joined(separator: ", ")).")
            }
            let rules: FactoryRules
            do { rules = try FactoryConfig.merge(f.rules, with: .object(allowed)) } catch { throw RemoteError.badParams(error.localizedDescription) }
            guard rules.problems.isEmpty else { throw RemoteError.badParams(rules.problems.joined(separator: " ")) }
            engine.factories.save(id: f.id, name: f.name, rules: rules)
            engine.factories.note(f.id, "\(g.name) changed its settings from \(client.guestDevice).")
            return ["id": .string(f.id)]
        case "action.run":
            return try await guestAction(p, g, client)
        case "factory.couple", "factory.uncouple":
            let f = try factory(p["factory"]?.string, g, .couple)
            guard let partner = p["partnerFactory"]?.string, !partner.isEmpty else { throw RemoteError.badParams("partnerFactory") }
            let items = (p["items"]?.array ?? []).compactMap(\.int)
            let claim = PartnerClaim(keyID: g.keyID, owner: g.name, factory: partner,
                                     factoryName: p["partnerName"]?.string ?? "their factory", items: items)
            engine.factories.partnerClaimed(f.id, claim, remove: method == "factory.uncouple")
            return ["coupled": .bool(method == "factory.couple")]
        case "action.confirm":
            guard let token = p["token"]?.string, client.guestTokens.remove(token) != nil else { throw forbidden() }
            return await engine.actions.confirm(token, channel: .remote).json
        case "action.cancel":
            let token = p["token"]?.string ?? ""
            if client.guestTokens.remove(token) != nil { engine.actions.cancel(token) }
            return ["status": "cancelled"]
        case "session.get":
            guard let f = factory(ofSession: p["id"]?.string), permissions(g, f).contains(.view) else {
                throw RemoteError.notFound("No such session.")
            }
            return try await engine.call(method, p, from: client)
        case "session.send":
            guard let f = factory(ofSession: p["id"]?.string), permissions(g, f).contains(.view) else {
                throw RemoteError.notFound("No such session.")
            }
            guard permissions(g, f).contains(.answer) else { throw forbidden() }
            let result = try await engine.call(method, ["id": p["id"] ?? .null, "text": p["text"] ?? .null,
                                                        "from": .string(ChatSender.person(g.name))], from: client)
            engine.factories.note(f.id, "\(g.name) replied to a session from \(client.guestDevice).")
            return result
        default:
            throw forbidden()
        }
    }

    private func guestAction(_ p: JSONValue, _ g: NetworkGuest, _ client: RemoteClient) async throws -> JSONValue {
        guard let name = p["name"]?.string else { throw RemoteError.badParams("name") }
        guard let need = NetworkAccess.permission(forAction: name) else { throw forbidden() }
        var params = p["params"] ?? [:]
        if name == "factories.status" {
            let list = sharedFactories(g)
            let speech = list.isEmpty ? "\(ownerName) shares no factories with you." : ActionText.count(list.count, "shared factory") + "."
            return ["status": "done", "speech": .string(speech), "data": ["factories": .array(list)]]
        }
        let f: Factory
        if name == "factory.answer" || name == "factory.question.skip" {
            engine.factories.loadIfNeeded()
            guard let (found, _) = try? engine.factories.question(params["question"]?.string ?? "") else {
                throw RemoteError.notFound("That question is already answered or gone.")
            }
            f = try factory(found.id, g, need)
        } else {
            f = try factory(params["factory"]?.string, g, need)
            if case .object(var o) = params {
                o["factory"] = .string(f.id)
                params = .object(o)
            }
        }
        if need == .edit {
            let editable = NetworkAccess.editable(permissions(g, f), sharing: f.sharing, settings: settings, owner: g.isOwner)
            guard case .object(let patch) = FactoryConfig.patch(fromAction: params) else { throw forbidden() }
            let refused = patch.keys.filter { !editable.contains($0) }
            if !refused.isEmpty { throw RemoteError(code: "forbidden", message: "\(ownerName) doesn't let you change \(refused.sorted().joined(separator: ", ")).") }
            if case .object(var o) = params { o["name"] = nil; params = .object(o) }
        }
        let outcome = await engine.actions.run(name, params, channel: .remote)
        if case .confirm(let token, _) = outcome { client.guestTokens.insert(token) }
        if case .done = outcome, need != .view, need != .see {
            engine.factories.note(f.id, "\(g.name) ran \(name) from \(client.guestDevice).")
        }
        return outcome.json
    }

    /// Tells the guests who may see a factory that it changed.
    public func factoryChanged(_ f: Factory, _ data: JSONValue) {
        engine.remote.broadcastGuests("factory.changed", data) { [settings] g in
            NetworkAccess.permissions(g, sharing: f.sharing, settings: settings).contains(.see)
        }
    }
}
