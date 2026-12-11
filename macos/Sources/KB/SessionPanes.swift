import AppKit
import KBCore
import KBEngine
import Observation
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// A session being dragged: onto a pane to place it there, or out of the window for a window of its own.
    static let mindmillSession = UTType(exportedAs: "dk.langkilde.kb.session")
}

extension NSItemProvider {
    /// What dragging a session carries: only its id, under Mindmill's own type, so a text field never takes it.
    static func session(_ id: String) -> NSItemProvider {
        let p = NSItemProvider()
        p.registerDataRepresentation(forTypeIdentifier: UTType.mindmillSession.identifier, visibility: .ownProcess) { done in
            done(Data(id.utf8), nil)
            return nil
        }
        return p
    }
}

/// Where a dragged session goes on a pane: beside it, above or below it, or in its place.
enum PaneDrop: Equatable {
    case leading, trailing, top, bottom, replace

    /// The zone under `point` in a pane of `size`: a band along each edge, the middle replaces.
    static func at(_ point: CGPoint, in size: CGSize) -> PaneDrop {
        guard size.width > 0, size.height > 0 else { return .replace }
        let x = point.x / size.width, y = point.y / size.height
        let edges: [(PaneDrop, CGFloat)] = [(.leading, x), (.trailing, 1 - x), (.top, y), (.bottom, 1 - y)]
        let nearest = edges.min { $0.1 < $1.1 }!
        return nearest.1 < 0.28 ? nearest.0 : .replace
    }
}

/// How Build or Plan shows its sessions: panes in rows (top to bottom), each row's panes side by side, so two can sit
/// next to each other with one below. One pane is the main one: picking in the sidebar shows there, and clicking
/// in another pane makes that the main one. Sessions can also have windows of their own. Build and Plan each keep
/// their own layout.
@MainActor
@Observable
final class PaneLayout {
    struct Pane: Identifiable, Equatable {
        let id: UUID
        /// What it shows: a session id, or in Build a sidebar tag (a factory, Test, a pull request); nil is the
        /// overview in Build and the start page in Plan.
        var item: String?
        init(id: UUID = UUID(), item: String?) {
            self.id = id
            self.item = item
        }
    }

    struct Pulse: Equatable {
        var id: String
        var token = UUID()
    }

    private let key: String
    private(set) var rows: [[Pane]]
    private(set) var active: UUID
    /// Sessions open in windows of their own.
    private(set) var windows: Set<String> = []
    private(set) var pulse: Pulse?
    /// A session no pane or window shows any more: the host drops it if nothing was written in it.
    @ObservationIgnored var onLeave: (String) -> Void = { _ in }
    /// A session in a window of its own was put in a pane: the host closes its window.
    @ObservationIgnored var closeWindow: (String) -> Void = { _ in }

    init(key: String) {
        self.key = key
        let saved = (UserDefaults.standard.array(forKey: key) as? [[String]]) ?? []
        var rows = saved.map { $0.map { Pane(item: $0.isEmpty ? nil : $0) } }.filter { !$0.isEmpty }
        if rows.isEmpty { rows = [[Pane(item: nil)]] }
        self.rows = rows
        let index = UserDefaults.standard.integer(forKey: key + ".active")
        let all = rows.flatMap { $0 }
        active = all.indices.contains(index) ? all[index].id : all[0].id
    }

    var panes: [Pane] { rows.flatMap { $0 } }
    var isSplit: Bool { panes.count > 1 }
    var activeItem: String? { panes.first { $0.id == active }?.item }

    func pane(showing item: String) -> Pane? { panes.first { $0.item == item } }
    func shows(_ item: String) -> Bool { pane(showing: item) != nil || windows.contains(item) }

    /// The sidebar's pick. One a pane shows already becomes the main one (and pulses so it can be found); one in a
    /// window comes to the front; anything else replaces what the main pane showed.
    func picked(_ item: String?, openWindow: (String) -> Void) {
        if let item, let p = pane(showing: item) {
            if p.id != active {
                active = p.id
                saveActive()
                pulse = Pulse(id: item)
            }
            return
        }
        if let item, windows.contains(item) {
            openWindow(item)
            pulse = Pulse(id: item)
            return
        }
        if item == nil, let p = panes.first(where: { $0.item == nil }) {
            active = p.id
            saveActive()
            return
        }
        set(active, to: item)
    }

    /// A click in a pane: it becomes the main one. Returns what it shows, for the sidebar.
    @discardableResult
    func activate(_ id: UUID) -> String?? {
        guard id != active, let p = panes.first(where: { $0.id == id }) else { return nil }
        active = id
        saveActive()
        return .some(p.item)
    }

    /// A session dropped on a pane: beside it, above or below it, or in its place. A session already in a pane moves.
    /// Dropped beside, the pane it was dropped on stays the main one, so the next pick goes there; dropped on the edge
    /// of its own pane, it moves to that side and an empty pane takes the other, for the next pick.
    func drop(_ item: String, on target: UUID, _ where: PaneDrop) {
        if windows.contains(item) {
            windows.remove(item)
            closeWindow(item)
        }
        if let from = pane(showing: item) {
            if from.id == target {
                guard `where` != .replace, let (r, c) = position(target) else { return }
                let fresh = Pane(item: nil)
                switch `where` {
                case .leading: rows[r].insert(fresh, at: c + 1)
                case .trailing: rows[r].insert(fresh, at: c)
                case .top: rows.insert([fresh], at: r + 1)
                case .bottom: rows.insert([fresh], at: r)
                case .replace: return
                }
                active = fresh.id
                save()
                return
            }
            if `where` == .replace {
                let old = panes.first { $0.id == target }?.item
                remove(from.id)
                set(target, to: item, leaving: old)
                return
            }
            remove(from.id)
        }
        guard let (r, c) = position(target) else { return }
        let pane = Pane(item: item)
        switch `where` {
        case .replace:
            set(target, to: item)
            return
        case .leading: rows[r].insert(pane, at: c)
        case .trailing: rows[r].insert(pane, at: c + 1)
        case .top: rows.insert([pane], at: r)
        case .bottom: rows.insert([pane], at: r + 1)
        }
        active = target
        save()
    }

    /// A session in a window of its own comes back to the main pane; the host closes the window.
    func reclaim(_ item: String) {
        windows.remove(item)
        if let p = pane(showing: item) {
            active = p.id
            saveActive()
        } else {
            set(active, to: item)
        }
    }

    /// Closes a pane; what it showed goes on in the sidebar.
    func close(_ id: UUID) {
        guard isSplit, let item = panes.first(where: { $0.id == id })?.item else {
            if isSplit { remove(id); save() }
            return
        }
        remove(id)
        save()
        leave(item)
    }

    fileprivate func pulseItem(_ id: String) { pulse = Pulse(id: id) }

    func windowOpened(_ id: String) {
        windows.insert(id)
        if let p = pane(showing: id) {
            if isSplit { remove(p.id) } else { replace(p.id, with: nil) }
            save()
        }
    }

    func windowClosed(_ id: String) {
        windows.remove(id)
        leave(id)
    }

    /// Panes left from last time whose item is gone (a session deleted, or never saved) close.
    func prune(keeping valid: (String) -> Bool) {
        for p in panes { if let item = p.item, !valid(item) { forget(item) } }
    }

    /// On showing the panes: the sidebar's pick goes to the main pane, or with none, the sidebar takes what the
    /// main pane shows. Returns what the sidebar should pick.
    func appeared(selection: String?, openWindow: (String) -> Void) -> String? {
        if selection == nil { return activeItem }
        picked(selection, openWindow: openWindow)
        return selection
    }

    /// A pane whose session is gone shows nothing in its place.
    func forget(_ item: String) {
        guard let p = pane(showing: item) else { return }
        if isSplit { remove(p.id) } else { replace(p.id, with: nil) }
        save()
    }

    // MARK: Private

    private func set(_ id: UUID, to item: String?, leaving old: String?? = nil) {
        let was: String? = old ?? panes.first { $0.id == id }?.item
        replace(id, with: item)
        active = id
        save()
        if let was, was != item { leave(was) }
    }

    private func replace(_ id: UUID, with item: String?) {
        guard let (r, c) = position(id) else { return }
        rows[r][c].item = item
    }

    private func remove(_ id: UUID) {
        guard let (r, c) = position(id) else { return }
        rows[r].remove(at: c)
        if rows[r].isEmpty { rows.remove(at: r) }
        if rows.isEmpty { rows = [[Pane(item: nil)]] }
        if !panes.contains(where: { $0.id == active }) { active = panes[0].id }
    }

    private func position(_ id: UUID) -> (Int, Int)? {
        for (r, row) in rows.enumerated() {
            if let c = row.firstIndex(where: { $0.id == id }) { return (r, c) }
        }
        return nil
    }

    private func leave(_ item: String) {
        if !shows(item) { onLeave(item) }
    }

    private func save() {
        UserDefaults.standard.set(rows.map { $0.map { $0.item ?? "" } }, forKey: key)
        saveActive()
    }

    private func saveActive() {
        UserDefaults.standard.set(panes.firstIndex { $0.id == active } ?? 0, forKey: key + ".active")
    }
}

extension AppModel {
    func openSessionWindow(_ id: String) { openWindowAction?("session", id) }

    func layout(_ mode: AppMode) -> PaneLayout { mode == .build ? buildLayout : planLayout }

    /// The layout a session's window belongs to.
    func windowLayout(_ id: String) -> PaneLayout { layout(session(id)?.space == .plan ? .plan : .build) }

    func inWindow(_ id: String) -> Bool { windowLayout(id).windows.contains(id) }

    /// Brings a session's window to the front, back on screen if it was off it, and shakes it so it can be seen.
    func findSessionWindow(_ id: String) {
        guard let w = sessionWindows[id]?.window else { return openSessionWindow(id) }
        if w.isMiniaturized { w.deminiaturize(nil) }
        if let screen = NSScreen.main, !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(w.frame) }) {
            w.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - w.frame.width / 2, y: screen.visibleFrame.midY - w.frame.height / 2))
        }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        WindowShake.shake(w)
        windowLayout(id).pulseNow(id)
    }

    /// Closes a session's own window and shows the session in the main pane again.
    func bringWindowBack(_ id: String) {
        let space = session(id)?.space
        windowLayout(id).reclaim(id)
        windowLayout(id).closeWindow(id)
        if space == .plan { selectedSessionID = id } else { buildSelection = id }
    }
}

final class WeakWindow {
    weak var window: NSWindow?
    init(_ w: NSWindow?) { window = w }
}

enum WindowShake {
    /// A short side-to-side shake, like a refused password.
    static func shake(_ w: NSWindow) {
        let f = w.frame
        let a = CAKeyframeAnimation()
        let path = CGMutablePath()
        path.move(to: f.origin)
        for _ in 0..<4 {
            path.addLine(to: CGPoint(x: f.minX - 14, y: f.minY))
            path.addLine(to: CGPoint(x: f.minX + 14, y: f.minY))
        }
        path.addLine(to: f.origin)
        a.path = path
        a.duration = 0.45
        w.animations = ["frameOrigin": a]
        w.animator().setFrameOrigin(f.origin)
    }
}

extension PaneLayout {
    func pulseNow(_ id: String) { pulseItem(id) }
}

// MARK: The panes

/// A layout's panes in their rows, each resizable against its neighbours; one pane alone shows just its content.
struct PaneGrid<Content: View>: View {
    @Environment(AppModel.self) private var model
    let layout: PaneLayout
    /// Called when a click makes another pane the main one, with what it shows.
    let activated: (String?) -> Void
    @ViewBuilder let content: (PaneLayout.Pane) -> Content

    var body: some View {
        if layout.rows.count == 1 {
            row(layout.rows[0])
        } else {
            VSplitView {
                ForEach(Array(layout.rows.enumerated()), id: \.offset) { _, r in
                    row(r).frame(minHeight: 220, maxHeight: .infinity)
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ panes: [PaneLayout.Pane]) -> some View {
        if panes.count == 1 {
            cell(panes[0])
        } else {
            HSplitView {
                ForEach(panes) { p in cell(p).frame(minWidth: BuildView.minSessionWidth, maxWidth: .infinity, maxHeight: .infinity) }
            }
        }
    }

    private func cell(_ p: PaneLayout.Pane) -> some View {
        PaneCell(layout: layout, pane: p, activated: activated) { content(p) }
    }
}

/// One pane: its bar when there are several (a grip to drag it by, its title, a window button and a clear close
/// button), what it shows, and the zones a dragged session can be dropped on.
private struct PaneCell<Content: View>: View {
    @Environment(AppModel.self) private var model
    let layout: PaneLayout
    let pane: PaneLayout.Pane
    let activated: (String?) -> Void
    @ViewBuilder let content: () -> Content
    @State private var target: PaneDrop?
    @State private var size: CGSize = .zero

    var body: some View {
        let isActive = layout.active == pane.id
        VStack(spacing: 0) {
            if layout.isSplit {
                PaneBar(layout: layout, pane: pane, active: isActive)
                Divider()
            }
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(PaneClickReporter { if let item = layout.activate(pane.id) { activated(item) } })
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .overlay { dropZone }
        .onDrop(of: [.mindmillSession], delegate: PaneDropDelegate(layout: layout, pane: pane.id, size: size, target: $target) {
            model.session($0) != nil
        })
        .pulsingBorder(pane.item ?? "")
    }

    @ViewBuilder
    private var dropZone: some View {
        if let target {
            GeometryReader { g in
                let w = g.size.width, h = g.size.height
                let r: CGRect = switch target {
                case .leading: CGRect(x: 0, y: 0, width: w / 2, height: h)
                case .trailing: CGRect(x: w / 2, y: 0, width: w / 2, height: h)
                case .top: CGRect(x: 0, y: 0, width: w, height: h / 2)
                case .bottom: CGRect(x: 0, y: h / 2, width: w, height: h / 2)
                case .replace: CGRect(x: 0, y: 0, width: w, height: h)
                }
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.accentColor.opacity(0.14))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [6, 4])))
                    .frame(width: r.width - 8, height: r.height - 8)
                    .offset(x: r.minX + 4, y: r.minY + 4)
            }
            .allowsHitTesting(false)
            .animation(.easeOut(duration: 0.12), value: target)
        }
    }
}

private struct PaneDropDelegate: DropDelegate {
    let layout: PaneLayout
    let pane: UUID
    let size: CGSize
    @Binding var target: PaneDrop?
    let accepts: @MainActor (String) -> Bool

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.mindmillSession]) }
    func dropEntered(info: DropInfo) { target = PaneDrop.at(info.location, in: size) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        target = PaneDrop.at(info.location, in: size)
        return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) { target = nil }

    func performDrop(info: DropInfo) -> Bool {
        let zone = PaneDrop.at(info.location, in: size)
        target = nil
        guard let provider = info.itemProviders(for: [.mindmillSession]).first else { return false }
        _ = provider.loadDataRepresentation(for: .mindmillSession) { data, _ in
            guard let data, let id = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in
                guard accepts(id) else { return }
                layout.drop(id, on: pane, zone)
            }
        }
        return true
    }
}

/// A pane's bar: the whole bar drags the session (to another pane, or out of the window for a window of its own),
/// with a grip to show it; its title; and Open in Window and Close.
private struct PaneBar: View {
    @Environment(AppModel.self) private var model
    let layout: PaneLayout
    let pane: PaneLayout.Pane
    let active: Bool
    @State private var hoverClose = false

    var body: some View {
        let session = model.session(pane.item)
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
                .allowsHitTesting(false)
            Text(title(session))
                .font(.callout.weight(active ? .semibold : .regular))
                .foregroundStyle(active ? .primary : .secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .allowsHitTesting(false)
            Spacer(minLength: 4)
            if let session {
                Button { model.openSessionWindow(session.id) } label: {
                    Image(systemName: "macwindow.badge.plus").font(.callout)
                }
                .buttonStyle(.borderless)
                .help("Open in a window of its own")
            }
            Button { layout.close(pane.id) } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(hoverClose ? Color.primary : Color.secondary)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hoverClose = $0 }
            .help("Close this pane. A session goes on; find it in the list.")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .frame(minHeight: 32)
        .background {
            if let session {
                PaneDragArea(id: session.id) { model.openSessionWindow(session.id) }
            }
        }
        .background(active ? Color.accentColor.opacity(0.10) : Color.secondary.opacity(0.05))
        .overlay(alignment: .top) {
            if active { Color.accentColor.frame(height: 2) }
        }
        .help(session == nil ? "" : "Drag to move it beside, above or below another pane, or out of the window")
    }

    private func title(_ s: WorkSession?) -> String {
        if let s { return s.title }
        guard let item = pane.item else { return model.mode == .build ? "Overview" : "New Session" }
        if item == AppModel.testTag { return "Test" }
        if item == AppModel.readyTag { return "Ready to Start" }
        if item.hasPrefix(AppModel.factoryTag) {
            return model.factories.first { AppModel.factoryTag + $0.id == item }?.name ?? "Software Factory"
        }
        if item.hasPrefix("pr:") { return "Pull Request !" + item.dropFirst(3) }
        return item
    }
}

/// Reports a click anywhere in its pane, before the click goes where it was meant to.
private struct PaneClickReporter: NSViewRepresentable {
    let clicked: () -> Void

    func makeNSView(context: Context) -> ClickView {
        let v = ClickView()
        v.clicked = clicked
        return v
    }

    func updateNSView(_ v: ClickView, context: Context) { v.clicked = clicked }

    final class ClickView: NSView {
        var clicked: () -> Void = {}
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                if let self, event.window === self.window, self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                    self.clicked()
                }
                return event
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

/// A session in a window of its own.
struct SessionWindow: View {
    @Environment(AppModel.self) private var model
    let id: String

    var body: some View {
        Group {
            if let s = model.session(id) {
                SessionView(session: s).id(s.id)
                    .navigationTitle(s.title)
            } else {
                ListEmptyState(title: "Session Gone", systemImage: "bubble.left.and.text.bubble.right",
                               message: "This session was deleted or archived.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .pulsingBorder(id)
        .background(WindowFinder { w in
            if let w, model.sessionWindows[id]?.window !== w { model.sessionWindows[id] = WeakWindow(w) }
        })
        .onAppear {
            model.windowLayout(id).windowOpened(id)
            // The lists no longer select it: clicking it there brings this window forward.
            if model.buildSelection == id { model.buildSelection = model.buildLayout.activeItem }
            if model.selectedSessionID == id { model.selectedSessionID = model.planLayout.activeItem }
        }
        .onDisappear {
            model.windowLayout(id).windowClosed(id)
            if model.sessionWindows[id]?.window?.isVisible != true { model.sessionWindows[id] = nil }
        }
    }
}

/// A soft accent border that pulses twice when the session is picked while it sits in a pane or window.
private struct PulsingBorder: ViewModifier {
    @Environment(AppModel.self) private var model
    let id: String
    @State private var glow = 0.0

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2.5)
                    .shadow(color: Color.accentColor.opacity(0.55), radius: 8)
                    .padding(2)
                    .opacity(glow)
                    .allowsHitTesting(false)
            }
            .onChange(of: model.buildLayout.pulse) { _, p in pulse(p) }
            .onChange(of: model.planLayout.pulse) { _, p in pulse(p) }
    }

    private func pulse(_ p: PaneLayout.Pulse?) {
        guard !id.isEmpty, p?.id == id else { return }
        Task { @MainActor in
            for _ in 0..<2 {
                withAnimation(.easeOut(duration: 0.3)) { glow = 1 }
                try? await Task.sleep(for: .milliseconds(380))
                withAnimation(.easeInOut(duration: 0.55)) { glow = 0 }
                try? await Task.sleep(for: .milliseconds(560))
            }
        }
    }
}

extension View {
    func pulsingBorder(_ sessionID: String) -> some View { modifier(PulsingBorder(id: sessionID)) }
}

/// Behind a pane's bar: dragging it carries the session; let go outside Mindmill's windows and the session opens in
/// a window of its own (`outside`). SwiftUI can't tell where a drag ended, so AppKit does the dragging here.
private struct PaneDragArea: NSViewRepresentable {
    let id: String
    let outside: () -> Void

    func makeNSView(context: Context) -> DragView {
        let v = DragView()
        v.id = id
        v.outside = outside
        return v
    }

    func updateNSView(_ v: DragView, context: Context) {
        v.id = id
        v.outside = outside
    }

    final class DragView: NSView, NSDraggingSource {
        var id = ""
        var outside: () -> Void = {}
        private var down: NSPoint?

        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func mouseDown(with event: NSEvent) { down = event.locationInWindow }

        override func mouseDragged(with event: NSEvent) {
            guard let start = down, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3 else { return }
            down = nil
            let item = NSPasteboardItem()
            item.setData(Data(id.utf8), forType: NSPasteboard.PasteboardType(UTType.mindmillSession.identifier))
            let dragging = NSDraggingItem(pasteboardWriter: item)
            let preview = NSImage(size: NSSize(width: 160, height: 100), flipped: false) { r in
                let shape = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
                NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
                shape.fill()
                NSColor.controlAccentColor.setStroke()
                shape.lineWidth = 2
                shape.stroke()
                return true
            }
            let at = convert(event.locationInWindow, from: nil)
            dragging.setDraggingFrame(NSRect(x: at.x - 80, y: at.y - 50, width: 160, height: 100), contents: preview)
            beginDraggingSession(with: [dragging], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? .move : .generic
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            guard operation == [] else { return }
            let insideOurs = NSApp.windows.contains { $0.isVisible && $0.frame.contains(screenPoint) }
            if !insideOurs { outside() }
        }
    }
}

// MARK: Bringing archived sessions back

struct RestoreAsk: Identifiable {
    let id: String
    let title: String
    let way: SessionRestore
}

extension AppModel {
    /// A click on a session in a list. An archived one asks first whether to bring it back; one that can't come back
    /// is deleted and says so. Returns whether to select it now.
    func clickedSession(_ id: String?) -> Bool {
        guard let s = session(id) else { return true }
        let archived = s.space == .plan ? s.archived == true : isArchived(s)
        guard archived, !buildLayout.shows(s.id), !planLayout.shows(s.id) else { return true }
        let way = engine.sessions.restoreWay(s)
        if way == .gone {
            let title = s.title
            deleteSession(s)
            notice = "“\(title)” couldn't be brought back: nothing of its conversation is left, so it's removed."
            return false
        }
        restoreAsk = RestoreAsk(id: s.id, title: s.title, way: way)
        return false
    }

    func bringBack(_ ask: RestoreAsk) {
        guard let s = session(ask.id) else { return }
        guard engine.sessions.restore(s) else {
            notice = "“\(ask.title)” couldn't be brought back: nothing of its conversation is left, so it's removed."
            return
        }
        if s.space == .plan { selectedSessionID = s.id } else { buildSelection = s.id }
    }
}

/// The question an archived session's click asks.
struct RestoreAlert: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        @Bindable var model = model
        content.alert(model.restoreAsk.map { "Bring “\($0.title)” back?" } ?? "", isPresented: Binding(
            get: { model.restoreAsk != nil }, set: { if !$0 { model.restoreAsk = nil } }), presenting: model.restoreAsk) { ask in
            Button("Bring Back") { model.bringBack(ask) }
            Button("Cancel", role: .cancel) {}
        } message: { ask in
            Text(ask.way == .reseed
                 ? "It goes back with your sessions and opens. \(Brain.name) no longer has its conversation, so it carries on from the messages Mindmill kept."
                 : "It goes back with your sessions and opens.")
        }
    }
}
