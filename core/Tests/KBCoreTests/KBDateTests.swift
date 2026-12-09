import Foundation
import Testing
@testable import KBCore

struct KBDateTests {
    @Test func todayIsTheLocalCalendarDay() {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        let date = c.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 23, minute: 59))!
        #expect(KBDate.today(date) == "2026-03-07")
    }

    @Test func parseReadsRealDaysOnly() {
        #expect(KBDate.parse("2026-12-09").map(KBDate.today) == "2026-12-09")
        #expect(KBDate.parse("2024-02-29") != nil)
        #expect(KBDate.parse("2026-02-30") == nil)
        #expect(KBDate.parse("2026-13-01") == nil)
        #expect(KBDate.parse("2026-1-01") == nil)
        #expect(KBDate.parse("") == nil)
    }
}
