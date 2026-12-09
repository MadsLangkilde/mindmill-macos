import Testing
@testable import KBCore

struct OverviewAskTests {
    @Test func aNeedsReportBecomesAQuestionWithOptions() throws {
        let a = try #require(OverviewAsk.parse("NEEDS: Which map SDK should the spike try first? Options: (1) Mapbox (Recommended) (2) Google Maps (3) Both"))
        #expect(a.question == "Which map SDK should the spike try first?")
        #expect(a.options == ["Mapbox (Recommended)", "Google Maps", "Both"])
        #expect(OverviewAsk.parse("needs: Go on?")?.options == [])
        #expect(OverviewAsk.parse("ASKED: Which SDK?") == nil)
        #expect(OverviewAsk.parse("Done with part 1.") == nil)
        #expect(OverviewAsk.parse("NEEDS: Ship it? Options: Yes / No")?.options == ["Yes", "No"])
    }
}
