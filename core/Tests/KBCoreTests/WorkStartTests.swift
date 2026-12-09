import Testing
@testable import KBCore

struct WorkStartTests {
    @Test func spikesAndResearchAreInvestigatedTheRestImplemented() {
        #expect(WorkStart.of(type: "pbi", title: "Spike: background uploads on iOS") == .investigate)
        #expect(WorkStart.of(type: "pbi", title: "[Spike] Which map SDK?") == .investigate)
        #expect(WorkStart.of(type: "Spike", title: "Map SDKs") == .investigate)
        #expect(WorkStart.of(type: "pbi", title: "Map SDKs", tags: ["Spike"]) == .investigate)
        #expect(WorkStart.of(type: "pbi", title: "Undersøg login-fejl") == .investigate)
        #expect(WorkStart.of(type: "pbi", title: "Spiked drinks menu") == .implement)
        #expect(WorkStart.of(type: "bug", title: "Login crashes") == .implement)
        #expect(WorkStart.of(type: "pbi", title: "Investigate", tags: []).button == "Start…")
        #expect(WorkStart.implement.button == "Implement…")
        #expect(WorkItemTurn.implementing.buttonTitle(.investigate) == "Investigating…")
    }

    @Test func aSpikeIsAskedForFindingsNotAPullRequest() {
        let m = WorkStart.investigateMessage(ref: "work item #7", id: 7, scope: "alpha", local: false, brief: nil)
        #expect(m.contains("no pull request") && m.contains("kb tracker note 7 --text") && m.contains("--comment"))
        let local = WorkStart.investigateMessage(ref: "work item #7", id: 7, scope: "alpha", local: true, brief: "The brief")
        #expect(local.hasSuffix("The brief") && local.contains("--heading Findings"))
    }
}
