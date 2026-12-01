import Foundation
import Testing
@testable import KBCore

@Suite struct CouplingTests {
    func item(_ id: Int, _ tags: [String], stage: TrackerBacklog.Stage = .notStarted) -> TrackerBacklog.Item {
        TrackerBacklog.Item(id: id, title: "#\(id)", stage: stage, scope: "a", tags: tags)
    }

    @Test func invitesAndNearbyMindmillsBecomeLinks() throws {
        let fp = String(repeating: "ab", count: 32)
        let l = try #require(MindmillLink.parse(invite: "mindmill://join?v=1&hosts=10.0.0.2,mac.ts.net&port=7979&fp=\(fp)&invite=abc&name=Anna%27s%20Mac&owner=Anna"))
        #expect(l.hosts == ["10.0.0.2", "mac.ts.net"] && l.port == 7979 && l.invite == "abc" && l.name == "Anna's Mac" && l.owner == "Anna")
        #expect(MindmillLink.parse(invite: "kb://join?fp=\(fp)&hosts=x") == nil)
        #expect(MindmillLink.parse(invite: "mindmill://join?fp=\(fp)") == nil)
        let n = try #require(MindmillLink.nearby(service: "Anna's Mac", txt: ["fp": fp.uppercased(), "owner": "Anna"]))
        #expect(n.id == l.id && n.fingerprint == fp)
        let m = l.merged(with: n)
        #expect(m.service == "Anna's Mac" && m.hosts == l.hosts && m.invite == "abc")
    }

    @Test func myFactoryLeavesTheirTagsAndWhatTheyWorkOn() {
        let c = FactoryCoupling(mindmill: "m", mindmillName: "M", owner: "Anna", factory: "f", factoryName: "API",
                                theirTags: ["API"], myTags: [])
        #expect(CouplingDecisions.leaves(item(1, ["api"]), couplings: [c], partnerItems: []))
        #expect(!CouplingDecisions.leaves(item(2, ["ui"]), couplings: [c], partnerItems: []))
        #expect(CouplingDecisions.leaves(item(2, ["ui"]), couplings: [c], partnerItems: [2]))
        var mineOnly = c
        mineOnly.myTags = ["ui"]
        #expect(CouplingDecisions.leaves(item(3, []), couplings: [mineOnly], partnerItems: []))
        #expect(!CouplingDecisions.leaves(item(3, ["UI"]), couplings: [mineOnly], partnerItems: []))
    }

    @Test func taggedItemsWaitForOpenItemsWithTheAwaitedTag() {
        let c = FactoryCoupling(mindmill: "m", mindmillName: "M", owner: "A", factory: "f", factoryName: "API",
                                waits: [.init(whenTagged: "needs-api", waitFor: "api")])
        let backlog = [item(1, ["needs-api"]), item(2, ["api"]), item(3, ["api"], stage: .resolved), item(4, ["ui"])]
        #expect(CouplingDecisions.blockers(backlog[0], couplings: [c], backlog: backlog) == [2])
        #expect(CouplingDecisions.blockers(backlog[3], couplings: [c], backlog: backlog).isEmpty)
        #expect(CouplingDecisions.blockers(backlog[0], couplings: [c], backlog: [backlog[0], backlog[2]]).isEmpty)
    }

    @Test func partnersBoardsAndFreshClaimsCount() {
        let board: JSONValue = ["lanes": [
            ["id": "upNext", "cards": [["workItem": 1]]],
            ["id": "working", "cards": [["workItem": 2]]],
            ["id": "review", "cards": [["workItem": 3]]],
        ]]
        #expect(CouplingDecisions.taken(board: board) == [2, 3])
        let now = Date()
        let fresh = PartnerClaim(keyID: "k", owner: "A", factory: "f", factoryName: "F", items: [5], at: now)
        let old = PartnerClaim(keyID: "k", owner: "A", factory: "g", factoryName: "G", items: [6], at: now.addingTimeInterval(-PartnerClaim.lifetime - 1))
        #expect(CouplingDecisions.partnerItems(boards: [[2]], claims: [fresh, old], now: now) == [2, 5])
    }

    @Test func factoriesKeepCouplingsAndReadOldFiles() throws {
        var f = Factory(name: "F")
        f.couplings = [FactoryCoupling(mindmill: "m", mindmillName: "M", owner: "A", factory: "x", factoryName: "X")]
        let back = try JSONDecoder().decode(Factory.self, from: JSONEncoder().encode(f))
        #expect(back.couplings == f.couplings && back.partnerClaims.isEmpty)
    }

    @Test func sharedFactoriesDecode() {
        let v: JSONValue = ["id": "f", "name": "API", "status": "paused", "running": true, "can": ["see", "view", "control"],
                            "questions": [["id": "q", "text": "Which?", "options": ["A", "B"]]]]
        let f = SharedFactory.decode(v)
        #expect(f?.isPaused == true && f?.can.contains(.control) == true && f?.questions.first?.options == ["A", "B"])
        #expect(f?.roleTitle.hasPrefix("Custom") == true)
    }
}
