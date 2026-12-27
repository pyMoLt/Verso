import AppKit
import Combine
import SwiftUI

/// Was ein Klick auf das Menüleisten-Symbol tut.
nonisolated enum MenuBarClick: String, Codable, CaseIterable, Identifiable, Sendable {
    case overview, screenshot, mini, window
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: L("Übersicht")
        case .screenshot: L("Screenshot, dann Mini-Fenster")
        case .mini: L("Mini-Fenster")
        case .window: L("Hauptfenster")
        }
    }
}

/// Eingabe des Mini-Fensters (Text und Bild), damit Screenshot und Ablegen sie von außen füllen können.
@MainActor
final class MiniChatInput: ObservableObject {
    @Published var text = ""
    @Published var image: NSImage?
    @Published var isPinned = UserDefaults.standard.bool(forKey: "miniChatPinned") {
        didSet { UserDefaults.standard.set(isPinned, forKey: "miniChatPinned") }
    }
}

/// Menüleisten-Symbol, Übersicht und Mini-Fenster: Klick = Übersicht (umstellbar), Rechtsklick = Menü,
/// Dateien und Bilder lassen sich auf das Symbol ziehen.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate, NSWindowDelegate {
    private let viewModel: ChatViewModel
    private let actions: Actions
    private var statusItem: NSStatusItem?
    private var panel: MiniPanel?
    private var overview: MiniPanel?
    let input = MiniChatInput()
    private var clickMonitor: Any?
    /// Was der letzte Klick außerhalb geschlossen hat und wann (Sekunden seit dem Systemstart).
    private var closedByClick: (mini: Bool, time: TimeInterval)?
    private var cancellables = Set<AnyCancellable>()
    /// Eine Antwort wurde fertig, während kein Verso-Fenster zu sehen war.
    private var hasNews = false

    struct Actions {
        var showMainWindow: () -> Void
        var isMainWindowVisible: () -> Bool
        var toggleMainWindow: () -> Void
        var screenshotToMainWindow: () -> Void
        var explainSelection: () -> Void
        var hideMainWindow: () -> Void = {}
        var openOverlay: () -> Void = {}
        /// Overlay für eine Aufnahme aus dem Weg räumen und danach zurückholen.
        var hideOverlay: (Bool) -> Void = { _ in }
    }

    init(viewModel: ChatViewModel, actions: Actions) {
        self.viewModel = viewModel
        self.actions = actions
        super.init()
        viewModel.$isStreaming.removeDuplicates().dropFirst().receive(on: RunLoop.main).sink { [weak self] streaming in
            guard let self else { return }
            if !streaming, !self.isMiniVisible, !self.actions.isMainWindowVisible() { self.hasNews = true }
            self.updateIcon()
        }.store(in: &cancellables)
        viewModel.$interfaceMode.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in self?.interfaceModeChanged() }.store(in: &cancellables)
    }

    // MARK: Symbol

    /// In der schlichten Oberfläche gibt es weder Übersicht noch Mini-Fenster: Alles führt ins Hauptfenster.
    private func interfaceModeChanged() {
        if viewModel.isSimplified {
            hideOverview()
            hideMini()
        }
        updateToolTip()
    }

    private func updateToolTip() {
        statusItem?.button?.toolTip = viewModel.isSimplified ? L("Verso") : L("Verso: Klick öffnet die Übersicht, Rechtsklick das Menü")
    }

    func setVisible(_ visible: Bool) {
        // Der Test-Host stellt kein zweites Symbol in die Menüleiste des Nutzers.
        guard !AppStorageLocation.isRunningUnitTests else { return }
        if visible, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.button?.target = self
            item.button?.action = #selector(clicked)
            item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
            item.button?.setAccessibilityLabel("Verso")
            // Ablegen auf dem Symbol: Das Fenster des Symbols nimmt die Dateien an.
            item.button?.window?.registerForDraggedTypes([.fileURL, .png, .tiff, .string])
            item.button?.window?.delegate = self
            statusItem = item
            updateIcon()
            updateToolTip()
        } else if !visible, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func updateIcon() {
        statusItem?.button?.image = MenuBarIcon.image(viewModel.isStreaming ? .working : hasNews ? .news : .idle)
    }

    @objc private func clicked() {
        // Von VoiceOver ausgelöst, ist das letzte Ereignis irgendeines; nur ein Mausklick zählt mit seinen Tasten.
        let event = NSApp.currentEvent.flatMap { [.leftMouseUp, .rightMouseUp].contains($0.type) ? $0 : nil }
        if viewModel.isSimplified || event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true { return showMenu() }
        // macOS zeichnet das Symbol in einem eigenen Prozess: Das Drücken zählt als Klick außerhalb und hat schon
        // geschlossen. Das Loslassen soll nicht gleich wieder öffnen.
        let closed = closedByClick.flatMap { ProcessInfo.processInfo.systemUptime - $0.time < 0.6 ? $0 : nil }
        closedByClick = nil
        if event?.modifierFlags.contains(.option) == true { return closed?.mini == true ? () : toggleMini() }
        if closed != nil { return }
        if isOverviewVisible { return hideOverview() }
        if isMiniVisible { return hideMini() }
        switch viewModel.menuBarClick {
        case .overview: showOverview()
        case .screenshot: captureForMini()
        case .mini: toggleMini()
        case .window: actions.toggleMainWindow()
        }
    }

    /// Bildausschnitt wählen und im Mini-Fenster fragen. Esc bricht nur die Aufnahme ab – das Fenster
    /// öffnet trotzdem, damit ein Klick immer weiterführt. Ist das Hauptfenster offen, landet das Bild dort.
    @objc func captureForMini() {
        if viewModel.isSimplified { return actions.screenshotToMainWindow() }
        let intoMain = actions.isMainWindowVisible() && !isMiniVisible
        // Alles von Verso verschwindet, damit der Bildschirm dahinter frei ist.
        hideOverview()
        hideMini()
        if intoMain { return actions.screenshotToMainWindow() }
        actions.hideMainWindow()
        actions.hideOverlay(true)
        ScreenshotManager.shared.captureScreenshot { [weak self] image in
            guard let self else { return }
            self.actions.hideOverlay(false)
            if let image {
                self.startFreshIfStale()
                self.input.image = image
            }
            self.showMini()
        }
    }

    static func isFresh(_ chat: ChatSession) -> Bool { Date().timeIntervalSince(chat.lastActivityDate) <= Double(Tuning.current.freshChatMinutes) * 60 }

    /// Eine Frage aus der Menüleiste gehört selten zum Chat von gestern.
    fileprivate func startFreshIfStale() {
        guard !viewModel.isStreaming, let chat = viewModel.activeSession, !chat.messages.isEmpty, !Self.isFresh(chat) else { return }
        viewModel.createNewChat(inTopic: nil)
    }

    // MARK: Menü

    /// Als Menü des Symbols geöffnet, bestimmt macOS die Lage und hebt das Symbol hervor. Ein selbst
    /// platziertes `popUp` rückte das offene Menü nach etwa zwei Sekunden noch einmal zurecht.
    private func showMenu() {
        guard let statusItem, let button = statusItem.button else { return }
        hideOverview()
        let menu = menu()
        menu.delegate = self
        statusItem.menu = menu
        button.performClick(nil)
    }

    /// Ohne Menü am Symbol meldet der nächste Klick wieder `clicked`.
    func menuDidClose(_ menu: NSMenu) {
        guard menu === statusItem?.menu else { return }
        statusItem?.menu = nil
    }

    func menu() -> NSMenu { viewModel.isSimplified ? simplifiedMenu() : fullMenu() }

    private func add(_ title: String, _ symbol: String, _ hotkey: HotkeyAction? = nil, to menu: NSMenu, _ action: @escaping () -> Void) {
        let item = ClosureMenuItem(title: title, action: action)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        if let key = hotkey.flatMap(viewModel.shortcut) { item.badge = NSMenuItemBadge(string: key) }
        menu.addItem(item)
    }

    /// Letzte Chats als Untermenü; `open` öffnet den gewählten.
    private func addRecentChats(to menu: NSMenu, open: @escaping (UUID) -> Void) {
        let recent = Self.recentChats(viewModel)
        guard !recent.isEmpty else { return }
        let submenu = NSMenu()
        for chat in recent {
            let item = ClosureMenuItem(title: chat.displayTitle) { open(chat.id) }
            item.state = chat.id == viewModel.activeSessionId ? .on : .off
            submenu.addItem(item)
        }
        let parent = NSMenuItem(title: L("Letzte Chats"), action: nil, keyEquivalent: "")
        parent.image = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)
        parent.submenu = submenu
        menu.addItem(parent)
    }

    /// Schlichte Oberfläche: Aufnahme, Chat, Einstellungen. Alles öffnet das Hauptfenster.
    private func simplifiedMenu() -> NSMenu {
        let menu = NSMenu()
        add(L("Bildausschnitt fragen"), "camera.viewfinder", .screenshot, to: menu) { [weak self] in
            // Erst das Menü ganz verschwinden lassen, sonst ist es auf der Aufnahme.
            DispatchQueue.main.async { self?.captureForMini() }
        }
        add(L("Chat öffnen"), "bubble.left", nil, to: menu) { [weak self] in self?.viewModel.showChat(); self?.openMain() }
        add(L("Neuer Chat"), "square.and.pencil", nil, to: menu) { [weak self] in self?.viewModel.createNewChat(inTopic: nil); self?.openMain() }
        addRecentChats(to: menu) { [weak self] id in
            self?.viewModel.activeSessionId = id
            self?.viewModel.showChat()
            self?.openMain()
        }
        menu.addItem(.separator())
        add(L("Einstellungen …"), "gearshape", nil, to: menu) { [weak self] in self?.viewModel.openSettings(); self?.openMain() }
        add(L("Verso beenden"), "power", nil, to: menu) { NSApp.terminate(nil) }
        return menu
    }

    private func fullMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ symbol: String, _ hotkey: HotkeyAction? = nil, _ action: @escaping () -> Void) {
            self.add(title, symbol, hotkey, to: menu, action)
        }
        add(L("Mini-Fenster"), "macwindow.badge.plus", .miniWindow) { [weak self] in self?.showMini() }
        add(L("Bildausschnitt fragen"), "camera.viewfinder", nil) { [weak self] in self?.captureForMini() }
        if viewModel.isOverlayAvailable { add(L("Overlay"), "viewfinder", .overlay) { [weak self] in self?.actions.openOverlay() } }
        add(L("Zwischenablage erklären"), "doc.on.clipboard", .explainClipboard) { [weak self] in self?.askAboutClipboard() }
        add(L("Auswahl erklären"), "text.magnifyingglass", .explainSelection) { [weak self] in self?.actions.explainSelection() }
        add(L("Neuer Chat"), "square.and.pencil", nil) { [weak self] in self?.newChat() }
        menu.addItem(.separator())
        let due = viewModel.dueFlashcardsCount
        add(due > 0 ? L("Lernen · \(due) fällig") : L("Lernen"), "rectangle.on.rectangle.angled", nil) { [weak self] in
            self?.viewModel.navigate(to: .learn(.today)); self?.openMain()
        }
        addRecentChats(to: menu) { [weak self] id in self?.viewModel.activeSessionId = id; self?.showMini() }
        menu.addItem(.separator())
        add(L("Hauptfenster öffnen"), "macwindow", nil) { [weak self] in self?.openMain() }
        add(L("Einstellungen …"), "gearshape", nil) { [weak self] in self?.viewModel.openSettings(); self?.openMain() }
        menu.addItem(.separator())
        add(L("Verso beenden"), "power", nil) { NSApp.terminate(nil) }
        return menu
    }

    static func recentChats(_ viewModel: ChatViewModel) -> [ChatSession] {
        Array(viewModel.sessions.filter { !$0.messages.isEmpty && !$0.isTemporary }.sorted { $0.lastActivityDate > $1.lastActivityDate }.prefix(6))
    }

    private func newChat() {
        viewModel.createNewChat(inTopic: nil)
        input.text = ""; input.image = nil
        showMini()
    }

    /// Text oder Bild aus der Zwischenablage als Frage vorbereiten (gesendet wird erst mit Enter).
    func askAboutClipboard() {
        let board = NSPasteboard.general
        if viewModel.isSimplified {
            let text = board.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return askInMain(text: text.isEmpty ? nil : L("Erkläre mir das:") + "\n\n" + String(text.prefix(6_000)), image: text.isEmpty ? NSImage(pasteboard: board) : nil)
        }
        startFreshIfStale()
        if let image = NSImage(pasteboard: board), board.string(forType: .string) == nil {
            input.image = image
        } else if let text = board.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            input.text = L("Erkläre mir das:") + "\n\n" + String(text.prefix(6_000))
        }
        showMini()
    }

    /// Frage im Hauptfenster vorbereiten (schlichte Oberfläche); gesendet wird erst mit Enter.
    private func askInMain(text: String?, image: NSImage?) {
        if !actions.isMainWindowVisible() { viewModel.prepareForQuickQuestion() }
        viewModel.showChat()
        openMain()
        if let text { NotificationCenter.default.post(name: .prefillInput, object: nil, userInfo: ["text": text]) }
        if let image { NotificationCenter.default.post(name: .externalScreenshotCaptured, object: image) }
    }

    /// Markierten Text aus einer anderen App im Mini-Fenster erklären.
    func explain(_ text: String) { ask(L("Erkläre mir kurz und klar:") + "\n\n„\(text)“") }

    // MARK: Übersicht

    var isOverviewVisible: Bool { overview?.isVisible == true }

    func showOverview() {
        hasNews = false
        updateIcon()
        hideMini()
        hideOverview()
        let panel = MiniPanel(contentRect: NSRect(x: 0, y: 0, width: MenuOverviewView.width, height: 400),
                              styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        configure(panel, title: L("Verso – Übersicht"))
        panel.onCancel = { [weak self] in self?.hideOverview() }
        let host = NSHostingView(rootView: MenuOverviewView(viewModel: viewModel, actions: overviewActions()))
        host.safeAreaRegions = []   // kein leerer Streifen für die unsichtbare Titelleiste
        panel.contentView = host
        // Erst fertig rechnen, dann zeigen: Sonst wächst das Fenster sichtbar nach.
        let width = MenuOverviewView.width * max(1, viewModel.chatFontSize)
        panel.setContentSize(NSSize(width: width, height: host.fittingSize.height))
        host.layoutSubtreeIfNeeded()
        panel.setContentSize(NSSize(width: width, height: host.fittingSize.height))
        overview = panel
        place(panel)
        if AppStorageLocation.isRunningUnitTests { panel.orderFrontRegardless() } else { panel.makeKeyAndOrderFront(nil) }
        watchOutsideClicks()
    }

    func hideOverview() {
        overview?.orderOut(nil)
        overview = nil   // baut sich beim nächsten Öffnen mit dem aktuellen Stand neu auf
        stopWatchingIfClosed()
    }

    private func overviewActions() -> MenuOverviewView.Actions {
        func closing(_ action: @escaping (MenuBarController) -> Void) -> () -> Void {
            { [weak self] in guard let self else { return }; self.hideOverview(); action(self) }
        }
        return .init(
            capture: { [weak self] in self?.captureForMini() },
            overlay: closing { $0.actions.openOverlay() },
            openMini: closing { $0.showMini() },
            openChat: { [weak self] id in self?.hideOverview(); self?.viewModel.activeSessionId = id; self?.showMini() },
            newChat: closing { $0.newChat() },
            ask: { [weak self] text in self?.hideOverview(); self?.ask(text) },
            clipboard: closing { $0.askAboutClipboard() },
            explainSelection: closing { $0.actions.explainSelection() },
            learn: closing { $0.viewModel.navigate(to: .learn(.today)); $0.openMain() },
            openMain: closing { $0.openMain() },
            settings: closing { $0.viewModel.openSettings(); $0.openMain() },
            readAnswer: { [weak self] in
                guard let vm = self?.viewModel, let id = vm.lastReadableAnswerId else { return }
                vm.readAloud(messageId: id)
            },
            resized: { [weak self] height in
                // Oberkante bleibt stehen, das Fenster wächst nach unten. Rundungsreste aus dem ersten
                // Aufbau verschieben nichts mehr.
                guard let panel = self?.overview, abs(panel.frame.height - height) > 1.5 else { return }
                panel.setFrame(NSRect(x: panel.frame.minX, y: panel.frame.maxY - height, width: panel.frame.width, height: height), display: true)
            },
            drop: { [weak self] files in self?.hideOverview(); return self?.accept(files: files) ?? false },
            quit: { NSApp.terminate(nil) })
    }

    /// Frage aus der Übersicht: gleich senden, die Antwort erscheint im Mini-Fenster.
    func ask(_ text: String) {
        startFreshIfStale()
        if viewModel.activeSession == nil { viewModel.createNewChat(inTopic: nil) }
        showMini()
        if viewModel.isStreaming { input.text = text } else { viewModel.sendMessage(text: text) }
    }

    /// Klick in eine andere App schließt Übersicht und Mini-Fenster wie ein Menü – außer angeheftet.
    private func watchOutsideClicks() {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeForOutsideClick() }
        }
    }

    func closeForOutsideClick() {
        guard !ModalActivity.isActive else { return }
        let mini = isMiniVisible && !input.isPinned
        if mini || isOverviewVisible { closedByClick = (mini, ProcessInfo.processInfo.systemUptime) }
        hideOverview()
        if mini { hideMini() }
    }

    private func stopWatchingIfClosed() {
        guard !isMiniVisible, !isOverviewVisible, let clickMonitor else { return }
        NSEvent.removeMonitor(clickMonitor)
        self.clickMonitor = nil
    }

    private func configure(_ panel: MiniPanel, title: String) {
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.title = title
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        NotificationCenter.default.addObserver(self, selector: #selector(panelDragged), name: .panelDragged, object: panel)
        NotificationCenter.default.addObserver(self, selector: #selector(panelResetPlace), name: .panelResetPlace, object: panel)
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(button)?.isHidden = true }
    }

    // MARK: Mini-Fenster

    var isMiniVisible: Bool { panel?.isVisible == true }

    @objc func toggleMini() {
        if viewModel.isSimplified { return openMain() }
        isMiniVisible ? hideMini() : showMini()
    }

    func openMain() {
        if !input.isPinned { hideMini() }
        hasNews = false
        updateIcon()
        actions.showMainWindow()
    }

    func showMini() {
        if viewModel.isSimplified { return openMain() }
        hideOverview()
        hasNews = false
        updateIcon()
        let isNew = panel == nil
        let panel = panel ?? makePanel()
        self.panel = panel
        if isNew || !input.isPinned { place(panel) }
        // Tests zeigen das Fenster ohne Tastaturfokus.
        if AppStorageLocation.isRunningUnitTests { panel.orderFrontRegardless() } else { panel.makeKeyAndOrderFront(nil) }
        focusInput(panel)
        watchOutsideClicks()
    }

    /// Cursor ins Eingabefeld: Wer das Fenster öffnet, will sofort tippen. Beim ersten Öffnen baut
    /// SwiftUI den Inhalt erst auf, deshalb ein paar Versuche.
    private func focusInput(_ panel: NSPanel, attempt: Int = 0) {
        func editor(_ view: NSView?) -> NSTextView? {
            guard let view else { return nil }
            if let text = view as? NSTextView, text.isEditable, !text.isFieldEditor { return text }
            for child in view.subviews { if let found = editor(child) { return found } }
            return nil
        }
        if let text = editor(panel.contentView), panel.makeFirstResponder(text) { return }
        guard attempt < 10 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard panel.isVisible else { return }
            self?.focusInput(panel, attempt: attempt + 1)
        }
    }

    func hideMini() {
        panel?.orderOut(nil)
        stopWatchingIfClosed()
    }

    private func makePanel() -> MiniPanel {
        let panel = MiniPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 560),
                              styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        configure(panel, title: L("Verso – Mini-Fenster"))
        panel.contentMinSize = NSSize(width: 360, height: 320)
        panel.onCancel = { [weak self] in self?.hideMini() }
        let view = MiniChatView(viewModel: viewModel, input: input, actions: .init(
            capture: { [weak self] in self?.captureForMini() }, openMain: { [weak self] in self?.openMain() },
            close: { [weak self] in self?.hideMini() }, newChat: { [weak self] in self?.newChat() },
            clipboard: { [weak self] in self?.askAboutClipboard() },
            learn: { [weak self] in self?.viewModel.navigate(to: .learn(.today)); self?.openMain() }))
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        panel.contentView = host
        if !AppStorageLocation.isRunningUnitTests { panel.setFrameAutosaveName("VersoMiniWindow") }
        return panel
    }

    // MARK: Lage

    /// Wo der Nutzer Übersicht oder Mini-Chat zuletzt hingezogen hat (Mitte der Oberkante, für beide gemeinsam).
    private static let placeKey = "menuPanelTopCenter"
    static var storedPlace: NSPoint? {
        get { (UserDefaults.standard.array(forKey: placeKey) as? [Double]).flatMap { $0.count == 2 ? NSPoint(x: $0[0], y: $0[1]) : nil } }
        set { UserDefaults.standard.set(newValue.map { [Double($0.x), Double($0.y)] }, forKey: placeKey) }
    }

    /// Losgelassen: Stelle merken.
    @objc private func panelDragged(_ note: Notification) {
        guard let panel = note.object as? NSPanel, viewModel.tuning.panelPlace == .remembered else { return }
        // Halb hinausgezogen: ganz auf den Bildschirm rücken und diese Stelle merken.
        if let visible = (panel.screen ?? NSScreen.main)?.visibleFrame {
            panel.setFrameOrigin(Self.origin(topCenter: NSPoint(x: panel.frame.midX, y: panel.frame.maxY), size: panel.frame.size, visible: visible))
        }
        Self.storedPlace = NSPoint(x: panel.frame.midX, y: panel.frame.maxY)
    }

    /// Doppelklick auf den Griff: zurück unter das Symbol.
    @objc private func panelResetPlace(_ note: Notification) {
        guard let panel = note.object as? NSPanel else { return }
        Self.storedPlace = nil
        place(panel)
    }

    /// Fensterecke zu einer Mitte der Oberkante, ganz auf dem sichtbaren Teil des Bildschirms.
    static func origin(topCenter: NSPoint, size: NSSize, visible: NSRect) -> NSPoint {
        NSPoint(x: min(max(topCenter.x - size.width / 2, visible.minX + 8), visible.maxX - size.width - 8),
                y: min(max(topCenter.y - size.height, visible.minY + 8), visible.maxY - size.height - 6))
    }

    /// An die gemerkte Stelle, sonst unter das Symbol.
    private func place(_ panel: NSPanel) {
        if viewModel.tuning.panelPlace == .remembered, let stored = Self.storedPlace,
           let screen = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(stored) }) {
            return panel.setFrameOrigin(Self.origin(topCenter: stored, size: panel.frame.size, visible: screen.visibleFrame))
        }
        let screen = statusItem?.button?.window?.screen ?? NSScreen.main
        guard let screen else { return }
        let visible = screen.visibleFrame
        // Hat das Symbol neben der Kamera keinen Platz, liegt sein Fenster irgendwo: dann rechts oben.
        let anchor = (statusItem?.button?.window?.frame).flatMap { $0.midX > (screen.auxiliaryTopRightArea?.minX ?? screen.frame.minX) ? $0 : nil }
        let top = NSPoint(x: anchor?.midX ?? visible.maxX, y: visible.maxY)
        panel.setFrameOrigin(Self.origin(topCenter: top, size: panel.frame.size, visible: visible))
    }

    // MARK: Ablegen auf dem Symbol (das Fenster des Symbols fragt seinen Delegate)

    @objc func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    @objc func performDragOperation(_ sender: NSDraggingInfo) -> Bool { accept(sender.draggingPasteboard) }

    @discardableResult
    func accept(_ board: NSPasteboard) -> Bool {
        let files = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !files.isEmpty { return accept(files: files) }
        if viewModel.isSimplified {
            let image = NSImage(pasteboard: board), text = image == nil ? board.string(forType: .string) : nil
            guard image != nil || text?.isEmpty == false else { return false }
            askInMain(text: text, image: image)
            return true
        }
        startFreshIfStale()
        if let image = NSImage(pasteboard: board) {
            input.image = image
        } else if let text = board.string(forType: .string), !text.isEmpty {
            input.text = text
        } else { return false }
        showMini()
        return true
    }
}

extension MenuBarController {
    /// Dateien an den Chat hängen (abgelegt auf Symbol oder Übersicht) und im Mini-Chat weitermachen.
    func accept(files: [URL]) -> Bool {
        guard !files.isEmpty else { return false }
        if viewModel.isSimplified { askInMain(text: nil, image: nil) } else { startFreshIfStale() }
        if viewModel.activeSession == nil { viewModel.createNewChat(inTopic: nil) }
        for file in files {
            if let image = NSImage(contentsOf: file), file.pathExtension.lowercased() != "pdf" {
                if viewModel.isSimplified { NotificationCenter.default.post(name: .externalScreenshotCaptured, object: image) } else { input.image = image }
            }
            else if viewModel.transcriptionEnabled, InputArea.isAudio(file) { viewModel.addAudioTranscript(url: file) }
            else { viewModel.addDocument(url: file) }
        }
        showMini()
        return true
    }
}

/// Panel ohne Titelknöpfe, das trotzdem Tastatureingaben annimmt; Esc schließt.
final class MiniPanel: NSPanel {
    var onCancel: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel() }
}

final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void
    init(title: String, action: @escaping () -> Void) {
        run = action
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError("init(coder:)") }
    @objc private func fire() { run() }
}

/// Das Verso-Zeichen als einfarbiges Menüleisten-Symbol: Blatt und gewendete Karte.
enum MenuBarIcon {
    enum State { case idle, working, news }

    static func image(_ state: State) -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
            func card(_ center: NSPoint, _ size: NSSize, _ degrees: CGFloat) -> NSBezierPath {
                let path = NSBezierPath(roundedRect: NSRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height), xRadius: 2.4, yRadius: 2.4)
                var transform = AffineTransform(translationByX: center.x, byY: center.y)
                transform.rotate(byDegrees: degrees)
                path.transform(using: transform)
                return path
            }
            NSColor.black.set()
            // Hinteres Blatt als Umriss, vordere Karte gefüllt mit zwei ausgesparten Zeilen.
            let back = card(NSPoint(x: 8.2, y: 10.9), NSSize(width: 12.4, height: 9), 9)
            back.lineWidth = 1.4
            back.stroke()
            let front = card(NSPoint(x: 11.2, y: 6.8), NSSize(width: 13, height: 9.2), -5)
            NSGraphicsContext.current?.compositingOperation = .clear
            let gap = card(NSPoint(x: 11.2, y: 6.8), NSSize(width: 15.4, height: 11.6), -5)
            gap.fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            front.fill()
            NSGraphicsContext.current?.compositingOperation = .clear
            for (y, width) in [(8.4, 7.4), (5.4, 4.8)] as [(CGFloat, CGFloat)] {
                let line = NSBezierPath(roundedRect: NSRect(x: 7.2, y: y - 0.65, width: state == .working && y < 6 ? 7.4 : width, height: 1.3), xRadius: 0.65, yRadius: 0.65)
                line.fill()
            }
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            if state != .idle {
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: NSRect(x: 12.6, y: 10.6, width: 7.4, height: 7.4)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                let dot = NSBezierPath(ovalIn: NSRect(x: 13.9, y: 11.9, width: 4.8, height: 4.8))
                if state == .news { dot.fill() } else { dot.lineWidth = 1.3; dot.stroke() }
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = switch state {
        case .idle: "Verso"
        case .working: L("Verso antwortet gerade")
        case .news: L("Verso: Antwort ist fertig")
        }
        return image
    }
}
