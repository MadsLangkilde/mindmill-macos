import Foundation
import Testing
@testable import KBCore

struct SessionKeepingTests {
    @Test func onlySessionsTheUserStartsAndSeesGetTheChoice() {
        #expect(SessionKeeping.initial(role: .solo, parentID: nil, shown: true, about: nil) == .undecided)
        #expect(SessionKeeping.initial(role: .lead, parentID: nil, shown: true, about: "pbi:12") == .undecided)
        #expect(SessionKeeping.initial(role: .solo, parentID: nil, shown: false, about: "pbi:12") == nil)
        #expect(SessionKeeping.initial(role: .member, parentID: "lead", shown: true, about: nil) == nil)
        #expect(SessionKeeping.initial(role: .overseer, parentID: nil, shown: true, about: nil) == nil)
        #expect(SessionKeeping.initial(role: .solo, parentID: nil, shown: true, about: SessionRecord.assistantAbout) == nil)
    }

    @Test func incognitoIsNeverWritten() {
        #expect(!SessionKeeping.persisted(.incognito))
        #expect(SessionKeeping.persisted(.undecided) && SessionKeeping.persisted(.saved) && SessionKeeping.persisted(nil))
    }

    @Test func theChoiceSurvivesSavingAndOldRecordsAreSaved() throws {
        var r = SessionRecord(title: "x", project: nil, workingDirectory: "/tmp")
        r.keeping = .undecided
        let back = try JSONDecoder().decode(SessionRecord.self, from: JSONEncoder().encode(r))
        #expect(back.keeping == .undecided)
        let old = #"{"id":"a","title":"t","workingDirectory":"/tmp","created":0,"updated":0}"#
        #expect(try JSONDecoder().decode(SessionRecord.self, from: Data(old.utf8)).keeping == nil)
    }
}
