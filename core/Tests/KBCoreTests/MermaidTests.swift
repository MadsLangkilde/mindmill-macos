import Foundation
import Testing
@testable import KBCore

@Suite struct MermaidTests {
    private let doc = "# Arch\n\n```mermaid\nflowchart LR\n  A --> B\n```\n\nText\n\n```kotlin\nval x = 1\n```\n\n```mermaid\nsequenceDiagram\n  A->>B: hi\n```\n"

    @Test func rendersDiagramsWithEditLinks() {
        let html = MarkdownRenderer(diagramLinks: true).render(doc)
        #expect(html.contains("<pre class=\"mermaid\">flowchart LR\n  A --&gt; B</pre><div class=\"diagram-edit\"><a href=\"kb://diagram?index=0\">"))
        #expect(html.contains("kb://diagram?index=1"))
        #expect(html.contains("language-kotlin"))
        #expect(MarkdownRenderer.page(body: html).contains(MarkdownRenderer.mermaidScript))
        #expect(!MarkdownRenderer.page(body: "<p>x</p>").contains(MarkdownRenderer.mermaidScript))
        #expect(!MarkdownRenderer().render(doc).contains("diagram-edit"))
    }

    @Test func diagramsOpenLargerAndZoom() {
        let html = MarkdownRenderer(diagramLinks: true, zoomLinks: true).render(doc)
        #expect(html.contains("<a class=\"diagram-zoom\" href=\"kb://zoom?index=0\" title=\"Open larger\"><pre class=\"mermaid\">"))
        #expect(html.contains("kb://zoom?index=1\">Open larger</a> · <a href=\"kb://diagram?index=1\">Edit diagram</a>"))
        #expect(MarkdownRenderer.zoomIndex("kb://zoom?index=1") == 1)
        #expect(MarkdownRenderer.zoomIndex("kb://diagram?index=1") == nil)
        #expect(!MarkdownRenderer(diagramLinks: true).render(doc).contains("kb://zoom"))

        let page = DiagramViewer.page(source: "flowchart LR\n  A --> B<script>", theme: "dark")
        #expect(page.contains("flowchart LR\n  A --&gt; B&lt;script&gt;"))
        #expect(page.contains("var forced = 'dark'") && page.contains("'full' === 'thumb'"))
        #expect(!page.contains("{{"))
        #expect(page.contains(MarkdownRenderer.mermaidScript))
        #expect(DiagramViewer.page(source: "x", mode: .thumb).contains("'thumb' === 'thumb'"))
    }

    @Test func replacesOrAppendsADiagram() {
        #expect(MermaidBlocks.find(in: doc).map(\.source) == ["flowchart LR\n  A --> B", "sequenceDiagram\n  A->>B: hi"])
        let edited = MermaidBlocks.replacing(1, with: "sequenceDiagram\n  A->>C: yo\n", in: doc)
        #expect(MermaidBlocks.find(in: edited).map(\.source) == ["flowchart LR\n  A --> B", "sequenceDiagram\n  A->>C: yo"])
        #expect(edited.contains("val x = 1"))
        let added = MermaidBlocks.replacing(5, with: "graph TD\n  X", in: "# T\n")
        #expect(added == "# T\n\n```mermaid\ngraph TD\n  X\n```\n")
    }
}
