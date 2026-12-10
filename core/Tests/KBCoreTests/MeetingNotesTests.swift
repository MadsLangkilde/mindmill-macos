import Foundation
import Testing
@testable import KBCore

@Suite struct MeetingNotesTests {
    @Test func aMeetingsKindComesFromItsTitle() {
        #expect(MeetingKind.of("Team stand-up") == .standup)
        #expect(MeetingKind.of("Daily Standup") == .standup)
        #expect(MeetingKind.of("Team weekly refinement") == .refinement)
        #expect(MeetingKind.of("Team sprint planning") == .planning)
        #expect(MeetingKind.of("Retrospective Team") == .retrospective)
        #expect(MeetingKind.of("Backend and app weekly allingment") == .alignment)
        #expect(MeetingKind.of("AB / CD 1:1") == .oneOnOne)
        #expect(MeetingKind.of("Daily gift draw with Comet") == .other)
        #expect(MeetingKind.of("Digital Solutions Friday bar") == .other)
        #expect(MeetingKind.of("Retrofit the app") == .other, "whole words only")
    }

    let body = """
    ## Prep
    - Goal: agree on auth.

    ## Raw notes
    - BFF checks Play Integrity

    ## Summary
    We agreed on the challenge format.

    ## Decisions
    - JSON body

    ## Transcript
    [10:00] Room: hello
    """

    @Test func theSummaryAndNotesAreReadAndWrittenAloneLeavingTheRest() {
        let (summary, notes) = MeetingNotes.split(body)
        #expect(notes == "- BFF checks Play Integrity")
        #expect(summary.hasPrefix("We agreed") && summary.contains("## Decisions"), "a summary keeps its own headings")
        #expect(!summary.contains("Transcript"))

        let edited = MeetingNotes.setting(summary: "New summary.", notes: "- one\n- two", in: body)
        #expect(MeetingNotes.split(edited).summary == "New summary.")
        #expect(MeetingNotes.split(edited).notes == "- one\n- two")
        #expect(edited.contains("- Goal: agree on auth.") && edited.contains("[10:00] Room: hello"))

        let onlyNotes = MeetingNotes.setting(summary: nil, notes: "x", in: body)
        #expect(MeetingNotes.split(onlyNotes).summary == summary)
        #expect(!MeetingNotes.setting(summary: "", notes: "x", in: "## Raw notes\n\ny\n").contains("## Summary"),
                "an empty summary doesn't add a heading")

        #expect(MeetingNotes.split("Just some text.").notes == "Just some text.", "a file without sections is all notes")
        #expect(MeetingNotes.split(MeetingNotes.setting(summary: nil, notes: "Better text.", in: "Just some text.")).notes == "Better text.")
        #expect(!MeetingNotes.setting(summary: nil, notes: "Better text.", in: "Just some text.").contains("Just some"))
    }

    @Test func aDayOrARunOfDaysIsPickedByClicking() {
        let one = DayRange.tapping("2026-12-07", current: nil)
        #expect(one == DayRange(day: "2026-12-07") && one.isDay)
        let run = DayRange.tapping("2026-12-03", current: one)
        #expect(run.from == "2026-12-03" && run.to == "2026-12-07", "the other way round works too")
        #expect(run.contains("2026-12-05") && !run.contains("2026-12-08") && !run.contains("someday"))
        #expect(DayRange.tapping("2026-12-10", current: run) == DayRange(day: "2026-12-10"), "the next click starts again")
        #expect(DayRange.tapping("2026-12-07", current: one) == one)
    }

    @Test func notesAreListedNewestFirstByKindAndDays() throws {
        func entry(_ stem: String, _ title: String, _ date: String, _ start: String, _ body: String) -> KBEntry {
            KBEntry(id: EntryID("alpha/meetings/\(stem)")!, url: URL(fileURLWithPath: "/x/\(stem).md"),
                    text: "---\ntitle: \(title)\ndate: \(date)\nstart: \"\(start)\"\n---\n\(body)")
        }
        let list = [
            entry("a", "Team stand-up", "2026-12-07", "09:00", "## Raw notes\n\n- a\n"),
            entry("b", "Team stand-up", "2026-12-08", "09:00", "## Raw notes\n\n- b\n"),
            entry("c", "Weekly refinement", "2026-12-08", "13:00", "## Summary\n\nDone.\n"),
            entry("d", "Friday bar", "2026-12-04", "16:00", "## Raw notes\n\n- beer\n"),
            entry("e", "Empty stand-up", "2026-12-09", "09:00", "## Raw notes\n\n## Summary\n"),
        ]
        #expect(MeetingNotes.list(list).map { $0.id.components(separatedBy: "/").last! } == ["c", "b", "a", "d"], "nothing written: not listed")
        #expect(MeetingNotes.list(list, kind: .standup).count == 2)
        #expect(MeetingNotes.list(list, range: DayRange(from: "2026-12-07", to: "2026-12-07")).map(\.title) == ["Team stand-up"])
        #expect(MeetingNotes.list(list, query: "beer").map(\.title) == ["Friday bar"])
        let kinds = MeetingNotes.kinds(MeetingNotes.list(list))
        #expect(kinds.map(\.kind) == [.standup, .refinement, .other])
        #expect(kinds.first?.count == 2)
    }

    @Test func savingOnlyTheSummaryOfAnUnsectionedBodyKeepsItAsNotes() {
        let body = MeetingNotes.setting(summary: "Agreed on rounder buttons.", notes: nil, in: "We talked about buttons.")
        let parts = MeetingNotes.split(body)
        #expect(parts.summary.contains("Agreed on rounder buttons."))
        #expect(parts.notes.contains("We talked about buttons."))
    }
}
