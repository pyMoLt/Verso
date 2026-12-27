import AppKit
import XCTest
@testable import Verso

/// Schlichte Oberfläche: was wegfällt, was bleibt, und wann ein Chat gespeichert wird.
@MainActor
final class SimplifiedModeTests: XCTestCase {
    private func model(_ chats: SimplifiedChatMode = .save) -> ChatViewModel {
        let vm = ChatViewModel()
        vm.autoLabelingEnabled = false
        vm.interfaceMode = .simplified
        vm.simplifiedChatMode = chats
        vm.createNewChat()
        return vm
    }

    private func write(_ vm: ChatViewModel, _ text: String = "Was ist Osmose?") -> UUID {
        let index = vm.sessions.firstIndex { $0.id == vm.activeSessionId }!
        vm.sessions[index].messages = [ChatMessage(role: "user", content: text), ChatMessage(role: "assistant", content: "Wasser folgt dem Gefälle.")]
        return vm.sessions[index].id
    }

    private func isOnDisk(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: AppStorageLocation.sessionFile(id: id, archived: false).path) }

    // MARK: Speichern

    func testSettingsSurviveAndOldFilesStayFull() throws {
        var settings = PersistedSettings.defaults
        XCTAssertEqual(settings.interfaceMode, .full)
        settings.interfaceMode = .simplified
        settings.simplifiedChatMode = .temporary
        let saved = try JSONEncoder().encode(settings), again = try JSONDecoder().decode(PersistedSettings.self, from: saved)
        XCTAssertEqual(again.interfaceMode, .simplified)
        XCTAssertEqual(again.simplifiedChatMode, .temporary)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        old["interfaceMode"] = nil; old["simplifiedChatMode"] = nil
        let migrated = try JSONDecoder().decode(PersistedSettings.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(migrated.interfaceMode, .full)
        XCTAssertEqual(migrated.simplifiedChatMode, .save)
    }

    func testChatFilesKeepTheirFormat() throws {
        var chat = ChatSession(title: "Osmose", messages: [ChatMessage(role: "user", content: "x")], isPinned: true)
        chat.topicId = UUID(); chat.subject = "Biologie"; chat.titleRefined = true; chat.suggestedTopicName = "Zelle"
        chat.isTemporary = true
        let data = try JSONEncoder().encode(chat)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(json["isTemporary"])
        let again = try JSONDecoder().decode(ChatSession.self, from: data)
        XCTAssertFalse(again.isTemporary)
        XCTAssertEqual([again.title, again.subject, again.suggestedTopicName], ["Osmose", "Biologie", "Zelle"])
        XCTAssertEqual(again.topicId, chat.topicId)
        XCTAssertEqual(again.isPinned, true)
        XCTAssertEqual(again.titleRefined, true)
    }

    func testSavedChatStaysOnDisk() {
        let vm = model(.save), id = write(vm)
        XCTAssertFalse(vm.activeSession!.isTemporary)
        SessionStore.shared.save(vm.activeSession!)
        XCTAssertTrue(isOnDisk(id))
        vm.mainWindowClosed()
        XCTAssertEqual(vm.activeSessionId, id, "Schließen verwirft keinen gespeicherten Chat")
        vm.trashSession(id: id)
        XCTAssertFalse(isOnDisk(id))
        XCTAssertTrue(vm.trashedSessions.contains { $0.id == id })
    }

    func testTemporaryChatNeverReachesDisk() {
        let vm = model(.temporary), id = write(vm)
        XCTAssertTrue(vm.activeSession!.isTemporary)
        SessionStore.shared.save(vm.activeSession!)
        SessionStore.shared.archive(vm.activeSession!)
        XCTAssertFalse(isOnDisk(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: AppStorageLocation.sessionFile(id: id, archived: true).path))
        XCTAssertFalse(MenuBarController.recentChats(vm).contains { $0.id == id })
        vm.mainWindowClosed()
        XCTAssertFalse(vm.sessions.contains { $0.id == id })
        XCTAssertTrue(vm.activeSession!.messages.isEmpty && vm.activeSession!.isTemporary, "Es wartet ein frischer Chat")
        XCTAssertFalse(vm.trashedSessions.contains { $0.id == id })
    }

    func testTemporaryChatCanBeKept() {
        let vm = model(.temporary), id = write(vm)
        vm.keepTemporaryChat(id: id)
        XCTAssertTrue(isOnDisk(id))
        vm.mainWindowClosed()
        XCTAssertEqual(vm.activeSessionId, id)
        vm.createNewChat()
        XCTAssertTrue(vm.sessions.contains { $0.id == id })
        XCTAssertTrue(vm.activeSession!.isTemporary)
        vm.trashSession(id: id)
    }

    func testPinningKeepsTemporaryChat() {
        let vm = model(.temporary), id = write(vm)
        vm.togglePin(id: id)
        XCTAssertTrue(isOnDisk(id), "Angeheftet heißt behalten")
        vm.mainWindowClosed()
        XCTAssertEqual(vm.sessions.first { $0.id == id }?.isPinned, true)
        vm.togglePin(id: id)
        XCTAssertEqual(vm.sessions.first { $0.id == id }?.isTemporary, false, "Lösen macht ihn nicht wieder temporär")
        vm.trashSession(id: id)
    }

    func testNewChatReplacesTemporaryOne() {
        let vm = model(.temporary), first = write(vm)
        vm.prepareForQuickQuestion()
        XCTAssertFalse(vm.sessions.contains { $0.id == first }, "Eine neue Aufnahme löst den temporären Chat ab")
        let second = write(vm)
        vm.trashSession(id: second)
        XCTAssertFalse(vm.sessions.contains { $0.id == second } || vm.trashedSessions.contains { $0.id == second }, "Verworfen, nicht im Papierkorb")
    }

    func testSwitchingChatModeKeepsWhatIsOpen() {
        let vm = model(.temporary), id = write(vm)
        vm.simplifiedChatMode = .save
        XCTAssertFalse(vm.sessions.first { $0.id == id }!.isTemporary)
        XCTAssertTrue(isOnDisk(id))
        vm.createNewChat()
        XCTAssertFalse(vm.activeSession!.isTemporary)
        vm.simplifiedChatMode = .temporary
        XCTAssertTrue(vm.activeSession!.isTemporary, "Der noch leere Chat folgt der Wahl")
        XCTAssertFalse(vm.sessions.first { $0.id == id }!.isTemporary)
        vm.trashSession(id: id)
    }

    /// Zurück zur vollständigen Oberfläche geht nichts verloren, auch kein temporärer Chat.
    func testSwitchingInterfaceLosesNothing() {
        let vm = model(.temporary), id = write(vm), topics = vm.topics.count, cards = vm.cards.count
        vm.interfaceMode = .full
        XCTAssertTrue(vm.sessions.contains { $0.id == id })
        vm.mainWindowClosed()
        XCTAssertTrue(vm.sessions.contains { $0.id == id })
        vm.createNewChat()
        XCTAssertFalse(vm.activeSession!.isTemporary)
        XCTAssertTrue(vm.sessions.contains { $0.id == id })
        XCTAssertEqual([vm.topics.count, vm.cards.count], [topics, cards])
    }

    func testStaleSavedChatIsNotReused() {
        let vm = model(.save), id = write(vm)
        vm.prepareForQuickQuestion()
        XCTAssertEqual(vm.activeSessionId, id, "Eben erst benutzt: weiter im selben Chat")
        let index = vm.sessions.firstIndex { $0.id == id }!
        for message in vm.sessions[index].messages.indices { vm.sessions[index].messages[message].timestamp = Date().addingTimeInterval(-86_400) }
        vm.prepareForQuickQuestion()
        XCTAssertNotEqual(vm.activeSessionId, id)
        XCTAssertTrue(vm.sessions.contains { $0.id == id })
        vm.trashSession(id: id)
    }

    // MARK: Ziele, Overlay, Menüs

    func testLearningPagesAreClosed() {
        let vm = ChatViewModel()
        vm.navigate(to: .learn(.today))
        vm.openSettings()
        vm.interfaceMode = .simplified
        XCTAssertEqual(vm.route, .settings(tab: nil), "Umschalten in den Einstellungen bleibt dort")
        vm.goBack()
        XCTAssertEqual(vm.route, .chat, "Zurück führt nicht in den Lernbereich")
        for target in [AppRoute.learn(.cards), .topic(UUID()), .exam(UUID()), .archiveTopics] {
            vm.navigate(to: target)
            XCTAssertEqual(vm.route, .chat)
        }
        vm.navigate(to: .trash)
        XCTAssertEqual(vm.route, .trash)
        vm.interfaceMode = .full
        vm.navigate(to: .learn(.today))
        XCTAssertEqual(vm.route, .learn(.today))
    }

    func testOverlayPausesWithoutLosingItsSwitch() {
        let vm = ChatViewModel()
        vm.overlayEnabled = true
        vm.interfaceMode = .simplified
        XCTAssertFalse(vm.isOverlayAvailable)
        XCTAssertTrue(vm.overlayEnabled)
        vm.interfaceMode = .full
        XCTAssertTrue(vm.isOverlayAvailable)
    }

    func testMenuIsShort() {
        let vm = model()
        let controller = MenuBarController(viewModel: vm, actions: .init(showMainWindow: {}, isMainWindowVisible: { false }, toggleMainWindow: {}, screenshotToMainWindow: {}, explainSelection: {}))
        func titles() -> [String] { controller.menu().items.filter { !$0.isSeparatorItem }.map(\.title) }
        let id = write(vm)
        XCTAssertEqual(titles(), [L("Bildausschnitt fragen"), L("Chat öffnen"), L("Neuer Chat"), L("Letzte Chats"), L("Einstellungen …"), L("Verso beenden")])
        vm.interfaceMode = .full
        XCTAssertTrue(titles().contains(L("Mini-Fenster")))
        // Mit und ohne fällige Karten steht derselbe Name vorn, in beiden Sprachen.
        let language = Loc.current
        defer { Loc.current = language }
        for next in [AppLanguage.german, .english] {
            Loc.current = next
            for due in [0, 3] {
                vm.dueFlashcardsCount = due
                XCTAssertTrue(titles().contains { due == 0 ? $0 == L("Lernen") : $0.hasPrefix(L("Lernen")) && $0.contains("3") }, "\(next), \(due)")
            }
        }
        vm.trashSession(id: id)
    }

    func testMenuActionsOpenTheMainWindow() async throws {
        let vm = model()
        var opened = 0, captured = 0
        let controller = MenuBarController(viewModel: vm, actions: .init(showMainWindow: { opened += 1 }, isMainWindowVisible: { false }, toggleMainWindow: {}, screenshotToMainWindow: { captured += 1 }, explainSelection: {}))
        controller.toggleMini()
        controller.showMini()
        XCTAssertEqual(opened, 2)
        XCTAssertFalse(controller.isMiniVisible)
        controller.captureForMini()
        XCTAssertEqual(captured, 1)
    }

    func testTemplatesAndCommands() {
        XCTAssertEqual(ChatTemplate.available(isSimplified: true), [.simple, .diagram, .summary])
        XCTAssertEqual(ChatTemplate.available(isSimplified: false), ChatTemplate.allCases)
        let vm = model()
        XCTAssertTrue(SlashCommandRegistry.learning.isSubset(of: Set(vm.slashCommandRegistry.commands.map(\.id))))
    }
}
