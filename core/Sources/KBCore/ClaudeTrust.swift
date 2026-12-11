import Foundation

/// Claude Code's folder trust, kept in `~/.claude.json` (`projects.<folder>.hasTrustDialogAccepted`). `claude --bg`
/// refuses a folder that isn't trusted; a session asks the user (`kb crew trust`) and the app trusts it on their yes,
/// as the trust prompt in a terminal would.
public enum ClaudeTrust {
    public static var configFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")
    }

    /// Trusted itself. A trusted folder above it doesn't count: `claude --bg` refuses a repository under a trusted
    /// home folder.
    public static func isTrusted(_ folder: String, config: URL = configFile) -> Bool {
        guard let projects = read(config)?["projects"] as? [String: Any] else { return false }
        let path = URL(fileURLWithPath: folder).standardizedFileURL.path
        return (projects[path] as? [String: Any])?["hasTrustDialogAccepted"] as? Bool == true
    }

    /// Marks the folders trusted, keeping everything else in the file. Read just before writing, and written in one
    /// step, since Claude Code writes the same file.
    public static func trust(_ folders: [String], config: URL = configFile) throws {
        var root = read(config) ?? [:]
        var projects = root["projects"] as? [String: Any] ?? [:]
        for f in folders {
            let path = URL(fileURLWithPath: f).standardizedFileURL.path
            var p = projects[path] as? [String: Any] ?? [:]
            p["hasTrustDialogAccepted"] = true
            projects[path] = p
        }
        root["projects"] = projects
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: config, options: .atomic)
    }

    static func read(_ config: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: config) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

/// A session asks the user to trust folders in Claude Code: shown with a Trust button until answered.
public struct TrustAsk: Codable, Equatable, Sendable {
    public var folders: [String]
    public var why: String

    public init(folders: [String], why: String = "") {
        self.folders = folders
        self.why = why
    }
}
