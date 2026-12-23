import AppKit
import ApplicationServices

/// Liest den markierten Text der vordersten App: zuerst direkt über die Bedienungshilfen, sonst per ⌘C.
/// Die Zwischenablage ist danach wieder wie vorher.
enum SelectionReader {
    static func read() async -> String? {
        if let text = await direct(), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        return await viaClipboard(.general, copy: pressCopy)
    }

    /// Fragt die fremde App, deshalb nicht im Hauptthread und mit kurzer Frist.
    private static func direct() async -> String? {
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let pid = front.processIdentifier
        return await Task.detached(priority: .userInitiated) {
            func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
                var value: CFTypeRef?
                return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
            }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.25)
            guard let focused = value(app, kAXFocusedUIElementAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
            return value(focused as! AXUIElement, kAXSelectedTextAttribute) as? String
        }.value
    }

    /// Leert, lässt kopieren, wartet höchstens 1 s und stellt wieder her.
    static func viaClipboard(_ pasteboard: NSPasteboard, copy: () -> Void) async -> String? {
        let before = (pasteboard.pasteboardItems ?? []).map { old in
            let item = NSPasteboardItem()
            for type in old.types { if let data = old.data(forType: type) { item.setData(data, forType: type) } }
            return item
        }
        // Das Leeren zählt selbst als Änderung: Gewartet wird ab dem Stand danach.
        let emptied = pasteboard.clearContents()
        copy()
        var text: String?
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(25))
            guard pasteboard.changeCount != emptied else { continue }
            text = pasteboard.string(forType: .string)
            if text != nil { break }
        }
        pasteboard.clearContents()
        if !before.isEmpty { pasteboard.writeObjects(before) }
        return text
    }

    private static func pressCopy() {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 8, keyDown: down)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
    }
}
