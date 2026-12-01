import Foundation

// Sharing factories with other people's Mindmills (docs/remote-api.md, "Other people's Mindmills"). A person is a
// key pair their Mindmill made; nothing depends on an outside account. This Mindmill trusts a key because its owner
// approved it, it came with an invite, or it is on a project's team list in the project's own repository.

/// What someone else may do with one factory. Everything but `see` also lets them see and view it.
public enum FactoryPermission: String, Codable, CaseIterable, Sendable, Identifiable {
    /// It is listed for them.
    case see
    /// Its board, status, settings and its sessions' transcripts.
    case view
    /// Answer its questions and reply to its sessions that wait.
    case answer
    /// Start, pause, resume and stop it; put items back or skip them.
    case control
    /// Change the settings its owner lets others change.
    case edit
    /// Couple it with a factory of their own.
    case couple

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .see: "See it's there"
        case .view: "View the board"
        case .answer: "Answer its questions"
        case .control: "Start, pause and stop"
        case .edit: "Change allowed settings"
        case .couple: "Couple with their factory"
        }
    }

    /// Adds what a permission needs: anything beyond `see` needs `view`, and everything needs `see`.
    public static func normalized<S: Sequence>(_ p: S) -> Set<FactoryPermission> where S.Element == FactoryPermission {
        var s = Set(p)
        if !s.isEmpty { s.insert(.see) }
        if !s.subtracting([.see, .view]).isEmpty { s.insert(.view) }
        return s
    }
}

/// The usual sets of permissions, as the owner picks them.
public enum FactoryRole: String, Codable, CaseIterable, Sendable, Identifiable {
    case none, listed, viewer, `operator`, editor, partner

    public var id: String { rawValue }

    public var permissions: Set<FactoryPermission> {
        switch self {
        case .none: []
        case .listed: [.see]
        case .viewer: [.see, .view]
        case .operator: [.see, .view, .answer, .control]
        case .editor: [.see, .view, .answer, .control, .edit]
        case .partner: [.see, .view, .answer, .control, .edit, .couple]
        }
    }

    public var title: String {
        switch self {
        case .none: "Nothing"
        case .listed: "Listed only"
        case .viewer: "Viewer"
        case .operator: "Operator"
        case .editor: "Editor"
        case .partner: "Partner"
        }
    }

    public var summary: String {
        switch self {
        case .none: "Can't see it."
        case .listed: "Sees that it exists, nothing more."
        case .viewer: "Sees the board, status and settings."
        case .operator: "Also answers questions, and starts, pauses and stops it."
        case .editor: "Also changes the settings you allow."
        case .partner: "Also couples it with a factory of their own."
        }
    }

    /// The role with exactly these permissions; nil when it is a custom set.
    public static func matching(_ p: Set<FactoryPermission>) -> FactoryRole? {
        let n = FactoryPermission.normalized(p)
        return allCases.first { $0.permissions == n }
    }

    /// The highest role these permissions cover, for a short label.
    public static func covering(_ p: Set<FactoryPermission>) -> FactoryRole {
        allCases.last { $0.permissions.isSubset(of: FactoryPermission.normalized(p)) } ?? .none
    }
}

/// Who a rule is about.
public enum AccessAudience: Codable, Hashable, Sendable {
    /// One person, by their key id.
    case person(String)
    /// Someone by email, before or after they joined. Only counts for a person this Mindmill trusts.
    case email(String)
    /// The people on a project's team list (the project's id).
    case team(String)
    /// Everyone this Mindmill trusts: approved, invited, or on a team list.
    case trusted
    /// Everyone who may connect, including guests the owner let in without knowing them.
    case everyone

    enum CodingKeys: String, CodingKey { case kind, value }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
        switch try c.decode(String.self, forKey: .kind) {
        case "person": self = .person(value)
        case "email": self = .email(value.lowercased())
        case "team": self = .team(value)
        case "trusted": self = .trusted
        default: self = .everyone
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        if let value { try c.encode(value, forKey: .value) }
    }

    public var kind: String {
        switch self {
        case .person: "person"
        case .email: "email"
        case .team: "team"
        case .trusted: "trusted"
        case .everyone: "everyone"
        }
    }

    public var value: String? {
        switch self {
        case .person(let v), .email(let v), .team(let v): v
        case .trusted, .everyone: nil
        }
    }

    /// Rules about everyone don't apply to a private factory: it is only for the people it names.
    public var namesSomeone: Bool {
        switch self {
        case .person, .email, .team: true
        case .trusted, .everyone: false
        }
    }
}

public struct AccessRule: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var who: AccessAudience
    public var permissions: Set<FactoryPermission>

    public init(id: String = UUID().uuidString.lowercased(), who: AccessAudience, permissions: Set<FactoryPermission>) {
        self.id = id
        if case .email(let e) = who { self.who = .email(e.lowercased()) } else { self.who = who }
        self.permissions = FactoryPermission.normalized(permissions)
    }

    public init(id: String = UUID().uuidString.lowercased(), who: AccessAudience, role: FactoryRole) {
        self.init(id: id, who: who, permissions: role.permissions)
    }

    enum CodingKeys: String, CodingKey { case id, who, permissions }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString.lowercased()
        who = try c.decode(AccessAudience.self, forKey: .who)
        let raw = try c.decodeIfPresent([String].self, forKey: .permissions) ?? []
        permissions = FactoryPermission.normalized(raw.compactMap(FactoryPermission.init(rawValue:)))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(who, forKey: .who)
        try c.encode(FactoryPermission.allCases.filter(permissions.contains).map(\.rawValue), forKey: .permissions)
    }
}

/// A factory's sharing, set by its owner.
public struct FactorySharing: Codable, Equatable, Sendable {
    public enum Visibility: String, Codable, CaseIterable, Sendable, Identifiable {
        /// Only the owner and the people its rules name.
        case `private`
        /// Listed for everyone who may connect; this Mindmill's defaults apply on top of its own rules.
        case network

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .private: "Private"
            case .network: "Open on the network"
            }
        }

        public var summary: String {
            switch self {
            case .private: "Only you and the people you name below."
            case .network: "Listed for everyone who may connect to this Mindmill. Your defaults for others apply, plus the rules below."
            }
        }
    }

    public var visibility: Visibility = .private
    public var rules: [AccessRule] = []
    /// The rule keys (`FactoryConfig`) people with `edit` may change. Nil: this Mindmill's default list.
    public var editable: [String]?

    public init(visibility: Visibility = .private, rules: [AccessRule] = [], editable: [String]? = nil) {
        self.visibility = visibility
        self.rules = rules
        self.editable = editable
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        visibility = (try? c.decodeIfPresent(Visibility.self, forKey: .visibility)) ?? .private
        rules = (try? c.decodeIfPresent([AccessRule].self, forKey: .rules)) ?? []
        editable = try? c.decodeIfPresent([String].self, forKey: .editable)
    }

    enum CodingKeys: String, CodingKey { case visibility, rules, editable }

    public var isShared: Bool { visibility == .network || !rules.isEmpty }
}

/// The settings others may change when the owner allows `edit` and names none: how much it does and for how long.
public enum FactoryEditable {
    public static let defaults = ["maxParallel", "duration", "hours", "until"]

    /// Every key an editor can be allowed to change, with a title, in the editor's order.
    public static let choices: [(key: String, title: String)] = [
        ("maxParallel", "Work items at once"),
        ("duration", "How long it runs"),
        ("hours", "Hours to run"),
        ("until", "When it stops"),
        ("scopes", "Scopes it takes work from"),
        ("assignedToMe", "Items assigned to you"),
        ("unassigned", "Unassigned items"),
        ("pbis", "PBIs"),
        ("bugs", "Bugs"),
        ("sprint", "Which sprints"),
        ("resumeStarted", "Items already in progress"),
        ("newWorkItems", "New work items"),
        ("questions", "When it asks"),
        ("checkpoints", "Checkpoints"),
        ("defaultStrategy", "Strategy"),
        ("strategyRules", "Strategy exceptions"),
        ("openPRs", "Open pull requests"),
        ("completePRs", "Complete pull requests"),
        ("mergeToMain", "Merge into main"),
    ]
}

/// Who may connect to this Mindmill at all. What they may then do is per factory.
public enum NetworkJoining: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Nobody but the owner's paired phones.
    case off
    /// Anyone not known yet asks the owner first.
    case ask
    /// People on a project's team list come in at once; others ask.
    case teamOrAsk
    /// Only people on a team list, approved or invited before.
    case teamOnly
    /// Anyone who can reach this Mindmill comes in at once, known or not.
    case anyone

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .off: "Nobody"
        case .ask: "Anyone, after I allow them"
        case .teamOrAsk: "My teams at once, others after I allow them"
        case .teamOnly: "Only my teams and people I allowed"
        case .anyone: "Anyone on the network, without asking"
        }
    }
}

/// This Mindmill's settings for other people's Mindmills.
public struct NetworkSettings: Codable, Equatable, Sendable {
    public var joining: NetworkJoining = .off
    /// Announce this Mindmill on the local network, so nearby Mindmills list it without a QR code.
    public var advertise = true
    /// What others may do with an open factory that names nobody else: the owner's default for everyone.
    public var defaults: [AccessRule] = [AccessRule(who: .everyone, role: .viewer)]
    /// The settings people with `edit` may change when a factory doesn't say.
    public var editable: [String] = FactoryEditable.defaults

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base = NetworkSettings()
        joining = (try? c.decodeIfPresent(NetworkJoining.self, forKey: .joining)) ?? base.joining
        advertise = (try? c.decodeIfPresent(Bool.self, forKey: .advertise)) ?? base.advertise
        defaults = (try? c.decodeIfPresent([AccessRule].self, forKey: .defaults)) ?? base.defaults
        editable = (try? c.decodeIfPresent([String].self, forKey: .editable)) ?? base.editable
    }

    enum CodingKeys: String, CodingKey { case joining, advertise, defaults, editable }

    public var isOn: Bool { joining != .off }

    public static func load(_ url: URL) -> NetworkSettings {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(NetworkSettings.self, from: $0) } ?? NetworkSettings()
    }

    public func save(_ url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? e.encode(self) { try? data.write(to: url, options: .atomic) }
    }
}

/// Someone whose Mindmill connected to this one.
public struct NetworkPerson: Codable, Equatable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable {
        case approved
        /// The owner's own Mindmill on another computer: everything the owner can do.
        case owner
        case blocked
    }

    /// How this Mindmill came to trust them.
    public enum Via: String, Codable, Sendable {
        case approved, invite, team, open
    }

    /// The key id: SHA-256 of the public key's bytes, hex.
    public var id: String
    /// The public key (P-256, SubjectPublicKeyInfo DER), base64.
    public var key: String
    public var name: String
    public var email: String
    public var status: Status
    public var via: Via
    public var devices: [String]
    public var added: Date
    public var lastSeen: Date?

    public init(id: String, key: String, name: String, email: String, status: Status = .approved, via: Via = .approved,
                devices: [String] = [], added: Date = Date(), lastSeen: Date? = nil) {
        self.id = id
        self.key = key
        self.name = name
        self.email = email.lowercased()
        self.status = status
        self.via = via
        self.devices = devices
        self.added = added
        self.lastSeen = lastSeen
    }

    public var isTrusted: Bool { status != .blocked && via != .open }
}

/// The people this Mindmill knows, kept next to the paired phones.
public struct NetworkPeople: Codable, Equatable, Sendable {
    public var people: [NetworkPerson] = []

    public init(people: [NetworkPerson] = []) { self.people = people }

    public func person(_ id: String) -> NetworkPerson? { people.first { $0.id == id } }

    /// Adds or updates someone: a newer name, email and device; status and how they came only when given.
    public mutating func record(id: String, key: String, name: String, email: String, device: String?,
                                status: NetworkPerson.Status? = nil, via: NetworkPerson.Via? = nil, now: Date = Date()) {
        if let i = people.firstIndex(where: { $0.id == id }) {
            if !name.isEmpty { people[i].name = name }
            if !email.isEmpty { people[i].email = email.lowercased() }
            if let device, !device.isEmpty, !people[i].devices.contains(device) { people[i].devices.append(device) }
            if let status { people[i].status = status }
            if let via { people[i].via = via }
            people[i].lastSeen = now
        } else {
            people.append(NetworkPerson(id: id, key: key, name: name, email: email, status: status ?? .approved,
                                        via: via ?? .approved, devices: device.map { [$0] } ?? [], added: now, lastSeen: now))
        }
    }

    public mutating func set(_ id: String, status: NetworkPerson.Status) {
        if let i = people.firstIndex(where: { $0.id == id }) { people[i].status = status }
    }

    public mutating func remove(_ id: String) { people.removeAll { $0.id == id } }

    public static func load(_ url: URL) -> NetworkPeople {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: url)).flatMap { try? d.decode(NetworkPeople.self, from: $0) } ?? NetworkPeople()
    }

    public func save(_ url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        if let data = try? e.encode(self) { try? data.write(to: url, options: .atomic) }
    }
}

/// A project's team list, `knowledgebase/mindmill-team.json` in the project's repository: who is on the team, by
/// their Mindmill key. Whoever can push to the repository can add themselves, so the repository's own access
/// (GitHub, Azure DevOps, GitLab or any other) decides who the team is.
public struct TeamList: Codable, Equatable, Sendable {
    public struct Member: Codable, Equatable, Sendable {
        public var name: String
        public var email: String
        /// The public key, base64, as `PersonKey.publicKey` gives it.
        public var key: String

        public init(name: String, email: String, key: String) {
            self.name = name
            self.email = email
            self.key = key
        }

        public var keyID: String { PersonKey.keyID(publicKey: key) ?? "" }
    }

    public static let fileName = "mindmill-team.json"

    public var members: [Member] = []

    public init(members: [Member] = []) { self.members = members }

    public static func url(repository: URL) -> URL {
        repository.appendingPathComponent("knowledgebase", isDirectory: true).appendingPathComponent(fileName)
    }

    public static func load(_ url: URL) -> TeamList? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(TeamList.self, from: $0) }
    }

    public func contains(keyID: String) -> Bool { members.contains { $0.keyID == keyID } }

    /// Adds or replaces the member with this key; false when nothing changed.
    @discardableResult
    public mutating func add(_ m: Member) -> Bool {
        if let i = members.firstIndex(where: { $0.key == m.key }) {
            guard members[i] != m else { return false }
            members[i] = m
        } else {
            members.append(m)
        }
        members.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return true
    }

    public func encoded() -> Data? {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try? e.encode(self)
    }
}

/// A one-off way in: whoever uses it comes in at once, approved, with a role on the factories it names.
public struct NetworkInvite: Codable, Equatable, Sendable, Identifiable {
    public var id: String { code }
    public var code: String
    public var note: String
    /// Factory id → role, given to whoever uses it.
    public var factories: [String: FactoryRole]
    public var expires: Date
    public var usesLeft: Int

    public init(code: String = NetworkInvite.newCode(), note: String = "", factories: [String: FactoryRole] = [:],
                expires: Date = Date().addingTimeInterval(7 * 86_400), uses: Int = 1) {
        self.code = code
        self.note = note
        self.factories = factories
        self.expires = expires
        self.usesLeft = uses
    }

    public func isValid(at now: Date = Date()) -> Bool { usesLeft > 0 && now < expires }

    public static func newCode() -> String {
        let letters = Array("abcdefghjkmnpqrstuvwxyz23456789")
        return String((0..<12).map { _ in letters.randomElement()! })
    }
}

/// Someone connected through `join`, as the checks see them.
public struct NetworkGuest: Equatable, Sendable {
    public var keyID: String
    public var name: String
    public var email: String
    public var status: NetworkPerson.Status
    public var via: NetworkPerson.Via
    /// The projects whose team list has them.
    public var teams: Set<String>

    public init(keyID: String, name: String, email: String, status: NetworkPerson.Status = .approved,
                via: NetworkPerson.Via = .approved, teams: Set<String> = []) {
        self.keyID = keyID
        self.name = name
        self.email = email.lowercased()
        self.status = status
        self.via = via
        self.teams = teams
    }

    public var isOwner: Bool { status == .owner }
    public var isTrusted: Bool { status != .blocked && (via != .open || !teams.isEmpty) }

    public func matches(_ who: AccessAudience) -> Bool {
        switch who {
        case .person(let id): return id == keyID
        case .email(let e): return isTrusted && !email.isEmpty && e.lowercased() == email
        case .team(let p): return teams.contains(p)
        case .trusted: return isTrusted
        case .everyone: return true
        }
    }
}

/// The decisions: who comes in, and what they may do with each factory.
public enum NetworkAccess {
    public enum JoinDecision: Equatable, Sendable {
        case admit(NetworkPerson.Via)
        /// The owner decides; the guest waits.
        case ask
        case deny(String)
    }

    /// Whether someone who proved their key comes in. `known` is what this Mindmill has on them, `onTeam` whether a
    /// team list has them, `invite` a valid invite they brought.
    public static func join(known: NetworkPerson?, onTeam: Bool, invite: NetworkInvite?, joining: NetworkJoining,
                            now: Date = Date()) -> JoinDecision {
        if known?.status == .blocked { return .deny("The owner of this Mindmill doesn't let you in.") }
        if joining == .off { return .deny("This Mindmill doesn't take connections from other people's Mindmills.") }
        if let k = known, k.status == .owner || k.via != .open { return .admit(k.via) }
        if let invite, invite.isValid(at: now) { return .admit(.invite) }
        if onTeam, joining != .ask { return .admit(.team) }
        switch joining {
        case .ask, .teamOrAsk: return .ask
        case .anyone: return .admit(.open)
        case .teamOnly: return .deny("This Mindmill only lets in its teams and the people its owner allowed. Ask them to allow you or to send you an invite.")
        case .off: return .deny("This Mindmill doesn't take connections from other people's Mindmills.")
        }
    }

    /// What `guest` may do with a factory shared like this. The owner's own Mindmills may do everything.
    public static func permissions(_ guest: NetworkGuest, sharing: FactorySharing?, settings: NetworkSettings) -> Set<FactoryPermission> {
        if guest.isOwner { return Set(FactoryPermission.allCases) }
        guard guest.status != .blocked, settings.isOn else { return [] }
        let sharing = sharing ?? FactorySharing()
        var out = Set<FactoryPermission>()
        for r in sharing.rules where guest.matches(r.who) {
            if sharing.visibility == .private && !r.who.namesSomeone { continue }
            out.formUnion(r.permissions)
        }
        if sharing.visibility == .network {
            out.insert(.see)
            for r in settings.defaults where guest.matches(r.who) { out.formUnion(r.permissions) }
        }
        return FactoryPermission.normalized(out)
    }

    /// The rule keys `guest` may change on a factory, given its permissions.
    public static func editable(_ permissions: Set<FactoryPermission>, sharing: FactorySharing?, settings: NetworkSettings,
                                owner: Bool = false) -> [String] {
        if owner { return FactoryEditable.choices.map(\.key) }
        guard permissions.contains(.edit) else { return [] }
        return sharing?.editable ?? settings.editable
    }

    /// Keeps only the keys of a `factory.config.save` patch that may be changed; the rest are named in `refused`.
    public static func filterPatch(_ rules: [String: JSONValue], editable: [String]) -> (allowed: [String: JSONValue], refused: [String]) {
        let allowed = Set(editable)
        var keep: [String: JSONValue] = [:]
        var refused: [String] = []
        for (k, v) in rules {
            if allowed.contains(k) { keep[k] = v } else if v != .null { refused.append(k) }
        }
        return (keep, refused.sorted())
    }

    /// Which permission a factory action needs from someone else; nil when only the owner may run it.
    public static func permission(forAction name: String) -> FactoryPermission? {
        switch name {
        case "factories.status": .see
        case "factory.board", "factory.get": .view
        case "factory.answer", "factory.question.skip": .answer
        case "factory.start", "factory.pause", "factory.resume", "factory.stop", "factory.item.requeue", "factory.item.skip": .control
        case "factory.update", "factory.settings": .edit
        default: nil
        }
    }

    /// One line on what someone may do, for lists ("Operator", "Custom: view, answer").
    public static func label(_ p: Set<FactoryPermission>) -> String {
        if let r = FactoryRole.matching(p) { return r.title }
        let names = FactoryPermission.allCases.filter { p.contains($0) && $0 != .see }.map { $0.title.lowercased() }
        return "Custom: " + names.joined(separator: ", ")
    }
}

/// Someone to name in a sharing rule, while typing: people who joined before, team lists, then the tracker's people.
public struct NetworkSuggestion: Equatable, Sendable, Identifiable {
    public var name: String
    public var email: String
    /// Their key id when their Mindmill is known (joined or on a team list): the rule names them by key.
    public var keyID: String?
    /// `joined`, `team` or the directory's source (`ado`, `manual`…).
    public var source: String

    public var id: String { keyID ?? email.lowercased() }

    /// The audience a rule for them gets.
    public var audience: AccessAudience { keyID.map(AccessAudience.person) ?? .email(email.lowercased()) }

    public static func suggest(_ query: String, known: [NetworkPerson], teams: [String: TeamList], directory: [Person],
                               limit: Int = 8) -> [NetworkSuggestion] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        func hit(_ name: String, _ email: String) -> Bool {
            q.isEmpty || name.lowercased().contains(q) || email.lowercased().contains(q)
        }
        var out: [NetworkSuggestion] = []
        var seen = Set<String>()
        func add(_ s: NetworkSuggestion) {
            let keys = [s.keyID, s.email.isEmpty ? nil : s.email.lowercased()].compactMap { $0 }
            guard !keys.contains(where: seen.contains) else { return }
            keys.forEach { seen.insert($0) }
            out.append(s)
        }
        for p in known where p.status != .blocked && hit(p.name, p.email) {
            add(.init(name: p.name, email: p.email, keyID: p.id, source: "joined"))
        }
        for (_, list) in teams.sorted(by: { $0.key < $1.key }) {
            for m in list.members where hit(m.name, m.email) { add(.init(name: m.name, email: m.email, keyID: m.keyID, source: "team")) }
        }
        for p in directory where !p.email.isEmpty && hit(p.name, p.email) {
            add(.init(name: p.name, email: p.email, keyID: nil, source: p.source))
        }
        return Array(out.prefix(limit))
    }
}
