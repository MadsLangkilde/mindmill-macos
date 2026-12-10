import Foundation
import Testing
@testable import KBCore

struct ProjectEntryPointsTests {
    let repo = FileManager.default.temporaryDirectory.appendingPathComponent("entry-\(UUID().uuidString)")

    func write(_ path: String, _ text: String) throws {
        let url = repo.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    @Test func aCoordinatorRepoIsReadAndAsksHowToStart() throws {
        try write("README.md", "# app\n\nAn overwatch session plans the task. It then starts one Claude session in each platform repo.\n")
        try write(".claude/CLAUDE.md", "Rules.\n")
        try write(".claude/skills/overwatch/SKILL.md", "---\nname: overwatch\ndescription: \"Plan a task, then start the platform sessions\"\n---\nSteps\n")
        try write(".claude/commands/report.md", "Write the weekly report\n")
        let e = ProjectEntryPoints.scan(repo)
        #expect(e.instructions == [".claude/CLAUDE.md", "README.md"])
        #expect(e.skills == [.init(name: "overwatch", description: "Plan a task, then start the platform sessions")])
        #expect(e.commands == ["report"])
        #expect(e.startsSessions && e.asksHowToStart)
        let m = e.orientMessage(ref: "work item #7", read: "`kb tracker item 7`")
        #expect(m.contains("`overwatch` (Plan a task, then start the platform sessions)"))
        #expect(m.contains("`/report`") && m.contains("kb crew start --under me") && m.contains("Just implement it here"))
    }

    @Test func anImplementSkillOrNothingOfItsOwnGoesStraightToWork() throws {
        #expect(!ProjectEntryPoints.scan(repo).asksHowToStart)
        try write(".claude/skills/implement/SKILL.md", "---\nname: implement\n---\n")
        try write(".claude/skills/release/SKILL.md", "---\nname: release\n---\n")
        #expect(!ProjectEntryPoints.scan(repo).asksHowToStart)
    }

    @Test func startingSessionsIsToldFromOtherMentionsOfSessions() {
        #expect(ProjectEntryPoints.mentionsStartingSessions("It coordinates one Claude session per platform repo"))
        #expect(ProjectEntryPoints.mentionsStartingSessions("the skill spawns sessions in parallel"))
        #expect(!ProjectEntryPoints.mentionsStartingSessions("The session starts and runs tests."))
        #expect(ImplementPace(param: "ask") == .ask && ImplementPace(param: nil) == nil && ImplementPace(param: "x") == nil)
    }
}
