import Foundation
import KBEngine
import SwiftUI

/// A choice the user just clicked, shown at once while the screen it opens is built a moment later.
struct PendingClick<Value: Equatable>: Equatable {
    let value: Value
}

extension AppModel {
    /// Runs `work` after the window has drawn what is on screen now: the clicked row shows selected before the work
    /// of opening its screen, instead of the click seeming to wait for it.
    func afterRedraw(_ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(12)) { MainActor.assumeIsolated(work) }
    }

    /// The Plan sidebar's selection, as its list shows it.
    var sidebarListSelection: SidebarItem? { sidebarClick.map(\.value) ?? sidebarSelection }

    func clickSidebar(_ item: SidebarItem?) {
        sidebarClick = PendingClick(value: item)
        afterRedraw { [self] in
            sidebarClick = nil
            selectSidebar(item)
        }
    }

    /// The mode the mode picker shows.
    var shownMode: AppMode { modeClick ?? mode }

    func clickMode(_ new: AppMode) {
        modeClick = new
        afterRedraw { [self] in
            modeClick = nil
            set(\.mode, new)
        }
    }
}

extension AppModel {
    /// The user dismissed what the session asks: it stops waiting for them.
    func dismissQuestion(_ s: WorkSession) {
        withAnimation(.snappy) { _ = engine.sessions.dismissQuestion(s) }
    }
}
