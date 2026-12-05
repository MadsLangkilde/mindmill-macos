import Testing
@testable import KBCore

@Suite struct SessionMessagesTests {
    @Test func crewLinesNameTheirSender() {
        let lead = ChatSender.of(role: "user", text: "✉ Login (lead)\nPlease add tests.", from: nil)
        #expect(lead == ChatSender(name: "Session “Login” (lead)", kind: .session, body: "Please add tests."))
        #expect(ChatSender.of(role: "user", text: "✉ the overview session\nHi", from: nil)?.kind == .overview)
        #expect(ChatSender.of(role: "user", text: "[From the factory]\nNext step", from: nil)?.kind == .factory)
        #expect(ChatSender.of(role: "user", text: "✉ the Mindmill app\nThe build failed", from: nil)?.name == "Mindmill")
    }

    @Test func theUsersOwnWordsHaveNoSender() {
        #expect(ChatSender.of(role: "user", text: "Make it blue", from: nil) == nil)
        #expect(ChatSender.of(role: "user", text: "[From you, via the lead]\nMake it blue", from: nil) == nil)
        #expect(ChatSender.of(role: "assistant", text: "✉ looks like a crew line", from: nil) == nil)
    }

    @Test func aRecordedSenderWinsAndVoiceIsNamedVoice() {
        let voice = ChatSender.of(role: "user", text: "Add a dark mode", from: ChatSender.voice)
        #expect(voice == ChatSender(name: "Voice", kind: .voice, body: "Add a dark mode"))
        #expect(ChatSender.of(role: "user", text: "Carry on", from: ChatSender.app)?.kind == .app)
        #expect(ChatSender.of(role: "user", text: "Looks good", from: ChatSender.person("Ann")) == ChatSender(name: "Ann", kind: .person, body: "Looks good"))
    }

    @Test func oneWaitingMessageGoesAsItIs() {
        #expect(QueuedMessages.combine([.init(text: " Make it blue ")]) == "Make it blue")
        #expect(QueuedMessages.combine([.init(text: "Make it blue", spoken: true)]) == SpokenReply.message("Make it blue"))
    }

    @Test func severalWaitingMessagesGoAsOneTurnThatAnswersEach() {
        let text = QueuedMessages.combine([.init(text: "Make it blue"), .init(text: "Also add a title\nwith the date", spoken: true)])
        #expect(text.contains("1. Make it blue"))
        #expect(text.contains("2. Also add a title\n   with the date"))
        #expect(text.contains("say which one each part is about"))
        #expect(text.hasSuffix(SpokenReply.note))
    }

    @Test func anIncognitoRecapKeepsTheLatestMessagesWithinTheLimit() {
        let items: [(role: String, text: String)] = [("user", "first"), ("tool", "Read\tx"), ("assistant", "answer one"), ("user", "second")]
        let recap = IncognitoRecap.text(items)
        #expect(recap?.contains("Me: first\n\nYou: answer one\n\nMe: second") == true)
        #expect(IncognitoRecap.text([("user", String(repeating: "a", count: 50)), ("user", "latest")], limit: 20)?.contains("aaaa") == false)
        #expect(IncognitoRecap.text([("tool", "x")]) == nil)
    }
}
