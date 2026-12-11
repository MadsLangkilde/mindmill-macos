import Testing
@testable import KBCore

struct ScrollEndTests {
    @Test func leavingTakesAScrollAndComingBackTakesTheEnd() {
        #expect(ScrollEnd.atEnd(gap: 40, was: true))
        #expect(!ScrollEnd.atEnd(gap: 80, was: true))
        #expect(!ScrollEnd.atEnd(gap: 40, was: false))
        #expect(ScrollEnd.atEnd(gap: 2, was: false))
        #expect(ScrollEnd.atEnd(gap: -10, was: false))
    }
}
