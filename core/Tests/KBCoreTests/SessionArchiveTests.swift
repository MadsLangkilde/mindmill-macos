import Foundation
import Testing
@testable import KBCore

struct SessionArchiveTests {
    @Test func archivedSessionsExpireAfterTheChosenDaysAndNeverWithZero() {
        let now = Date()
        #expect(ArchiveCleanup.expired(since: now.addingTimeInterval(-31 * 86_400), days: 30, now: now))
        #expect(!ArchiveCleanup.expired(since: now.addingTimeInterval(-29 * 86_400), days: 30, now: now))
        #expect(!ArchiveCleanup.expired(since: .distantPast, days: 0, now: now))
        let d = UserDefaults(suiteName: "kb-archive-\(UUID().uuidString)")!
        #expect(ArchiveCleanup.days(d) == ArchiveCleanup.defaultDays)
        d.set(7, forKey: ArchiveCleanup.key)
        #expect(ArchiveCleanup.days(d) == 7)
    }

    @Test func aSessionComesBackFromItsTranscriptOrItsMessagesOrNotAtAll() {
        #expect(SessionRestore.of(hasTranscript: true, claudeSessionID: "a", messages: 0) == .resume)
        #expect(SessionRestore.of(hasTranscript: false, claudeSessionID: "a", messages: 3) == .reseed)
        #expect(SessionRestore.of(hasTranscript: false, claudeSessionID: "a", messages: 0) == .gone)
        #expect(SessionRestore.of(hasTranscript: false, claudeSessionID: nil, messages: 0) == .gone)
        let recap = SessionRestore.recap([("user", "One"), ("status", "x"), ("assistant", "Two")])
        #expect(recap.hasSuffix("**Me:** One\n\n**You:** Two"))
        let long = SessionRestore.recap((0..<50).map { ("user", String(repeating: "\($0 % 10)", count: 1_000)) }, limit: 3_000)
        #expect(long.contains(String(repeating: "9", count: 1_000)) && !long.contains(String(repeating: "0", count: 1_000)))
    }

    @Test func theFirstMessageSavesAnUndecidedSession() {
        #expect(SessionKeeping.afterMessage(.undecided) == .saved)
        #expect(SessionKeeping.afterMessage(.incognito) == .incognito)
        #expect(SessionKeeping.afterMessage(nil) == nil)
    }

    @Test func theStoreKeepsWhatTheUserArchivedPastTheAgeLimit() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kb-store-\(UUID().uuidString).json")
        let msg = [SessionRecord.Message(role: "user", text: "Hi")]
        let old = Date().addingTimeInterval(-200 * 86_400)
        let archived = SessionRecord(title: "A", project: nil, workingDirectory: "/", updated: old, messages: msg, archived: true)
        let stale = SessionRecord(title: "B", project: nil, workingDirectory: "/", updated: old, messages: msg)
        try SessionStore.save([archived, stale], to: url)
        #expect(SessionStore.load(from: url).map(\.title) == ["A"])
    }
}
