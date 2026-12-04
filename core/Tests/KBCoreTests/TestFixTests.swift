import Foundation
import Testing
@testable import KBCore

/// Asking a session to fix a broken test build: what it is told, and when the fixed version gets built.
@Suite struct TestFixTests {
    @Test func theFirstErrorNamesTheCompilersLineNotGradlesTask() {
        let kotlin = """
            > Task :app:compileDebugKotlin FAILED
            e: file:///Users/me/app/src/main/java/dk/x/Foo.kt:12:5 Unresolved reference 'bar'.
            e: file:///Users/me/app/src/main/java/dk/x/Baz.kt:3:1 Unresolved reference 'qux'.

            FAILURE: Build failed with an exception.

            * What went wrong:
            Execution failed for task ':app:compileDebugKotlin'.
            > A failure occurred while executing org.jetbrains.kotlin.compilerRunner.GradleCompilerRunnerWithWorkers$GradleKotlinCompilerWorkAction
            """
        #expect(XcodeSchemes.firstError(kotlin) == "Foo.kt:12:5: Unresolved reference 'bar'.")
        #expect(XcodeSchemes.firstError("e: /x/Foo.kt: (7, 2): Unresolved reference: bar") == "Foo.kt:7:2: Unresolved reference: bar")
        let java = "/x/app/Foo.java:12: error: cannot find symbol\n\n* What went wrong:\nExecution failed for task ':app:compileDebugJavaWithJavac'.\n> Compilation failed; see the compiler error output for details."
        #expect(XcodeSchemes.firstError(java) == "cannot find symbol")
        let tests = "dk.x.FooTest > parsesDates FAILED\n    java.lang.AssertionError\n\n* What went wrong:\nExecution failed for task ':app:testDebugUnitTest'.\n> There were failing tests. See the report at: file:///x/index.html"
        #expect(XcodeSchemes.firstError(tests) == "dk.x.FooTest > parsesDates failed")
        let deps = "* What went wrong:\nCould not resolve all files for configuration ':app:debugRuntimeClasspath'.\n> Could not find com.example:lib:1.0."
        #expect(XcodeSchemes.firstError(deps) == "Could not resolve all files for configuration ':app:debugRuntimeClasspath': Could not find com.example:lib:1.0.")
        let task = "* What went wrong:\nExecution failed for task ':app:mergeDebugResources'.\n> Resource compilation failed. Check logs for details."
        #expect(XcodeSchemes.firstError(task) == "Execution failed for task ':app:mergeDebugResources': Resource compilation failed. Check logs for details.")
        #expect(XcodeSchemes.firstError("src/App.tsx(4,7): error TS2322: Type 'string' is not assignable to type 'number'.")
            == "Type 'string' is not assignable to type 'number'.")
        #expect(XcodeSchemes.firstError("src/App.tsx:4:7 - error TS2304: Cannot find name 'foo'.") == "Cannot find name 'foo'.")
    }

    @Test func theSessionIsToldWhatFailedWhereAndThatMindmillDeliversAfterwards() {
        var d = TestDelivery(scope: "alpha", target: "app", kind: .apk, title: "App")
        d.state = .failed
        d.message = "The build failed. Foo.kt:12:5: Unresolved reference 'bar'."
        let log = "$ ./gradlew assembleDebug\ne: file:///r/Foo.kt:12:5 Unresolved reference 'bar'.\nBUILD FAILED in 3s\n"
        let prompt = TestFix.prompt(target: "App", delivery: d, log: log, folder: "/r", note: "  it broke after the login change ")
        #expect(prompt.hasPrefix("The test build of App failed."))
        #expect(prompt.contains("The first error: Foo.kt:12:5: Unresolved reference 'bar'."))
        #expect(prompt.contains("It ran `./gradlew assembleDebug` in /r."))
        #expect(prompt.contains("The user says: it broke after the login change\n"))
        #expect(prompt.contains("BUILD FAILED in 3s"))
        #expect(prompt.contains("Mindmill builds this version again and delivers it"))

        var installing = TestDelivery(scope: "alpha", target: "app", kind: .apk, title: "App")
        installing.state = .sent
        installing.message = "The phone has a newer version of dk.x than this build."
        #expect(installing.wentWrong)
        let ask = TestFix.prompt(target: "App", delivery: installing, log: log, folder: nil, note: nil)
        #expect(ask.contains("couldn't install it") && ask.contains("newer version"))
        #expect(!ask.contains("The end of the log"))
        #expect(TestFix.title(target: "App", installing: true) == "Fix installing App")

        var fine = installing
        fine.message = nil
        #expect(!fine.wentWrong)
        #expect(TestFix.prompt(target: "App", delivery: fine, log: nil, folder: nil, note: "It crashes on start").contains("The user says: It crashes on start"))
    }

    @Test func theFixedVersionIsBuiltOnceTheSessionFinishesWithoutAQuestion() {
        let fix = TestFix(session: "s1")
        #expect(TestFix.afterTurn(fix, needsUser: false) == .build)
        #expect(TestFix.afterTurn(fix, needsUser: true) == .waitForUser)
        var asked = fix
        asked.state = .needsYou
        #expect(TestFix.afterTurn(asked, needsUser: false) == .build, "after the user answered")
        var building = fix
        building.state = .building
        #expect(TestFix.afterTurn(building, needsUser: false) == .nothing)
        #expect(TestFix.afterTurn(nil, needsUser: false) == .nothing)

        #expect(TestFix.live(.working, sessionExists: true, busy: true, needsUser: false) == .working)
        #expect(TestFix.live(.working, sessionExists: true, busy: false, needsUser: true) == .needsYou)
        #expect(TestFix.live(.working, sessionExists: true, busy: false, needsUser: false) == .stopped)
        #expect(TestFix.live(.needsYou, sessionExists: false, busy: false, needsUser: false) == .stopped)
        #expect(TestFix.live(.fixed, sessionExists: false, busy: false, needsUser: false) == .fixed)
    }

    @Test func theLastCommandIsTheOneThatFailed() {
        #expect(TestFix.failingCommand("$ npm test\nok\n$ npm run build\nboom\n") == "npm run build")
        #expect(TestFix.failingCommand("nothing ran") == nil)
        let long = (1...200).map { "line \($0)" }.joined(separator: "\n")
        #expect(TestFix.tail(long, lines: 3) == "line 198\nline 199\nline 200")
    }

    @Test func deliveriesSayWhatTheyFixAndHowTheirFixGoes() {
        var d = TestDelivery(scope: "alpha", target: "app", kind: .apk, title: "App")
        d.fixes = "old"
        d.fix = TestFix(session: "s1", asked: Date(timeIntervalSince1970: 10), state: .fixed, next: "new")
        #expect(d.event?["fixes"]?.string == "old")
        #expect(d.summary["fixes"]?.string == "old")
        #expect(d.summary["fix"]?["state"]?.string == "fixed" && d.summary["fix"]?["next"]?.string == "new")
        let decoded = try? JSONDecoder().decode(TestDelivery.self, from: JSONEncoder().encode(d))
        #expect(decoded == d)
        let old = #"{"id":"a","scope":"s","target":"t","kind":"apk","title":"T","created":0,"state":"failed"}"#
        #expect((try? JSONDecoder().decode(TestDelivery.self, from: Data(old.utf8)))?.fix == nil, "history from before fixes still loads")
    }
}
