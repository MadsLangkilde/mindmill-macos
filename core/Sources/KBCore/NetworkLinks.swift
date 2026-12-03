import Foundation

/// Another person's Mindmill this one connects to: found nearby (Bonjour) or from an invite link, and kept so it
/// reconnects. `fingerprint` is the certificate to pin.
public struct MindmillLink: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    /// The machine's name ("Anna's MacBook").
    public var name: String
    /// The owner's name, as their Mindmill says it.
    public var owner: String
    /// The Bonjour service name, when found nearby.
    public var service: String?
    public var hosts: [String]
    public var port: Int
    public var fingerprint: String
    /// The invite code to bring on the first join; dropped once in.
    public var invite: String?

    public init(id: String, name: String, owner: String = "", service: String? = nil, hosts: [String] = [], port: Int = 7878,
                fingerprint: String, invite: String? = nil) {
        self.id = id
        self.name = name
        self.owner = owner
        self.service = service
        self.hosts = hosts
        self.port = port
        self.fingerprint = fingerprint.lowercased()
        self.invite = invite
    }

    /// The id of a link to the Mindmill with this certificate: the same Mindmill keeps its id however it was found.
    public static func id(fingerprint: String) -> String { String(fingerprint.lowercased().prefix(16)) }

    /// `mindmill://join?v=1&hosts=…&port=…&fp=…&invite=…&name=…&owner=…`; nil when it isn't one.
    public static func parse(invite url: String) -> MindmillLink? {
        guard let c = URLComponents(string: url.trimmingCharacters(in: .whitespacesAndNewlines)), c.scheme == "mindmill",
              c.host == "join" else { return nil }
        func q(_ n: String) -> String? { c.queryItems?.first { $0.name == n }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        guard let fp = q("fp"), fp.count >= 16 else { return nil }
        let hosts = (q("hosts") ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !hosts.isEmpty else { return nil }
        return MindmillLink(id: id(fingerprint: fp), name: q("name") ?? "Mindmill", owner: q("owner") ?? "", hosts: hosts,
                            port: q("port").flatMap(Int.init) ?? 7878, fingerprint: fp, invite: q("invite"))
    }

    /// A Mindmill found nearby, from its Bonjour name and TXT record; nil without a fingerprint.
    public static func nearby(service: String, txt: [String: String]) -> MindmillLink? {
        guard let fp = txt["fp"], fp.count >= 16 else { return nil }
        return MindmillLink(id: id(fingerprint: fp), name: service, owner: txt["owner"] ?? "", service: service, fingerprint: fp)
    }

    /// What was saved, updated with how it was just found (a new address, a new name).
    public func merged(with found: MindmillLink) -> MindmillLink {
        var m = self
        m.name = found.name
        if !found.owner.isEmpty { m.owner = found.owner }
        if let s = found.service { m.service = s }
        if !found.hosts.isEmpty { m.hosts = found.hosts; m.port = found.port }
        if let i = found.invite { m.invite = i }
        return m
    }
}

/// What a guest's Mindmill knows of a factory shared with it (`factories.shared`).
public struct SharedFactory: Equatable, Sendable, Identifiable {
    public struct Question: Equatable, Sendable, Identifiable {
        public var id: String
        public var text: String
        public var options: [String]
        public var workItem: Int?
    }

    public struct Task: Equatable, Sendable, Identifiable {
        public var workItem: Int
        public var title: String
        public var session: String
        public var milestone: String?
        public var id: Int { workItem }
    }

    /// A scope the factory works in, as its owner names it.
    public struct Scope: Equatable, Hashable, Sendable, Identifiable {
        public var id: String
        public var title: String
    }

    public var id: String
    public var name: String
    public var status: String
    public var running: Bool
    public var can: Set<FactoryPermission>
    public var maxParallel: Int?
    public var tasks: [Task]
    public var questions: [Question]
    /// Empty from a Mindmill too old to say.
    public var scopes: [Scope] = []

    public var isPaused: Bool { status == "paused" }

    public static func decode(_ v: JSONValue) -> SharedFactory? {
        guard let id = v["id"]?.string, let name = v["name"]?.string else { return nil }
        return SharedFactory(
            id: id, name: name, status: v["status"]?.string ?? "never", running: v["running"]?.bool ?? false,
            can: Set(v["can"]?.strings.compactMap(FactoryPermission.init(rawValue:)) ?? []),
            maxParallel: v["maxParallel"]?.int,
            tasks: (v["tasks"]?.array ?? []).compactMap { t in
                guard let n = t["workItem"]?.int else { return nil }
                return Task(workItem: n, title: t["title"]?.string ?? "", session: t["session"]?.string ?? "", milestone: t["milestone"]?.string)
            },
            questions: (v["questions"]?.array ?? []).compactMap { q in
                guard let id = q["id"]?.string else { return nil }
                return Question(id: id, text: q["text"]?.string ?? "", options: q["options"]?.strings ?? [], workItem: q["workItem"]?.int)
            },
            scopes: (v["scopes"]?.array ?? []).compactMap { s in
                guard let id = s["id"]?.string else { return nil }
                return Scope(id: id, title: s["title"]?.string ?? id)
            })
    }

    /// The role these permissions make, for "you're an Operator".
    public var roleTitle: String { NetworkAccess.label(can) }
}

/// A factory of mine working with someone else's on the same project: each leaves the other's work items alone, and
/// items can wait for the partner's.
public struct FactoryCoupling: Codable, Equatable, Sendable, Identifiable {
    /// "Items tagged `whenTagged` wait until no open item tagged `waitFor` is left."
    public struct Wait: Codable, Equatable, Hashable, Sendable, Identifiable {
        public var id: String
        public var whenTagged: String
        public var waitFor: String

        public init(id: String = UUID().uuidString.lowercased(), whenTagged: String, waitFor: String) {
            self.id = id
            self.whenTagged = whenTagged
            self.waitFor = waitFor
        }
    }

    public var id: String
    /// The partner's Mindmill (`MindmillLink.id`) and its name, and the partner factory.
    public var mindmill: String
    public var mindmillName: String
    public var owner: String
    public var factory: String
    public var factoryName: String
    /// Items with any of these tags are the partner's: mine never takes them.
    public var theirTags: [String]
    /// Mine only takes items with one of these tags; empty: any it would take anyway.
    public var myTags: [String]
    public var waits: [Wait]

    public init(id: String = UUID().uuidString.lowercased(), mindmill: String, mindmillName: String, owner: String, factory: String,
                factoryName: String, theirTags: [String] = [], myTags: [String] = [], waits: [Wait] = []) {
        self.id = id
        self.mindmill = mindmill
        self.mindmillName = mindmillName
        self.owner = owner
        self.factory = factory
        self.factoryName = factoryName
        self.theirTags = theirTags
        self.myTags = myTags
        self.waits = waits
    }
}

/// Work items a partner's factory said it works on (pushed with `factory.couple`), kept on my factory so mine leaves them.
public struct PartnerClaim: Codable, Equatable, Sendable, Identifiable {
    /// The partner's key id and their factory: one claim per partner factory.
    public var keyID: String
    public var owner: String
    public var factory: String
    public var factoryName: String
    public var items: [Int]
    public var at: Date

    public var id: String { keyID + "/" + factory }

    /// A claim nobody renewed for this long no longer counts: the partner went away.
    public static let lifetime: TimeInterval = 15 * 60

    public init(keyID: String, owner: String, factory: String, factoryName: String, items: [Int], at: Date = Date()) {
        self.keyID = keyID
        self.owner = owner
        self.factory = factory
        self.factoryName = factoryName
        self.items = items
        self.at = at
    }

    public func isFresh(at now: Date = Date()) -> Bool { now.timeIntervalSince(at) < Self.lifetime }
}

public enum CouplingDecisions {
    static func has(_ item: TrackerBacklog.Item, _ tag: String) -> Bool {
        let t = tag.trimmingCharacters(in: .whitespaces).lowercased()
        return !t.isEmpty && item.tags.contains { $0.lowercased() == t }
    }

    /// Whether my factory leaves this item to a partner: it has one of their tags, it lacks all of mine, or a
    /// partner works on it now.
    public static func leaves(_ item: TrackerBacklog.Item, couplings: [FactoryCoupling], partnerItems: Set<Int>) -> Bool {
        if partnerItems.contains(item.id) { return true }
        for c in couplings {
            if c.theirTags.contains(where: { has(item, $0) }) { return true }
            if !c.myTags.isEmpty && !c.myTags.contains(where: { has(item, $0) }) { return true }
        }
        return false
    }

    /// The open items this one waits for, by the couplings' wait rules: items with the awaited tag that aren't
    /// resolved or done. Empty: it can start.
    public static func blockers(_ item: TrackerBacklog.Item, couplings: [FactoryCoupling], backlog: [TrackerBacklog.Item]) -> [Int] {
        let waits = couplings.flatMap(\.waits).filter { has(item, $0.whenTagged) }
        guard !waits.isEmpty else { return [] }
        return backlog.filter { other in
            other.id != item.id && ![.resolved, .done].contains(other.stage) && waits.contains { has(other, $0.waitFor) }
        }.map(\.id).sorted()
    }

    /// The items partners work on now: what their boards show as working, and the claims they pushed.
    public static func partnerItems(boards: [Set<Int>], claims: [PartnerClaim], now: Date = Date()) -> Set<Int> {
        var out = Set<Int>()
        for b in boards { out.formUnion(b) }
        for c in claims where c.isFresh(at: now) { out.formUnion(c.items) }
        return out
    }

    /// Work items on a factory board that are taken: working, waiting for the user, or in review.
    public static func taken(board: JSONValue) -> Set<Int> {
        var out = Set<Int>()
        for lane in board["lanes"]?.array ?? [] where ["working", "needsYou", "review"].contains(lane["id"]?.string ?? "") {
            for card in lane["cards"]?.array ?? [] { if let n = card["workItem"]?.int { out.insert(n) } }
        }
        return out
    }
}

/// A computer on the user's tailnet (`tailscale status --json`) where another Mindmill may run. Bonjour doesn't cross
/// Tailscale, so these are asked one by one instead.
public struct TailnetPeer: Equatable, Sendable {
    public var name: String
    /// The MagicDNS name, without the trailing dot.
    public var dnsName: String?
    public var ip: String?
    public var os: String

    public init(name: String, dnsName: String? = nil, ip: String? = nil, os: String) {
        self.name = name
        self.dnsName = dnsName
        self.ip = ip
        self.os = os
    }

    /// Where to reach it: the address first (no name lookup), then the name.
    public var hosts: [String] { [ip, dnsName].compactMap { $0 } }

    /// The computers online on the tailnet, phones and tablets left out.
    public static func computers(statusJSON: String) -> [TailnetPeer] { online(statusJSON, os: ["macos", "windows", "linux"]) }

    /// The phones and tablets online on the tailnet.
    public static func phones(statusJSON: String) -> [TailnetPeer] { online(statusJSON, os: ["android", "ios"]) }

    private static func online(_ statusJSON: String, os kinds: Set<String>) -> [TailnetPeer] {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(statusJSON.utf8)) as? [String: Any],
              let peers = obj["Peer"] as? [String: Any] else { return [] }
        return peers.values.compactMap { v -> TailnetPeer? in
            guard let p = v as? [String: Any], p["Online"] as? Bool == true else { return nil }
            let os = (p["OS"] as? String ?? "").lowercased()
            guard kinds.contains(os) else { return nil }
            let dns = (p["DNSName"] as? String).map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }.flatMap { $0.isEmpty ? nil : $0 }
            let ip = (p["TailscaleIPs"] as? [String])?.first { !$0.contains(":") }
            guard ip != nil || dns != nil else { return nil }
            return TailnetPeer(name: p["HostName"] as? String ?? dns ?? ip ?? "", dnsName: dns, ip: ip, os: os)
        }.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }
}

extension MindmillLink {
    /// A Mindmill asked directly at `hosts` (not announced): its certificate and what its `join.challenge` said.
    public static func asked(fingerprint: String, challenge: JSONValue?, hosts: [String], port: Int, fallbackName: String) -> MindmillLink {
        MindmillLink(id: id(fingerprint: fingerprint), name: challenge?["name"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackName,
                     owner: challenge?["owner"]?["name"]?.string ?? "", hosts: hosts, port: port, fingerprint: fingerprint)
    }
}

/// What a Mac sends the phones on its tailnet while it shows a pairing code, so a phone's pairing screen lists it
/// without a QR code (Bonjour doesn't cross Tailscale). One JSON line to the phone's port 7879; the phone answers with
/// one line naming itself. It carries no code: the code is still typed from the Mac's screen.
public struct PairingOffer: Equatable, Sendable {
    public static let port = 7879
    public var name: String
    public var owner: String
    public var hosts: [String]
    public var port: Int
    public var fingerprint: String
    /// Seconds the offer lasts, so the phone needn't trust the Mac's clock.
    public var expiresIn: Int
    /// The owner lets any phone pair without a code.
    public var open: Bool

    public init(name: String, owner: String, hosts: [String], port: Int, fingerprint: String, expiresIn: Int, open: Bool = false) {
        self.name = name
        self.owner = owner
        self.hosts = hosts
        self.port = port
        self.fingerprint = fingerprint
        self.expiresIn = expiresIn
        self.open = open
    }

    public var line: String {
        let o: JSONValue = ["v": 1, "kind": "mindmill.pair", "name": .string(name), "owner": .string(owner),
                            "hosts": .array(hosts.map(JSONValue.string)), "port": .number(Double(port)),
                            "fp": .string(fingerprint), "expiresIn": .number(Double(expiresIn)), "open": .bool(open)]
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return ((try? enc.encode(o)).map { String(decoding: $0, as: UTF8.self) } ?? "{}") + "\n"
    }

    /// The phone's answer: the name it goes by, or nil when it didn't take the offer.
    public static func device(fromReply reply: String) -> String? {
        guard let v = try? JSONDecoder().decode(JSONValue.self, from: Data(reply.utf8)), v["ok"]?.bool == true else { return nil }
        return v["device"]?.string ?? ""
    }
}
