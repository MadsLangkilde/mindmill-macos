import Foundation
import Testing
@testable import KBCore

@Suite struct ClaudeUsageTests {
    /// A line Claude Code 2.1 writes with every turn.
    static let allowed = #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":1796124000,"rateLimitType":"five_hour","overageStatus":"rejected","isUsingOverage":false,"unifiedWindows":{"seven_day":{"utilization":0.12,"resetsAt":1796680800,"status":"allowed"},"five_hour":{"utilization":0.34,"resetsAt":1796124000,"status":"allowed"}}},"session_id":"s"}"#

    @Test func eachTurnSaysHowFullEveryWindowIs() throws {
        guard case .usage(let u)? = ClaudeStreamLine.parse(Self.allowed).first else { Issue.record("no usage"); return }
        #expect(u.status == "allowed")
        #expect(!u.isRejected)
        #expect(u.limit == nil)
        #expect(u.windows.map(\.id) == ["five_hour", "seven_day"])
        #expect(u.windows.map(\.title) == ["5-hour", "Weekly"])
        let now = Date(timeIntervalSince1970: 1796100000)
        #expect(u.windows.map { $0.percent(now: now) } == [34, 12])
        #expect(u.windows[0].resetsAt == Date(timeIntervalSince1970: 1796124000))
        // Once a window has reset, nothing of it is used.
        #expect(u.windows[0].percent(now: Date(timeIntervalSince1970: 1796124001)) == 0)
        #expect(ClaudeStreamLine.parse(#"{"type":"rate_limit_event"}"#).isEmpty)
    }

    @Test func aRejectedWindowIsTheLimitWithItsReset() throws {
        let line = #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":1796124000,"rateLimitType":"five_hour","unifiedWindows":{"five_hour":{"utilization":1.0,"resetsAt":1796124000,"status":"rejected"},"seven_day":{"utilization":0.4,"resetsAt":1796680800,"status":"allowed"}}}}"#
        guard case .usage(let u)? = ClaudeStreamLine.parse(line).first, let limit = u.limit else { Issue.record("no limit"); return }
        #expect(limit.kind == "five_hour")
        #expect(limit.resetsAt == Date(timeIntervalSince1970: 1796124000))
        #expect(limit.name == "the 5-hour limit")
        #expect(limit.resumeAt == Date(timeIntervalSince1970: 1796124000 + ClaudeLimit.margin))
        #expect(!limit.isOver(now: Date(timeIntervalSince1970: 1796124000)))
        #expect(limit.isOver(now: Date(timeIntervalSince1970: 1796124000 + 61)))
    }

    @Test func claudeCodesLimitMessageIsKnownWithItsResetTime() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Copenhagen")!
        let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 17, minute: 17))!
        let text = "You've hit your 5-hour limit · resets 7:30pm (Europe/Copenhagen)"
        #expect(ClaudeLimit.isLimitMessage(text))
        let l = try #require(ClaudeLimit.from(message: text, now: now))
        #expect(l.kind == "five_hour")
        #expect(l.resetsAt == cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 19, minute: 30)))
        // Past midnight it's tomorrow's.
        let late = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 22, minute: 34))!
        #expect(ClaudeLimit.resetTime("You've hit your 5-hour limit · resets 12:50am (Europe/Copenhagen)", now: late)
                == cal.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 0, minute: 50)))
        #expect(ClaudeLimit.resetTime("You’ve hit your weekly limit · resets Dec 3, 9am (Europe/Copenhagen)", now: now)
                == cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 9)))
        #expect(ClaudeLimit.from(message: "You’ve hit your weekly limit · resets Dec 3, 9am (UTC)", now: now)?.kind == "seven_day")
        #expect(ClaudeLimit.resetTime("Claude AI usage limit reached|1796124000") == Date(timeIntervalSince1970: 1796124000))
        // A reply that only talks about limits isn't one.
        #expect(!ClaudeLimit.isLimitMessage("The API returns 429 when you hit your rate limit, so I added a retry."))
        #expect(!ClaudeLimit.isLimitMessage("Login expired · Please run /login"))
    }

    @Test func theLimitSaysWhenWorkGoesOn() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Copenhagen")!
        let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 17))!
        let reset = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 19, minute: 30))!
        let l = ClaudeLimit(kind: "five_hour", resetsAt: reset, since: now)
        #expect(l.text(now: now, calendar: cal) == "Claude's 5-hour limit is reached. Stopped sessions carry on by themselves when it resets at 19:30.")
        let unknown = ClaudeLimit(kind: nil, resetsAt: nil, since: now)
        #expect(unknown.resumeAt == now.addingTimeInterval(ClaudeLimit.retryWithoutReset))
        #expect(unknown.text(now: now, calendar: cal) == "Claude's usage limit is reached. Stopped sessions try again at 17:30.")
        #expect(ClaudeLimit.when(cal.date(byAdding: .day, value: 2, to: reset)!, now: now, calendar: cal) == "Mon 19:30")
    }

    @Test func aTurnThatHitsTheLimitSaysSoBeforeItsResult() async throws {
        let fake = FakeClaudeProcess()
        let session = ClaudeSession(process: fake)
        try session.start()
        session.send("go", tag: "t")
        var it = session.events.makeAsyncIterator()
        _ = await it.next()
        fake.emit(#"{"type":"assistant","message":{"content":[{"type":"text","text":"You've hit your 5-hour limit · resets 7:30pm (Europe/Copenhagen)"}]}}"#)
        fake.emit(#"{"type":"result","subtype":"success","is_error":true,"result":"You've hit your 5-hour limit · resets 7:30pm (Europe/Copenhagen)"}"#)
        _ = await it.next()
        guard case .limited(let l)? = await it.next() else { Issue.record("no limit event"); return }
        #expect(l.kind == "five_hour")
        guard case .turnResult(_, let isError, let tag)? = await it.next() else { Issue.record("no result"); return }
        #expect(isError && tag == "t")
    }
}

@Suite struct FactoryDeliveryTests {
    @Test func oneChoiceSetsThePullRequestSwitches() throws {
        var r = FactoryRules()
        #expect(r.delivery == .pullRequest)
        r.delivery = .mergeToMain
        #expect(!r.openPRs && !r.completePRs && r.mergeToMain)
        #expect(r.askableCheckpoints.contains(.beforeMerge))
        #expect(!r.askableCheckpoints.contains(.beforePR))
        r.delivery = .pullRequestCompleted
        #expect(r.openPRs && r.completePRs && !r.mergeToMain)
        #expect(!r.askableCheckpoints.contains(.beforeMerge))
        r.delivery = .branch
        #expect(!r.openPRs && !r.mergeToMain)

        var merge = FactoryRules()
        merge.delivery = .mergeToMain
        let data = try JSONEncoder().encode(merge)
        #expect(try JSONDecoder().decode(FactoryRules.self, from: data).delivery == .mergeToMain)
        // Rules saved before the choice existed read as they were.
        #expect(try JSONDecoder().decode(FactoryRules.self, from: Data(#"{"openPRs": false}"#.utf8)).delivery == .branch)
    }

    @Test func aMergingFactoryTellsItsSessionsToMergeAndNeverOpenAPullRequest() {
        var r = FactoryRules()
        r.delivery = .mergeToMain
        r.checkpoints = []
        let brief = FactoryBrief.prRules(r)
        #expect(brief.contains("merge it into the default branch yourself"))
        #expect(brief.contains("don't open a pull request"))
        #expect(brief.contains("don't stop to ask"))
        r.checkpoints = [.beforeMerge]
        #expect(FactoryBrief.prRules(r).contains("Ask before merging"))
        #expect(r.deliverSummary.contains("Merges each finished item"))
    }

    @Test func theEditorGetsTheWaysToDeliver() {
        let o = FactoryConfig.options(scopes: [], strategies: [])
        let ids = o["delivery"]?.array?.compactMap { $0["id"]?.string }
        #expect(ids == ["pullRequest", "pullRequestCompleted", "mergeToMain", "branch"])
        let merge = o["checkpoints"]?.array?.first { $0["id"]?.string == "beforeMerge" }
        #expect(merge?["requires"]?.array?.compactMap(\.string) == ["mergeToMain"])
        #expect(merge?["unless"]?.array?.compactMap(\.string) == ["openPRs"])
        let patch = FactoryConfig.patch(fromAction: ["open_prs": false, "merge_to_main": true])
        #expect(patch["mergeToMain"]?.bool == true)
    }
}

@Suite struct LandingMemoryTests {
    @Test func workMergedIntoMainStaysInMainAfterItsBranchIsGone() {
        // The branch was fast-forwarded into main, or merged and deleted: its remembered last commit is in main.
        let f = WorkLanding.Facts(main: "main", branch: "feature/x", ahead: 0)
        #expect(WorkLanding.decide(f).state == .nothing)
        var merged = f
        merged.tipInMain = true
        let l = WorkLanding.decide(merged)
        #expect(l.state == .main)
        #expect(l.inMain)
        #expect(l.title == "In main")
    }

    @Test func aSessionWorkingOnMainItselfIsInMainOncePushed() {
        var f = WorkLanding.Facts(main: "main", branch: "main", ahead: 0, pushed: true)
        f.onMain = true
        #expect(WorkLanding.decide(f).state == .main)
        f.ahead = 2
        #expect(WorkLanding.decide(f).title == "Not pushed")
        f.uncommitted = true
        #expect(WorkLanding.decide(f).title == "Not committed")
    }
}

@Suite struct DeliveryLabelTests {
    @Test func aBuildSaysItsNumberAndWhenItWasMade() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Copenhagen")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 15))!
        var d = TestDelivery(scope: "s", target: "android", kind: .apk, title: "Android app",
                             created: cal.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 14, minute: 32))!)
        #expect(d.label(now: now, calendar: cal) == "today 14:32")
        d.number = 12
        #expect(d.label(now: now, calendar: cal) == "Build 12 · today 14:32")
        d.created = cal.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 9, minute: 5))!
        #expect(d.label(now: now, calendar: cal) == "Build 12 · 29 Nov 09:05")
        #expect(d.summary["number"]?.int == 12)
        #expect(d.event?["number"]?.int == 12)
    }
}
