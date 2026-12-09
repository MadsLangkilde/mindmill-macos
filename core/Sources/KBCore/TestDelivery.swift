import Foundation

/// A build or preview the Mac made for a target.
public struct TestDelivery: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable { case building, ready, sent, installed, failed }

    public var id: String
    public var scope: String
    public var target: String
    public var kind: DeliveryKind
    public var title: String
    public var created: Date
    public var state: State
    /// The file in the delivery folder (APK), its size and SHA-256.
    public var file: String?
    public var size: Int?
    public var sha256: String?
    /// For `url` deliveries and iOS install links.
    public var url: String?
    public var message: String?
    public var session: String?
    /// 1, 2, 3, … per target, so builds can be told apart; nil for those from before numbers.
    public var number: Int?
    /// The separate copy of the code it was built from (a session's worktree); nil: the project's own folder.
    public var copy: String?
    /// A session asked to fix this build, and how that goes.
    public var fix: TestFix?
    /// The build this one is the fixed version of.
    public var fixes: String?
    /// Why it failed and what to try, for a failed one.
    public var diagnosis: TestDiagnosis?
    /// The app's version as its build says (Android versionName, iOS CFBundleShortVersionString), for kinds that have one.
    public var versionName: String?
    /// Android versionCode, iOS CFBundleVersion.
    public var versionCode: String?

    public init(id: String = UUID().uuidString.prefix(10).lowercased(), scope: String, target: String, kind: DeliveryKind, title: String,
                created: Date = Date(), state: State = .building) {
        self.id = id
        self.scope = scope
        self.target = target
        self.kind = kind
        self.title = title
        self.created = created
        self.state = state
    }

    /// The kind the phone sees: an iOS link opens like a URL; a TestFlight upload opens the TestFlight app; device
    /// installs don't go to the phone.
    public var phoneKind: String? {
        switch kind {
        case .apk: return "apk"
        case .url, .iosLink: return "url"
        case .preview: return "preview"
        case .testflight: return "testflight"
        case .iosDevice: return nil
        }
    }

    /// The phone platform that can use it; nil for any phone (links and previews).
    public var platform: String? {
        switch kind {
        case .apk: return RemotePlatform.android
        case .iosLink, .testflight, .iosDevice: return RemotePlatform.ios
        case .url, .preview: return nil
        }
    }

    /// The `test.delivery` event, as docs/remote-api.md has it.
    public var event: JSONValue? {
        guard let phoneKind else { return nil }
        var d: [String: JSONValue] = ["id": .string(id), "scope": .string(scope), "target": .string(target),
                                      "kind": .string(phoneKind), "title": .string(title), "created": .number(created.timeIntervalSince1970)]
        if let number { d["number"] = .number(Double(number)) }
        if let platform { d["platform"] = .string(platform) }
        if let url { d["url"] = .string(url) }
        if let size { d["size"] = .number(Double(size)) }
        if let fixes { d["fixes"] = .string(fixes) }
        addVersion(&d)
        return .object(d)
    }

    private func addVersion(_ d: inout [String: JSONValue]) {
        guard kind.hasVersion else { return }
        if let versionName { d["versionName"] = .string(versionName) }
        if let versionCode { d["versionCode"] = .string(versionCode) }
    }

    /// "Version 1.4.0 · code 52" (Android) or "Version 1.4.0 · build 52" (iOS); nil for a website or when the build
    /// didn't say.
    public var versionLabel: String? {
        guard kind.hasVersion, versionName != nil || versionCode != nil else { return nil }
        let code = versionCode.map { (kind == .apk ? "code " : "build ") + $0 }
        return ([versionName.map { "Version " + $0 }, code].compactMap { $0 }).joined(separator: " · ")
    }

    /// Whether this build takes `old`'s place in the list, so trying again doesn't make the list ever longer: an
    /// earlier build of the same target from the same copy of the code that failed, that is the same app version, or
    /// (for a dev server link) that points at the same server. A failed build a session is fixing stays until its fix
    /// comes, which takes its place whichever copy it was built from.
    public func replaces(_ old: TestDelivery) -> Bool {
        guard old.id != id, old.scope == scope, old.target == target, old.state != .building else { return false }
        if fixes == old.id { return true }
        guard old.session == session else { return false }
        if old.state == .failed { return old.fix?.pending != true }
        if kind == .url, old.kind == .url { return true }
        guard kind.hasVersion, old.kind == kind, let name = versionName, let code = versionCode else { return false }
        return old.versionName == name && old.versionCode == code
    }

    /// The build or the install went wrong: something a session can fix.
    public var wentWrong: Bool { state == .failed || (state == .sent && message != nil && kind == .apk) }

    public var summary: JSONValue {
        var d: [String: JSONValue] = ["id": .string(id), "scope": .string(scope), "target": .string(target), "kind": .string(phoneKind ?? kind.rawValue),
                                      "title": .string(title), "state": .string(state.rawValue), "created": .number(created.timeIntervalSince1970)]
        if let platform { d["platform"] = .string(platform) }
        if let url { d["url"] = .string(url) }
        if let size { d["size"] = .number(Double(size)) }
        if let message { d["message"] = .string(message) }
        if let session { d["session"] = .string(session) }
        if let number { d["number"] = .number(Double(number)) }
        if let fixes { d["fixes"] = .string(fixes) }
        if let fix { d["fix"] = fix.json }
        if state == .failed, let diagnosis { d["diagnosis"] = diagnosis.json }
        addVersion(&d)
        return .object(d)
    }

    /// "Build 12 · 1 Dec 14:32": which build it is, to tell builds of the same app apart.
    public func label(now: Date = Date(), calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = calendar.isDate(created, inSameDayAs: now) ? "'today' HH:mm" : calendar.isDate(created, equalTo: now, toGranularity: .year) ? "d MMM HH:mm" : "d MMM yyyy HH:mm"
        return (number.map { "Build \($0) · " } ?? "") + f.string(from: created)
    }
}

extension TestDelivery {
    /// Why the phone didn't install a build, in plain words, from what Android said.
    public static func installProblem(_ said: String?) -> String {
        guard let said = said?.trimmingCharacters(in: .whitespacesAndNewlines), !said.isEmpty else { return "Installing on the phone failed." }
        let app = said.firstMatch(of: #/[Ee]xisting package ([\w.]+)/#).map { String($0.1) } ?? "this app"
        let upper = said.uppercased()
        if upper.contains("INSTALL_FAILED_UPDATE_INCOMPATIBLE") || said.localizedCaseInsensitiveContains("signatures do not match") {
            return "The phone already has \(app), signed with another key (from the Play Store or another computer, say), and Android "
                + "only updates an app signed with the same key. Uninstall it on the phone, then install again: its data on the phone goes with it."
        }
        if upper.contains("INSTALL_FAILED_VERSION_DOWNGRADE") {
            return "The phone has a newer version of \(app) than this build. Uninstall it on the phone, then install again: its data on the phone goes with it."
        }
        if upper.contains("INSTALL_FAILED_INSUFFICIENT_STORAGE") { return "The phone doesn't have room for it. Free some space, then install again." }
        if upper.contains("INSTALL_FAILED_ABORTED") || said.localizedCaseInsensitiveContains("user rejected") { return "The install was cancelled on the phone." }
        return "Not installed on the phone: \(said)"
    }
}

/// A test build's version, read from what the build tools leave behind.
public enum BuildVersion {
    /// From the `output-metadata.json` the Android Gradle plugin writes beside the APKs it makes: the element for
    /// `apk` (by file name), else the first.
    public static func fromOutputMetadata(_ data: Data, apk: String) -> (name: String?, code: String?)? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let elements = obj["elements"] as? [[String: Any]], !elements.isEmpty else { return nil }
        let e = elements.first { ($0["outputFile"] as? String) == apk } ?? elements[0]
        let name = (e["versionName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let code = (e["versionCode"] as? NSNumber).map { $0.stringValue } ?? (e["versionCode"] as? String)
        return name == nil && code == nil ? nil : (name, code)
    }

    /// From `aapt2 dump badging`: `package: name='x' versionCode='52' versionName='1.4.0' …`.
    public static func fromBadging(_ output: String) -> (name: String?, code: String?)? {
        guard let line = output.split(separator: "\n").first(where: { $0.hasPrefix("package:") }) else { return nil }
        func value(_ key: String) -> String? {
            guard let start = line.range(of: " \(key)='") else { return nil }
            let v = line[start.upperBound...].prefix { $0 != "'" }
            return v.isEmpty ? nil : String(v)
        }
        let name = value("versionName"), code = value("versionCode")
        return name == nil && code == nil ? nil : (name, code)
    }
}

public enum DeliveryFiles {
    public static let chunkSize = 256 * 1024

    public static func sha256(_ data: Data) -> String {
        Digest.sha256Hex(data)
    }

    /// The `file` frames for a download, per docs/remote-api.md.
    public static func frames(_ data: Data, delivery: String) -> [RemoteFrame] {
        let count = max(1, (data.count + chunkSize - 1) / chunkSize)
        return (0..<count).map { i in
            let start = data.startIndex + i * chunkSize
            let end = min(data.endIndex, start + chunkSize)
            return RemoteFrame(header: ["kind": "file", "delivery": .string(delivery), "seq": .number(Double(i)), "last": .bool(i == count - 1)],
                               payload: Data(data[start..<end]))
        }
    }

    /// A path a preview may ask for: inside its folder, no `..`.
    public static func safePath(_ path: String) -> String? {
        let clean = path.split(separator: "?").first.map(String.init) ?? path
        let parts = clean.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." }
        guard !parts.contains(".."), !parts.isEmpty else { return parts.isEmpty ? "index.html" : nil }
        return parts.joined(separator: "/")
    }

    public static func mime(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "html", "htm": return "text/html"
        case "css": return "text/css"
        case "js": return "text/javascript"
        case "json": return "application/json"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "svg": return "image/svg+xml"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "mp4": return "video/mp4"
        case "webm": return "video/webm"
        case "txt", "log": return "text/plain"
        default: return "application/octet-stream"
        }
    }

    /// The manifest an iPhone reads from an `itms-services` link.
    public static func installManifest(ipaURL: String, bundleID: String, version: String, title: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>items</key><array><dict>
        <key>assets</key><array><dict><key>kind</key><string>software-package</string><key>url</key><string>\(xml(ipaURL))</string></dict></array>
        <key>metadata</key><dict><key>bundle-identifier</key><string>\(xml(bundleID))</string><key>bundle-version</key><string>\(xml(version))</string>
        <key>kind</key><string>software</string><key>title</key><string>\(xml(title))</string></dict>
        </dict></array></dict></plist>
        """
    }

    public static func installLink(manifestURL: String) -> String {
        "itms-services://?action=download-manifest&url=" + (manifestURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=?"))) ?? manifestURL)
    }

    /// `xcodebuild -exportArchive` options for an ad hoc build or a TestFlight upload.
    public static func exportOptions(testflight: Bool) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>method</key><string>\(testflight ? "app-store-connect" : "release-testing")</string>
        <key>signingStyle</key><string>automatic</string>
        \(testflight ? "<key>destination</key><string>upload</string>" : "")
        </dict></plist>
        """
    }

    static func xml(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}

/// How a test run went, read from its output.
public struct TestRunSummary: Codable, Equatable, Sendable {
    public var passed: Int
    public var failed: Int
    /// The failing lines, and a few around the totals.
    public var lines: [String]
    public var exitCode: Int32

    public init(passed: Int, failed: Int, lines: [String], exitCode: Int32) {
        self.passed = passed
        self.failed = failed
        self.lines = lines
        self.exitCode = exitCode
    }

    public var ok: Bool { exitCode == 0 && failed == 0 }

    public var json: JSONValue {
        ["passed": .number(Double(passed)), "failed": .number(Double(failed)), "lines": .array(lines.map(JSONValue.string))]
    }

    /// Understands the totals of the common runners (Jest/Vitest, pytest, XCTest and swift-testing, Gradle, go,
    /// cargo, dotnet, PlatformIO); otherwise counts by the exit code.
    public static func parse(_ output: String, exitCode: Int32) -> TestRunSummary {
        var passed = 0, failed = 0
        func ints(_ pattern: String) -> [[Int]] {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
            return re.matches(in: output, range: NSRange(output.startIndex..., in: output)).map { m in
                (1..<m.numberOfRanges).compactMap { Range(m.range(at: $0), in: output).flatMap { Int(output[$0]) } }
            }
        }
        if let m = ints(#"Tests:\s+(?:(\d+) failed, )?(?:\d+ skipped, )?(\d+) passed"#).last, !m.isEmpty {
            if m.count == 2 { failed = m[0]; passed = m[1] } else { passed = m[0] }
        } else if let m = ints(#"Tests\s+(\d+) failed \| (\d+) passed"#).last, m.count == 2 {
            failed = m[0]; passed = m[1]
        } else if let m = ints(#"Tests\s+(\d+) passed"#).last, m.count == 1 {
            passed = m[0]
        } else if !ints(#"=+ .*?(\d+) passed"#).isEmpty || !ints(#"=+ .*?(\d+) failed"#).isEmpty {
            passed = ints(#"(\d+) passed"#).last?.first ?? 0
            failed = ints(#"(\d+) failed"#).last?.first ?? 0
        } else if let m = ints(#"Executed (\d+) tests?, with (\d+) failures?"#).last, m.count == 2 {
            passed = m[0] - m[1]; failed = m[1]
        } else if let m = ints(#"Test run with (\d+) tests?.*?passed"#).last, m.count == 1 {
            passed = m[0]
        } else if let m = ints(#"Test run with (\d+) tests?.*?failed"#).last, m.count == 1 {
            failed = ints(#"(\d+) issues?"#).last?.first ?? 1; passed = max(0, m[0] - failed)
        } else if let m = ints(#"(\d+) tests completed, (\d+) failed"#).last, m.count == 2 {
            passed = m[0] - m[1]; failed = m[1]
        } else if let m = ints(#"test result: \w+\. (\d+) passed; (\d+) failed"#).last, m.count == 2 {
            passed = m[0]; failed = m[1]
        } else if let m = ints(#"Passed!\s+-\s+Failed:\s+(\d+), Passed:\s+(\d+)"#).last, m.count == 2 {
            failed = m[0]; passed = m[1]
        } else if let m = ints(#"Failed!\s+-\s+Failed:\s+(\d+), Passed:\s+(\d+)"#).last, m.count == 2 {
            failed = m[0]; passed = m[1]
        } else {
            let lines = output.components(separatedBy: "\n")
            passed = lines.filter { $0.hasPrefix("ok ") || $0.hasPrefix("--- PASS") || $0.contains("[PASSED]") }.count
            failed = lines.filter { $0.hasPrefix("FAIL") || $0.hasPrefix("--- FAIL") || $0.contains("[FAILED]") }.count
        }
        if exitCode != 0, failed == 0 { failed = 1 }
        let failing = output.components(separatedBy: "\n")
            .filter { l in ["fail", "error", "✘", "assert"].contains { l.lowercased().contains($0) } }
            .map { String($0.trimmingCharacters(in: .whitespaces).prefix(240)) }
        return TestRunSummary(passed: max(0, passed), failed: failed, lines: Array(failing.prefix(30)), exitCode: exitCode)
    }
}
