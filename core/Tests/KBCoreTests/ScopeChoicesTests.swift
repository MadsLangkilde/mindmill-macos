import Foundation
import Testing
@testable import KBCore

struct ScopeChoicesTests {
    func index(split: Bool) -> KBIndex {
        var i = KBIndex(root: URL(fileURLWithPath: "/tmp/none"), projects: [
            KBProject(id: "all", title: "Overview", group: "p", wide: true),
            KBProject(id: "android", title: "Android", paths: ["~/a"], group: "p", wide: false),
            KBProject(id: "ios", title: "iOS", paths: ["~/i"], group: "p", wide: false),
            KBProject(id: "mobile", title: "Mobile", group: "p", wide: false, includes: ["android", "ios"]),
            KBProject(id: "web", title: "Web", group: "q", wide: true),
        ], entries: [:])
        i.overviewSpansAll = split
        return i
    }

    @Test func splitsProjectsFromScopesThatCombineThem() {
        let c = ScopeChoices(index(split: true))
        #expect(c.all == "all")
        #expect(c.groups.first?.projects.map(\.id) == ["android", "ios"])
        #expect(c.groups.first?.combined.map(\.id) == ["mobile"])
        #expect(c.groups.allSatisfy { $0.all == nil })
        #expect(c.ordered == ["all", "android", "ios", "mobile"])
    }

    @Test func withoutTheSplitLayoutEachGroupHasItsOwnAll() {
        let c = ScopeChoices(index(split: false))
        #expect(c.all == nil)
        #expect(c.groups.map(\.all) == ["all", "web"])
        #expect(c.ordered == ["all", "android", "ios", "mobile", "web"])
    }

    @Test func onlyTheOverviewThatSpansEverythingShowsEverything() {
        let split = index(split: true)
        #expect(split.visibleScopes(nil) == nil)
        #expect(split.visibleScopes("all") == nil)
        #expect(split.visibleScopes("android") == ["android"])
        #expect(split.visibleScopes("mobile") == ["mobile", "android", "ios"])
        #expect(index(split: false).visibleScopes("all") == ["all", "android", "ios", "mobile"])
    }

    @Test func aSharedFactorySaysWhichScopesItWorksIn() {
        let v: JSONValue = ["id": "f", "name": "API", "scopes": [["id": "android", "title": "Android"], ["id": "ios"]]]
        #expect(SharedFactory.decode(v)?.scopes == [.init(id: "android", title: "Android"), .init(id: "ios", title: "ios")])
        #expect(SharedFactory.decode(["id": "f", "name": "API"])?.scopes == [])
    }
}
