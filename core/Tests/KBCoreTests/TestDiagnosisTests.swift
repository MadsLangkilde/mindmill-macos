import Foundation
import Testing
@testable import KBCore

@Suite struct TestDiagnosisTests {
    @Test func aGradleLockIsAnotherBuildInTheWay() {
        let log = "$ ./gradlew assembleDebug\nTimeout waiting to lock build logic queue. It is currently in use by another Gradle instance.\nBUILD FAILED"
        let d = TestDiagnosis.of(message: "The build failed.", log: log, ending: .exited(1))
        #expect(d.title == "Another build is in the way")
        #expect(d.fixes.first == .repair)
    }

    @Test func missingToolsOfferFixingTestingThenARestart() {
        let d = TestDiagnosis.of(message: "The build failed.", log: "zsh:1: command not found: java\n", ending: .exited(127))
        #expect(d.title == "The build couldn't find its tools")
        #expect(d.fixes == [.repair, .restart, .retry])
        #expect(d.detail.contains("command not found: java"))
        let sdk = TestDiagnosis.of(message: nil, log: "SDK location not found. Define a valid SDK location with an ANDROID_HOME environment variable", ending: .exited(1))
        #expect(sdk.title == "The build couldn't find its tools")
    }

    @Test func aTimeoutSaysHowLongItRan() {
        let d = TestDiagnosis.of(message: "The build failed.", log: "…\n[Stopped after 1800 seconds]", ending: .timedOut(seconds: 1800))
        #expect(d.title == "It took too long")
        #expect(d.detail.contains("30 minutes"))
        #expect(d.fixes.first == .repair)
    }

    @Test func stoppedAndInterruptedBuildsOnlyOfferBuildingAgain() {
        #expect(TestDiagnosis.of(message: TestDiagnosis.stoppedMessage, log: "", ending: nil).fixes == [.retry])
        #expect(TestDiagnosis.of(message: nil, log: "x", ending: .stopped).title == "You stopped it")
        #expect(TestDiagnosis.of(message: TestDiagnosis.interruptedMessage, log: "", ending: nil).title == "Mindmill closed during the build")
    }

    @Test func aCompileErrorPointsAtTheCode() {
        let log = "e: file:///x/Main.kt:3:5 Unresolved reference: foo\n* What went wrong:\nExecution failed for task ':app:compileDebugKotlin'.\nBUILD FAILED in 4s"
        let d = TestDiagnosis.of(message: "The build failed.", log: log, ending: .exited(1))
        #expect(d.title == "The code doesn't compile")
        #expect(d.fixes.first == .retry)
    }

    @Test func theWrongJavaAndTheNetworkAreNamed() {
        #expect(TestDiagnosis.of(message: nil, log: "Android Gradle plugin requires Java 17 to run.", ending: .exited(1)).title == "The wrong Java")
        #expect(TestDiagnosis.of(message: nil, log: "Could not resolve com.android.tools.build:gradle:8.5.0", ending: .exited(1)).title
                == "Couldn't download what the build needs")
    }

    @Test func aShellThatDidntStartAsksForARestart() {
        let d = TestDiagnosis.of(message: "The operation couldn't be completed.", log: "", ending: .couldNotStart)
        #expect(d.fixes.first == .restart)
    }

    @Test func anythingElseStillOffersAWayOut() {
        let d = TestDiagnosis.of(message: "The build failed.", log: "something odd", ending: .exited(2))
        #expect(d.title == "The build failed")
        #expect(d.fixes == [.retry, .repair, .restart])
    }

    @Test func aFailedDeliveryCarriesItsDiagnosisToThePhone() {
        var d = TestDelivery(scope: "s", target: "t", kind: .apk, title: "App")
        d.diagnosis = TestDiagnosis(title: "T", detail: "D", fixes: [.repair])
        #expect(d.summary["diagnosis"] == nil)
        d.state = .failed
        #expect(d.summary["diagnosis"]?["fixes"] == ["repair"])
    }
}
