import Foundation
import KBCore

/// The owner's side of other people's Mindmills, for the owner's phones (docs/remote-api.md): settings, people,
/// join requests, invites, team lists and each factory's sharing. Guests never reach these.
extension MindmillEngine {
    func registerNetworkMethods() {
        let m = methods
        m.register("network.get") { [unowned self] _, _ in networkJSON() }
        m.register("network.nearby") { [unowned self] _, p in
            await links.scanTailnet(maxAge: p["refresh"]?.bool == true ? 0 : 30)
            return ["mindmills": .array(links.nearby.filter { !$0.hosts.isEmpty }.map { l in
                .object(["id": .string(l.id), "name": .string(l.name), "owner": .string(l.owner),
                         "hosts": .array(l.hosts.map(JSONValue.string)), "port": .number(Double(l.port)),
                         "fingerprint": .string(l.fingerprint), "takesOthers": links.takesOthers[l.id].map(JSONValue.bool) ?? .null,
                         "via": .string(links.tailnet.contains { $0.id == l.id } ? "tailscale" : "nearby")])
            }), "computers": .array(links.tailnetComputers.map { c in
                .object(["name": .string(c.name), "hosts": .array(c.hosts.map(JSONValue.string))])
            })]
        }
        m.register("network.save") { [unowned self] _, p in
            var s = network.settings
            if let j = p["joining"]?.string {
                guard let v = NetworkJoining(rawValue: j) else { throw RemoteError.badParams("joining") }
                s.joining = v
            }
            if let a = p["advertise"]?.bool { s.advertise = a }
            if let d = p["defaults"] { s.defaults = try Self.decode([AccessRule].self, d, "defaults") }
            if let e = p["editable"] { s.editable = e.strings }
            network.save(s)
            if p["name"]?.string != nil || p["email"]?.string != nil {
                network.setIdentity(name: p["name"]?.string ?? network.ownerName, email: p["email"]?.string ?? network.ownerEmail)
            }
            return networkJSON()
        }
        m.register("network.decide") { [unowned self] _, p in
            guard let id = p["request"]?.string, let d = p["decision"]?.string.flatMap(NetworkCenter.Decision.init(rawValue:)) else {
                throw RemoteError.badParams("request and decision (allow, owner, deny, block)")
            }
            guard network.requests.contains(where: { $0.id == id }) else { throw RemoteError.notFound("That request is gone.") }
            network.decide(id, d)
            return ["done": true]
        }
        m.register("network.person") { [unowned self] _, p in
            guard let id = p["id"]?.string, network.people.person(id) != nil else { throw RemoteError.notFound("No such person.") }
            if p["forget"]?.bool == true {
                network.forget(id)
            } else if let st = p["status"]?.string.flatMap(NetworkPerson.Status.init(rawValue:)) {
                network.setStatus(id, st)
            } else {
                throw RemoteError.badParams("status (approved, owner, blocked) or forget")
            }
            return ["done": true]
        }
        m.register("network.suggest") { [unowned self] _, p in
            if !plan.peopleLoaded { plan.loadPeople() }
            let list = NetworkSuggestion.suggest(p["query"]?.string ?? "", known: network.people.people, teams: network.teamLists(),
                                                 directory: plan.people.all, limit: p["limit"]?.int ?? 8)
            return ["people": .array(list.map { s in
                ["name": .string(s.name), "email": .string(s.email), "source": .string(s.source),
                 "who": (try? Self.encode(s.audience)) ?? .null]
            })]
        }
        m.register("network.invite") { [unowned self] _, p in
            var roles: [String: FactoryRole] = [:]
            if case .object(let o)? = p["factories"] {
                for (k, v) in o { if let r = v.string.flatMap(FactoryRole.init(rawValue:)) { roles[k] = r } }
            }
            let i = network.createInvite(note: p["note"]?.string ?? "", factories: roles,
                                         days: { if case .number(let d)? = p["days"] { return d } else { return 7 } }(), uses: p["uses"]?.int ?? 1)
            return ["code": .string(i.code), "link": .string(network.inviteLink(i)), "expires": .number(i.expires.timeIntervalSince1970)]
        }
        m.register("network.invite.revoke") { [unowned self] _, p in
            network.revokeInvite(p["code"]?.string ?? "")
            return ["done": true]
        }
        m.register("factory.sharing.get") { [unowned self] _, p in
            factories.loadIfNeeded()
            guard let f = factories.factory(p["id"]?.string) else { throw RemoteError.notFound("No such factory") }
            return try sharingJSON(f)
        }
        m.register("factory.sharing.save") { [unowned self] _, p in
            factories.loadIfNeeded()
            guard let f = factories.factory(p["id"]?.string) else { throw RemoteError.notFound("No such factory") }
            let s = try Self.decode(FactorySharing.self, p["sharing"] ?? .null, "sharing")
            factories.editSharing(f.id) { $0 = s }
            return try sharingJSON(factories.factory(f.id) ?? f)
        }
    }

    func sharingJSON(_ f: Factory) throws -> JSONValue {
        let s = f.sharing ?? FactorySharing()
        var o: [String: JSONValue] = ["sharing": try Self.encode(s)]
        o["people"] = .array(network.people.people.map(personJSON))
        o["connected"] = .array(network.engine.remote.guests.compactMap { c -> JSONValue? in
            guard let g = c.guest, network.permissions(g, f).contains(.see) else { return nil }
            return ["id": .string(g.keyID), "name": .string(g.name), "device": .string(c.guestDevice)]
        })
        o["editableChoices"] = .array(FactoryEditable.choices.map { ["key": .string($0.key), "title": .string($0.title)] })
        o["roles"] = .array(FactoryRole.allCases.map { r in
            ["id": .string(r.rawValue), "title": .string(r.title), "summary": .string(r.summary),
             "permissions": .array(FactoryPermission.allCases.filter(r.permissions.contains).map { .string($0.rawValue) })]
        })
        return .object(o)
    }

    func personJSON(_ p: NetworkPerson) -> JSONValue {
        ["id": .string(p.id), "name": .string(p.name), "email": .string(p.email), "status": .string(p.status.rawValue),
         "via": .string(p.via.rawValue), "devices": .array(p.devices.map(JSONValue.string)),
         "words": .string(PersonKey.words(keyID: p.id)),
         "teams": .array(network.teams(of: p.id).sorted().map(JSONValue.string)),
         "connected": .array(network.connectedDevices(p.id).map(JSONValue.string)),
         "lastSeen": p.lastSeen.map { .number($0.timeIntervalSince1970) } ?? .null]
    }

    func networkJSON() -> JSONValue {
        let n = network
        return [
            "owner": n.ownerJSON,
            "settings": (try? Self.encode(n.settings)) ?? .null,
            "joiningChoices": .array(NetworkJoining.allCases.map { ["id": .string($0.rawValue), "title": .string($0.title)] }),
            "people": .array(n.people.people.map(personJSON)),
            "requests": .array(n.requests.map { r in
                ["id": .string(r.id), "name": .string(r.name), "email": .string(r.email), "device": .string(r.device),
                 "words": .string(r.words), "at": .number(r.at.timeIntervalSince1970), "waiting": .bool(r.waiting),
                 "teams": .array(n.teams(of: r.keyID).sorted().map(JSONValue.string))]
            }),
            "invites": .array(n.invites.filter { $0.isValid() }.map { i in
                ["code": .string(i.code), "note": .string(i.note), "expires": .number(i.expires.timeIntervalSince1970),
                 "usesLeft": .number(Double(i.usesLeft)), "link": .string(n.inviteLink(i))]
            }),
            "teams": .array(n.teamLists().sorted { $0.key < $1.key }.map { id, list in
                ["project": .string(id), "title": .string(index.groups.first { $0.id == id }?.title ?? id),
                 "members": .number(Double(list.members.count)), "you": .bool(list.contains(keyID: n.ownerKeyID))]
            }),
        ]
    }

    static func encode<T: Encodable>(_ v: T) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(v))
    }

    static func decode<T: Decodable>(_ type: T.Type, _ v: JSONValue, _ what: String) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: JSONEncoder().encode(v)) } catch { throw RemoteError.badParams(what) }
    }
}
