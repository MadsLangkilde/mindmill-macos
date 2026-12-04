import Foundation
import Testing
@testable import KBCore

@Suite struct MeetingReviewTests {
    static let transcriptLines = "- 10:01 [en] **Room:** we should ship on Friday\n- 10:02 **You:** agreed, Ann owns it"

    static let reviewBody = """

    ## Questions

    - [x] When do we ship?

    ## Raw notes

    ship friday

    ## Transcript

    \(transcriptLines)

    ## Transcript summary

    ### Release
    Ann owns the Friday release.

    ### Hiring
    Two roles open.

    ## Suggested summary

    **Context:** release sync.

    ## Decisions
    - Ship on Friday.

    """

    @Test func transcriptNeverLandsInTheFiledNotes() {
        let filed = MeetingReview(body: Self.reviewBody).filedBody(Self.reviewBody)
        #expect(!filed.contains("we should ship on Friday"))
        #expect(!filed.contains("**Room:**"))
        #expect(MeetingBody.section(.transcript, in: filed) == nil)
        #expect(MeetingBody.section(.transcriptSummary, in: filed) == nil)
        #expect(MeetingBody.section(.suggestedSummary, in: filed) == nil)
        #expect(MeetingBody.section(.rawNotes, in: filed) == "ship friday")
    }

    @Test func shownNotesLeaveOutTheTranscriptAndPendingSuggestions() {
        let shown = MeetingBody.notes(Self.reviewBody)
        #expect(!shown.contains("we should ship on Friday"))
        #expect(!shown.contains("Two roles open."))
        #expect(!shown.contains("release sync"))
        #expect(MeetingBody.section(.rawNotes, in: shown) == "ship friday")
    }

    @Test func acceptedSuggestionsBecomeTheSummary() throws {
        var review = MeetingReview(body: Self.reviewBody)
        #expect(review.suggestedSummary?.hasPrefix("**Context:** release sync.") == true)
        #expect(review.parts.map(\.title) == ["Release", "Hiring"])
        review.rejectedParts = [1]
        let summary = try #require(MeetingBody.section(.summary, in: review.filedBody(Self.reviewBody)))
        #expect(summary.hasPrefix("**Context:** release sync.\n\n## Decisions\n- Ship on Friday."))
        #expect(summary.contains("## From the conversation\n\n### Release\n\nAnn owns the Friday release."))
        #expect(!summary.contains("Hiring"))
    }

    @Test func rejectedSuggestionsAreNotWritten() {
        var review = MeetingReview(body: Self.reviewBody)
        review.summaryAccepted = false
        review.rejectedParts = [0, 1]
        let filed = review.filedBody(Self.reviewBody)
        #expect(MeetingBody.section(.summary, in: filed) == nil)
        #expect(!filed.contains("Ship on Friday."))
        #expect(!filed.contains("Two roles open."))
    }

    @Test func aRejectedSuggestionKeepsTheSummaryThereWas() {
        let body = MeetingBody.setting(.summary, to: "Filed last time.", in: Self.reviewBody)
        var review = MeetingReview(body: body)
        review.summaryAccepted = false
        review.rejectedParts = [1]
        let summary = MeetingBody.section(.summary, in: review.filedBody(body)) ?? ""
        #expect(summary.hasPrefix("Filed last time.\n\n## From the conversation"))
        #expect(summary.contains("Ann owns the Friday release."))
    }

    @Test func anEditedSuggestionIsWhatGetsWritten() {
        var review = MeetingReview(body: Self.reviewBody)
        review.suggestedSummary = "My own words."
        review.rejectedParts = [0, 1]
        #expect(MeetingBody.section(.summary, in: review.filedBody(Self.reviewBody)) == "My own words.")
    }

    @Test func onlyAcceptedProposalsAreCreated() throws {
        let a = try #require(EntryID("alpha/inbox/20261204-a"))
        let b = try #require(EntryID("alpha/backlog/b"))
        let c = try #require(EntryID("alpha/inbox/20261204-c"))
        let split = MeetingReview.decide([a, b, c], rejected: [b])
        #expect(split.create == [a, c])
        #expect(split.drop == [b])
    }

    @Test func itemsRoundTrip() throws {
        #expect(MeetingReview.Item("summary") == .summary)
        #expect(MeetingReview.Item("part:2") == .part(2))
        let id = try #require(EntryID("alpha/inbox/20261204-a"))
        #expect(MeetingReview.Item(id.rawValue) == .entry(id))
        #expect(MeetingReview.Item("part:2")?.raw == "part:2")
        #expect(MeetingReview.Item("") == nil)
    }

    @Test func payloadListsEverySuggestionWithItsChoice() throws {
        var review = MeetingReview(body: Self.reviewBody)
        review.rejectedParts = [1]
        let kb = try makeKB()
        try kb.write("projects/alpha/inbox/20261204-ship.md",
                     "---\ntitle: Ship on Friday\nproposed_section: decisions\nproposed_by: alpha/meetings/2026-02-10-sync\nreason: From the transcript: said by Ann\n---\n")
        let index = try KBIndex.load(root: kb.url)
        let shipID = try #require(EntryID("alpha/inbox/20261204-ship"))
        let entry = try #require(index.entry(shipID))
        let p = review.payload(proposals: [entry], rejected: [entry.id], useTranscript: true, keepTranscript: true, looking: false, reply: "FOUND 1")
        #expect(p["summary"]?["accepted"]?.bool == true)
        #expect(p["parts"]?.array?.map { $0["accepted"]?.bool } == [true, false])
        #expect(p["parts"]?.array?.first?["id"]?.string == "part:0")
        let proposal = try #require(p["proposals"]?.array?.first)
        #expect(proposal["section"]?.string == "decisions")
        #expect(proposal["accepted"]?.bool == false)
        #expect(proposal["fromTranscript"]?.bool == true)
        #expect(p["reply"]?.string == "FOUND 1")
    }

    @Test func transcriptLivesInItsOwnFile() throws {
        let kb = try makeKB()
        let id = try #require(EntryID("alpha/meetings/2026-02-10-sync"))
        try MeetingFile.update(id, root: kb.url) { $0.setMeetingSection(.rawNotes, "my notes") }
        try MeetingTranscriptFile.write(Self.transcriptLines, id: id, root: kb.url)
        let doc = try KBStore.load(id, root: kb.url)
        #expect(!doc.body.contains("we should ship"))
        #expect(MeetingTranscriptFile.lines(doc).map(\.speaker) == ["Room", "You"])
        #expect(try kb.read("projects/alpha/meetings/2026-02-10-sync.files/transcript.md").contains("Ann owns it"))
        #expect(try KBIndex.load(root: kb.url).entries.count == 8)

        try MeetingTranscriptFile.remove(id: id, root: kb.url)
        #expect(MeetingTranscriptFile.read(id, root: kb.url) == nil)
    }

    @Test func anOlderTranscriptSectionIsReadAndMovedOut() throws {
        let kb = try makeKB()
        let id = try #require(EntryID("alpha/meetings/2026-02-10-sync"))
        try MeetingFile.update(id, root: kb.url) { d in
            d.setMeetingSection(.rawNotes, "my notes")
            d.setMeetingSection(.transcript, Self.transcriptLines)
        }
        #expect(MeetingTranscriptFile.read(id, root: kb.url) == Self.transcriptLines)
        try MeetingTranscriptFile.moveOut(id: id, root: kb.url)
        let doc = try KBStore.load(id, root: kb.url)
        #expect(doc.meetingSection(.transcript) == nil)
        #expect(doc.meetingSection(.rawNotes) == "my notes")
        #expect(MeetingTranscriptFile.read(doc) == Self.transcriptLines)
    }

    @Test func anOlderSectionWithOtherLinesStays() throws {
        let kb = try makeKB()
        let id = try #require(EntryID("alpha/meetings/2026-02-10-sync"))
        try MeetingFile.update(id, root: kb.url) { $0.setMeetingSection(.transcript, "- 09:00 **Room:** only here") }
        try MeetingTranscriptFile.write(Self.transcriptLines, id: id, root: kb.url)
        #expect(try KBStore.load(id, root: kb.url).meetingSection(.transcript) == "- 09:00 **Room:** only here")
    }

    @Test func lookAgainRepliesParse() {
        #expect(ClaudeModes.parseFound("FOUND 2 the pricing talk")?.count == 2)
        #expect(ClaudeModes.parseFound("FOUND 2 the pricing talk")?.text == "the pricing talk")
        #expect(ClaudeModes.parseFound("Looked.\nFOUND 0 nothing about pricing")?.count == 0)
        #expect(ClaudeModes.parseFound("OK") == nil)
    }

    @Test func promptsKeepTheTranscriptOutOfTheMeetingFile() {
        let review = ClaudeModes.review("alpha/meetings/x", transcript: "/kb/x.files/transcript.md")
        #expect(review.contains("`/kb/x.files/transcript.md`"))
        #expect(review.contains("## Suggested summary"))
        #expect(review.contains("never write or change `## Summary`"))
        #expect(ClaudeModes.review("alpha/meetings/x").contains("write no `## Transcript summary`"))
        #expect(ClaudeModes.lookAgain("alpha/meetings/x", request: "add pricing", transcript: nil).contains("“add pricing”"))
    }
}
