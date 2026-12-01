import Foundation
import Testing
@testable import KBCore

@Suite struct NetworkAccessTests {
    let anna = NetworkGuest(keyID: "k-anna", name: "Anna", email: "Anna@Example.com")
    let stranger = NetworkGuest(keyID: "k-x", name: "X", email: "anna@example.com", via: .open)
    var on: NetworkSettings {
        var s = NetworkSettings()
        s.joining = .teamOrAsk
        return s
    }

    @Test func permissionsImplyWhatTheyNeed() {
        #expect(FactoryPermission.normalized([.control]) == [.see, .view, .control])
        #expect(FactoryPermission.normalized([]) == [])
        #expect(FactoryRole.matching([.control, .answer]) == .operator)
        #expect(FactoryRole.matching([.control]) == nil)
        #expect(NetworkAccess.label([.see, .view, .control]).hasPrefix("Custom"))
        #expect(FactoryRole.covering([.see, .view, .answer]) == .viewer)
    }

    @Test func aFactoryWithoutSharingIsPrivate() {
        #expect(NetworkAccess.permissions(anna, sharing: nil, settings: on).isEmpty)
        let owner = NetworkGuest(keyID: "k-me", name: "Me", email: "", status: .owner)
        #expect(NetworkAccess.permissions(owner, sharing: nil, settings: on) == Set(FactoryPermission.allCases))
    }

    @Test func privateFactoriesOnlyCountRulesThatNameSomeone() {
        let s = FactorySharing(visibility: .private, rules: [AccessRule(who: .everyone, role: .editor),
                                                            AccessRule(who: .person("k-anna"), role: .operator)])
        #expect(NetworkAccess.permissions(anna, sharing: s, settings: on) == FactoryRole.operator.permissions)
        let other = NetworkGuest(keyID: "k-bo", name: "Bo", email: "")
        #expect(NetworkAccess.permissions(other, sharing: s, settings: on).isEmpty)
    }

    @Test func openFactoriesListForEveryoneWithTheDefaultsOnTop() {
        var settings = on
        settings.defaults = [AccessRule(who: .trusted, role: .viewer)]
        let s = FactorySharing(visibility: .network, rules: [AccessRule(who: .email("anna@example.com"), role: .editor)])
        #expect(NetworkAccess.permissions(anna, sharing: s, settings: settings) == FactoryRole.editor.permissions)
        // Someone let in without being known only sees it listed: the email they claim doesn't count.
        #expect(NetworkAccess.permissions(stranger, sharing: s, settings: settings) == [.see])
    }

    @Test func teamsCountForTeamRulesAndTrust() {
        let teamGuest = NetworkGuest(keyID: "k-t", name: "T", email: "t@x.dk", via: .open, teams: ["alpha"])
        let s = FactorySharing(visibility: .private, rules: [AccessRule(who: .team("alpha"), role: .operator)])
        #expect(NetworkAccess.permissions(teamGuest, sharing: s, settings: on) == FactoryRole.operator.permissions)
        #expect(teamGuest.isTrusted)
    }

    @Test func nothingWhenSharingIsOffOrTheyAreBlocked() {
        let s = FactorySharing(visibility: .network, rules: [AccessRule(who: .everyone, role: .partner)])
        #expect(NetworkAccess.permissions(anna, sharing: s, settings: NetworkSettings()).isEmpty)
        var blocked = anna
        blocked.status = .blocked
        #expect(NetworkAccess.permissions(blocked, sharing: s, settings: on).isEmpty)
    }

    @Test func joiningFollowsTheSetting() {
        let known = NetworkPerson(id: "k", key: "", name: "A", email: "")
        #expect(NetworkAccess.join(known: known, onTeam: false, invite: nil, joining: .teamOnly) == .admit(.approved))
        #expect(NetworkAccess.join(known: nil, onTeam: true, invite: nil, joining: .teamOrAsk) == .admit(.team))
        #expect(NetworkAccess.join(known: nil, onTeam: true, invite: nil, joining: .ask) == .ask)
        #expect(NetworkAccess.join(known: nil, onTeam: false, invite: nil, joining: .teamOrAsk) == .ask)
        #expect(NetworkAccess.join(known: nil, onTeam: false, invite: NetworkInvite(), joining: .teamOnly) == .admit(.invite))
        #expect(NetworkAccess.join(known: nil, onTeam: false, invite: nil, joining: .anyone) == .admit(.open))
        if case .deny = NetworkAccess.join(known: nil, onTeam: false, invite: nil, joining: .teamOnly) {} else { Issue.record("teamOnly") }
        if case .deny = NetworkAccess.join(known: known, onTeam: true, invite: nil, joining: .off) {} else { Issue.record("off") }
        var blocked = known
        blocked.status = .blocked
        if case .deny = NetworkAccess.join(known: blocked, onTeam: true, invite: NetworkInvite(), joining: .anyone) {} else { Issue.record("blocked") }
        // Someone who came in openly before asks once joining is no longer open.
        let open = NetworkPerson(id: "o", key: "", name: "O", email: "", via: .open)
        #expect(NetworkAccess.join(known: open, onTeam: false, invite: nil, joining: .ask) == .ask)
        let used = NetworkInvite(uses: 0)
        #expect(NetworkAccess.join(known: nil, onTeam: false, invite: used, joining: .ask) == .ask)
    }

    @Test func editorsOnlyChangeTheAllowedKeys() {
        let can = FactoryRole.editor.permissions
        let keys = NetworkAccess.editable(can, sharing: nil, settings: on)
        #expect(keys == FactoryEditable.defaults)
        let (allowed, refused) = NetworkAccess.filterPatch(["maxParallel": .number(2), "scopes": .array([]), "openPRs": .null],
                                                           editable: keys)
        #expect(allowed.keys.sorted() == ["maxParallel"])
        #expect(refused == ["scopes"])
        #expect(NetworkAccess.editable(FactoryRole.operator.permissions, sharing: nil, settings: on).isEmpty)
        #expect(NetworkAccess.permission(forAction: "factory.delete") == nil)
        #expect(NetworkAccess.permission(forAction: "factory.pause") == .control)
    }

    @Test func sharingSurvivesARoundTripAndOldFiles() throws {
        let s = FactorySharing(visibility: .network, rules: [AccessRule(who: .team("alpha"), role: .viewer),
                                                            AccessRule(who: .email("A@B.dk"), permissions: [.answer])],
                               editable: ["maxParallel"])
        let back = try JSONDecoder().decode(FactorySharing.self, from: JSONEncoder().encode(s))
        #expect(back == s)
        #expect(back.rules[1].permissions == [.see, .view, .answer])
        let f = try JSONDecoder().decode(Factory.self, from: Data(#"{"id": "f", "name": "F"}"#.utf8))
        #expect(f.sharing == nil)
        let settings = try JSONDecoder().decode(NetworkSettings.self, from: Data(#"{"joining": "ask"}"#.utf8))
        #expect(settings.joining == .ask && settings.advertise && settings.editable == FactoryEditable.defaults)
    }

    #if canImport(CryptoKit)
    @Test func keysSignJoinsThatOnlyCountForTheirChallenge() {
        let k = PersonKey.make(name: "Anna", email: "anna@x.dk")
        let msg = PersonKey.joinMessage(nonce: "n1", fingerprint: "AB")
        let sig = k.sign(msg)
        #expect(PersonKey.verify(publicKey: k.publicKey, message: msg, signature: sig))
        #expect(!PersonKey.verify(publicKey: k.publicKey, message: PersonKey.joinMessage(nonce: "n2", fingerprint: "ab"), signature: sig))
        #expect(!PersonKey.verify(publicKey: PersonKey.make(name: "", email: "").publicKey, message: msg, signature: sig))
        #expect(k.keyID.count == 64)
        #expect(k.words.split(separator: " ").count == 4)
    }

    @Test func keysAreKeptAndTeamListsFindThem() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kb-key-\(UUID().uuidString)")
        let url = dir.appendingPathComponent("person-key.json")
        let a = try PersonKey.load(url, defaultName: "Anna", defaultEmail: "anna@x.dk")
        let b = try PersonKey.load(url, defaultName: "Other", defaultEmail: "")
        #expect(a.publicKey == b.publicKey && b.name == "Anna")
        var team = TeamList()
        let first = team.add(.init(name: a.name, email: a.email, key: a.publicKey))
        let second = team.add(.init(name: a.name, email: a.email, key: a.publicKey))
        #expect(first && !second)
        #expect(team.contains(keyID: a.keyID))
        let decoded = try JSONDecoder().decode(TeamList.self, from: try #require(team.encoded()))
        #expect(decoded == team)
    }
    #endif

    @Test func suggestionsPutKnownPeopleFirstAndDropDuplicates() {
        let known = [NetworkPerson(id: "k1", key: "", name: "Ada Lund", email: "anna@x.dk")]
        let dir = [Person(name: "Ada Lund", email: "anna@x.dk"), Person(name: "Adam", email: "adam@x.dk"),
                   Person(name: "Bo", email: "bo@x.dk")]
        let s = NetworkSuggestion.suggest("ada", known: known, teams: [:], directory: dir)
        #expect(s.map(\.name) == ["Ada Lund", "Adam"])
        #expect(s[0].audience == .person("k1"))
        #expect(s[1].audience == .email("adam@x.dk"))
    }
}
