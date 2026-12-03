import AppKit
import KBCore
import KBEngine
import SwiftUI

extension AppModel {
    /// Every diagram in a scope's architecture notes and project docs.
    func architectureDiagrams(_ scope: String) -> [ArchitectureDiagram] {
        ArchitectureDiagram.gather(entries: index.entries(project: scope, section: .architecture), docs: docTexts[scope] ?? [])
    }

    /// Reads the project docs' text for the gallery (the draft where there is one).
    func loadDocTexts(_ scope: String) {
        guard let list = projectDocs[scope] else {
            loadProjectDocs(scope)
            return
        }
        let docs = list.docs.filter { $0.path.lowercased().hasSuffix(".md") }
        Task.detached {
            let texts = docs.compactMap { d -> (path: String, title: String, text: String)? in
                guard let t = try? String(contentsOfFile: d.file, encoding: .utf8), t.contains("```mermaid") else { return nil }
                return (d.path, d.title, t)
            }
            await MainActor.run { self.docTexts[scope] = texts }
        }
    }

    /// Opens the editor on a gathered diagram and saves the result where it lives.
    func editDiagram(_ d: ArchitectureDiagram, scope: String) {
        diagramRequest = DiagramRequest(title: "Edit Diagram", source: d.source, project: scope) { [weak self] source in
            guard let self else { return }
            switch d.origin {
            case .entry(let id):
                guard var doc = try? KBStore.load(id, root: self.rootURL) else { return }
                doc.body = MermaidBlocks.replacing(d.index, with: source, in: doc.body)
                _ = try? KBStore.save(&doc, root: self.rootURL)
                self.reload()
            case .doc(let path):
                guard let text = self.docTexts[scope]?.first(where: { $0.path == path })?.text else { return }
                self.saveDocDraft(scope, path, MermaidBlocks.replacing(d.index, with: source, in: text))
                self.loadDocTexts(scope)
            }
        }
    }

    /// Draws a new diagram and keeps it as an architecture note of its own.
    func newArchitectureDiagram(_ scope: String) {
        diagramRequest = DiagramRequest(title: "New Diagram", source: MermaidBlocks.templates.first { $0.name == "Architecture" }?.source
                                            ?? MermaidBlocks.templates[0].source, project: scope) { [weak self] source in
            guard let self else { return }
            let kind = ArchitectureDiagram.kind(of: source)
            Task {
                do {
                    let id = try await self.engine.createEntry(scope: scope, section: "architecture", title: "\(kind) diagram",
                                                               summary: nil, tags: [], fields: [:],
                                                               body: "```mermaid\n\(source.trimmingCharacters(in: .newlines))\n```\n")
                    self.reload()
                    self.architectureTab = .diagrams
                    self.selectedDiagram = "entry:\(id)#0"
                    self.notice = "Saved as the architecture note “\(kind) diagram”. Rename it under Notes."
                } catch {
                    self.notice = "Couldn't save the diagram: \(error.localizedDescription)"
                }
            }
        }
    }

    /// Saved Claude artifact links of a scope, newest first.
    func artifactLinks(_ scope: String) -> [KBEntry] {
        index.entries(project: scope, section: .architecture).filter { $0.artifactURL != nil }
    }

    func saveArtifactLink(scope: String, title: String, url: String, summary: String) async throws {
        var args = ["artifact", "add", "--project", scope, "--cross-project", "--title", title, "--url", url]
        if !summary.isEmpty { args += ["--summary", summary] }
        _ = try await cli.run(args)
        reload()
    }
}

// MARK: - Diagrams

/// Architecture → Diagrams: every Mermaid diagram in the scope's architecture notes and docs.
struct DiagramGalleryList: View {
    @Environment(AppModel.self) private var model
    let project: KBProject

    var body: some View {
        @Bindable var model = model
        let diagrams = model.architectureDiagrams(project.id)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("\(diagrams.count) diagram\(diagrams.count == 1 ? "" : "s")").font(.headline)
                Spacer()
                Button { model.newArchitectureDiagram(project.id) } label: { Label("New Diagram", systemImage: "plus") }
                    .fixedSize()
                    .help("Draw an architecture, C4, sequence or other Mermaid diagram, by hand or with \(Brain.name)")
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            Divider().padding(.top, 6)
            if diagrams.isEmpty {
                ListEmptyState(title: "No Diagrams Yet", systemImage: "point.3.connected.trianglepath.dotted",
                               message: "Diagrams in architecture notes and project docs show here. Draw one to keep it as a note.") {
                    Button("New Diagram…") { model.newArchitectureDiagram(project.id) }
                }
            } else {
                List(selection: $model.selectedDiagram) {
                    ForEach(diagrams) { d in
                        HStack(spacing: 8) {
                            Image(systemName: icon(d.kind)).foregroundStyle(.purple).frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(d.title).lineLimit(2)
                                Text(d.kind + (d.index > 0 ? " · diagram \(d.index + 1)" : "") + (isDoc(d) ? " · project doc" : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .tag(d.id)
                    }
                }
            }
        }
        .onAppear { model.loadDocTexts(project.id) }
        .onChange(of: model.projectDocs[project.id]) { model.loadDocTexts(project.id) }
    }

    private func isDoc(_ d: ArchitectureDiagram) -> Bool { if case .doc = d.origin { return true } else { return false } }

    private func icon(_ kind: String) -> String {
        switch kind {
        case "Architecture", "C4", "Block": "square.stack.3d.up"
        case "Sequence": "arrow.left.arrow.right"
        case "Entities", "Class": "tablecells"
        case "Mind map": "brain"
        case "Timeline", "Gantt": "calendar"
        default: "point.3.connected.trianglepath.dotted"
        }
    }
}

/// The selected diagram, large, with where it lives and Edit.
struct DiagramDetail: View {
    @Environment(AppModel.self) private var model
    let scope: String
    @State private var height: CGFloat = 300

    var body: some View {
        if let d = model.architectureDiagrams(scope).first(where: { $0.id == model.selectedDiagram }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    AdaptiveCardLayout(minInfoWidth: 220) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.title).font(.title2.weight(.semibold))
                            Text(d.kind).foregroundStyle(.secondary)
                        }
                        ChipRow(spacing: 6) {
                            Button("Open Larger") { model.openDiagram(title: d.title, source: d.source) }
                                .help("Open it in its own window to zoom and move around")
                            Button("Edit Diagram…") { model.editDiagram(d, scope: scope) }
                            Button(isDoc(d) ? "Open Doc" : "Open Note") { open(d) }
                        }
                    }
                    MarkdownWebView(html: MarkdownRenderer.page(body: MarkdownRenderer(zoomLinks: true).render("```mermaid\n\(d.source)\n```")),
                                    baseURL: nil, onLink: { url in
                                        if MarkdownRenderer.zoomIndex(url) != nil { model.openDiagram(title: d.title, source: d.source) }
                                    }, contentHeight: $height)
                        .frame(height: max(height, 120))
                }
                .padding(20)
            }
            .id(d.id + d.source)
        } else {
            ListEmptyState(title: "No Diagram Selected", systemImage: "point.3.connected.trianglepath.dotted",
                           message: "Pick a diagram, or draw a new one.")
        }
    }

    private func isDoc(_ d: ArchitectureDiagram) -> Bool { if case .doc = d.origin { return true } else { return false } }

    private func open(_ d: ArchitectureDiagram) {
        switch d.origin {
        case .entry(let id):
            model.architectureTab = .notes
            model.selectEntry(id)
        case .doc(let path):
            model.architectureTab = .docs
            model.selectedProjectDoc = path
        }
    }
}

// MARK: - Claude artifacts

/// Architecture → Artifacts (Claude only): saved links to Claude artifacts about the architecture.
struct ArtifactLinksList: View {
    @Environment(AppModel.self) private var model
    let project: KBProject
    @State private var adding = false

    var body: some View {
        let links = model.artifactLinks(project.id)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("\(links.count) artifact\(links.count == 1 ? "" : "s")").font(.headline)
                Spacer()
                Button { adding = true } label: { Label("Add Link", systemImage: "plus") }.fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            Divider().padding(.top, 6)
            if links.isEmpty {
                ListEmptyState(title: "No Artifacts Saved", systemImage: "link",
                               message: "Keep links to Claude artifacts about the architecture: pages, diagrams and designs. \(Brain.name) also offers to save the ones it makes, and reads them when they matter.") {
                    Button("Add Link…") { adding = true }
                }
            } else {
                List(selection: Binding(get: { model.selectedEntryID }, set: { model.selectEntry($0) })) {
                    ForEach(links) { e in
                        AdaptiveCardLayout(minInfoWidth: 160) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(e.title).lineLimit(2)
                                if !e.summary.isEmpty { Text(e.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                            }
                            Button("Open") { if let u = e.artifactURL { NSWorkspace.shared.open(u) } }
                                .help(e.artifactURL?.absoluteString ?? "")
                        }
                        .tag(e.id)
                    }
                }
            }
        }
        .sheet(isPresented: $adding) { AddArtifactSheet(scope: project.id) }
    }
}

struct AddArtifactSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let scope: String
    @State private var url = ""
    @State private var title = ""
    @State private var summary = ""
    @State private var problem: String?
    @State private var saving = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Link", text: $url, prompt: Text("https://claude.ai/…/artifact/…"))
                if !url.isEmpty && !ArtifactLink.isArtifact(url) {
                    Text("That isn't a Claude artifact link.").foregroundStyle(.orange)
                }
                TextField("Title", text: $title)
                TextField("What it shows (optional)", text: $summary)
                if let problem { Text(problem).foregroundStyle(.orange) }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || !ArtifactLink.isArtifact(url) || title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(14)
        }
        .frame(minWidth: 360, idealWidth: 460)
    }

    private func save() {
        saving = true
        Task {
            do {
                try await model.saveArtifactLink(scope: scope, title: title, url: url, summary: summary)
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
            saving = false
        }
    }
}

/// On an architecture note that links a Claude artifact: open it.
struct ArtifactBanner: View {
    let doc: EntryDocument

    var body: some View {
        if doc.id.section == .architecture, doc.frontmatter.string("kind") == "artifact",
           let raw = doc.frontmatter.string("url"), ArtifactLink.isArtifact(raw), let url = URL(string: raw) {
            AdaptiveCardLayout(spacing: 10, stackedSpacing: 6, minInfoWidth: 200) {
                Image(systemName: "link").foregroundStyle(Color.accentColor)
                Text(raw).font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Open Artifact") { NSWorkspace.shared.open(url) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.accentColor.opacity(0.08))
            .overlay(alignment: .bottom) { Divider() }
        }
    }
}
