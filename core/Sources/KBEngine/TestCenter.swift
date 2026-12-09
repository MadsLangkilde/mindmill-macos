import Foundation
import KBCore
import KBEngine
import Observation

/// The Test menu's state: each scope's plan, what this machine has, and deliveries.
@MainActor
@Observable
public final class TestCenter {
    public var store: TestStore
    public var facts = TestEnvironmentFacts()
    public var gathering = false
    public var ask = TestAsk()
    /// Scopes whose compatibility check is running.
    public var checking: Set<String> = []
    /// Targets whose delivery is running, with what it is doing.
    public var working: [String: String] = [:]
    /// When each of those started.
    public var started: [String: Date] = [:]
    /// What stops each of those, and has what it printed so far.
    @ObservationIgnored public var controls: [String: TestShell.Control] = [:]
    public var deliveries: [TestDelivery] = []
    /// The last build number per `scope/target`.
    @ObservationIgnored var numbers: [String: Int] = [:]
    /// The scope the Test view shows, and a type to put first when a prompt opened it. Remembered across launches;
    /// Test shows it again only while it is one of the open scope's choices (`TestScopes.pick`).
    public var selectedScope: String? = UserDefaults.standard.string(forKey: TestCenter.selectedScopeKey) {
        didSet { UserDefaults.standard.set(selectedScope, forKey: Self.selectedScopeKey) }
    }
    public static let selectedScopeKey = "testSelectedScope"
    public var preselectType: ProjectType?
    /// Last output per target, for the "Last run" log under More options.
    public var logs: [String: String] = [:]
    @ObservationIgnored public var listings: [String: RepoListing] = [:]
    @ObservationIgnored public var servers: [String: Process] = [:]
    @ObservationIgnored public var serverOutput: [String: String] = [:]
    @ObservationIgnored public var lastAutoDelivery: [String: Date] = [:]

    nonisolated public static var folder: URL {
        AppPaths.instanceFile("deliveries")
    }

    nonisolated public static var historyURL: URL { folder.appendingPathComponent("history.json") }

    /// Where deliveries and their history are kept, and the testing plans.
    public let root: URL
    public let storeURL: URL
    var historyURL: URL { root.appendingPathComponent("history.json") }

    public init(root: URL = TestCenter.folder, storeURL: URL = TestStore.defaultURL) {
        self.root = root
        self.storeURL = storeURL
        store = TestStore.load(storeURL)
        loadHistory()
    }

    public func save() { store.save(storeURL) }

    public func edit(_ scope: String, _ change: (inout ScopeTestPlan) -> Void) {
        change(&store[scope])
        save()
    }

    public func editTarget(_ scope: String, _ id: String, _ change: (inout TestTarget) -> Void) {
        edit(scope) { plan in
            if let i = plan.targets.firstIndex(where: { $0.id == id }) { change(&plan.targets[i]) }
            if let i = plan.modules.firstIndex(where: { $0.id == id }) { change(&plan.modules[i]) }
        }
    }

    /// Each delivery's build and test output, in its folder.
    public static let logFile = "log.txt"

    /// A delivery's saved output, when it has one.
    public func log(_ deliveryID: String) -> String? {
        try? String(contentsOf: root.appendingPathComponent(deliveryID).appendingPathComponent(Self.logFile), encoding: .utf8)
    }

    public func hasLog(_ deliveryID: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(deliveryID).appendingPathComponent(Self.logFile).path)
    }

    public func folder(_ id: String) -> URL {
        let url = root.appendingPathComponent(id)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Adds a delivery or replaces it, keeping the build number it was given; returns it as kept.
    @discardableResult
    public func update(_ d: TestDelivery) -> TestDelivery {
        if let i = deliveries.firstIndex(where: { $0.id == d.id }) {
            let number = deliveries[i].number
            deliveries[i] = d
            deliveries[i].number = d.number ?? number
        } else {
            var d = d
            if d.number == nil {
                let key = "\(d.scope)/\(d.target)"
                let last = max(numbers[key] ?? 0, deliveries.filter { $0.scope == d.scope && $0.target == d.target }.compactMap(\.number).max() ?? 0)
                d.number = last + 1
                numbers[key] = last + 1
            }
            deliveries.insert(d, at: 0)
        }
        if deliveries.count > 40 {
            for old in deliveries.dropFirst(40) { try? FileManager.default.removeItem(at: root.appendingPathComponent(old.id)) }
            deliveries = Array(deliveries.prefix(40))
        }
        saveHistory()
        return deliveries.first { $0.id == d.id } ?? d
    }

    /// Drops a build and its files; the build numbers go on counting from it. False when there is no such build.
    @discardableResult
    public func remove(_ id: String) -> Bool {
        guard deliveries.contains(where: { $0.id == id }) else { return false }
        deliveries.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: root.appendingPathComponent(id))
        saveHistory()
        return true
    }

    /// Drops the earlier builds `d` takes the place of (`TestDelivery.replaces`); returns their ids.
    @discardableResult
    public func removeReplaced(by d: TestDelivery) -> [String] {
        let gone = deliveries.filter { d.replaces($0) }.map(\.id)
        for id in gone { remove(id) }
        return gone
    }

    private struct History: Codable {
        var deliveries: [TestDelivery]
        /// The last build number per `scope/target`, kept when old builds are dropped.
        var numbers: [String: Int]?
    }

    private func saveHistory() {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? e.encode(History(deliveries: deliveries, numbers: numbers)) { try? data.write(to: historyURL, options: .atomic) }
    }

    private func loadHistory() {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: historyURL), let h = try? d.decode(History.self, from: data) else { return }
        deliveries = h.deliveries.map { d in
            guard d.state == .building else { return d }
            var d = d
            d.state = .failed
            d.message = TestDiagnosis.interruptedMessage
            d.diagnosis = TestDiagnosis.of(message: d.message, log: "", ending: nil)
            return d
        }
        numbers = h.numbers ?? [:]
        dropReviewCards(data)
    }

    /// Review cards are gone: an older history's cards and their folders are removed.
    private func dropReviewCards(_ data: Data) {
        struct Old: Decodable {
            struct Card: Decodable { var id: String }
            var cards: [Card]?
        }
        guard let ids = (try? JSONDecoder().decode(Old.self, from: data))?.cards?.map(\.id), !ids.isEmpty else { return }
        for id in ids where !id.isEmpty && !id.contains("/") && !id.contains("..") {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(id))
        }
        saveHistory()
    }

    public func stopServers() {
        for p in servers.values where p.isRunning { p.terminate() }
        servers = [:]
    }
}

/// Runs shell commands for testing with the user's login environment: zsh on macOS, Git Bash on Windows (Claude Code
/// needs Git for Windows anyway), so the same POSIX commands and `quote` work on both.
public enum TestShell {
    /// What `command` printed, trimmed, when it succeeded and printed something.
    public nonisolated static func output(_ command: String, environment: [String: String], timeout: TimeInterval = 20) async -> String? {
        let r = await run(command, environment: environment, timeout: timeout)
        let out = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.code == 0 && !out.isEmpty ? out : nil
    }

    /// Runs every probe at once (name, command) and gives each one's first line of output, for those that worked.
    public nonisolated static func probe(_ probes: [(String, String)], environment: [String: String], timeout: TimeInterval = 10) async -> [String: String] {
        await withTaskGroup(of: (String, String?).self) { group in
            for (name, command) in probes {
                group.addTask { (name, await output(command + " 2>&1", environment: environment, timeout: timeout)) }
            }
            var found: [String: String] = [:]
            for await (name, out) in group {
                if let line = out?.components(separatedBy: "\n").first?.trimmingCharacters(in: .whitespaces) { found[name] = line }
            }
            return found
        }
    }

    public struct Result {
        public var code: Int32
        public var output: String

        public init(code: Int32, output: String) {
            self.code = code
            self.output = output
        }
    }

    /// `code` when the shell couldn't start the command, it ran out of time, or the user stopped it.
    public static let couldNotStart: Int32 = -1
    public static let timedOut: Int32 = -2
    public static let stopped: Int32 = -4

    /// Stops the commands of one build, and holds what they printed so far for showing while it runs.
    public final class Control: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        private var text = ""

        public init() {}

        public var isStopped: Bool { lock.withLock { stopped } }
        /// Each command after a `$ command` line, as the log has it.
        public var output: String { lock.withLock { text } }

        /// The command running now ends within a moment, with its children; no new one starts.
        public func stop() { lock.withLock { stopped = true } }

        func began(_ command: String) { lock.withLock { text += "$ \(command)\n" } }

        func append(_ piece: String) {
            lock.withLock {
                text += piece
                if text.count > 200_000 { text = String(text.suffix(120_000)) }
            }
        }

        func ended() { lock.withLock { text += "\n" } }
    }

    public nonisolated static func run(_ command: String, cwd: URL? = nil, environment: [String: String], timeout: TimeInterval = 900,
                                       control: Control? = nil) async -> Result {
        await Task.detached {
            let p = Process()
            let shell = ShellInvocation.current(command)
            p.executableURL = shell.executable
            p.arguments = shell.arguments
            p.environment = environment
            if let cwd { p.currentDirectoryURL = cwd }
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            p.standardInput = FileHandle.nullDevice
            let buffer = OutputBuffer()
            pipe.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty {
                    h.readabilityHandler = nil
                    buffer.end()
                } else {
                    buffer.append(d)
                    control?.append(String(decoding: d, as: UTF8.self))
                }
            }
            if control?.isStopped == true { return Result(code: stopped, output: "[Stopped]") }
            control?.began(command)
            defer { control?.ended() }
            do { try p.run() } catch { return Result(code: couldNotStart, output: error.localizedDescription) }
            // Polls instead of `waitUntilExit`, which can hang off the main thread after the process is gone, and
            // never reads to the end of the pipe, which a daemon the command started (adb, Gradle) keeps open.
            let deadline = Date().addingTimeInterval(timeout)
            while p.isRunning && Date() < deadline && control?.isStopped != true { try? await Task.sleep(for: .milliseconds(100)) }
            var ended: Int32?
            if p.isRunning {
                ended = control?.isStopped == true ? stopped : timedOut
                await terminateTree(p)
            }
            let drained = Date().addingTimeInterval(0.5)
            while !buffer.ended && Date() < drained { try? await Task.sleep(for: .milliseconds(20)) }
            pipe.fileHandleForReading.readabilityHandler = nil
            var out = buffer.text
            if ended == timedOut { out += "\n[Stopped after \(Int(timeout)) seconds]" }
            if ended == stopped { out += "\n[Stopped]" }
            return Result(code: ended ?? (p.isRunning ? -3 : p.terminationStatus), output: out)
        }.value
    }

    /// Ends a command and everything it started (a compound command's children, Gradle's client): asks first,
    /// then forces what is left after a few seconds.
    nonisolated static func terminateTree(_ p: Process) async {
        #if os(Windows)
        let kill = Process()
        kill.executableURL = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#) + #"\System32\taskkill.exe"#)
        kill.arguments = ["/PID", String(p.processIdentifier), "/T", "/F"]
        try? kill.run()
        #else
        let children = descendants(of: p.processIdentifier)
        p.terminate()
        for pid in children { kill(pid, SIGTERM) }
        let grace = Date().addingTimeInterval(3)
        while p.isRunning && Date() < grace { try? await Task.sleep(for: .milliseconds(50)) }
        if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        for pid in children where kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        #endif
    }

    #if !os(Windows)
    /// Every process `pid` started, and theirs, from `pgrep -P`.
    nonisolated static func descendants(of pid: Int32) -> [Int32] {
        var found: [Int32] = []
        var queue = [pid]
        while let next = queue.popLast(), found.count < 500 {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
            p.arguments = ["-P", String(next)]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { break }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let kids = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { Int32($0) }
            found += kids
            queue += kids
        }
        return found
    }
    #endif

    final class OutputBuffer: @unchecked Sendable {
        private var data = Data()
        private let lock = NSLock()
        private var finished = false
        func append(_ d: Data) { lock.withLock { data.append(d) } }
        func end() { lock.withLock { finished = true } }
        var ended: Bool { lock.withLock { finished } }
        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
    }

    /// Single-quoted for zsh and bash.
    public nonisolated static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
