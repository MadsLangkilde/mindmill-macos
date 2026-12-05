import Foundation

/// Why a test build failed, in plain words, and what to try: worked out from what the build printed and how it ended,
/// so the user isn't left with "the build failed" and nothing to do about it.
public struct TestDiagnosis: Codable, Equatable, Sendable {
    /// What the Test screens offer, in this order.
    public enum Fix: String, Codable, Sendable, CaseIterable {
        /// Build the same target again.
        case retry
        /// Fix testing: stop what hangs (builds, Gradle's daemons, dev servers), read the shell's settings again and
        /// look at the machine's tools again (`test.repair`).
        case repair
        /// Restart Mindmill.
        case restart

        public var title: String {
            switch self {
            case .retry: return "Build Again"
            case .repair: return "Fix Testing"
            case .restart: return "Restart Mindmill"
            }
        }
    }

    public var title: String
    public var detail: String
    public var fixes: [Fix]

    public init(title: String, detail: String, fixes: [Fix]) {
        self.title = title
        self.detail = detail
        self.fixes = fixes
    }

    public var json: JSONValue {
        ["title": .string(title), "detail": .string(detail), "fixes": .array(fixes.map { .string($0.rawValue) })]
    }

    /// How a command run ended besides its own exit code.
    public enum Ending: Equatable, Sendable {
        case exited(Int32)
        /// The shell couldn't start it.
        case couldNotStart
        /// It ran past its time limit and was stopped.
        case timedOut(seconds: Int)
        /// The user stopped it.
        case stopped
    }

    public static let stoppedMessage = "You stopped it."
    public static let interruptedMessage = "Mindmill closed while this was building, so it never finished."

    /// `message` is what the delivery already says; `log` what it printed; `ending` how its last command ended.
    public static func of(message: String?, log: String, ending: Ending?, machine: String = "Mac") -> TestDiagnosis {
        let first = XcodeSchemes.firstError(log)
        let lower = log.lowercased()
        func has(_ needles: [String]) -> Bool { needles.contains { lower.contains($0.lowercased()) } }
        func withError(_ text: String) -> String {
            guard let first else { return text }
            return text + " It said: “\(first)”"
        }

        if ending == .stopped || message == stoppedMessage {
            return TestDiagnosis(title: "You stopped it", detail: "Nothing was delivered.", fixes: [.retry])
        }
        if message == interruptedMessage {
            return TestDiagnosis(title: "Mindmill closed during the build",
                                 detail: "Mindmill quit or restarted while this was building. Build it again.", fixes: [.retry])
        }
        if case .timedOut(let seconds) = ending {
            return TestDiagnosis(title: "It took too long",
                                 detail: "The build ran for \(seconds / 60) minutes and was stopped. Something is usually holding it up: a Gradle daemon or an earlier build that never ended. Fix testing stops those; then build again.",
                                 fixes: [.repair, .retry, .restart])
        }
        if ending == .couldNotStart {
            return TestDiagnosis(title: "The build couldn't start",
                                 detail: "The \(machine)'s shell didn't run the build command\(message.map { ": \($0)" } ?? "."). Restarting Mindmill usually fixes this.",
                                 fixes: [.restart, .retry])
        }
        if has(["Timeout waiting to lock", "is currently in use by another Gradle instance", "Gradle could not start your build",
                "Could not connect to the Gradle daemon", "daemon disappeared unexpectedly", "Could not create service of type",
                "Unable to delete directory", "being used by another process", "Could not receive a message from the daemon"]) {
            return TestDiagnosis(title: "Another build is in the way",
                                 detail: "A Gradle daemon or an earlier build is still holding the project's files. Fix testing stops them; then build again.",
                                 fixes: [.repair, .retry, .restart])
        }
        if has(["Unsupported class file major version", "UnsupportedClassVersionError", "requires Java ", "Android Gradle plugin requires Java",
                "invalid source release", "Unsupported Java", "incompatible with the Java version"]) {
            return TestDiagnosis(title: "The wrong Java",
                                 detail: withError("The project needs another Java than the one the build found. Set JAVA_HOME in your shell profile (~/.zshrc) to the JDK it needs, then fix testing so Mindmill reads it again."),
                                 fixes: [.repair, .retry])
        }
        if has(["command not found", "JAVA_HOME is not set", "Unable to locate a Java Runtime", "No Java runtime present",
                "SDK location not found", "ANDROID_HOME", "ANDROID_SDK_ROOT", "xcrun: error", "xcode-select: error",
                "no such file or directory: ./gradlew", "Permission denied"]) {
            return TestDiagnosis(title: "The build couldn't find its tools",
                                 detail: withError("The build ran without everything your shell sets up (PATH, JAVA_HOME, the Android SDK). That happens when Mindmill started before your shell's settings could be read. Fix testing reads them again; if that doesn't help, restart Mindmill."),
                                 fixes: [.repair, .restart, .retry])
        }
        if has(["No space left on device"]) {
            return TestDiagnosis(title: "The \(machine)'s disk is full",
                                 detail: "Free some space on the \(machine), then build again.", fixes: [.retry])
        }
        if has(["Could not resolve", "Could not GET", "Could not HEAD", "UnknownHostException", "Connection timed out",
                "Network is unreachable", "Could not download", "Read timed out", "Connection reset"]) {
            return TestDiagnosis(title: "Couldn't download what the build needs",
                                 detail: withError("Check the \(machine)'s internet connection, then build again."), fixes: [.retry, .repair])
        }
        if has(["The tests failed"]) || message?.hasPrefix("The tests failed") == true {
            return TestDiagnosis(title: "The tests failed", detail: "Nothing was delivered. See the output for which ones.", fixes: [.retry])
        }
        if has(["Compilation error", "Compilation failed", "Execution failed for task ':app:compile", "error: cannot find symbol",
                "Unresolved reference", "BUILD FAILED"]) || lower.contains("\ne: ") || lower.hasPrefix("e: ") {
            return TestDiagnosis(title: "The code doesn't compile",
                                 detail: withError("The project itself has an error. Fix it in the session, then build again."),
                                 fixes: [.retry, .repair])
        }
        if message?.contains("dev server didn't start") == true {
            return TestDiagnosis(title: "The dev server didn't start",
                                 detail: withError("Check the start command under Test on the \(machine). Fix testing stops servers left running on its port."),
                                 fixes: [.repair, .retry])
        }
        if ending == nil, log.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let message, !message.isEmpty {
            return TestDiagnosis(title: "It couldn't build", detail: message, fixes: [.repair, .retry])
        }
        return TestDiagnosis(title: "The build failed",
                             detail: withError("See the output for what went wrong. If it worked before and fails for no clear reason, fix testing, or restart Mindmill."),
                             fixes: [.retry, .repair, .restart])
    }
}
