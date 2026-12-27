import SwiftUI
import AppKit
import Combine
import os

/// Start direkt über AppKit. Mit einer SwiftUI-`App` ersetzte deren Standardmenü nach dem Start das
/// eigene: Neuer Chat (⌘N), Bearbeiten, Suche und Schriftgröße fehlten in der Menüleiste.
@main
enum VersoMain {
    @MainActor private static let delegate = AppDelegate()

    @MainActor static func main() {
        let app = NSApplication.shared
        app.delegate = delegate
        app.run()
    }
}

class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    /// Hauptfenster: schwebendes NSPanel („Immer im Vordergrund“, Standard) oder normales
    /// NSWindow (Darstellung → Fenster). Siehe applyWindowMode(alwaysOnTop:).
    var window: NSWindow?
    var viewModel: ChatViewModel?
    var menuBar: MenuBarController?
    var overlay: OverlayController?
    var overlayWindows: OverlayWindows?
    private var services: SystemServices?
    var localKeyboardShortcutMonitor: Any?
    var cancellables = Set<AnyCancellable>()
    /// Fenster des Berechtigungs-Assistenten (erster Start + erneut über Einstellungen).
    var permissionOnboardingWindow: NSWindow?
    /// Fenster des Einrichtungs-Assistenten (erster Start + Einstellungen → Erweitert).
    var setupAssistantWindow: NSWindow?
    private var setupAssistantCloseObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Erster Start nach der Umbenennung: ausgewählte Einstellungen aus LernAssist übernehmen
        // (Datenordner und Schlüsselbund ziehen beim ersten Zugriff selbst nach).
        if !AppStorageLocation.isRunningUnitTests, ProcessInfo.processInfo.environment["VERSO_DATA_DIR"] == nil {
            LegacyMigration.migrateDefaultsIfNeeded()
        }
        let vm = ChatViewModel()
        self.viewModel = vm

        // Immer ein minimales App-Menü (v.a. für Cmd+Q) setzen, unabhängig von Dock-Icon/
        // Menüleisten-Symbol – siehe setupGlobalKeyboardShortcutFallback() für den Fall, dass die
        // App gar keine eigene System-Menüleiste zeigt (activation policy .accessory).
        setupMainMenu()
        // Sprachwechsel: Menüs neu aufbauen (SwiftUI baut sich selbst neu auf).
        NotificationCenter.default.addObserver(forName: .appLanguageChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setupMainMenu() }
        }
        setupGlobalKeyboardShortcutFallback()
        ScrollChaining.shared.install()

        // Dock-Icon (isMenuBarApp) und Menüleisten-Symbol (showMenuBarIcon) sind zwei Einstellungen;
        // beide zugleich aus geht nicht (siehe ChatViewModel).
        //
        // Live an- und abschalten, sobald sich die Einstellung ändert. $isMenuBarApp liefert beim
        // Abonnieren sofort den aktuellen Wert und richtet damit auch den Anfangszustand ein.
        // Test- und Demo-Starts (VERSO_DATA_DIR, Unit-Test-Host) holen sich beim Start nicht den
        // Vordergrund, damit keine Tastenanschläge aus anderen Apps im Testfenster landen.
        var isFirstPolicy = true
        let quietStart = AppStorageLocation.isRunningUnitTests || ProcessInfo.processInfo.environment["VERSO_DATA_DIR"] != nil
        vm.$isMenuBarApp
            .removeDuplicates()
            .sink { hide in
                NSApp.setActivationPolicy(hide ? .accessory : .regular)
                defer { isFirstPolicy = false }
                if isFirstPolicy && quietStart { return }
                // Nach einem Policy-Wechsel zur Laufzeit reaktiviert AppKit die App nicht von
                // selbst neu – ohne das hier bleibt das Dock-Icon teils bis zum nächsten
                // Fokuswechsel sichtbar bzw. das Fenster verliert kurzzeitig den Vordergrund.
                NSApp.activate(ignoringOtherApps: true)
            }
            .store(in: &cancellables)

        menuBar = MenuBarController(viewModel: vm, actions: .init(
            showMainWindow: { [weak self] in self?.showWindow() },
            isMainWindowVisible: { [weak self] in self?.window?.isVisible == true },
            toggleMainWindow: { [weak self] in self?.handleToggleWindow() },
            screenshotToMainWindow: { [weak self] in self?.handleScreenshot() },
            explainSelection: { [weak self] in self?.handleExplainSelection() },
            hideMainWindow: { [weak self] in self?.window?.orderOut(nil) },
            openOverlay: { [weak self] in self?.handleOverlay() },
            hideOverlay: { [weak self] in self?.overlayWindows?.setHidden($0) }))
        setupOverlay(vm)
        // Live an-/abschalten, sobald die Einstellung sich ändert – kein Neustart mehr nötig.
        // $showMenuBarIcon liefert beim Abonnieren sofort den aktuellen Wert, das übernimmt daher
        // gleich auch das initiale Einrichten (kein separater "if vm.showMenuBarIcon { ... }" nötig).
        vm.$showMenuBarIcon
            .removeDuplicates()
            .sink { [weak self] show in
                self?.menuBar?.setVisible(show)
            }
            .store(in: &cancellables)

        setupFloatingWindow(vm: vm)
        applyHotkeys(from: vm)
        // /screenshot im Chat nutzt denselben Ablauf wie der Hotkey.
        NotificationCenter.default.addObserver(forName: .screenshotRequested, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleScreenshot() }
        }

        // Wenn Settings geändert werden → Hotkeys neu verdrahten
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(hotkeySettingsChanged),
            name: .hotkeySettingsChanged,
            object: nil
        )

        // Berechtigungs-Assistent erneut anzeigen (aus Einstellungen → Erweitert)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(showPermissionOnboardingRequested),
            name: .showPermissionOnboarding,
            object: nil
        )

        // Settings-Scene-Redirect-Fenster (Cmd+,) sicher schließen
        // Initialisiere Coding Environment asynchron im Hintergrund.
        // Task.detached statt DispatchQueue: CodingEnvironment ist `nonisolated`, aber ein
        // gewöhnliches `Task { }` würde hier trotzdem die Main-Actor-Affinität des aufrufenden
        // Kontexts (applicationDidFinishLaunching) erben – detached vermeidet das explizit.
        // Eigene Python-3.12-Umgebung (uv) im Hintergrund einrichten; Status in Einstellungen → Tools.
        // Testläufe ohne eigenen Datenordner laden keine Umgebung herunter.
        if !AppStorageLocation.isRunningUnitTests || ProcessInfo.processInfo.environment["VERSO_DATA_DIR"] != nil { vm.setupPythonEnvironment() }
        PowerManager.shared.startMonitoring()
        if !AppStorageLocation.isRunningUnitTests {
            Task { await ResearchUsageStore.shared.adoptToolHistory() }
            if vm.readAloudEnabled { Task { await AppleVoiceCache.shared.load() } }
        }
        ReadAloudHighlighter.shared.onReadFrom = { [weak vm] id, text in vm?.readAloud(messageId: id, from: text) }

        // Hang-Watchdog: erkennt einen blockierten Main-Thread und sichert einen vollständigen
        // Backtrace per /usr/bin/sample als hang-report.txt im Datenordner.
        if !AppStorageLocation.isRunningUnitTests { installHangWatchdog() }

        // Einrichtung beim ersten Start, auch nach der Übernahme aus LernAssist (enthält die
        // Berechtigungen). Danach erscheint nur noch der Berechtigungs-Assistent: Bedienungshilfen für
        // „Auswahl erklären“, Bildschirmaufnahme für Screenshots, mit Live-Status. „Fertig“ schließt ihn
        // ab, „Später“ pausiert ihn 14 Tage. In den Einstellungen lässt er sich jederzeit öffnen.
        let snoozedUntil = UserDefaults.standard.object(forKey: "permissionOnboardingSnoozedUntil") as? Date ?? .distantPast
        if AppStorageLocation.isRunningUnitTests {
            // Der Test-Host öffnet keine Assistenten.
        } else if vm.needsSetup, snoozedUntil < Date() {
            showSetupAssistant(activate: !quietStart)
        } else if !UserDefaults.standard.bool(forKey: "hasCompletedPermissionOnboarding"), snoozedUntil < Date() {
            showPermissionOnboarding()
        }
        NotificationCenter.default.addObserver(forName: .showSetupAssistant, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showSetupAssistant() }
        }

        // Startoption für UI-Tests: Verso --open-settings-tab=<Tab> öffnet die Einstellungen nach dem
        // Start direkt auf dem benannten Tab.
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--open-settings-tab=") }) {
            let tab = String(arg.dropFirst("--open-settings-tab=".count))
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                NotificationCenter.default.post(name: .openSettingsRequested, object: nil, userInfo: ["tab": tab])
            }
        }
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--select-session=") }) {
            let query = String(arg.dropFirst("--select-session=".count)).lowercased()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak vm] in
                guard let vm else { return }
                if let match = vm.sessions.first(where: { $0.title.lowercased().contains(query) }) {
                    vm.activeSessionId = match.id
                }
            }
        }
        // Startoption für Bilder und Rundgänge: --open-route=learn[:today|cards|mistakes|stats] oder
        // --open-route=topic:<Name> öffnet den Bereich; --window-size=<Breite>x<Höhe> setzt die Größe
        // des Hauptfensters.
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--open-route=") }) {
            let parts = String(arg.dropFirst("--open-route=".count)).split(separator: ":", maxSplits: 1).map(String.init)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak vm] in
                guard let vm else { return }
                switch parts.first {
                case "learn":
                    vm.navigate(to: .learn(LearnSection(rawValue: parts.count > 1 ? parts[1] : "") ?? .today))
                case "topic" where parts.count > 1:
                    if let topic = vm.topics.first(where: { $0.name.lowercased() == parts[1].lowercased() }) {
                        vm.navigate(to: .topic(topic.id))
                    }
                default:
                    break
                }
            }
        }
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--window-size=") }) {
            let size = String(arg.dropFirst("--window-size=".count)).split(separator: "x").compactMap { Double($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard size.count == 2, let window = self?.window else { return }
                window.setContentSize(NSSize(width: size[0], height: size[1]))
                window.center()
            }
        }
        if CommandLine.arguments.contains("--welcome") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak vm] in
                vm?.activeSessionId = UUID()
            }
        }
        if CommandLine.arguments.contains("--mock-telemetry") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak vm] in
                guard let vm else { return }
                vm.currentMetrics = ChatMetrics(
                    promptTokens: 1840,
                    completionTokens: 512,
                    cachedTokens: 920,
                    tokensPerSecond: 68.4,
                    prefillTokensPerSecond: 418.0,
                    timeToFirstToken: 0.42,
                    totalDuration: 7.9,
                    contextWindowSize: 32768,
                    isPrefilling: false,
                    prefillElapsed: 0.42,
                    tpsHistory: [48, 55, 61, 64, 63, 66, 69, 71, 68, 65, 67, 70, 72, 69, 66, 68, 71, 69, 67, 68.4]
                )
                for p in vm.profiles where (vm.cachedModelsByProfile[p.id] ?? []).isEmpty {
                    vm.cachedModelsByProfile[p.id] = [
                        (id: p.model, contextWindow: p.contextSizeOverride ?? 32768),
                        (id: "Qwen3-30B-A3B-Instruct-8bit", contextWindow: 32768),
                        (id: "Qwen2.5-VL-7B-Instruct-8bit", contextWindow: 16384)
                    ]
                }
            }
        }
        // Startoption für UI-Tests: --settings-then-tab=<Tab> öffnet die Einstellungen auf dem
        // Standard-Tab und schaltet nach 2,5 s auf den benannten Tab, wie ein Klick in der Seitenleiste.
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--settings-then-tab=") }) {
            let tab = String(arg.dropFirst("--settings-then-tab=".count))
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                NotificationCenter.default.post(name: .openSettingsRequested, object: nil)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) {
                NotificationCenter.default.post(name: .debugSwitchSettingsTab, object: nil, userInfo: ["tab": tab])
            }
        }
        // Startoption für UI-Tests: --resize-stress[=<Tab>] öffnet die Einstellungen auf dem Tab
        // (Standard: Learning) und ändert danach mehrfach die Größe des Hauptfensters.
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--resize-stress") }) {
            let tab: String
            if arg.contains("=") {
                tab = String(arg.dropFirst("--resize-stress=".count))
            } else {
                tab = "Learning"
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                NotificationCenter.default.post(name: .openSettingsRequested, object: nil, userInfo: ["tab": tab])
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) {
                self.runResizeStress()
            }
        }
    }

    /// Resize-Stresstest: ändert die Größe des Hauptfensters in 7 Schritten über 5 s, während die
    /// Einstellungen offen sind.
    private func runResizeStress() {
        guard let panel = window else { return }
        let sizes: [CGSize] = [
            CGSize(width: 950, height: 720),
            CGSize(width: 700, height: 520),
            CGSize(width: 1150, height: 820),
            CGSize(width: 620, height: 460),
            CGSize(width: 1020, height: 640),
            CGSize(width: 800, height: 600),
        ]
        var step = 0
        Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { timer in
            guard step < sizes.count else { timer.invalidate(); return }
            var frame = panel.frame
            frame.size = sizes[step]
            panel.setFrame(frame, display: true)
            step += 1
        }
    }

    // MARK: - Einrichtungs-Assistent

    func showSetupAssistant(activate: Bool = true) {
        guard let viewModel else { return }
        if let existing = setupAssistantWindow, existing.isVisible {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: SetupAssistantView.size),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = L("Verso einrichten")
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.isMovableByWindowBackground = false
        window.center()
        window.contentView = NSHostingView(rootView: SetupAssistantView(viewModel: viewModel) { [weak self] openSettings in
            self?.setupAssistantWindow?.close()
            if openSettings { self?.viewModel?.openSettings() }
        })
        // „Später“ oder Fenster geschlossen ohne Abschluss: in zwei Wochen erneut fragen.
        setupAssistantCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.viewModel?.needsSetup == true {
                        UserDefaults.standard.set(Date().addingTimeInterval(14 * 86_400), forKey: "permissionOnboardingSnoozedUntil")
                    }
                    if let observer = self.setupAssistantCloseObserver { NotificationCenter.default.removeObserver(observer) }
                    self.setupAssistantCloseObserver = nil
                    self.setupAssistantWindow = nil
                }
            }
        setupAssistantWindow = window
        guard activate else { window.orderFront(nil); return }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Berechtigungs-Assistent

    /// Zeigt das Berechtigungs-Fenster (idempotent: bereits geöffnet → nur nach vorn holen).
    func showPermissionOnboarding() {
        if let existing = permissionOnboardingWindow, existing.isVisible {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 470),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = L("Berechtigungen einrichten")
        panel.isReleasedWhenClosed = false
        // Nicht schweben: Die Systemeinstellungen, die der Assistent öffnet, müssen davor liegen können.
        // Nur wenn das Hauptfenster selbst immer vorn steht, muss er auf dieselbe Ebene.
        panel.level = window?.level ?? .normal
        // Nie beliebigen Panel-/Sheet-Hintergrund als Drag-Fläche verwenden. Unter macOS 26
        // kann ein Klick in ein SwiftUI-Sheet sonst eine nicht terminierende AppKit-Tracking-
        // Session starten (Hauptthread im Eventloop idle, aber keine Eingaben mehr erreichbar).
        // Bewegen bleibt über die explizite Griff-Fläche in ChatView möglich.
        panel.isMovableByWindowBackground = false
        panel.center()
        panel.contentView = NSHostingView(rootView: PermissionOnboardingView { [weak self] completed in
            self?.closePermissionOnboarding(completed: completed)
        })
        permissionOnboardingWindow = panel
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func closePermissionOnboarding(completed: Bool) {
        // completed=true setzt die View bereits selbst (AppStorage) – hier nur noch der
        // einmalige UserDefaults-Fallback für den Fall, dass die App vor dem nächsten Start
        // nicht mehr durch den SwiftUI-Pfad kommt (gleicher Standard-Defaults-Store).
        if completed {
            UserDefaults.standard.set(true, forKey: "hasCompletedPermissionOnboarding")
        } else {
            UserDefaults.standard.set(Date().addingTimeInterval(14 * 86_400), forKey: "permissionOnboardingSnoozedUntil")
        }
        permissionOnboardingWindow?.orderOut(nil)
    }

    // MARK: - App-Menü / Beenden

    /// Minimales App-Menü mit u.a. Cmd+Q – relevant vor allem im `.regular`-Modus (Dock-Icon
    /// sichtbar), wo eine System-Menüleiste tatsächlich angezeigt wird.
    func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenuItem.submenu = appMenu

        appMenu.addItem(withTitle: L("Über Verso"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        let settingsItem = appMenu.addItem(withTitle: L("Einstellungen …"), action: #selector(openSettingsFromMenu), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: L("Verso ausblenden"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: L("Andere ausblenden"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: L("Alle einblenden"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: L("Verso beenden"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        // Ablage: Fenster zurückholen (das Panel ist sonst nur per Hotkey/Dock erreichbar) und
        // neuer Chat per ⌘N.
        let fileMenuItem = NSMenuItem()
        mainMenu.addItem(fileMenuItem)
        let fileMenu = NSMenu(title: L("Ablage"))
        fileMenuItem.submenu = fileMenu
        let newChat = fileMenu.addItem(withTitle: L("Neuer Chat"), action: #selector(newChatFromMenu), keyEquivalent: "n")
        newChat.target = self
        let showItem = fileMenu.addItem(withTitle: L("Verso-Fenster zeigen"), action: #selector(showWindowFromMenu), keyEquivalent: "0")
        showItem.target = self
        fileMenu.addItem(NSMenuItem.separator())
        fileMenu.addItem(withTitle: L("Fenster schließen"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        // Bearbeiten-Menü: AppKit leitet ⌘C/V/X/A/Z über die Key-Equivalents dieser Menüpunkte an den
        // First Responder weiter. Ein selbst gesetztes mainMenu ersetzt das Standardmenü von SwiftUI,
        // deshalb muss das Bearbeiten-Menü hier ausdrücklich angelegt werden.
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: L("Bearbeiten"))
        editMenuItem.submenu = editMenu
        editMenu.addItem(withTitle: L("Rückgängig"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: L("Wiederholen"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: L("Ausschneiden"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L("Kopieren"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L("Einfügen"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L("Alles auswählen"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(NSMenuItem.separator())
        let findItem = editMenu.addItem(withTitle: L("Im Chat suchen …"), action: #selector(findInChatFromMenu), keyEquivalent: "f")
        findItem.target = self

        // Darstellung: Seitenleiste und Schriftgröße im Chat.
        let viewMenuItem = NSMenuItem()
        mainMenu.addItem(viewMenuItem)
        let viewMenu = NSMenu(title: Loc.current == .english ? "View" : "Darstellung")
        viewMenuItem.submenu = viewMenu
        let sidebarItem = viewMenu.addItem(withTitle: L("Seitenleiste ein-/ausblenden"), action: #selector(toggleSidebarFromMenu), keyEquivalent: "s")
        sidebarItem.keyEquivalentModifierMask = [.command, .option]
        sidebarItem.target = self
        let searchItem = viewMenu.addItem(withTitle: L("Themen, Chats und Karten suchen"), action: #selector(focusSidebarSearchFromMenu), keyEquivalent: "f")
        searchItem.keyEquivalentModifierMask = [.command, .shift]
        searchItem.target = self
        viewMenu.addItem(NSMenuItem.separator())
        let learnItem = viewMenu.addItem(withTitle: L("Lernen"), action: #selector(showLearnFromMenu), keyEquivalent: "1")
        learnItem.target = self
        let topicItem = viewMenu.addItem(withTitle: L("Thema dieses Chats"), action: #selector(showTopicFromMenu), keyEquivalent: "2")
        topicItem.target = self
        viewMenu.addItem(NSMenuItem.separator())
        let readItem = viewMenu.addItem(withTitle: L("Letzte Antwort vorlesen"), action: #selector(toggleReadAloudFromMenu), keyEquivalent: "")
        readItem.target = self
        viewMenu.addItem(NSMenuItem.separator())
        let biggerItem = viewMenu.addItem(withTitle: L("Schrift größer"), action: #selector(increaseChatFontFromMenu), keyEquivalent: "+")
        biggerItem.target = self
        let smallerItem = viewMenu.addItem(withTitle: L("Schrift kleiner"), action: #selector(decreaseChatFontFromMenu), keyEquivalent: "-")
        smallerItem.target = self
        let resetItem = viewMenu.addItem(withTitle: L("Normale Schriftgröße"), action: #selector(resetChatFontFromMenu), keyEquivalent: "0")
        resetItem.keyEquivalentModifierMask = [.command, .option]
        resetItem.target = self

        // Fenster: Übersicht und Mini-Fenster auch hier, falls das Symbol in der Menüleiste keinen Platz hat.
        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: L("Fenster"))
        windowMenuItem.submenu = windowMenu
        windowMenu.addItem(withTitle: L("Im Dock ablegen"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: L("Zoomen"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(NSMenuItem.separator())
        let overviewItem = windowMenu.addItem(withTitle: L("Übersicht"), action: #selector(showOverviewFromMenu), keyEquivalent: "")
        overviewItem.target = self
        let miniItem = windowMenu.addItem(withTitle: L("Mini-Fenster"), action: #selector(toggleMiniFromMenu), keyEquivalent: "")
        miniItem.target = self
        windowMenu.addItem(NSMenuItem.separator())
        windowMenu.addItem(withTitle: L("Alle nach vorne bringen"), action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    /// Zwei Zwecke in einem lokalen Event-Monitor:
    ///
    /// 1. Cmd+Q: `.accessory`-Apps (Dock-Icon ausgeblendet) bekommen keine eigene System-
    ///    Menüleiste, wodurch das Cmd+Q im App-Menü dort nicht zuverlässig greift.
    ///
    /// 2. Cmd+C/V/X/A: Trotz des Bearbeiten-Menüs in `setupMainMenu()` (das für die normale
    ///    Menü-Key-Equivalent-Auflösung nötig ist) routete Cmd+V in Textfeldern innerhalb des
    ///    manuell erstellten NSPanel weiterhin nicht zuverlässig zum First Responder – das Panel
    ///    wird nicht über eine normale SwiftUI-WindowGroup verwaltet, wodurch `performKeyEquivalent`
    ///    den First Responder des Feld-Editors offenbar nicht immer korrekt auflöst. Statt uns auf
    ///    diese Auflösung zu verlassen, senden wir die Standard-Editieraktion hier direkt und
    ///    zuverlässig per `NSApp.sendAction` an den First Responder – exakt der Mechanismus, den
    ///    auch ein Klick auf "Bearbeiten > Einfügen" nutzen würde, nur ohne den (hier offenbar
    ///    unzuverlässigen) Umweg über die Menü-Key-Equivalent-Auflösung.
    ///
    /// In beiden Fällen wird der Event durch `return nil` konsumiert, damit er nicht zusätzlich
    /// noch über das Bearbeiten-Menü ein zweites Mal verarbeitet wird (kein Doppel-Paste).
    func setupGlobalKeyboardShortcutFallback() {
        localKeyboardShortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Esc schließt einen Overlay-Dialog bzw. führt aus Einstellungen, Archiv und Papierkorb
            // zurück – nur im Hauptfenster (Popover und Menüs sind eigene Fenster).
            if event.keyCode == 53, let self, let vm = self.viewModel,
               event.window != nil, event.window === self.window {
                if vm.overlay != nil { vm.overlay = nil; return nil }
                if !vm.route.isChat { vm.goBack(); return nil }
            }
            guard event.modifierFlags.contains(.command) else { return event }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "q":
                NSApp.terminate(nil)
                return nil
            case "n" where !event.modifierFlags.contains(.shift) && !event.modifierFlags.contains(.option):
                self?.newChatFromMenu()
                return nil
            case "," where !event.modifierFlags.contains(.shift) && !event.modifierFlags.contains(.option):
                self?.openSettingsFromMenu()
                return nil
            // Auch ohne Menüleiste (Dock-Symbol ausgeblendet).
            case "1" where event.modifierFlags.intersection([.shift, .option, .control]).isEmpty:
                self?.showLearnFromMenu()
                return nil
            case "2" where event.modifierFlags.intersection([.shift, .option, .control]).isEmpty:
                self?.showTopicFromMenu()
                return nil
            case "f" where event.modifierFlags.contains(.shift):
                self?.focusSidebarSearchFromMenu()
                return nil
            case "[" where !(self?.viewModel?.route.isChat ?? true):
                self?.viewModel?.goBack()
                return nil
            case "v":
                NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
                return nil
            case "c":
                NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
                return nil
            case "x":
                NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
                return nil
            case "a":
                NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
                return nil
            default:
                return event
            }
        }
    }

    // MARK: - Fenster

    func setupFloatingWindow(vm: ChatViewModel) {
        // Vibrancy-Hintergrund: NSVisualEffectView mit behindWindow-Blending statt einer opaken
        // Fensterfarbe. Das Fenster übernimmt die Farben dessen, was dahinter liegt; darauf wirken die
        // Glasflächen der Bedienelemente.
        let effect = NSVisualEffectView()
        effect.material = .underWindowBackground
        effect.blendingMode = .behindWindow
        effect.state = .active

        let hosting = NSHostingView(rootView: ChatView(viewModel: vm))
        // Die Fenstergrenzen stehen fest. Sonst misst AppKit bei jedem Textstück den ganzen Inhalt neu.
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(hosting)
        // Die SwiftUI-Fläche ist an alle Kanten des Effekt-Views gepinnt. Autoresizing allein reicht
        // nicht: Der Hosting-View startet ohne eigenen Frame und würde nicht mit dem Fenster wachsen.
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: effect.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])

        let window = Self.makeMainWindow(alwaysOnTop: vm.alwaysOnTop)
        window.contentView = effect
        window.center()
        // Direkt nach dem Aufbau ausdrücklich nach vorn holen, damit das Fenster bei jeder Startart
        // (open, Dock, Autostart) sichtbar ist.
        window.makeKeyAndOrderFront(nil)
        self.window = window
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: nil)

        // „Immer im Vordergrund“ live umschalten (der erste Wert ist schon angewendet).
        vm.$alwaysOnTop
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] onTop in self?.applyWindowMode(alwaysOnTop: onTop) }
            .store(in: &cancellables)
    }

    @objc private func windowWillClose(_ note: Notification) {
        guard note.object as? NSWindow === window else { return }
        viewModel?.mainWindowClosed()
    }

    /// Baut das Hauptfenster passend zur Einstellung: schwebendes, nicht aktivierendes Panel auf
    /// allen Spaces – oder ein normales Fenster.
    static func makeMainWindow(alwaysOnTop: Bool) -> NSWindow {
        let rect = NSRect(x: 0, y: 0, width: 800, height: 600)
        let window: NSWindow
        if alwaysOnTop {
            let panel = NSPanel(
                contentRect: rect,
                styleMask: [.titled, .closable, .miniaturizable, .resizable,
                            .fullSizeContentView, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window = panel
        } else {
            window = NSWindow(
                contentRect: rect,
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.level = .normal
            window.collectionBehavior = [.fullScreenPrimary]
        }
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "Verso"
        // Der Panel- oder Sheet-Hintergrund ist nie Drag-Fläche: Unter macOS 26 kann ein Klick in ein
        // SwiftUI-Sheet sonst eine nicht endende AppKit-Tracking-Session starten. Bewegen geht über die
        // Griff-Fläche (WindowDragHandle) in ChatView.
        window.isMovableByWindowBackground = false
        window.hasShadow = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = false
        window.contentMinSize = NSSize(width: 400, height: 400)
        return window
    }

    /// Wechselt zwischen Panel und normalem Fenster. Der Inhalt (SwiftUI-Hierarchie samt
    /// Chat-Zustand) wird umgehängt, nicht neu aufgebaut; Position und Größe bleiben.
    func applyWindowMode(alwaysOnTop: Bool) {
        guard let old = window else { return }
        let isNowPanel = old is NSPanel
        guard isNowPanel != alwaysOnTop else { return }
        let frame = old.frame
        let wasVisible = old.isVisible
        let content = old.contentView
        old.contentView = nil

        let replacement = Self.makeMainWindow(alwaysOnTop: alwaysOnTop)
        replacement.contentView = content
        replacement.setFrame(frame, display: false)
        window = replacement
        old.close()
        if wasVisible {
            replacement.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        AppLog.ui.info("Hauptfenster: \(alwaysOnTop ? "immer im Vordergrund" : "normales Fenster")")
    }
    
    // MARK: - Hotkeys verdrahten

    /// Liest die Hotkey-Map aus dem ViewModel (aus settings.json) und registriert alle Aktionen.
    func applyHotkeys(from vm: ChatViewModel) {
        let mgr = GlobalHotkeyManager.shared
        mgr.unregisterAll()

        for action in HotkeyAction.allCases {
            guard let hotkey = vm.hotkeys[action], vm.isOverlayAvailable || !action.needsOverlay else { continue }
            mgr.register(action: action, hotkey: hotkey)
        }

        // Callbacks
        mgr.handlers[.toggleWindow]  = { [weak self] in self?.handleToggleWindow() }
        mgr.handlers[.screenshot]    = { [weak self] in self?.handleScreenshot() }
        mgr.handlers[.newChat]       = { [weak self] in self?.viewModel?.createNewChatHere() }
        mgr.handlers[.toggleSidebar] = {
            NotificationCenter.default.post(name: .toggleSidebar, object: nil)
        }
        mgr.handlers[.miniWindow] = { [weak self] in self?.menuBar?.toggleMini() }
        mgr.handlers[.overview] = { [weak self] in self?.showOverviewFromMenu() }
        mgr.handlers[.explainClipboard] = { [weak self] in self?.menuBar?.askAboutClipboard() }
        mgr.handlers[.readAnswer] = { [weak self] in self?.toggleReadAloudFromMenu() }
        mgr.handlers[.explainSelection] = { [weak self] in self?.handleExplainSelection() }
        mgr.handlers[.overlay] = { [weak self] in self?.handleOverlay() }
        mgr.handlers[.overlayMode] = { [weak self] in Task { await self?.overlay?.toggleMode() } }
        mgr.handlers[.overlayPlay] = { [weak self] in Task { await self?.overlay?.toggleReading() } }
        mgr.handlers[.readSelection] = { [weak self] in self?.handleReadSelection() }
        mgr.handlers[.talk] = { [weak self] in self?.overlay?.startTalking() }
        mgr.releaseHandlers[.talk] = { [weak self] in self?.overlay?.stopTalking() }
    }

    @objc func hotkeySettingsChanged() {
        if let vm = viewModel { applyHotkeys(from: vm) }
    }

    @objc func showPermissionOnboardingRequested() {
        showPermissionOnboarding()
    }

    // MARK: - Hang-Watchdog

    /// Hintergrund-Thread, der alle 2 s ein Lebenszeichen vom Main-Thread anfordert. Bleibt es zweimal
    /// (≈ 4 s) aus, sichert ein /usr/bin/sample-Lauf den Backtrace in hang-report.txt, höchstens ein
    /// Bericht je Blockade.
    private func installHangWatchdog() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var missedTicks = 0
            while !Task.isCancelled {
                Thread.sleep(forTimeInterval: 2.0)
                guard self != nil else { return }
                let responsive = MainLoopPulse.answers(within: 0.5)
                // Ein offener modaler Dialog blockiert den Main-Thread absichtlich.
                missedTicks = responsive || ModalActivity.isActive ? 0 : missedTicks + 1
                // Nach etwa 4 s gilt der Main-Thread als blockiert; 3 s Aufzeichnung genügen für den Backtrace.
                if missedTicks >= 2 {
                    missedTicks = 0
                    let pid = Int(ProcessInfo.processInfo.processIdentifier)
                    let reportPath = AppStorageLocation.root.appendingPathComponent("hang-report.txt").path
                    AppLog.ui.error("Main-Thread-Blockade erkannt – sichere Backtrace nach \(reportPath)")
                    let sampler = Process()
                    sampler.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
                    sampler.arguments = [String(pid), "3", "-mayDie", "-file", reportPath]
                    try? sampler.run()
                    // Dem Sampler Zeit geben, bevor ein neuer Freeze-Check startet.
                    Thread.sleep(forTimeInterval: 8.0)
                }
            }
        }
    }

    // MARK: - Aktions-Implementierungen

    func handleToggleWindow() {
        guard let window else { return }
        // Sichtbar = ausblenden, unsichtbar = Screenshot + anzeigen. Geprüft wird nur die Sichtbarkeit:
        // Das Panel ist .nonactivatingPanel und aktiviert die App nicht, NSApp.isActive wäre hier falsch.
        if window.isVisible {
            window.orderOut(nil)
            viewModel?.mainWindowClosed()
        } else {
            // Screenshot + Fenster zeigen
            handleScreenshot()
        }
    }

    func handleScreenshot() {
        let isQuick = window?.isVisible != true
        menuBar?.hideOverview()
        menuBar?.hideMini()
        overlayWindows?.setHidden(true)
        window?.orderOut(nil)
        // Nutzt den zentralen ScreenshotManager.
        ScreenshotManager.shared.captureScreenshot { [weak self] image in
            self?.overlayWindows?.setHidden(false)
            if image != nil, isQuick { self?.viewModel?.prepareForQuickQuestion() }
            self?.showWindow()
            if let image {
                NotificationCenter.default.post(name: .externalScreenshotCaptured, object: image)
            }
        }
    }

    // MARK: - Systemweites „Auswahl erklären“

    /// Hotkey-Aktion: Liest die aktuelle Textauswahl der aktiven App und legt sie als
    /// vorausgefüllte Frage ins Chat-Panel. Technik: Cmd+C an die aktive App simulieren und
    /// die Zwischenablage lesen (die originale Zwischenablage wird gesichert und danach
    /// wiederhergestellt). Das Simulieren von Tasten erfordert die Bedienungshilfen-
    /// Berechtigung – fehlt sie, öffnet der Handler direkt die passende Systemeinstellung.
    func handleExplainSelection() {
        // Ohne Berechtigung direkt und mit Anleitung scheitern statt still nichts zu tun.
        guard requireAccessibility(for: L("Auswahl erklären")) else { return }
        readSystemSelection { [weak self] text in
            let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let target = self?.viewModel?.isOverlayAvailable == true ? self?.viewModel?.overlaySettings.explainTarget : .main
            if !trimmed.isEmpty, target == .overlay, let overlay = self?.overlay {
                Task { await overlay.open(text: trimmed, reading: false); await overlay.ask("") }
                return
            }
            if !trimmed.isEmpty, target == .mini { self?.menuBar?.explain(trimmed); return }
            if !trimmed.isEmpty, self?.window?.isVisible != true { self?.viewModel?.prepareForQuickQuestion() }
            self?.showWindow()
            guard !trimmed.isEmpty else {
                // Rückmeldung, wenn die Ziel-App keine Auswahl geliefert hat.
                self?.viewModel?.addSystemMessage(text: L("Keine Textauswahl erkannt. Markiere zuerst Text in der Ziel-App und drücke dann den Hotkey erneut."))
                return
            }
            NotificationCenter.default.post(name: .externalExplainSelection, object: nil, userInfo: ["text": trimmed])
        }
    }

    /// Ohne „Bedienungshilfen“ lässt sich die Auswahl anderer Apps nicht lesen: sagen und die Einstellung öffnen.
    private func requireAccessibility(for name: String) -> Bool {
        if AXIsProcessTrusted() { return true }
        viewModel?.addSystemMessage(text: L("Für „\(name)“ benötigt Verso die Berechtigung „Bedienungshilfen“ (Systemeinstellungen → Datenschutz & Sicherheit → Bedienungshilfen). Bitte dort aktivieren und danach erneut versuchen."))
        showWindow()
        AppPermissions.accessibility.request()
        return false
    }

    private func readSystemSelection(completion: @escaping (String?) -> Void) {
        Task { completion(await SelectionReader.read()) }
    }

    // MARK: - Overlay

    private func setupOverlay(_ vm: ChatViewModel) {
        let overlay = OverlayController(viewModel: vm)
        self.overlay = overlay
        overlayWindows = OverlayWindows(controller: overlay, actions: .init(
            openMain: { [weak self] in self?.showWindow() },
            capture: { [weak self, weak overlay] in
                self?.overlayWindows?.setHidden(true)
                ScreenshotManager.shared.captureScreenshot { image in
                    self?.overlayWindows?.setHidden(false)
                    if let image { overlay?.input.image = image; self?.overlayWindows?.focusInput() }
                }
            },
            perform: { [weak self] action in self?.performInOverlay(action) }))
        // Kurzbefehle hängen am Schalter.
        vm.$overlayEnabled.combineLatest(vm.$interfaceMode).map { $0 && $1 == .full }.removeDuplicates().dropFirst().receive(on: RunLoop.main).sink { [weak self, weak vm] _ in
            if let vm { self?.applyHotkeys(from: vm) }
        }.store(in: &cancellables)
        vm.$flashcardNotice.sink { [weak overlay] notice in
            if let notice, overlay?.isOpen == true { overlay?.status = .message(notice.text) }
        }.store(in: &cancellables)
        guard !AppStorageLocation.isRunningUnitTests else { return }
        services = SystemServices(read: { [weak self] in self?.openOverlay(text: $0, reading: true) }, ask: { [weak self] in self?.openOverlay(text: $0, reading: false) })
        if vm.isOverlayAvailable { OverlayWarmup.runIfNeeded() }
    }

    /// Öffnen → Cursor ins Feld → schließen.
    func handleOverlay() {
        guard let overlay, viewModel?.isOverlayAvailable == true else { return }
        menuBar?.hideOverview()
        if !overlay.isOpen || !overlay.hasFrame || overlay.isAway { Task { await overlay.open() } }
        else if overlayWindows?.isKey == true { overlay.close() }
        else { overlayWindows?.focusInput() }
    }

    private func openOverlay(text: String, reading: Bool) {
        guard let overlay else { return }
        // Schlicht gibt es kein Overlay: Vorlesen läuft ohne Fenster, Fragen gehen in den Chat.
        if let viewModel, viewModel.isSimplified {
            if reading {
                Task { try? await ReadAloudController.shared.speakAndWait(text) }
                return
            }
            if window?.isVisible != true { viewModel.prepareForQuickQuestion() }
            showWindow()
            NotificationCenter.default.post(name: .externalExplainSelection, object: nil, userInfo: ["text": text])
            return
        }
        Task {
            await overlay.open(text: text, reading: reading && overlay.canRead)
            if !reading { overlayWindows?.focusInput() }
        }
    }

    private func handleReadSelection() {
        guard requireAccessibility(for: L("Auswahl vorlesen")) else { return }
        readSystemSelection { [weak self] text in
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return NSSound.beep() }
            self?.openOverlay(text: text, reading: true)
        }
    }

    private func performInOverlay(_ action: SelectionAction) {
        guard let overlay else { return }
        let text = overlay.selectedText
        switch action {
        case .explain: Task { await overlay.ask("") }
        case .ask, .quote:
            overlay.quote = text
            overlayWindows?.focusInput()
        case .read:
            guard let sentence = overlay.selectedSentence else { return }
            overlay.leaveMarking()
            overlay.read(from: sentence)
        case .card:
            if let text { viewModel?.rememberAsFlashcards(text: text, from: overlay.source?.name ?? "") }
            overlay.status = .message(L("Erstelle Karteikarten …"))
        case .copy:
            guard let text else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    @objc func showWindowFromMenu() { showWindow() }
    @objc func showOverviewFromMenu() {
        if viewModel?.isSimplified == true { return showWindow() }
        menuBar?.isOverviewVisible == true ? menuBar?.hideOverview() : menuBar?.showOverview()
    }
    @objc func toggleMiniFromMenu() { menuBar?.toggleMini() }

    @objc func findInChatFromMenu() {
        showWindow()
        NotificationCenter.default.post(name: .findInChat, object: nil)
    }

    @objc func focusSidebarSearchFromMenu() {
        showWindow()
        NotificationCenter.default.post(name: .showSidebar, object: nil)
        viewModel?.focusesSidebarSearch = true
    }

    @objc func showLearnFromMenu() {
        guard viewModel?.isSimplified != true else { return }
        showWindow()
        viewModel?.navigate(to: .learn(.today))
    }

    @objc func showTopicFromMenu() {
        guard let vm = viewModel, !vm.isSimplified, let session = vm.activeSession, let topic = vm.topic(for: session) else { return }
        showWindow()
        vm.navigate(to: .topic(topic.id))
    }

    @objc func toggleReadAloudFromMenu() {
        if ReadAloudController.shared.isActive { ReadAloudController.shared.stop(); return }
        guard let vm = viewModel, let id = vm.lastReadableAnswerId else { return }
        vm.readAloud(messageId: id)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleReadAloudFromMenu):
            let reading = ReadAloudController.shared.isActive
            item.title = reading ? L("Vorlesen beenden") : L("Letzte Antwort vorlesen")
            item.isHidden = !(viewModel?.readAloudEnabled ?? false)
            return reading || viewModel?.lastReadableAnswerId != nil
        // Diese Ziele gibt es nur in der vollständigen Oberfläche.
        case #selector(showLearnFromMenu), #selector(showOverviewFromMenu), #selector(toggleMiniFromMenu):
            item.isHidden = viewModel?.isSimplified == true
            return !item.isHidden
        case #selector(focusSidebarSearchFromMenu):
            item.title = viewModel?.isSimplified == true ? L("Chats suchen") : L("Themen, Chats und Karten suchen")
            return true
        case #selector(showTopicFromMenu):
            item.isHidden = viewModel?.isSimplified == true
            guard !item.isHidden else { return false }
            return viewModel.flatMap { vm in vm.activeSession.flatMap(vm.topic(for:)) } != nil
        default:
            return true
        }
    }

    @objc func toggleSidebarFromMenu() {
        NotificationCenter.default.post(name: .toggleSidebar, object: nil)
    }

    @objc func increaseChatFontFromMenu() { adjustChatFont(by: 0.05) }
    @objc func decreaseChatFontFromMenu() { adjustChatFont(by: -0.05) }
    @objc func resetChatFontFromMenu() { viewModel?.chatFontSize = 1.0 }

    private func adjustChatFont(by delta: Double) {
        guard let viewModel else { return }
        let value = ((viewModel.chatFontSize + delta) * 100).rounded() / 100
        viewModel.chatFontSize = min(1.5, max(0.8, value))
    }

    /// ⌘,: Einstellungen im Hauptfenster öffnen bzw. wieder schließen.
    @objc func openSettingsFromMenu() {
        showWindow()
        viewModel?.toggleSettings()
    }

    @objc func newChatFromMenu() {
        showWindow()
        viewModel?.createNewChatHere()
    }

    func showWindow() {
        guard let window else { return }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// MCP-Server, die als Kindprozess laufen, enden mit der App.
    func applicationWillTerminate(_ notification: Notification) {
        // Temporäre Chats stehen in keiner Datei; auch ihre Skripte und Bildkopien sollen nicht bleiben.
        viewModel?.discardTemporaryChats()
        viewModel?.saveSettings()
        MCPManager.shared.terminateAll()
        // Rechnet beim Beenden noch ein Modell, greift es auf globale C++- und Metal-Objekte zu, die der
        // Prozess gerade abbaut, und stürzt ab. Alles ist gespeichert: ohne diesen Abbau enden.
        // Der Test-Host braucht den normalen Weg, er räumt dabei seinen Datenordner auf.
        guard !AppStorageLocation.isRunningUnitTests else { return }
        UserDefaults.standard.synchronize()
        atexit { _exit(0) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }
}

// MARK: - Notification-Namen

extension Notification.Name {
    static let externalScreenshotCaptured = Notification.Name("ExternalScreenshotCaptured")
    static let screenshotRequested        = Notification.Name("ScreenshotRequested")
    static let toggleSidebar              = Notification.Name("ToggleSidebar")
    static let showSidebar                = Notification.Name("ShowSidebar")
    static let findInChat                 = Notification.Name("FindInChat")
    /// Der Server hat Parameter abgelehnt; `names` nennt die weggelassenen.
    static let serverRejectedParameters   = Notification.Name("ServerRejectedParameters")
    static let appLanguageChanged         = Notification.Name("AppLanguageChanged")
    static let answerNowRequested         = Notification.Name("AnswerNowRequested")
    static let repairRequested            = Notification.Name("RepairRequested")
    static let hotkeySettingsChanged      = Notification.Name("HotkeySettingsChanged")
    /// Öffnet das Settings-Sheet, optional auf einem bestimmten Tab (userInfo["tab"] als String).
    static let openSettingsRequested      = Notification.Name("OpenSettingsRequested")
    /// Systemweite Auswahl wurde gelesen – userInfo["text"] kommt ins Eingabefeld.
    static let externalExplainSelection   = Notification.Name("ExternalExplainSelection")
    /// Fordert Karteikarten oder ein Quiz aus einem Dokument an –
    /// userInfo: ["text": String, "mode": "flashcards" | "quiz"].
    static let studyDocumentRequested     = Notification.Name("StudyDocumentRequested")
    /// Öffnet den Berechtigungs-Assistenten (Erweitert-Tab; erster Start macht das automatisch).
    static let showPermissionOnboarding  = Notification.Name("ShowPermissionOnboarding")
    /// Öffnet den Einrichtungs-Assistenten (Einstellungen → Erweitert).
    static let showSetupAssistant = Notification.Name("ShowSetupAssistant")
    /// Legt Text in das Eingabefeld des Chats (userInfo["text"]), z. B. „Lernplan erstellen“.
    static let prefillInput = Notification.Name("PrefillInput")
    /// Markierten Text als Zitat an die Eingabe hängen (userInfo["text"]).
    static let quoteIntoInput = Notification.Name("QuoteIntoInput")
    /// Startoption für UI-Tests: schaltet die offenen Einstellungen auf einen Tab.
    static let debugSwitchSettingsTab = Notification.Name("DebugSwitchSettingsTab")
}
