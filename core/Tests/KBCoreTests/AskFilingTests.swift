import Testing
@testable import KBCore

struct AskFilingTests {
    @Test func codeWorkGoesToBuild() {
        #expect(AskFiling.guess(said: ["Why do the tests fail on the login branch?"]) == .build)
        #expect(AskFiling.guess(said: ["Look at LoginView.swift"]) == .build)
        #expect(AskFiling.guess(said: ["Tell me about this"], tools: ["Read", "Edit"]) == .build)
    }

    @Test func everythingElseGoesToPlan() {
        #expect(AskFiling.guess(said: ["What did we decide in the meeting about pricing?"]) == .plan)
        #expect(AskFiling.guess(said: ["Help me prioritise my notes for today"]) == .plan)
        #expect(AskFiling.guess(said: ["Hello"]) == .plan)
        #expect(AskFiling.guess(said: []) == .plan)
    }

    @Test func whatTheUserSaidWeighsMoreThanTheReplies() {
        #expect(AskFiling.guess(said: ["Summarise the meeting"], replies: ["The meeting touched the build and a bug fix in the code"]) == .plan)
    }
}
