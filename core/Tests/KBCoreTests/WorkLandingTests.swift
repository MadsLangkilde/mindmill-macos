import Foundation
import Testing
@testable import KBCore

struct WorkLandingTests {
    let open5 = WorkPR(number: 5, url: "https://x/5", state: .open, head: "feature/1-buttons", base: "main")
    let open7 = WorkPR(number: 7, state: .open, head: "feature/5-labels", base: "feature/1-buttons")

    @Test func anOpenPullRequestWaitsAndOneOnAnotherBranchSaysWhatItBuildsOn() {
        let l = WorkLanding.decide(.init(branch: "feature/1-buttons", ahead: 3, pushed: true, prs: [open5], all: [open5, open7]))
        #expect(l.state == .pullRequest && l.waitsToMerge && !l.inMain)
        #expect(l.title == "PR #5 open")
        #expect(l.detail == "Pull request #5 on the branch feature/1-buttons waits to be merged, so main doesn't have it yet. To try it, test this item's own version.")

        let stacked = WorkLanding.decide(.init(branch: "feature/5-labels", ahead: 4, pushed: true, prs: [open7], all: [open5, open7]))
        #expect(stacked.after?.number == 5)
        #expect(stacked.detail.hasSuffix("It builds on pull request #5 (feature/1-buttons): it reaches main once both are merged."))
    }

    @Test func mergedWorkIsInMainOnlyWhenItReachedTheDefaultBranch() {
        var merged5 = open5
        merged5.state = .merged
        #expect(WorkLanding.decide(.init(branch: "feature/1-buttons", ahead: 2, prs: [merged5])).state == .main)
        var merged7 = open7
        merged7.state = .merged
        let elsewhere = WorkLanding.decide(.init(branch: "feature/5-labels", ahead: 5, prs: [merged7], all: [open5, merged7]))
        #expect(elsewhere.state == .mergedElsewhere && elsewhere.title == "Merged into feature/1-buttons")
        #expect(WorkLanding.decide(.init(branch: "feature/5-labels", ahead: 5, prs: [merged7], all: [merged5, merged7])).state == .main)
        let merged = WorkLanding.decide(.init(branch: "feature/1-buttons", ahead: 0, mergedByGit: true, prs: []))
        #expect(merged.state == .main && merged.detail == "In main. Testing main includes it.")
        #expect(WorkLanding.decide(.init(branch: "feature/7-new", ahead: 0, pushed: true)).state == .nothing)
    }

    @Test func withoutAPullRequestItSaysWhereTheBranchIs() {
        #expect(WorkLanding.decide(.init(branch: "f/7", ahead: 2, pushed: true)).state == .pushed)
        let local = WorkLanding.decide(.init(branch: "f/7", ahead: 2, unpushed: 2))
        #expect(local.state == .local && local.detail == "Only on this computer on the branch f/7, not pushed yet: main doesn't have it.")
        #expect(WorkLanding.decide(.init(branch: "f/7", ahead: 0)).state == .nothing)
        #expect(WorkLanding.decide(.init(branch: nil, uncommitted: true)).title == "Not committed")
        #expect(WorkLanding.decide(.init(repoFound: false)).state == .unknown)
        var closed = open5
        closed.state = .closed
        #expect(WorkLanding.decide(.init(branch: "feature/1-buttons", ahead: 2, prs: [closed])).state == .closed)
        #expect(WorkLanding.decide(.init(repoFound: false, prs: [WorkPR(number: 9, state: .merged, base: "main", workItems: [7])])).state == .main)
    }

    @Test func pullRequestsComeFromGitHubAndAzureDevOps() {
        let json = #"[{"number":19,"state":"OPEN","isDraft":true,"headRefName":"feature/17-x","baseRefName":"main","url":"u","title":"T"},{"number":3,"state":"CLOSED","headRefName":"a","baseRefName":"main"},{"number":2,"state":"MERGED","headRefName":"b","baseRefName":"main"}]"#
        #expect(WorkPR.gitHub(json).map(\.state) == [.draft, .closed, .merged])
        #expect(WorkPR.gitHub(json).first?.head == "feature/17-x")
        #expect(WorkPR.gitHub("not json").isEmpty)
        let ado = PullRequestList(prs: [PullRequest(id: 4, title: "A", source: "refs/heads/feature/4", target: "refs/heads/main", workItems: [4])],
                                  closed: [ClosedPR(id: 2, status: "abandoned", workItems: [2])])
        let prs = WorkPR.azure(ado, main: "main")
        #expect(prs.map(\.head) == ["feature/4", ""] && prs.map(\.state) == [.open, .closed] && prs[0].base == "main")
    }

    @Test func theBranchIsTheOneTheConversationNamesLast() {
        let branches = ["feature/2-map", "feature/2-map-route", "feature/9-x", "dev"]
        #expect(WorkLanding.mentionedBranch(branches, in: ["git checkout -b feature/9-x", "Pushed feature/2-map-route and opened a PR"]) == "feature/2-map-route")
        #expect(WorkLanding.mentionedBranch(branches, in: ["nothing here"]) == nil)
    }

    @Test func theSummarySaysWhatTestingMainGives() {
        let s = FactoryMainSummary([(5, WorkLanding(state: .pullRequest)), (1, WorkLanding(state: .pullRequest)), (7, WorkLanding(state: .local)),
                                    (9, WorkLanding(state: .nothing))])
        #expect(s.text(completesPRs: true, opensPRs: true) == "Nothing this factory made is in main yet. 2 pull requests wait to be merged: #1 and #5. Only on a branch: #7. Testing main gives you only what's in main; to try one that waits, open it and test its own version. The factory merges a pull request once it's approved; until then it waits.")
        let done = FactoryMainSummary([(3, WorkLanding(state: .main))])
        #expect(done.text(completesPRs: false, opensPRs: true) == "In main: #3.")
        #expect(FactoryMainSummary([]).isEmpty)
    }

    @Test func workStillInAPullRequestIsInReviewEvenWhenItsSessionFinished() {
        var t = FactoryTask(workItem: 14, title: "Chest", scope: "a", sessionID: "s")
        t.finished = Date()
        #expect(FactoryLane.of(t, occupiesSlot: false, waitsOnUser: false, landing: WorkLanding(state: .pullRequest)) == .review)
        #expect(FactoryLane.of(t, occupiesSlot: false, waitsOnUser: false, landing: WorkLanding(state: .main)) == .done)
        #expect(FactoryLane.of(t, occupiesSlot: false, waitsOnUser: false) == .done)
        t.finished = nil
        #expect(FactoryLane.of(t, occupiesSlot: false, waitsOnUser: false, landing: WorkLanding(state: .main)) == .done)
        #expect(FactoryLane.of(t, occupiesSlot: true, waitsOnUser: false, landing: WorkLanding(state: .main)) == .working)
        #expect(FactoryLane.of(t, occupiesSlot: false, waitsOnUser: false, landing: WorkLanding(state: .pullRequest)) == .review)
    }
}
