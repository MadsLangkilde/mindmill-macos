import Foundation
import Testing
@testable import KBCore

@Suite struct AskRecordTests {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("kb-ask-\(UUID().uuidString)/ask.json")

    @Test func conversationsAreKeptAndReadBack() throws {
        var list: [AskRecord] = []
        let at = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded())
        var r = AskRecord(project: "alpha", claudeSessionID: "c1", created: at, updated: at,
                          turns: [.init(question: "Where is login?", raw: "In Auth.swift [1]\n\nSources:\n[1] code — Auth.swift — Auth")])
        AskStore.upsert(r, into: &list)
        r.turns.append(.init(question: "Option A", viaChoice: true, picked: nil))
        AskStore.upsert(r, into: &list)
        #expect(list.count == 1 && list[0].turns.count == 2)
        try AskStore.save(list, to: url)
        let back = AskStore.load(from: url)
        #expect(back == list)
        #expect(back[0].title == "Where is login?", "a picked choice isn't the title")
    }

    @Test func emptyAndOldConversationsAreDropped() {
        let now = Date()
        let old = AskRecord(project: "a", updated: now.addingTimeInterval(-61 * 86_400), turns: [.init(question: "q")])
        let empty = AskRecord(project: "a", updated: now)
        let fresh = AskRecord(project: "a", updated: now, turns: [.init(question: "q")])
        #expect(AskStore.pruned([old, empty, fresh], now: now).map(\.id) == [fresh.id])
        let many = (0..<120).map { AskRecord(project: "a", updated: now.addingTimeInterval(-Double($0)), turns: [.init(question: "\($0)")]) }
        #expect(AskStore.pruned(many, now: now).count == AskStore.maxConversations)
    }
}
