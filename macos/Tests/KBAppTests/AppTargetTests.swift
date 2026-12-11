import Foundation
import Testing
@testable import KB
import KBCore

@Test func appTargetLinks() {
    #expect(AppSettingsKeys.pluginRoot == "pluginRoot")
}

@Test func keychainItemsKeepTheirEarlierService() {
    #expect(KeychainSecretStore.item("voice-api/openai") == ("dk.langkilde.kb.voice-api", "openai"))
    #expect(KeychainSecretStore.item("plain") == ("dk.langkilde.kb", "plain"))
}

@MainActor @Test func draggingASessionToAnEdgeOfItsOwnPaneSplitsItAndTheOtherSideTakesTheNextPick() {
    let key = "test.panes.\(UUID().uuidString)"
    defer { UserDefaults.standard.removeObject(forKey: key); UserDefaults.standard.removeObject(forKey: key + ".active") }
    let layout = PaneLayout(key: key)
    layout.picked("a") { _ in }
    let only = layout.panes[0].id
    layout.drop("a", on: only, .leading)
    #expect(layout.rows.map { $0.map(\.item) } == [["a", nil]])
    layout.picked("b") { _ in }
    #expect(layout.rows.map { $0.map(\.item) } == [["a", "b"]])
    let right = layout.panes[1].id
    layout.drop("c", on: right, .bottom)
    #expect(layout.rows.map { $0.map(\.item) } == [["a", "b"], ["c"]])
    #expect(layout.active == right)
}

@MainActor @Test func aSessionInItsOwnWindowComesBackToTheMainPane() {
    let key = "test.panes.\(UUID().uuidString)"
    defer { UserDefaults.standard.removeObject(forKey: key); UserDefaults.standard.removeObject(forKey: key + ".active") }
    let layout = PaneLayout(key: key)
    var closed: [String] = []
    layout.closeWindow = { closed.append($0) }
    layout.picked("a") { _ in }
    layout.windowOpened("a")
    #expect(layout.windows == ["a"] && layout.panes.map(\.item) == [nil])
    var opened: [String] = []
    layout.picked("a") { opened.append($0) }
    #expect(opened == ["a"])
    layout.reclaim("a")
    #expect(layout.windows.isEmpty && layout.panes.map(\.item) == ["a"])
    layout.windowOpened("b")
    layout.drop("b", on: layout.panes[0].id, .trailing)
    #expect(closed == ["b"] && layout.panes.map(\.item) == ["a", "b"])
}
