import AppKit

/// Einträge im Rechtsklick-Menü anderer Apps (Dienste): „Mit Verso vorlesen“ und „Verso fragen“.
/// Die Namen der Methoden stehen in der Info.plist unter `NSServices`.
@MainActor
final class SystemServices: NSObject {
    private let read: (String) -> Void
    private let ask: (String) -> Void
    /// Zuletzt benutzte andere App und seit wann Verso selbst vorn ist.
    private var otherApp: NSRunningApplication?
    private var activeSince: Date?

    init(read: @escaping (String) -> Void, ask: @escaping (String) -> Void) {
        self.read = read
        self.ask = ask
        super.init()
        otherApp = NSWorkspace.shared.frontmostApplication.flatMap { $0 == .current ? nil : $0 }
        activeSince = NSApp.isActive ? Date() : nil
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(appActivated), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        NSApp.servicesProvider = self
        // Sonst erscheinen neue Einträge erst nach dem nächsten Anmelden.
        NSUpdateDynamicServices()
    }

    @objc private func appActivated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        if app == .current { activeSince = activeSince ?? Date() } else { otherApp = app; activeSince = nil }
    }

    @objc func readSelection(_ board: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) { take(board, error, read) }
    @objc func askSelection(_ board: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) { take(board, error, ask) }

    private func take(_ board: NSPasteboard, _ error: AutoreleasingUnsafeMutablePointer<NSString>, _ action: (String) -> Void) {
        guard let text = board.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            error.pointee = L("Kein Text markiert.") as NSString
            return
        }
        // macOS holt den Anbieter eines Dienstes nach vorn; Versos Hauptfenster läge dann über dem Dokument.
        let wasInUse = activeSince.map { Date().timeIntervalSince($0) > 1 } ?? false
        action(text)
        if !wasInUse { giveBack(until: Date().addingTimeInterval(1.2)) }
    }

    /// Sobald Verso vorn ist, kommt die App von vorher zurück. Das Overlay schwebt ohnehin darüber.
    private func giveBack(until end: Date) {
        if NSApp.isActive, let otherApp, !otherApp.isTerminated {
            NSApp.yieldActivation(to: otherApp)
            otherApp.activate(from: .current)
            return
        }
        guard Date() < end else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.giveBack(until: end) }
    }
}
