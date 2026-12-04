import Foundation

/// Which Xcode scheme builds the app: a project lists a scheme for every package and library too.
public enum XcodeSchemes {
    /// The names of a project's targets that build an app, from its project.pbxproj.
    public static func appTargets(pbxproj: String) -> [String] {
        pbxproj.components(separatedBy: "isa = PBXNativeTarget;").dropFirst().compactMap { chunk in
            let block = chunk.components(separatedBy: "\n\t\t};").first ?? chunk
            guard block.contains("productType = \"com.apple.product-type.application\"") else { return nil }
            return value("name", in: block)
        }
    }

    /// The app's scheme: one named after an app target (the project's own name first, then the shortest, so
    /// `Contoso` before `Contoso Staging`), else one named after the project, else the first.
    public static func pick(_ schemes: [String], appTargets: [String], project: String?) -> String? {
        let apps = schemes.filter { appTargets.contains($0) }
        if let project, apps.contains(project) { return project }
        if let shortest = apps.min(by: { ($0.count, $0) < ($1.count, $1) }) { return shortest }
        if let project, schemes.contains(project) { return project }
        let named = schemes.filter { s in appTargets.contains { s.hasPrefix($0) } }
        return named.min(by: { ($0.count, $0) < ($1.count, $1) }) ?? schemes.first
    }

    /// The first error in a build log (xcodebuild, Gradle with Kotlin or Java, TypeScript, the shell), in one line.
    /// A compiler's or a test's own line beats Gradle's "Execution failed for task", which only names the task.
    public static func firstError(_ log: String) -> String? {
        let lines = log.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        func short(_ s: some StringProtocol) -> String { String(s.trimmingCharacters(in: .whitespaces).prefix(240)) }
        var gradle: String?
        if let i = lines.firstIndex(of: "* What went wrong:"), i + 1 < lines.count, !lines[i + 1].isEmpty {
            gradle = lines[i + 1]
            if i + 2 < lines.count, lines[i + 2].hasPrefix("> ") {
                let detail = lines[i + 2].dropFirst(2)
                if !detail.hasPrefix("A failure occurred while executing"), !detail.contains("See log for more details"),
                   !detail.contains("see the compiler error output") {
                    gradle = gradle.map { ($0.hasSuffix(".") ? String($0.dropLast()) : $0) + ": " + detail }
                }
            }
        }
        if let gradle, !gradle.hasPrefix("Execution failed for task") { return short(gradle) }
        if let k = lines.first(where: { $0.hasPrefix("e: ") }) { return short(kotlinError(String(k.dropFirst(3)))) }
        func shellError(_ l: String) -> Bool { l.contains("command not found") || l.contains("no such file or directory: ") }
        let ts = #"error TS\d+: "#
        if let line = lines.first(where: { $0.hasPrefix("error:") || $0.contains(": error:") || $0.range(of: ts, options: .regularExpression) != nil }) {
            if let r = line.range(of: ts, options: .regularExpression) { return short(line[r.upperBound...]) }
            return short(line.range(of: "error:").map { line[$0.upperBound...] } ?? line[...])
        }
        if let failed = lines.first(where: { $0.hasSuffix(" FAILED") && $0.contains(" > ") && !$0.hasPrefix(">") }) {
            return short(failed.dropLast(" FAILED".count) + " failed")
        }
        if let gradle { return short(gradle) }
        guard let line = lines.first(where: shellError) else { return nil }
        // `zsh:1: command not found: gradle` → `command not found: gradle`
        return short(line.range(of: #"^(zsh|bash|sh)(:[0-9]+)?: "#, options: .regularExpression).map { line[$0.upperBound...] } ?? line[...])
    }

    /// `file:///x/app/Foo.kt:12:5 Unresolved reference 'bar'.` (or the older `/x/Foo.kt: (12, 5): …`) →
    /// `Foo.kt:12:5: Unresolved reference 'bar'.`
    static func kotlinError(_ s: String) -> String {
        var text = s.hasPrefix("file://") ? String(s.dropFirst(7)) : s
        if let m = text.firstMatch(of: #/^(?:\S*/)?([^/\s:]+):(\d+):(\d+) (.*)$/#) {
            text = "\(m.1):\(m.2):\(m.3): \(m.4)"
        } else if let m = text.firstMatch(of: #/^(?:\S*/)?([^/\s:]+): \((\d+), (\d+)\): (.*)$/#) {
            text = "\(m.1):\(m.2):\(m.3): \(m.4)"
        }
        return text
    }

    static func value(_ key: String, in block: String) -> String? {
        guard let r = block.range(of: "\n\t\t\t\(key) = ") else { return nil }
        let rest = block[r.upperBound...]
        let raw = rest.prefix { $0 != ";" }
        return raw.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
    }
}
