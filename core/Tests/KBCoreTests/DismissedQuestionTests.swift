import Testing
@testable import KBCore

struct DismissedQuestionTests {
    @Test func keepsTheWordsAndListsTheOptions() {
        let text = "Which style for the buttons?\n\n```choices\nRounded (Recommended)\nSquare\n```"
        let out = DismissedQuestion.condensed(text)
        #expect(out.hasPrefix("Which style for the buttons?"))
        #expect(out.contains("• Rounded"))
        #expect(out.contains("• Square"))
        #expect(!out.contains("```"))
    }
}
