import AppKit
import KBCore
import KBEngine
import SwiftUI
import WebKit

/// Where a previews window gets its files: this Mac's engine, or another Mindmill's through `preview.get`.
enum PreviewSource: Equatable {
    case local(id: String)
    case remote(mindmill: String, id: String)

    /// The window's value: `local|<id>` or `remote|<mindmill>|<id>`.
    var windowValue: String {
        switch self {
        case .local(let id): return "local|\(id)"
        case .remote(let m, let id): return "remote|\(m)|\(id)"
        }
    }

    init?(windowValue: String) {
        let parts = windowValue.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 2, parts[0] == "local" { self = .local(id: parts[1]) }
        else if parts.count == 3, parts[0] == "remote" { self = .remote(mindmill: parts[1], id: parts[2]) }
        else { return nil }
    }
}

extension AppModel {
    /// What opens a reply's previews on this Mac, when it has any.
    func previewOpener(_ s: WorkSession, _ item: ClaudeChat.Item) -> (() -> Void)? {
        guard let p = engine.choicePreviews(s, item) else { return nil }
        return { [weak self] in self?.openPreviews(.local(id: p.id)) }
    }

    func openPreviews(_ source: PreviewSource) {
        openWindowAction?("previews", source.windowValue)
    }

    /// One file of a previews folder.
    func previewFile(_ source: PreviewSource, path: String) async throws -> (data: Data, mime: String) {
        guard let safe = DeliveryFiles.safePath(path) else { throw ActionError("No such file.") }
        switch source {
        case .local(let id):
            let url = engine.previewFolder(id).appendingPathComponent(safe)
            return (try Data(contentsOf: url), DeliveryFiles.mime(safe))
        case .remote(let m, let id):
            guard let mindmill = links.mindmills[m] else { throw ActionError("That Mindmill isn't connected.") }
            let r = try await mindmill.call("preview.get", ["delivery": .string(id), "path": .string(safe)])
            guard let b64 = r["base64"]?.string, let data = Data(base64Encoded: b64) else { throw ActionError("No such file.") }
            return (data, r["mime"]?.string ?? DeliveryFiles.mime(safe))
        }
    }
}

/// Under a reply that asks the user to choose: what there is to look at, and a button to look.
struct ChoicePreviewsCard: View {
    let titles: [String]
    let open: () -> Void

    var body: some View {
        AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 200) {
            VStack(alignment: .leading, spacing: 6) {
                Label(titles.count == 1 ? "1 option to look at" : "\(titles.count) options to look at", systemImage: "photo.on.rectangle.angled")
                    .font(.callout.weight(.medium))
                ChipRow(spacing: 5) {
                    ForEach(Array(titles.enumerated()), id: \.offset) { _, t in Chip(text: t, color: .secondary) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: open) { Label("Review Options", systemImage: "rectangle.on.rectangle") }
                .buttonStyle(.borderedProminent)
                .help("Flip through the options and zoom in, in a window of their own")
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// The previews window: the slideshow page fills it (`ChoicePreview.slideshow`), its files served from where they are.
struct ChoicePreviewsWindow: View {
    @Environment(AppModel.self) private var model
    let value: String

    var body: some View {
        if let source = PreviewSource(windowValue: value) {
            PreviewWebView(source: source, model: model)
                .navigationTitle("Options")
        } else {
            ListEmptyState(title: "Options Closed", systemImage: "photo.on.rectangle.angled",
                           message: "Open them again from the session.")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

private struct PreviewWebView: NSViewRepresentable {
    let source: PreviewSource
    let model: AppModel

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(context.coordinator, forURLScheme: PreviewSchemeHandler.scheme)
        let view = WKWebView(frame: .zero, configuration: config)
        view.allowsMagnification = false
        view.setValue(false, forKey: "drawsBackground")
        if let url = URL(string: "\(PreviewSchemeHandler.scheme)://options/index.html") { view.load(URLRequest(url: url)) }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    func makeCoordinator() -> PreviewSchemeHandler { PreviewSchemeHandler(source: source, model: model) }
}

/// Serves `mindmill-preview://options/<path>` from the previews folder, here or on another Mindmill.
final class PreviewSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "mindmill-preview"
    let source: PreviewSource
    weak var model: AppModel?
    private var stopped = Set<ObjectIdentifier>()

    init(source: PreviewSource, model: AppModel) {
        self.source = source
        self.model = model
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let key = ObjectIdentifier(task)
        let path = String((task.request.url?.path ?? "/index.html").dropFirst())
        Task { @MainActor in
            guard let model else { return }
            do {
                let file = try await model.previewFile(source, path: path.removingPercentEncoding ?? path)
                guard !stopped.contains(key), let url = task.request.url else { return }
                task.didReceive(URLResponse(url: url, mimeType: file.mime, expectedContentLength: file.data.count, textEncodingName: nil))
                task.didReceive(file.data)
                task.didFinish()
            } catch {
                guard !stopped.contains(key) else { return }
                task.didFailWithError(error)
            }
            stopped.remove(key)
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        stopped.insert(ObjectIdentifier(task))
    }
}
