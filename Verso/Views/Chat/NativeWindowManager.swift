import SwiftUI
import AppKit

/// Transparente, gezielte Griff-Fläche für das schwebende Hauptpanel. Ein breites
/// `isMovableByWindowBackground` kann bei Klicks in modalen SwiftUI-Sheets einen AppKit-
/// Tracking-Loop auslösen. Als Hintergrund einer SwiftUI-Leiste bekommt sie nur Klicks in
/// freie Flächen; Controls über ihr behalten ihre eigene Interaktion.
struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> DragHandleView {
        DragHandleView()
    }

    func updateNSView(_ nsView: DragHandleView, context: Context) {}
}

/// Griff für Übersicht und Mini-Chat: zieht das Fenster und meldet, wo es losgelassen wurde
/// (`panelDragged`); ein Doppelklick will es zurück an den Anfang (`panelResetPlace`).
struct PanelDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> PanelDragHandleView { PanelDragHandleView() }
    func updateNSView(_ nsView: PanelDragHandleView, context: Context) {}
}

final class PanelDragHandleView: NSView {
    /// Ein Fenster wird gerade gezogen: Dann ändert sonst nichts seine Größe oder Lage.
    static private(set) var isDragging = false
    /// Nur im Test gesetzt: Mausort auf dem Bildschirm. Sonst zieht macOS selbst, das ist ohne jedes Zittern.
    var mouse: (() -> NSPoint)?
    private var pressed: NSEvent?
    /// Abstand der Maus zur Fensterecke beim Zupacken.
    private var grip: NSPoint?
    private var didMove = false

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { return NotificationCenter.default.post(name: .panelResetPlace, object: window) }
        didMove = false
        guard let window, let mouse else { pressed = event; return }
        grip = NSPoint(x: mouse().x - window.frame.minX, y: mouse().y - window.frame.minY)
    }

    override func mouseDragged(with event: NSEvent) {
        if let window, let pressed {
            self.pressed = nil
            Self.isDragging = true
            window.performDrag(with: pressed)
            waitForRelease(of: window)
            return
        }
        guard let window, let grip, let mouse else { return }
        window.setFrameOrigin(NSPoint(x: mouse().x - grip.x, y: mouse().y - grip.y))
        didMove = true
    }

    override func mouseUp(with event: NSEvent) {
        if didMove { NotificationCenter.default.post(name: .panelDragged, object: window) }
        grip = nil
        pressed = nil
    }

    /// Beim Ziehen durch macOS kommt kein Loslassen an: nachsehen, bis die Taste oben ist.
    private func waitForRelease(of window: NSWindow) {
        guard NSEvent.pressedMouseButtons & 1 == 0 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak window] in
                if let self, let window { self.waitForRelease(of: window) } else { Self.isDragging = false }
            }
            return
        }
        Self.isDragging = false
        NotificationCenter.default.post(name: .panelDragged, object: window)
    }
}

extension Notification.Name {
    static let panelDragged = Notification.Name("PanelDragged")
    static let panelResetPlace = Notification.Name("PanelResetPlace")
}

final class DragHandleView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
}

// MARK: - NativeWindowManager
// Hilfsklasse zum Öffnen von SwiftUI-Views in eigenständigen, echten macOS-Fenstern (NSWindow).

class NativeWindowManager {
    
    // Speichert offene Fenster, damit ARC sie nicht sofort wieder löscht
    static var activeWindows: [NSWindow] = []
    
    /// Öffnet eine beliebige SwiftUI-View in einem neuen, freischwebenden macOS-Fenster.
    /// - Parameters:
    ///   - view: Die SwiftUI-View, die als Fensterinhalt dienen soll.
    ///   - title: Der Titel des Fensters.
    ///   - initialSize: Die Startgröße des Fensters.
    static func openWindow<V: View>(for view: V, title: String, initialSize: CGSize = CGSize(width: 800, height: 600),
                                    fullScreen: Bool = false) {
        let hostingController = NSHostingController(rootView: view)
        
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        
        window.title = title
        window.contentViewController = hostingController
        window.isReleasedWhenClosed = false
        
        // WICHTIG: Das Hauptfenster von Verso läuft auf `.floating`. 
        // Unser neues Fenster muss mindestens das gleiche Level haben, 
        // um nicht unsichtbar im Hintergrund zu verschwinden!
        window.level = .popUpMenu
        // Vollbild (grüner Knopf / Doppelklick auf eine Ausgabe): Fenster dieser Ebene dürfen
        // nicht in den Vollbildmodus – beim Wechsel auf normale Ebene, das schwebende Hauptpanel
        // solange ausblenden (es würde sonst über dem Vollbild liegen).
        window.collectionBehavior = [.fullScreenPrimary]
        let fullScreenObservers = FullScreenObservers(window: window)
        
        // ARC: Fenster behalten, solange es offen ist
        activeWindows.append(window)

        // Sobald das Fenster geschlossen wird, aus dem Array entfernen. Der Token wird im Handler selbst
        // entfernt und das Fenster nur weak gehalten, damit es nach dem Schließen freigegeben wird.
        // Token in einer Box, damit der Handler ihn nach dem Zuweisen sicher entfernen kann.
        let box = WindowObserverBox()
        box.token = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak window] _ in
            MainActor.assumeIsolated {
                if let window {
                    activeWindows.removeAll { $0 === window }
                }
            }
            if let token = box.token {
                NotificationCenter.default.removeObserver(token)
            }
            fullScreenObservers.remove()
        }
        
        // Zentriere das Fenster auf dem Bildschirm
        window.center()
        
        // Öffne und fokussiere das Fenster (auch wenn die App gerade keinen Fokus hat)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        
        // Um sicherzugehen, dass das Fenster auch über der aktuellen App schwebt und nicht im Hintergrund landet
        NSApp.activate(ignoringOtherApps: true)

        if fullScreen {
            window.level = .normal
            window.toggleFullScreen(nil)
        }
    }

    /// Das schwebende Hauptpanel der App.
    static var mainPanel: NSWindow? {
        NSApp.windows.first { ($0 as? NSPanel)?.isFloatingPanel == true && $0.contentView is NSVisualEffectView }
    }
}


/// Hält den Beobachter-Token, damit der Schließen-Handler ihn nach dem Zuweisen entfernen kann.
private final class WindowObserverBox: @unchecked Sendable {
    var token: NSObjectProtocol?
}

/// Wechselt beim Vollbild die Fensterebene und blendet das schwebende Hauptpanel aus.
private final class FullScreenObservers: @unchecked Sendable {
    private var tokens: [NSObjectProtocol] = []
    private var panelWasVisible = false

    @MainActor
    init(window: NSWindow) {
        let center = NotificationCenter.default
        tokens.append(center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                window?.level = .normal
                let panel = NativeWindowManager.mainPanel
                self?.panelWasVisible = panel?.isVisible ?? false
                panel?.orderOut(nil)
            }
        })
        tokens.append(center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                window?.level = .popUpMenu
                if self?.panelWasVisible == true { NativeWindowManager.mainPanel?.orderFront(nil) }
                self?.panelWasVisible = false
            }
        })
        tokens.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.panelWasVisible == true { NativeWindowManager.mainPanel?.orderFront(nil) }
            }
        })
    }

    func remove() {
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens.removeAll()
    }
}
