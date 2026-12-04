import AppKit
import KBCore
import SwiftUI
import WebKit

/// A diagram opened large in its own window: what it shows and where it came from.
struct ZoomedDiagram: Equatable {
    var title: String
    var source: String
}

extension AppModel {
    /// Opens [source] in a window of its own, to zoom and move around.
    func openDiagram(title: String, source: String) {
        let id = UUID().uuidString
        zoomedDiagrams[id] = ZoomedDiagram(title: title, source: source)
        openWindowAction?("diagram", id)
    }

    /// Opens the [index]th Mermaid diagram in [markdown].
    func openDiagram(in markdown: String, index: Int, title: String) {
        let blocks = MermaidBlocks.find(in: markdown)
        guard blocks.indices.contains(index) else { return }
        openDiagram(title: blocks.count > 1 ? "\(title) · diagram \(index + 1)" : title, source: blocks[index].source)
    }
}

/// The diagram window: the whole window is the diagram, with zoom buttons above it (`DiagramViewer`).
struct DiagramWindow: View {
    @Environment(AppModel.self) private var model
    let windowID: String

    var body: some View {
        if let d = model.zoomedDiagrams[windowID] {
            DiagramWebView(html: DiagramViewer.page(source: d.source))
                .navigationTitle(d.title)
        } else {
            ListEmptyState(title: "Diagram Closed", systemImage: "point.3.connected.trianglepath.dotted",
                           message: "Open the diagram again from Architecture.")
        }
    }
}

/// The viewer page; the page does its own zooming, so the web view's magnification stays off.
private struct DiagramWebView: NSViewRepresentable {
    let html: String

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view.stopAutomaticInsets()
        view.allowsMagnification = false
        view.setValue(false, forKey: "drawsBackground")
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        if context.coordinator.lastHTML != html {
            context.coordinator.lastHTML = html
            view.loadHTMLString(html, baseURL: nil)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator { var lastHTML: String? }
}
