import Foundation
import Testing
@testable import KBCore

struct PROutcomeTests {
    let at = Date(timeIntervalSince1970: 1_800_000_000)

    func landing(_ state: WorkPR.State, base: String = "main", branch: String = "feature/x", ahead: Int = 0, all: [WorkPR] = []) -> WorkLanding {
        let pr = WorkPR(number: 12, url: "https://github.com/o/r/pull/12", state: state, head: branch, base: base)
        return WorkLanding.decide(.init(branch: branch, ahead: ahead, pushed: true, prs: [pr], all: all + [pr]))
    }

    @Test func anOpenPullRequestIsNotAnOutcome() {
        #expect(PROutcome.detect(landing(.open), noted: nil, mine: true) == nil)
        #expect(PROutcome.detect(landing(.draft), noted: nil, mine: true) == nil)
        #expect(PROutcome.detect(WorkLanding(state: .pushed, branch: "feature/x"), noted: nil, mine: true) == nil)
    }

    @Test func aBugTakenUpAgainOnANewBranchIgnoresItsOldPullRequests() {
        let old = WorkPR(number: 7, url: "", state: .closed, head: "bug/42-first", base: "main", workItems: [42])
        let merged = WorkPR(number: 9, url: "", state: .merged, head: "bug/42-second", base: "main", workItems: [42])
        let prs = WorkLanding.sessionPRs(branch: "bug/42-again", own: true, itemPRs: [old, merged], all: [old, merged])
        #expect(prs.isEmpty)
        let l = WorkLanding.decide(.init(branch: "bug/42-again", ahead: 2, pushed: true, prs: prs, all: [old, merged]))
        #expect(l.pr == nil && l.state == .pushed)

        let open = WorkPR(number: 11, url: "", state: .open, head: "bug/42-other", base: "main", workItems: [42])
        #expect(WorkLanding.sessionPRs(branch: "bug/42-again", own: true, itemPRs: [old, open], all: [old, open]) == [open])
        // Without a branch of its own, the work item's pull requests are all it has.
        #expect(WorkLanding.sessionPRs(branch: "bug/42-first", own: false, itemPRs: [old, merged], all: [old, merged]) == [old, merged])
    }

    @Test func aPullRequestFinishedBeforeTheSessionFollowedItIsNotAnOutcome() {
        #expect(PROutcome.detect(landing(.closed, ahead: 2), noted: nil, mine: true, seenOpen: false, ownBranch: false) == nil)
        #expect(PROutcome.detect(landing(.closed, ahead: 2), noted: nil, mine: true, seenOpen: true, ownBranch: false) != nil)
        #expect(PROutcome.detect(landing(.merged), noted: nil, mine: true, seenOpen: false, ownBranch: true) != nil)
    }

    @Test func myPullRequestMergedIntoMainOffersArchiveAndCleanUp() throws {
        let o = try #require(PROutcome.detect(landing(.merged), noted: nil, mine: true, now: at))
        #expect(o.kind == .merged && o.inMain && o.number == 12 && o.at == at && o.asks)
        #expect(o.url == "https://github.com/o/r/pull/12")
        #expect(o.offersCleanup)
        #expect(o.text == "Pull request #12 was merged into main.")
        #expect(o.question == "Archive this session and clean up?")
    }

    @Test func someoneElsesOrAnotherBranchOrAClosedOneOnlyOffersArchive() throws {
        let theirs = try #require(PROutcome.detect(landing(.merged), noted: nil, mine: false))
        #expect(!theirs.offersCleanup && theirs.question == "Archive this session?")

        let elsewhere = try #require(PROutcome.detect(landing(.merged, base: "develop", ahead: 2), noted: nil, mine: true))
        #expect(!elsewhere.inMain && !elsewhere.offersCleanup)
        #expect(elsewhere.text == "Pull request #12 was merged into develop, which isn't in main yet.")

        let closed = try #require(PROutcome.detect(landing(.closed, ahead: 2), noted: nil, mine: true))
        #expect(closed.kind == .closed && !closed.offersCleanup)
        #expect(closed.text == "Pull request #12 was closed without merging.")
    }

    @Test func eachPullRequestIsNotedOnceButANewOutcomeIsNotedAgain() throws {
        let first = try #require(PROutcome.detect(landing(.closed, ahead: 2), noted: nil, mine: true))
        #expect(PROutcome.detect(landing(.closed, ahead: 2), noted: first, mine: true) == nil)
        var kept = first
        kept.answer = .keep
        #expect(PROutcome.detect(landing(.closed, ahead: 2), noted: kept, mine: true) == nil)
        // Reopened and merged after all: that is news.
        let merged = try #require(PROutcome.detect(landing(.merged), noted: kept, mine: true))
        #expect(merged.kind == .merged && merged.asks)
        // A later pull request of the same session.
        let next = WorkPR(number: 13, state: .merged, head: "feature/y", base: "main")
        let l = WorkLanding.decide(.init(branch: "feature/y", prs: [next]))
        #expect(PROutcome.detect(l, noted: merged, mine: true)?.number == 13)
    }

    @Test func theLineGoesAfterEverythingBeforeIt() {
        let t = { (s: Double) in Date(timeIntervalSince1970: s) }
        #expect(PROutcome.insertionIndex([], at: t(5)) == 0)
        #expect(PROutcome.insertionIndex([nil, t(1), t(4)], at: t(5)) == 3)
        #expect(PROutcome.insertionIndex([nil, t(1), t(6), t(7)], at: t(5)) == 2)
    }

    @Test func savedOutcomesDecodeAndOldRecordsHaveNone() throws {
        var o = PROutcome(number: 3, kind: .merged, inMain: true, at: at)
        o.answer = .cleanUp
        var r = SessionRecord(title: "T", project: nil, workingDirectory: "/tmp")
        r.prOutcome = o
        let back = try JSONDecoder().decode(SessionRecord.self, from: JSONEncoder().encode(r))
        #expect(back.prOutcome == o)
        let old = try JSONDecoder().decode(SessionRecord.self, from: Data(#"{"id":"a","title":"T","workingDirectory":"/","created":0,"updated":0}"#.utf8))
        #expect(old.prOutcome == nil)
    }

    @Test func gitHubAuthorsTellTheUsersOwnPullRequests() {
        let prs = WorkPR.gitHub(#"[{"number":4,"state":"MERGED","headRefName":"a","baseRefName":"main","url":"u","title":"t","author":{"login":"Mads"}},{"number":5,"state":"OPEN","headRefName":"b","baseRefName":"main"}]"#)
        #expect(prs.map(\.author) == ["Mads", nil])
        #expect(prs[0].isMine(login: "mads"))
        #expect(!prs[0].isMine(login: "someone"))
        #expect(prs[0].isMine(login: nil))
        #expect(prs[1].isMine(login: "someone"))
    }

    @Test func azureClosedPullRequestsKeepTheirBranches() throws {
        let json = #"{"prs":[],"closed":[{"id":8,"title":"t","status":"abandoned","closed":"x","repo":"app","work_items":[],"source":"refs/heads/feature/8","target":"refs/heads/develop"},{"id":9,"title":"t","status":"completed","closed":"x","repo":"app","work_items":[]}]}"#
        let list = try PullRequestList.decode(json)
        let prs = WorkPR.azure(list, main: "main")
        #expect(prs.map(\.head) == ["feature/8", ""])
        #expect(prs.map(\.base) == ["develop", "main"])
        #expect(prs.map(\.state) == [.closed, .merged])
    }

    @Test func aRememberedPullRequestIsFoundByNumberOnItsBranch() {
        let all = [WorkPR(number: 7, state: .merged, head: "feature/a"), WorkPR(number: 9, state: .closed)]
        #expect(WorkPR.remembered(7, branch: "feature/a", in: all)?.number == 7)
        #expect(WorkPR.remembered(7, branch: "feature/b", in: all) == nil)
        #expect(WorkPR.remembered(9, branch: "feature/b", in: all)?.number == 9)
        #expect(WorkPR.remembered(nil, branch: "feature/a", in: all) == nil)
    }

    @Test func cleanUpRemovesOnlyWhatLosesNothing() {
        let main = BranchCleanup.Copy(path: "/r", branch: "main", dirty: false)
        let clean = BranchCleanup.Copy(path: "/r-x", branch: "feature/x", dirty: false)
        let all = BranchCleanup.plan(branch: "feature/x", main: "main", copies: [main, clean], branchTip: "abc", merged: true)
        #expect(all.steps == [.removeWorktree("/r-x"), .deleteBranch("feature/x")] && all.left.isEmpty)

        let dirty = BranchCleanup.plan(branch: "feature/x", main: "main", copies: [main, .init(path: "/r-x", branch: "feature/x", dirty: true)],
                                       branchTip: "abc", merged: true)
        #expect(dirty.steps.isEmpty && dirty.left == ["The copy in /r-x has uncommitted changes."])

        let unmerged = BranchCleanup.plan(branch: "feature/x", main: "main", copies: [main, clean], branchTip: "abc", merged: false)
        #expect(unmerged.steps == [.removeWorktree("/r-x")])
        #expect(unmerged.left == ["The branch feature/x has commits the pull request didn't take."])

        let checkedOut = BranchCleanup.plan(branch: "feature/x", main: "main", copies: [.init(path: "/r", branch: "feature/x", dirty: false)],
                                            branchTip: "abc", merged: true)
        #expect(checkedOut.steps.isEmpty && checkedOut.left == ["The branch feature/x is checked out in /r."])

        #expect(BranchCleanup.plan(branch: "feature/x", main: "main", copies: [main], branchTip: nil, merged: false) == BranchCleanup())
        #expect(BranchCleanup.plan(branch: "main", main: "main", copies: [main], branchTip: "abc", merged: true) == BranchCleanup())
    }
}
