import XCTest
import SwiftUI
import WebKit
@testable import Verso

/// Rundgang durch alle Seiten: Ein Fenster (ohne Fokus) zeigt sie nacheinander, ein Skript
/// fotografiert jede. Nur mit VERSO_GALLERY_DIR; Daten aus VERSO_DATA_DIR (eine Kopie).
@MainActor
final class PageGalleryTests: XCTestCase {
    private struct Page { let name: String; let open: (ChatViewModel) -> Void }

    private func pages(_ vm: ChatViewModel) -> [Page] {
        var result = SettingsTab.allCases.map { tab in Page(name: "set-\(tab.rawValue)") { $0.openSettings(tab: tab.rawValue) } }
        result += LearnSection.allCases.map { section in Page(name: "learn-\(section.rawValue)") { $0.navigate(to: .learn(section)) } }
        result += [Page(name: "start") { $0.activeSessionId = UUID(); $0.navigate(to: .chat) },
                   Page(name: "archive") { $0.navigate(to: .archive(search: "")) },
                   Page(name: "archive-topics") { $0.navigate(to: .archiveTopics) },
                   Page(name: "trash") { $0.navigate(to: .trash) }]
        if let topic = vm.topics.first(where: { topic in vm.sessions.contains { $0.topicId == topic.id } }) ?? vm.topics.first {
            result.append(Page(name: "topic") { $0.navigate(to: .topic(topic.id)) })
        }
        if let chat = vm.sessions.max(by: { $0.messages.count < $1.messages.count }), !chat.messages.isEmpty {
            result.append(Page(name: "chat") { $0.activeSessionId = chat.id; $0.navigate(to: .chat) })
        }
        return result
    }

    /// Seltenere Zustände der Einstellungen: mehrere Server mit langen Namen, lokale Modelle, eigene Werkzeuge.
    private func states(_ vm: ChatViewModel) -> [Page] {
        func open(_ tab: SettingsTab, _ change: @escaping (ChatViewModel) -> Void) -> (ChatViewModel) -> Void {
            { change($0); $0.openSettings(tab: tab.rawValue) }
        }
        return [
            Page(name: "set-server-viele", open: open(.serverAndAI) { vm in
                var long = EndpointProfile(name: "Universitätsrechenzentrum mit sehr langem Namen", baseURL: "https://sprachmodelle.rechenzentrum.beispiel-universitaet.de/openai/v1", apiKey: "geheim", model: "organisation/Ein-sehr-langer-Modellname-235B-A22B-Instruct-2507-8bit", params: ModelParams())
                long.isRemote = true
                var omlx = EndpointProfile(name: "oMLX", baseURL: "http://127.0.0.1:8000", apiKey: "", model: "Qwen3.5-9B-8bit", params: ModelParams(temperature: 0.7))
                omlx.provider = .omlx
                vm.profiles += [long, omlx]; vm.activeProfileID = omlx.id; vm.fallbackProfileID = long.id
                vm.backgroundModelSource = .otherEndpoint; vm.backgroundProfileID = long.id
                vm.research.rerankerPlace = .server
            }),
            Page(name: "set-server-lokal", open: open(.serverAndAI) { vm in
                vm.backgroundModelSource = .onDevice; vm.localBackgroundModelID = LocalBackgroundModelID.allCases.first
                vm.research.rerankerPlace = .mac; vm.research.localReranker = .multilingualSmall
            }),
            Page(name: "set-energie-limit", open: open(.energy) { vm in
                vm.energy.energyMode = .saver; vm.energy.omlxPowerLimitMode = .always; vm.energy.saverPowerBudget = .quiet
                vm.energy.hardwareMemoryTier = .gb64; vm.energy.manualTTSWorkers = 3
            }),
            Page(name: "set-recherche-viele", open: open(.search) { vm in
                vm.searchEnabled = true
                vm.searxngServers = [SearXNGServer(name: "Zuhause", url: "http://192.168.178.20:8082", location: .local),
                                     SearXNGServer(name: "Suchserver mit einem sehr langen Namen", url: "https://suche.rechenzentrum.beispiel-universitaet.de/searxng/instanz", location: .remote)]
            }),
            Page(name: "set-werkzeuge-mcp", open: open(.toolsAndMCP) { vm in
                var files = MCPServerConfig(name: "Dateien"); files.command = "npx"
                files.arguments = ["-y", "@modelcontextprotocol/server-filesystem", "~/Dokumente/Universität/Semester 5"]
                var notes = MCPServerConfig(name: "Notizen und Wissensdatenbank der Lerngruppe"); notes.transport = .http; notes.url = "https://notizen.beispiel.de/mcp"
                vm.mcpServers = [files, notes]
                vm.downloadAllowedDomains = ["api.open-meteo.com", "raw.githubusercontent.com"]; vm.htmlLibraryDomains = ["cdn.jsdelivr.net"]
            }),
            Page(name: "set-schlicht-darstellung", open: open(.appearance) { $0.interfaceMode = .simplified; $0.simplifiedChatMode = .temporary }),
            Page(name: "set-schlicht-lernen", open: open(.learning) { _ in }), Page(name: "set-schlicht-overlay", open: open(.overlay) { _ in }),
        ]
    }

    func testAllPages() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["VERSO_GALLERY_DIR"] else { throw XCTSkip("VERSO_GALLERY_DIR nicht gesetzt") }
        await ResearchUsageStore.shared.adoptToolHistory()
        let vm = ChatViewModel()
        let demo = env["VERSO_GALLERY_DEMO"] != nil
        if demo { try GalleryDemo.fill(vm) }
        let english = env["VERSO_GALLERY_EN"] != nil, dark = env["VERSO_GALLERY_DARK"] != nil
        vm.appLanguage = english ? .english : .german
        let size = (env["VERSO_GALLERY_SIZE"] ?? "1080x1300").split(separator: "x").compactMap { Double($0) }
        let only = env["VERSO_GALLERY_ONLY"].map { $0.split(separator: ",").map(String.init) }
        vm.appTheme = dark ? "dark" : "light"
        if env["VERSO_GALLERY_SIMPLE"] != nil { vm.interfaceMode = .simplified }
        if env["VERSO_GALLERY_OPEN"] != nil { openSections() }
        if let scale = env["VERSO_GALLERY_SCALE"].flatMap(Double.init) { vm.chatFontSize = scale }
        let window = TallWindow(contentRect: NSRect(x: 40, y: 40, width: size[0], height: size[1]),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = NSHostingView(rootView: ChatView(viewModel: vm))
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(nanoseconds: 2_000_000_000)
        let next = dir + "/next"
        for page in (demo ? GalleryDemo.pages(vm).map { Page(name: $0.0, open: $0.1) } : env["VERSO_GALLERY_STATES"] != nil ? states(vm) : pages(vm)) where only?.contains(where: { page.name.hasPrefix($0) }) ?? true {
            page.open(vm)
            if page.name == "trash-cards" {
                window.contentView = NSHostingView(rootView: ArchiveBrowserView(viewModel: vm, mode: .trash, section: .cards, initialCard: vm.trashedCards.first?.id))
            }
            if page.name.hasPrefix("format") {   // der Chat springt ans Ende; das Bild beginnt oben
                try await Task.sleep(nanoseconds: 3_500_000_000)
                scrollToTop(window)
            }
            try await Task.sleep(nanoseconds: page.name.hasPrefix("format") ? 5_000_000_000 : page.name.hasPrefix("chat") ? 4_000_000_000 : 1_300_000_000)
            if page.name.hasPrefix("chat"), let scroll = largestScroll(window) {
                func tree(_ view: NSView, _ depth: Int) -> String {
                    guard depth < 9 else { return "" }
                    return String(repeating: " ", count: depth) + "\(type(of: view)) \(view.frame) α\(view.alphaValue) \(view.isHidden ? "versteckt" : "") l\(view.layer?.opacity ?? -1)\n" + view.subviews.map { tree($0, depth + 1) }.joined()
                }
                try "sicht \(scroll.documentVisibleRect) dok \(scroll.documentView?.frame ?? .zero)\n\(tree(scroll, 0))".write(toFile: dir + "/lage-\(page.name).txt", atomically: true, encoding: .utf8)
            }
            // Lange Seiten: mehrere Ausschnitte, bis das Ende erreicht ist.
            for part in 0..<12 {
                try "\(window.windowNumber) \(page.name)\(part == 0 ? "" : "-\(part)")".write(toFile: next, atomically: true, encoding: .utf8)
                let deadline = Date().addingTimeInterval(20)
                while FileManager.default.fileExists(atPath: next), Date() < deadline { try await Task.sleep(nanoseconds: 60_000_000) }
                guard ["set-", "topic", "format", "exam-done"].contains(where: page.name.hasPrefix), scrollDown(window) else { break }
                try await Task.sleep(nanoseconds: 350_000_000)
            }
        }
    }

    /// Fenster, das höher sein darf als der Bildschirm: eine ganze Seite in einem Bild.
    private final class TallWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    /// Klappt alle Bereiche auf, ohne etwas zu speichern.
    private func openSections() {
        let titles = SettingsSearchIndex.entries.flatMap { [$0.title, $0.section].compactMap { $0 } }
        var values = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        for title in Set(titles) { values["settingsSection." + L(dynamic: title)] = true }
        UserDefaults.standard.setVolatileDomain(values, forName: UserDefaults.argumentDomain)
    }

    private func scrollToTop(_ window: NSWindow) {
        guard let scroll = largestScroll(window) else { return }
        scroll.contentView.setBoundsOrigin(.zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func largestScroll(_ window: NSWindow) -> NSScrollView? {
        var best: NSScrollView?
        func walk(_ view: NSView) {
            if let scroll = view as? NSScrollView, scroll.frame.width > 300, scroll.frame.height > (best?.frame.height ?? 300) { best = scroll }
            view.subviews.forEach(walk)
        }
        if let content = window.contentView { walk(content) }
        return best
    }

    /// Blättert die größte Scrollfläche weiter; `false` am Ende.
    private func scrollDown(_ window: NSWindow) -> Bool {
        guard let scroll = largestScroll(window), let document = scroll.documentView else { return false }
        let visible = scroll.documentVisibleRect, end = document.bounds.height - visible.height
        guard visible.minY < end - 4 else { return false }
        scroll.contentView.setBoundsOrigin(NSPoint(x: visible.minX, y: min(end, visible.minY + visible.height - 90)))
        scroll.reflectScrolledClipView(scroll.contentView)
        return true
    }
}

/// Bilder des Mini-Fensters und des Menüleisten-Symbols (nur mit VERSO_SNAPSHOT_DIR).
@MainActor
final class MiniWindowSnapshotTests: XCTestCase {
    private func show(_ chat: ChatSession?, dark: Bool) async throws {
        let vm = ChatViewModel()
        vm.appLanguage = .german
        vm.sessions = [chat, ChatSession(title: "Regulation der Glykolyse", messages: [ChatMessage(role: "user", content: "x")]),
                       ChatSession(title: "Nernst-Gleichung", messages: [ChatMessage(role: "user", content: "x")])].compactMap { $0 }
        vm.activeSessionId = chat?.id ?? UUID()
        vm.dueFlashcardsCount = 21
        let icons = HStack(spacing: 20) {
            ForEach(Array([MenuBarIcon.State.idle, .working, .news].enumerated()), id: \.offset) { _, state in
                Image(nsImage: MenuBarIcon.image(state)).renderingMode(.template)
            }
            Image(nsImage: MenuBarIcon.image(.idle)).renderingMode(.template).resizable().frame(width: 80, height: 72)
        }.frame(height: 84)
        let view = VStack(spacing: 0) { icons; MiniChatView(viewModel: vm, input: MiniChatInput()).frame(width: 420, height: 560) }
        try await SnapshotWindow.show(view, size: NSSize(width: 420, height: 650), dark: dark, wait: 3)
    }

    func testEmpty() async throws { try await show(nil, dark: false) }
    func testChat() async throws {
        try await show(ChatSession(title: "Osmose", messages: [
            ChatMessage(role: "user", content: "Was passiert mit roten Blutkörperchen in destilliertem Wasser?"),
            ChatMessage(role: "assistant", content: "Sie **platzen** (Hämolyse).\n\n- Außen ist die Konzentration gelöster Teilchen fast null.\n- Wasser strömt nach dem Gefälle ein: $\\Delta\\pi = i \\cdot c \\cdot R \\cdot T$\n- Die Membran hält dem Druck nicht stand."),
        ]), dark: true)
    }
}

/// Menüleiste: Menü, Ablegen auf dem Symbol, Zwischenstand der Einstellungen.
@MainActor
final class MenuBarTests: XCTestCase {
    private func make(_ vm: ChatViewModel) -> MenuBarController {
        MenuBarController(viewModel: vm, actions: .init(showMainWindow: {}, isMainWindowVisible: { false }, toggleMainWindow: {}, screenshotToMainWindow: {}, explainSelection: {}))
    }

    /// Der Klick auf das Symbol kommt zuerst als Klick außerhalb an: Er schließt, und dabei bleibt es.
    func testSecondClickClosesOverviewForGood() async throws {
        let vm = ChatViewModel()
        (vm.interfaceMode, vm.menuBarClick) = (.full, .overview)
        let controller = make(vm), click = NSSelectorFromString("clicked")
        controller.perform(click)
        XCTAssertTrue(controller.isOverviewVisible)
        controller.closeForOutsideClick()
        controller.perform(click)
        XCTAssertFalse(controller.isOverviewVisible)
        controller.perform(click)
        XCTAssertTrue(controller.isOverviewVisible, "Der nächste Klick öffnet wieder")
        controller.closeForOutsideClick()
        try await Task.sleep(nanoseconds: 700_000_000)
        controller.perform(click)
        XCTAssertTrue(controller.isOverviewVisible, "Ein Klick daneben hält den nächsten auf das Symbol nicht auf")
        controller.hideOverview()
    }

    func testMenuOffersEverything() {
        let vm = ChatViewModel()
        vm.appLanguage = .german
        vm.sessions = [ChatSession(title: "Osmose", messages: [ChatMessage(role: "user", content: "x")])]
        let menu = make(vm).menu()
        let titles = menu.items.map(\.title)
        for title in ["Mini-Fenster", "Bildausschnitt fragen", "Zwischenablage erklären", "Auswahl erklären", "Neuer Chat", "Letzte Chats", "Hauptfenster öffnen", "Einstellungen …", "Verso beenden"] {
            XCTAssertTrue(titles.contains(title), title)
        }
        XCTAssertEqual(menu.items.first { $0.title == "Letzte Chats" }?.submenu?.items.map(\.title), ["Osmose"])
        XCTAssertTrue(menu.items.filter { !$0.isSeparatorItem && $0.submenu == nil }.allSatisfy { $0.target != nil && $0.action != nil })
    }

    func testDroppedTextAndImageLandInMiniWindow() {
        let vm = ChatViewModel()
        vm.createNewChat()
        let controller = make(vm)
        defer { controller.hideMini() }
        let board = NSPasteboard(name: .init("verso-test-\(UUID().uuidString)"))
        board.clearContents()
        XCTAssertFalse(controller.accept(board))
        board.setString("Was ist Km?", forType: .string)
        XCTAssertTrue(controller.accept(board))
        XCTAssertEqual(controller.input.text, "Was ist Km?")
        XCTAssertTrue(controller.isMiniVisible)
        board.clearContents()
        board.writeObjects([MenuBarIcon.image(.idle)])
        XCTAssertTrue(controller.accept(board))
        XCTAssertNotNil(controller.input.image)
    }

    func testMiniWindowIsReadyToTypeAndShowsTheEnd() async throws {
        let vm = ChatViewModel()
        let long = (1...40).map { "Absatz \($0): Wasser folgt dem Konzentrationsgefälle durch die Membran." }.joined(separator: "\n\n")
        let chat = ChatSession(title: "Osmose", messages: [ChatMessage(role: "user", content: "x"), ChatMessage(role: "assistant", content: long)])
        vm.sessions = [chat]
        vm.activeSessionId = chat.id
        let controller = make(vm)
        // Angeheftet: Sonst schließt es sich wie gewollt, sobald während des Tests eine andere App den Fokus nimmt.
        let wasPinned = controller.input.isPinned
        controller.input.isPinned = true
        controller.showMini()
        defer { controller.hideMini(); controller.input.isPinned = wasPinned }
        try await Task.sleep(nanoseconds: 2_500_000_000)
        let panel = try XCTUnwrap(NSApp.windows.first { $0 is MiniPanel && $0.isVisible })
        XCTAssertTrue(panel.firstResponder is NSTextView, "Cursor steht nicht im Eingabefeld")
        var scrolls: [NSScrollView] = []
        func walk(_ view: NSView) { if let s = view as? NSScrollView { scrolls.append(s) }; view.subviews.forEach(walk) }
        walk(try XCTUnwrap(panel.contentView))
        let list = try XCTUnwrap(scrolls.max { $0.frame.height < $1.frame.height })
        let document = try XCTUnwrap(list.documentView)
        XCTAssertGreaterThan(document.bounds.height, list.frame.height * 2)
        XCTAssertGreaterThan(list.documentVisibleRect.maxY, document.bounds.height - 60, "Der Chat beginnt nicht am Ende")
    }

    func testMiniHotkeyArrivesWithOldSettings() throws {
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(PersistedSettings.defaults)) as? [String: Any])
        var keys = try XCTUnwrap(old["hotkeys"] as? [String: Any])
        keys["miniWindow"] = nil
        old["hotkeys"] = keys; old["audioIntroduced"] = nil; old["showMenuBarIcon"] = false
        let settings = try JSONDecoder().decode(PersistedSettings.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(settings.hotkeys["miniWindow"], Hotkey.defaultMap[.miniWindow])
        XCTAssertTrue(settings.showMenuBarIcon)
        let codes = Hotkey.defaultMap.values.map { "\($0.keyCode)-\($0.modifiers)" }
        XCTAssertEqual(Set(codes).count, codes.count, "doppelt belegtes Tastenkürzel")
    }
}

/// Vorlese-Leiste mit Stimmwahl und Chat mit Lautsprecher (nur mit VERSO_SNAPSHOT_DIR, lautlos).
@MainActor
final class ReaderBarSnapshotTests: XCTestCase {
    func testBar() async throws {
        let bar = VStack(spacing: 20) { ReaderBar(controller: .shared).frame(width: 720); ReaderBar(controller: .shared).frame(width: 420) }
        try await SnapshotWindow.show(bar.padding(30), size: NSSize(width: 800, height: 170), wait: 1)
    }

    /// Stimmen-Menü der Leiste, mit und ohne große Schrift (Modelle aus VERSO_DATA_DIR).
    func testVoicePicker() async throws {
        await AppleVoiceCache.shared.load()
        let language = Loc.current
        defer { Loc.current = language }
        Loc.current = .german
        let voice = SpeechEngineHost.shared.voice(for: .de, settings: ReadAloudSettings())
        func picker(_ scale: Double) -> some View {
            VoicePicker(language: .de, current: voice, choose: { _ in }, openSettings: {})
                .environment(\.uiScale, scale)
                .background(RoundedRectangle(cornerRadius: 14).fill(.regularMaterial))
        }
        try await SnapshotWindow.show(HStack(alignment: .top, spacing: 24) { picker(1); picker(1.5) }.padding(30), size: NSSize(width: 780, height: 700),
                                      dark: ProcessInfo.processInfo.environment["VERSO_GALLERY_DARK"] != nil, wait: 1.5)
    }

    /// Hauptfenster und Mini-Fenster zeigen dieselbe Antwort: Beide bekommen die Markierung.
    func testSentenceIsMarkedInBothWindows() async throws {
        let id = UUID()
        let text = "Osmose ist wichtig. Wasser folgt dem **Gefälle**."
        let view = VStack { MarkdownView(markdown: text, readAloudId: id); MarkdownView(markdown: text, readAloudId: id) }
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(nanoseconds: 2_500_000_000)
        let reader = ReadAloudHighlighter.shared
        XCTAssertEqual(reader.views(id).count, 2)
        reader.prepare(messageId: id, probes: ["Osmose ist wichtig.", "Wasser folgt dem Gefälle."])
        reader.show(messageId: id, segment: 1, word: 0)
        try await Task.sleep(nanoseconds: 500_000_000)
        for web in reader.views(id) {
            let state = try await web.evaluateJavaScript("versoReader.current()") as? String ?? ""
            XCTAssertTrue(state.contains("Wasser folgt dem Gefälle"), state)
        }
        reader.clear(messageId: id)
    }

    /// Markierter Text: Die Leiste mit allen Aktionen erscheint, ein Knopf liefert Aktion und Text.
    func testSelectionButtonAndFollow() async throws {
        let id = UUID()
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 600, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        var heard: (SelectionAction, String)?
        window.contentView = NSHostingView(rootView: ScrollView { MarkdownView(markdown: "Osmose ist wichtig. Wasser folgt dem **Gefälle**. Die Zelle schwillt an.", readAloudId: id,
                                                                  selectionActions: SelectionAction.allCases, onSelectionAction: { heard = ($0, $1.text) })
            .padding(.top, 90).padding(.bottom, 200) }.frame(width: 600, height: 300))
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(nanoseconds: 2_000_000_000)
        func webView(_ view: NSView?) -> WKWebView? {
            guard let view else { return nil }
            if let web = view as? WKWebView { return web }
            for child in view.subviews { if let found = webView(child) { return found } }
            return nil
        }
        let web = try XCTUnwrap(webView(window.contentView))
        let script = """
        (function(){ var p = document.querySelector('#content p, p'); var r = document.createRange(); r.setStart(p.firstChild, 20); r.setEnd(p.firstChild, 32);
          var s = window.getSelection(); s.removeAllRanges(); s.addRange(r); document.dispatchEvent(new Event('selectionchange'));
          document.dispatchEvent(new MouseEvent('mouseup', {bubbles: true})); return 'ok'; })()
        """
        _ = try await web.evaluateJavaScript(script)
        try await Task.sleep(nanoseconds: 400_000_000)
        // Klick auf „Vorlesen“, den dritten Knopf der Leiste über der Markierung.
        let box = try await web.evaluateJavaScript("(function(){ var r = window.getSelection().getRangeAt(0).getBoundingClientRect(); return [r.left, r.top, r.width]; })()") as? [Double] ?? []
        XCTAssertEqual(box.count, 3)
        let width = SelectionBar.width(SelectionAction.allCases.count)
        let left = min(max(box[0] + box[2] / 2 - width / 2, 0), web.bounds.width - width)
        let index = CGFloat(try XCTUnwrap(SelectionAction.allCases.firstIndex(of: .read)))
        if let folder = ProcessInfo.processInfo.environment["VERSO_SNAP_DIR"], let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("leiste.png"))
            print("LEISTE", box, web.frame, web.bounds, web.isFlipped, left)
        }
        let inWeb = NSPoint(x: left + 4 + 66 * (index + 0.5), y: box[1] - 8 - SelectionBar.height / 2)
        let point = web.convert(web.isFlipped ? inWeb : NSPoint(x: inWeb.x, y: web.bounds.height - inWeb.y), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
            try await Task.sleep(nanoseconds: 60_000_000)
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(heard?.0, .read)
        XCTAssertEqual(heard?.1.hasPrefix("Wasser"), true, heard?.1 ?? "nichts")
    }
}
