import Foundation
import Carbon

// MARK: - Belegbare Aktionen

/// Jede Aktion, die per globalem Hotkey ausgelöst werden kann.
enum HotkeyAction: String, CaseIterable, Codable, Identifiable {
    case toggleWindow   = "toggleWindow"
    case screenshot     = "screenshot"
    case newChat        = "newChat"
    case toggleSidebar  = "toggleSidebar"
    case explainSelection = "explainSelection"
    case miniWindow = "miniWindow"
    case overview = "overview"
    case explainClipboard = "explainClipboard"
    case readAnswer = "readAnswer"
    case overlay, overlayMode, overlayPlay, readSelection, talk

    var id: String { rawValue }

    var label: String {
        switch self {
        case .toggleWindow:  return L("Fenster ein-/ausblenden")
        case .screenshot:    return L("Screenshot aufnehmen")
        case .newChat:       return L("Neuer Chat")
        case .toggleSidebar: return L("Sidebar ein-/ausblenden")
        case .explainSelection: return L("Auswahl erklären (systemweit)")
        case .miniWindow: return L("Mini-Chat ein-/ausblenden")
        case .overview: return L("Übersicht ein-/ausblenden")
        case .explainClipboard: return L("Zwischenablage erklären")
        case .readAnswer: return L("Letzte Antwort vorlesen")
        case .overlay: return L("Overlay öffnen")
        case .overlayMode: return L("Overlay: Durchgreifen/Markieren")
        case .overlayPlay: return L("Overlay: Vorlesen und Pause")
        case .readSelection: return L("Auswahl vorlesen (systemweit)")
        case .talk: return L("Sprechtaste (halten)")
        }
    }

    /// Zusätzlicher Hinweistext für die Hotkeys-Einstellungen – vor allem für `.toggleWindow`
    /// wichtig: die Aktion öffnet das Fenster bereits MIT Screenshot, wenn es verborgen ist, und
    /// blendet es nur aus, wenn es sichtbar ist. Eine eigene Belegung von `.screenshot` auf
    /// DENSELBEN Hotkey ist dafür nicht nötig (und wird von der Kollisionserkennung ohnehin
    /// verworfen) – ein einziger Hotkey auf `.toggleWindow` deckt "öffnen mit Screenshot" UND
    /// "wieder schließen" bereits ab.
    var hint: String? {
        switch self {
        case .toggleWindow: return L("Öffnet das Fenster MIT Screenshot, wenn es verborgen ist – und schließt es wieder, wenn es sichtbar ist. Ein Hotkey genügt für beides.")
        case .miniWindow: return L("Der aktuelle Chat als kleines Fenster, aus jeder App.")
        case .overview: return L("Dasselbe Fenster wie beim Klick auf das Menüleisten-Symbol.")
        case .explainSelection: return L("Markierten Text aus jeder App. Braucht die Berechtigung „Bedienungshilfen“.")
        case .readAnswer: return L("Noch einmal drücken hält an.")
        case .overlay: return L("Legt den Rahmen um das vorderste Fenster. Noch einmal: Cursor ins Fragefeld, danach schließen.")
        case .readSelection: return L("Markierten Text aus jeder App. Braucht die Berechtigung „Bedienungshilfen“.")
        case .talk: return L("Im Overlay: gedrückt halten und sprechen. Beim Loslassen steht der Text im Feld.")
        default: return nil
        }
    }

    var icon: String {
        switch self {
        case .toggleWindow:  return "macwindow"
        case .screenshot:    return "camera.viewfinder"
        case .newChat:       return "plus.bubble"
        case .toggleSidebar: return "sidebar.left"
        case .explainSelection: return "text.magnifyingglass"
        case .miniWindow: return "macwindow.badge.plus"
        case .overview: return "menubar.rectangle"
        case .explainClipboard: return "doc.on.clipboard"
        case .readAnswer: return "speaker.wave.2"
        case .overlay: return "viewfinder"
        case .overlayMode: return "highlighter"
        case .overlayPlay: return "playpause"
        case .readSelection: return "text.line.first.and.arrowtriangle.forward"
        case .talk: return "mic"
        }
    }

    /// Gehört zum Overlay und verschwindet mit dessen Schalter.
    var needsOverlay: Bool { [.overlay, .overlayMode, .overlayPlay, .readSelection, .talk].contains(self) }
}

// MARK: - Hotkey-Modell

/// Eine einzelne, gespeicherte Tastenkombination.
/// `keyCode` ist der Carbon-Key-Code (z.B. 37 = L, 35 = P).
/// `modifiers` ist eine Bitmaske aus Carbon-Modifier-Flags.
struct Hotkey: Codable, Equatable {
    var keyCode: Int
    var modifiers: Int   // Carbon: cmdKey=0x0100, shiftKey=0x0200, optionKey=0x0800, controlKey=0x1000

    /// Human-readable Darstellung (z.B. "⌘⇧L")
    var displayString: String {
        var s = ""
        if modifiers & controlKey != 0 { s += "⌃" }
        if modifiers & optionKey  != 0 { s += "⌥" }
        if modifiers & shiftKey   != 0 { s += "⇧" }
        if modifiers & cmdKey     != 0 { s += "⌘" }
        s += Self.keyCodeToString(keyCode)
        return s
    }

    /// Gibt true zurück wenn die Kombination keine Modifier-Tasten enthält (unsicher als globaler Hotkey).
    var hasModifiers: Bool { modifiers != 0 }

    /// Bewusst abgeschaltet (anders als „nie belegt“ kommt der Standard dann nicht zurück).
    static let off = Hotkey(keyCode: -1, modifiers: 0)
    var isSet: Bool { keyCode >= 0 && modifiers != 0 }

    // MARK: - Defaults

    static let defaultMap: [HotkeyAction: Hotkey] = [
        .toggleWindow:  Hotkey(keyCode: 37, modifiers: Int(cmdKey) | Int(shiftKey)),  // ⌘⇧L
        // Jede Aktion braucht einen eigenen Standard-Key: GlobalHotkeyManager registriert jede Aktion als
        // eigenen Carbon-Hotkey, und macOS feuert bei doppelter Belegung für einen Tastendruck beide.
        // HotkeysTabView warnt vor Duplikaten bei eigener Belegung.
        //
        // Globale Hotkeys gelten in allen Apps. ⌃⇧ ist systemweit kaum belegt und kollidiert nicht mit
        // Standard-Kürzeln anderer Programme.
        .screenshot:    Hotkey(keyCode: 1,  modifiers: Int(controlKey) | Int(shiftKey)), // ⌃⇧S
        .newChat:       Hotkey(keyCode: 45, modifiers: Int(controlKey) | Int(shiftKey)), // ⌃⇧N
        .toggleSidebar: Hotkey(keyCode: 38, modifiers: Int(controlKey) | Int(shiftKey)), // ⌃⇧J
        // ⌥⌘E ("Explain"): Liest die aktuelle Textauswahl der AKTIVEN App und fragt das
        // Modell danach – benötigt die Bedienungshilfen-Berechtigung (siehe AppDelegate).
        .explainSelection: Hotkey(keyCode: 14, modifiers: Int(cmdKey) | Int(optionKey)), // ⌘⌥E
        .miniWindow: Hotkey(keyCode: 9, modifiers: Int(controlKey) | Int(shiftKey)), // ⌃⇧V
        .overlay: Hotkey(keyCode: 31, modifiers: Int(controlKey) | Int(shiftKey)), // ⌃⇧O
    ]

    // MARK: - keyCode → lesbarer String

    /// Standardwerte älterer Fassungen, die beim Laden auf die neuen umgestellt werden – nur wenn der
    /// Nutzer sie nie geändert hat (Wert identisch mit dem alten Standard).
    static let legacyDefaultMap: [HotkeyAction: Hotkey] = [
        .screenshot:    Hotkey(keyCode: 1,  modifiers: Int(cmdKey) | Int(shiftKey)),
        .newChat:       Hotkey(keyCode: 78, modifiers: Int(cmdKey)),
        .toggleSidebar: Hotkey(keyCode: 38, modifiers: Int(cmdKey)),
    ]

    static func migratedFromLegacyDefaults(_ stored: [String: Hotkey]) -> [String: Hotkey] {
        var result = stored
        for (action, legacy) in legacyDefaultMap where stored[action.rawValue] == legacy {
            result[action.rawValue] = defaultMap[action]
        }
        return result
    }

    private static func characterOnCurrentKeyboard(_ keyCode: Int) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { bytes in
            UCKeyTranslate(bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0,
                           UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, characters.count, &length, &characters)
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: characters, count: length).uppercased()
        return text.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.union(.punctuationCharacters).union(.symbols).contains($0) } ? text : nil
    }

    static func keyCodeToString(_ kc: Int) -> String {
        let map: [Int: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
            11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
            31: "O", 32: "U", 34: "I", 35: "P", 37: "L", 38: "J", 40: "K",
            45: "N", 46: "M",
            18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5",
            25: "9", 26: "7", 28: "8", 29: "0",
            36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋",
            123: "←", 124: "→", 125: "↓", 126: "↑",
        ]
        // Buchstaben nach der eingestellten Tastatur: Auf deutschen Tastaturen liegen Y und Z vertauscht.
        if let typed = characterOnCurrentKeyboard(kc) { return typed }
        return map[kc] ?? "(\(kc))"
    }
}
