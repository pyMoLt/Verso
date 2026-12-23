import XCTest
@testable import Verso

/// Ziele im Hauptfenster (Einstellungen, Archiv, Papierkorb) mit Zurück-Verlauf und die
/// Einstellung „Immer im Vordergrund“.
@MainActor
final class NavigationTests: XCTestCase {
    func testSettingsOpenAndGoBackToChat() {
        let vm = ChatViewModel()
        XCTAssertEqual(vm.route, .chat)
        vm.openSettings(tab: "Search")
        XCTAssertEqual(vm.route, .settings(tab: "Search"))
        XCTAssertEqual(vm.backTitle, L("Zurück zum Chat"))
        vm.goBack()
        XCTAssertEqual(vm.route, .chat)
        // Ohne Verlauf bleibt „Zurück“ beim Chat.
        vm.goBack()
        XCTAssertEqual(vm.route, .chat)
    }

    func testHistoryReturnsThroughArchive() {
        let vm = ChatViewModel()
        vm.navigate(to: .archive(search: ""))
        vm.openSettings()
        XCTAssertEqual(vm.backTitle, L("Zurück zum Archiv"))
        vm.goBack()
        XCTAssertEqual(vm.route, .archive(search: ""))
        vm.goBack()
        XCTAssertEqual(vm.route, .chat)
    }

    func testSwitchingSettingsTabDoesNotStackHistory() {
        let vm = ChatViewModel()
        vm.openSettings(tab: "Endpoints")
        vm.openSettings(tab: "Tools")
        XCTAssertEqual(vm.route, .settings(tab: "Tools"))
        vm.goBack()
        XCTAssertEqual(vm.route, .chat)
    }

    func testToggleSettingsAndShowChat() {
        let vm = ChatViewModel()
        vm.toggleSettings()
        XCTAssertEqual(vm.route, .settings(tab: nil))
        vm.toggleSettings()
        XCTAssertEqual(vm.route, .chat)

        vm.navigate(to: .trash)
        vm.openSettings()
        vm.showChat()
        XCTAssertEqual(vm.route, .chat)
        XCTAssertTrue(vm.routeHistory.isEmpty)
    }

    func testNavigationClosesOverlay() {
        let vm = ChatViewModel()
        vm.overlay = .chatScreenshots
        vm.navigate(to: .trash)
        XCTAssertNil(vm.overlay)
    }

    func testAlwaysOnTopDefaultsToOnAndRoundTrips() throws {
        let fresh = try JSONDecoder().decode(PersistedSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(fresh.alwaysOnTop, "Ohne gespeicherten Wert bleibt das Fenster wie bisher im Vordergrund")

        var settings = PersistedSettings.defaults
        XCTAssertTrue(settings.alwaysOnTop)
        settings.alwaysOnTop = false
        let decoded = try JSONDecoder().decode(PersistedSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertFalse(decoded.alwaysOnTop)
    }
}
