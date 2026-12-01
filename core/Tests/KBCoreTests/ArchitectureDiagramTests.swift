import Foundation
import Testing
@testable import KBCore

@Suite struct ArchitectureDiagramTests {
    @Test func namesTheKindOfDiagram() {
        #expect(ArchitectureDiagram.kind(of: "architecture-beta\n  service a(server)[A]") == "Architecture")
        #expect(ArchitectureDiagram.kind(of: "%% note\n\ngraph TD\n A-->B") == "Flowchart")
        #expect(ArchitectureDiagram.kind(of: "C4Context\n Person(u, \"U\")") == "C4")
        #expect(ArchitectureDiagram.kind(of: "something") == "Diagram")
    }

    @Test func gathersDiagramsFromNotesAndDocs() {
        let doc = (path: "docs/arch.md", title: "Arch", text: "# A\n```mermaid\nflowchart LR\n A-->B\n```\n```mermaid\nmindmap\n root\n```\n")
        let found = ArchitectureDiagram.gather(entries: [], docs: [doc])
        #expect(found.map(\.kind) == ["Flowchart", "Mind map"])
        #expect(found.map(\.index) == [0, 1])
        #expect(found[1].id == "doc:docs/arch.md#1")
    }

    @Test func onlyClaudeArtifactLinksCount() {
        #expect(ArtifactLink.isArtifact("https://claude.ai/code/artifact/abc"))
        #expect(ArtifactLink.isArtifact("https://claude.ai/public/artifacts/abc"))
        #expect(ArtifactLink.isArtifact("https://claude.site/artifacts/abc"))
        #expect(!ArtifactLink.isArtifact("https://claude.ai/chat/abc"))
        #expect(!ArtifactLink.isArtifact("http://claude.ai/artifact/abc"))
        #expect(!ArtifactLink.isArtifact("https://example.com/artifact/abc"))
    }

    @Test func theNewDiagramKindsHaveTemplates() {
        let kinds = Set(MermaidBlocks.templates.map { ArchitectureDiagram.kind(of: $0.source) })
        #expect(kinds.isSuperset(of: ["Architecture", "C4", "Block", "Mind map", "Timeline", "Sequence"]))
        #expect(MarkdownRenderer.mermaidScript.contains("mermaid@11"))
    }
}
