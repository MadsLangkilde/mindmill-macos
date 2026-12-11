import Foundation
import Testing
@testable import KBCore

struct PastedTextTests {
    let long = (1...12).map { "line \($0)" }.joined(separator: "\n")

    @Test func longPastesBecomeChips() {
        #expect(PastedText.isLong(long))
        #expect(!PastedText.isLong("a short\nanswer"))
        #expect(PastedText.isLong(String(repeating: "x", count: 900)))
        #expect(PastedText(long).label == "Pasted text · 12 lines")
        #expect(PastedText("one\n").label == "Pasted text · 1 line")
    }

    @Test func theMessageHasTheTextAndTheConversationShowsTheChip() {
        let p = [PastedText(long)]
        #expect(PastedText.message(typed: "Look at this:", pastes: p) == "Look at this:\n\n" + long)
        #expect(PastedText.message(typed: "  ", pastes: p) == long)
        #expect(PastedText.display(typed: "Look at this:", pastes: p) == "Look at this:\n📋 Pasted text · 12 lines")
    }

    @Test func aLongInsertIsTakenOutOfTheBox() throws {
        let r = try #require(PastedText.takeLongInsert(old: "Hi ", new: "Hi " + long))
        #expect(r.kept == "Hi " && r.pasted == long)
        let mid = try #require(PastedText.takeLongInsert(old: "ab", new: "a" + long + "b"))
        #expect(mid.kept == "ab" && mid.pasted == long)
        #expect(PastedText.takeLongInsert(old: "Hi", new: "Hi there") == nil)
        #expect(PastedText.takeLongInsert(old: "abc", new: "x" + long) == nil)
    }
}

struct CaptureBlockTests {
    @Test func captureBlocksComeOutOfTheText() {
        let reply = "Open it below.\n\n```capture\nhttps://example.com/a\n```"
        let c = MarkdownBlocks.captures(reply)
        #expect(c.urls == ["https://example.com/a"])
        #expect(c.rest == "Open it below.")
        #expect(MarkdownBlocks.captures("No links.").urls.isEmpty)
    }

    @Test func aSharedPageSaysWhereItsTextIs() {
        let p = PageCapture(url: "https://example.com/doc", title: " Plan ", text: "one two three")
        #expect(p.name == "Plan" && p.words == 3)
        #expect(p.display == "🌐 Shared “Plan” (3 words)")
        #expect(p.message(path: "/tmp/x.md", browser: "the app").contains("`/tmp/x.md`"))
        #expect(p.fileName.hasSuffix("-plan.md"))
    }
}

struct BackgroundSessionTests {
    @Test func agentsListsTheBackgroundSessions() {
        let json = #"[{"id":"a1","cwd":"/r","kind":"background","startedAt":1796981944326,"sessionId":"s1","name":"twin-ios","state":"blocked"},{"id":"b","kind":"interactive","sessionId":"s2","status":"busy"}]"#
        let list = BackgroundSession.parse(Data(json.utf8))
        #expect(list.map(\.id) == ["a1"])
        #expect(BackgroundSession.crewState(list[0].state) == .blocked)
        #expect(BackgroundSession.crewState("failed") == .stopped)
    }

    @Test func namesWithShellVariablesMatch() {
        #expect(BackgroundSpawn.matches("twin-*-400123", "twin-android-400123"))
        #expect(BackgroundSpawn.matches("twin-ios", "TWIN-IOS"))
        #expect(!BackgroundSpawn.matches("twin-*-400123", "twin-ios-1"))
        let at = Date()
        let s = BackgroundSession(id: "a", sessionID: "x", cwd: "", name: "late", state: "", startedAt: at.addingTimeInterval(600))
        #expect(BackgroundSpawn.adopt([BackgroundSpawn(lead: "l", names: [], at: at)], sessions: [s], known: []).isEmpty)
    }

    @Test func transcriptsReadAsTheConversation() {
        let lines = [
            #"{"type":"user","message":{"content":"<command-message>twin</command-message>\n<command-name>/twin</command-name>\n<command-args>PBI 1</command-args>"}}"#,
            #"{"type":"user","isMeta":true,"message":{"content":[{"type":"text","text":"skill body"}]}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","content":"x"}]}}"#,
            #"{"type":"assistant","isSidechain":true,"message":{"content":[{"type":"text","text":"sub"}]}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"hm"},{"type":"text","text":"Done."}]}}"#,
        ]
        let e = ClaudeTranscript.entries(lines)
        #expect(e.map(\.text) == ["/twin PBI 1", "Done."])
    }
}

struct BackgroundPromptTests {
    @Test func aNewMCPServerPromptReadsAsAQuestionWithItsChoices() throws {
        let logs = "Session 03c08e5d · twin-ios-400123\n\u{1B}7\u{1B}8\n\n\u{1B}[38;2;255;193;7m────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────\u{1B}[39m\n\n\u{1B}[3G\u{1B}[38;2;255;193;7m\u{1B}[1mNew\u{1B}[7GMCP\u{1B}[11Gserver\u{1B}[18Gfound\u{1B}[24Gin\u{1B}[27Gthis\u{1B}[32Gproject:\u{1B}[41Gado\u{1B}[22m\u{1B}[39m\n\n\n\n\u{1B}[3GMCP\u{1B}[7Gservers\u{1B}[15Gmay\u{1B}[19Gexecute\u{1B}[27Gcode\u{1B}[32Gor\u{1B}[35Gaccess\u{1B}[42Gsystem\u{1B}[49Gresources.\u{1B}[60GAll\u{1B}[64Gtool\u{1B}[69Gcalls\u{1B}[75Grequire\u{1B}[83Gapproval.\u{1B}[93GLearn\u{1B}[99Gmore\u{1B}[104Gin\u{1B}[107Gthe\u{1B}[111GMCP\u{1B}[115Gdocumentation.\n\n\n\n\u{1B}[5GUse\u{1B}[9Gthis\u{1B}[14GMCP\u{1B}[18Gserver\n\n\u{1B}[5GUse\u{1B}[9Gthis\u{1B}[14Gand\u{1B}[18Gall\u{1B}[22Gfuture\u{1B}[29GMCP\u{1B}[33Gservers\u{1B}[41Gin\u{1B}[44Gthis\u{1B}[49Gproject\n\n\u{1B}[3G\u{1B}[38;2;177;185;249m❯\u{1B}[5GContinue\u{1B}[14Gwithout\u{1B}[22Gusing\u{1B}[28Gthis\u{1B}[33GMCP\u{1B}[37Gserver\u{1B}[39m\n\n\n\n\u{1B}[3G\u{1B}[38;2;153;153;153menter\u{1B}[9Gto\u{1B}[12Gconfirm\u{1B}[20G·\u{1B}[22Gesc\u{1B}[26Gto\u{1B}[29Greject\u{1B}[39m\n\n\u{1B}[2C\u{1B}[3A"
        let p = try #require(BackgroundPrompt.parse(logs: logs))
        #expect(p.title == "New MCP server found in this project: ado")
        #expect(p.detail.hasPrefix("MCP servers may execute code"))
        #expect(p.options == ["Use this MCP server", "Use this and all future MCP servers in this project", "Continue without using this MCP server"])
        #expect(p.selected == 2)
        #expect(p.keys(for: 0) == ["up", "up", "enter"])
    }

    @Test func aPermissionPromptDropsTheNumbers() throws {
        let logs = "──────\n\u{1B}[3GBash command\n\u{1B}[5Gxcodebuild test\n\u{1B}[3GDo you want to proceed?\n\u{1B}[3G❯ 1. Yes\n\u{1B}[5G2. Yes, and don't ask again\n\u{1B}[5G3. No\n\u{1B}[3GEsc to cancel"
        let p = try #require(BackgroundPrompt.parse(logs: logs))
        #expect(p.options == ["Yes", "Yes, and don't ask again", "No"])
        #expect(p.title == "Bash command" && p.detail == "xcodebuild test\nDo you want to proceed?")
        #expect(BackgroundPrompt.parse(logs: "just output\n") == nil)
    }
}

struct BackgroundRecoveryTests {
    @Test func aSessionsEarlierCommandsFindItsBackgroundSessionsAgain() throws {
        let sp = try #require(BackgroundSpawn.fromCommands([
            "Bash\tStart\tcd /w && claude --bg -n twin-ios-400123 --permission-mode=auto -- \"go\"",
            "Bash\tWake\tclaude --bg --resume 03c08e5d-8739 -- \"$(cat m)\"",
            "Bash\tList\tls",
        ], lead: "L"))
        #expect(sp.names == ["twin-ios-400123"] && sp.resumes == ["03c08e5d-8739"] && sp.anyTime)
        let old = BackgroundSession(id: "x", sessionID: "y", cwd: "", name: "twin-ios-400123", state: "", startedAt: .distantPast)
        let other = BackgroundSession(id: "z", sessionID: "w", cwd: "", name: "unrelated", state: "", startedAt: .distantPast)
        #expect(BackgroundSpawn.adopt([sp], sessions: [old, other], known: []).map(\.session.id) == ["x"])
        #expect(BackgroundSpawn.fromCommands(["Bash\tx\tgit status"], lead: "L") == nil)
    }
}
