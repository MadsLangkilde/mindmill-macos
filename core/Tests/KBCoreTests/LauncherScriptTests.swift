import Foundation
import Testing
@testable import KBCore

/// Runs the launcher script for real, with stand-in commands for starting, stopping and finding Mindmill.
@Suite(.serialized) struct LauncherScriptTests {
    let dir: URL
    let keys: URL
    let token = "phone-token"

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("launcher-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        keys = dir.appendingPathComponent("keys")
        try BackgroundAgents.keysText(tokenHashes: [Digest.sha256Hex(token)]).write(to: keys, atomically: true, encoding: .utf8)
    }

    func script() throws -> URL {
        let flag = dir.appendingPathComponent("running").path
        let log = dir.appendingPathComponent("log").path
        let text = BackgroundAgents.launcherScript(
            keys: keys.path,
            start: "echo start >> '\(log)'; touch '\(flag)'",
            running: "[ -f '\(flag)' ]",
            stop: "echo stop >> '\(log)'; rm -f '\(flag)'",
            kill: "echo kill >> '\(log)'; rm -f '\(flag)'")
        let url = dir.appendingPathComponent("launcher.sh")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// Talks to the script as a phone does: reads the greeting, answers `verb` with the proof, returns the answer.
    func ask(_ verb: String, token: String? = nil) throws -> (greeting: String, answer: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [try script().path]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        try p.run()
        var buffer = Data()
        while !buffer.contains(UInt8(ascii: "\n")) {
            let d = output.fileHandleForReading.availableData
            if d.isEmpty { break }
            buffer.append(d)
        }
        let greeting = String(decoding: buffer, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let nonce = greeting.split(separator: " ").last.map(String.init) ?? ""
        let proof = BackgroundAgents.proof(tokenHash: Digest.sha256Hex(token ?? self.token), nonce: nonce)
        input.fileHandleForWriting.write(Data("\(verb) \(proof)\n".utf8))
        let rest = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (greeting, String(decoding: rest, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var log: [String] {
        ((try? String(contentsOf: dir.appendingPathComponent("log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    func setRunning() throws { try "".write(to: dir.appendingPathComponent("running"), atomically: true, encoding: .utf8) }

    @Test func itGreetsWithVersionTwo() throws {
        #expect(try ask("START").greeting.hasPrefix("MINDMILL 2 "))
    }

    @Test func startOpensMindmillOnlyWhenItIsntRunning() throws {
        #expect(try ask("START").answer == "OK started")
        #expect(try ask("START").answer == "OK running")
        #expect(log == ["start"])
    }

    @Test func restartStopsARunningMindmillAndOpensItAgain() throws {
        try setRunning()
        #expect(try ask("RESTART").answer == "OK restarted")
        #expect(log == ["stop", "start"])
    }

    @Test func restartWhenItIsntRunningJustStartsIt() throws {
        #expect(try ask("RESTART").answer == "OK started")
        #expect(log == ["start"])
    }

    @Test func aPhoneThatIsntPairedIsRefused() throws {
        try setRunning()
        #expect(try ask("RESTART", token: "someone-else").answer == "NO")
        #expect(log.isEmpty)
    }
}
