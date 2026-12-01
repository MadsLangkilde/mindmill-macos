import Foundation

/// A Mermaid diagram somewhere in a scope's architecture: an architecture note or a project doc.
public struct ArchitectureDiagram: Identifiable, Equatable, Sendable {
    public enum Origin: Equatable, Hashable, Sendable {
        case entry(EntryID)
        /// A project doc, by its repository-relative path.
        case doc(String)
    }

    public var origin: Origin
    /// The note's or doc's title.
    public var title: String
    /// Which diagram in its text (as `MermaidBlocks` numbers them).
    public var index: Int
    public var source: String

    public var id: String {
        switch origin {
        case .entry(let e): "entry:\(e.rawValue)#\(index)"
        case .doc(let p): "doc:\(p)#\(index)"
        }
    }

    /// What kind of diagram it is, in words.
    public var kind: String { Self.kind(of: source) }

    public static func kind(of source: String) -> String {
        let first = source.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("%%") && $0 != "---" } ?? ""
        let word = first.split(separator: " ").first.map(String.init)?.lowercased() ?? ""
        switch word {
        case "flowchart", "graph": return "Flowchart"
        case "sequencediagram": return "Sequence"
        case "classdiagram", "classdiagram-v2": return "Class"
        case "statediagram", "statediagram-v2": return "State"
        case "erdiagram": return "Entities"
        case "architecture-beta": return "Architecture"
        case "c4context", "c4container", "c4component", "c4dynamic", "c4deployment": return "C4"
        case "block-beta": return "Block"
        case "mindmap": return "Mind map"
        case "timeline": return "Timeline"
        case "gantt": return "Gantt"
        case "journey": return "Journey"
        case "gitgraph": return "Git graph"
        case "pie": return "Pie"
        default: return "Diagram"
        }
    }

    /// Every diagram in the scope's architecture notes, then its docs, in order.
    public static func gather(entries: [KBEntry], docs: [(path: String, title: String, text: String)]) -> [ArchitectureDiagram] {
        var out: [ArchitectureDiagram] = []
        for e in entries where e.section == .architecture {
            for (i, b) in MermaidBlocks.find(in: e.body).enumerated() {
                out.append(.init(origin: .entry(e.id), title: e.title, index: i, source: b.source))
            }
        }
        for d in docs {
            for (i, b) in MermaidBlocks.find(in: d.text).enumerated() {
                out.append(.init(origin: .doc(d.path), title: d.title, index: i, source: b.source))
            }
        }
        return out
    }
}

/// A saved link to a Claude artifact: an architecture note with `kind: artifact` and `url` (`kb artifact add`).
public enum ArtifactLink {
    public static let hosts: Set<String> = ["claude.ai", "www.claude.ai", "claude.site"]

    /// Whether `url` is a Claude artifact link, as `kb artifact add` accepts it.
    public static func isArtifact(_ url: String) -> Bool {
        guard let u = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)), u.scheme == "https",
              let host = u.host?.lowercased(), hosts.contains(host) else { return false }
        return host == "claude.site" || u.path.contains("artifact")
    }
}

extension KBEntry {
    /// The Claude artifact this architecture note links to.
    public var artifactURL: URL? {
        guard section == .architecture, frontmatter.string("kind") == "artifact",
              let raw = frontmatter.string("url"), ArtifactLink.isArtifact(raw) else { return nil }
        return URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
