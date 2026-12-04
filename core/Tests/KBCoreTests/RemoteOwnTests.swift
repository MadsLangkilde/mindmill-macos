import Foundation
import Testing
@testable import KBCore

struct RemoteOwnTests {
    func session(_ id: String, space: String = "build", scope: String? = "android", updated: Double, lead: String? = nil,
                 role: String = "solo", archived: Bool = false) -> RemoteSession {
        var o: [String: JSONValue] = ["id": .string(id), "title": .string(id), "space": .string(space), "role": .string(role),
                                      "updated": .number(updated), "archived": .bool(archived), "state": "waiting", "needsYou": true]
        if let scope { o["scope"] = .string(scope) }
        if let lead { o["lead"] = .string(lead) }
        return RemoteSession.decode(.object(o))!
    }

    @Test func decodesASession() {
        let v: JSONValue = ["id": "s1", "title": "Fix login", "space": "build", "state": "blocked", "busy": true,
                            "updated": 1_700_000_000, "factory": ["id": "f", "name": "API"], "waitsFor": "#12"]
        let s = RemoteSession.decode(v)
        #expect(s?.state == .blocked && s?.busy == true && s?.factoryName == "API" && s?.waitsFor == "#12")
        #expect(s?.updated == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(RemoteSession.decode(["title": "no id"]) == nil)
    }

    @Test func listsNewestFirstWithMembersUnderTheirLead() {
        let all = [session("old", updated: 1), session("lead", updated: 5, role: "lead"),
                   session("member", updated: 2, lead: "lead", role: "member"), session("ios", scope: "ios", updated: 9),
                   session("plan", space: "plan", updated: 8), session("gone", updated: 10, archived: true),
                   session("over", updated: 11, role: "overseer")]
        #expect(RemoteSession.listed(all, space: "build", scopes: nil).map(\.id) == ["ios", "lead", "member", "old"])
        #expect(RemoteSession.listed(all, space: "build", scopes: ["android"]).map(\.id) == ["lead", "member", "old"])
        #expect(RemoteSession.listed(all, space: "plan", scopes: nil).map(\.id) == ["plan"])
    }

    @Test func theOtherComputersProjectsBecomeAnIndex() {
        let config: JSONValue = ["projects": [["id": "p", "title": "Product", "scopes": [
            ["id": "all", "title": "Overview", "wide": true],
            ["id": "android", "title": "Android", "paths": ["~/a"]],
            ["id": "mobile", "title": "Mobile", "includes": ["android"]],
        ]]]]
        let index = KBIndex.remote(config)
        let choices = ScopeChoices(index)
        #expect(choices.all == "all")
        #expect(choices.groups.first?.projects.map(\.id) == ["android"])
        #expect(choices.groups.first?.combined.map(\.id) == ["mobile"])
        #expect(index.visibleScopes("mobile") == ["mobile", "android"])
    }

    @Test func transcriptItemsKeepTheirPlace() {
        let i = RemoteSessionItem.decode(["role": "assistant", "text": "Done", "at": "2026-12-03T10:00:00Z"], index: 4)
        #expect(i.id == 4 && i.role == "assistant" && i.at != nil)
    }

    @Test func entriesAndStatesDecode() {
        let e = RemoteEntrySummary.decode(["id": "android/decisions/x", "title": "Use Compose", "date": "2026-12-01", "scope": "android"])
        #expect(e?.title == "Use Compose" && e?.summary == "")
        #expect(CrewSessionState.blocked.status == .needsPermission && CrewSessionState.working.status == .running)
    }
}
