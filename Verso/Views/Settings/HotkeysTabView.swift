import SwiftUI
import AppKit
import Carbon

// MARK: - HotkeysTabView

struct HotkeysTabView: View {
    @ObservedObject var viewModel: ChatViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            settingsSection(
                icon: "keyboard.fill",
                title: L("Globale Tastenkürzel"),
                tint: DS.Accent.rose,
                trailing: {
                    Button(L("Auf Standard zurücksetzen")) {
                        for action in HotkeyAction.allCases {
                            viewModel.updateHotkey(Hotkey.defaultMap[action] ?? .off, for: action)
                        }
                    }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.rose))
                }
            ) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    Text(L("Klicke auf ein Feld und drücke die gewünschte Kombination (mindestens ⌘, ⌥ oder ⌃). Das ✕ schaltet einen Kurzbefehl aus."))
                        .uiFont(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 4)

                    rows(Self.essential)
                }
            }
            SettingsDisclosureSection(title: L("Weitere Kurzbefehle"), subtitle: L("Fenster, Zwischenablage, Vorlesen und Overlay")) {
                VStack(alignment: .leading, spacing: DS.Space.s) { rows(HotkeyAction.allCases.filter { !Self.essential.contains($0) }) }
            }
        }
    }

    static let essential: [HotkeyAction] = [.screenshot, .toggleWindow, .newChat, .explainSelection]

    private func rows(_ actions: [HotkeyAction]) -> some View {
        ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
            if index > 0 { SettingsHairline() }
            HotkeyRow(action: action, viewModel: viewModel)
        }
    }
}

// MARK: - Einzelne Zeile

private struct HotkeyRow: View {
    let action: HotkeyAction
    @ObservedObject var viewModel: ChatViewModel

    @Environment(\.uiScale) private var scale

    private var collidingActionName: String? {
        guard let mine = viewModel.hotkeys[action], mine.isSet else { return nil }
        return HotkeyAction.allCases.first { other in
            other != action && viewModel.hotkeys[other] == mine
        }?.label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsRow(
                title: action.label,
                subtitle: action.hint,
                icon: action.icon,
                tint: DS.Accent.indigo
            ) {
                HStack(spacing: 6) {
                HotkeyRecorderField(
                    current: viewModel.hotkeys[action] ?? Hotkey(keyCode: -1, modifiers: 0),
                    onRecorded: { viewModel.updateHotkey($0, for: action) }
                )
                .frame(width: 140 * max(1, scale), height: 28 * max(1, scale))
                    let isSet = viewModel.hotkeys[action]?.isSet == true
                    Button { viewModel.updateHotkey(.off, for: action) } label: {
                        Image(systemName: "xmark.circle.fill").uiFont(size: 13).foregroundStyle(.tertiary).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .opacity(isSet ? 1 : 0)
                    .disabled(!isSet)
                    .help(L("Kurzbefehl ausschalten"))
                    .accessibilityLabel(L("Kurzbefehl ausschalten"))
                }
            }

            if let collidingActionName {
                Text(L("⚠️ Kollidiert mit „\(collidingActionName)“ – nur eine der beiden Aktionen wird ausgelöst."))
                    .uiFont(.caption2)
                    .foregroundStyle(DS.Accent.amber)
            }
        }
    }
}

// MARK: - Recorder-Feld (NSViewRepresentable)

struct HotkeyRecorderField: NSViewRepresentable {
    var current: Hotkey
    var onRecorded: (Hotkey) -> Void

    func makeNSView(context: Context) -> HotkeyTextField {
        let field = HotkeyTextField()
        field.delegate = context.coordinator
        field.onRecorded = onRecorded
        field.update(hotkey: current)
        return field
    }

    func updateNSView(_ nsView: HotkeyTextField, context: Context) {
        nsView.update(hotkey: current)
        nsView.onRecorded = onRecorded
        nsView.font = .monospacedSystemFont(ofSize: 12.5 * context.environment.uiScale, weight: .semibold)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    class Coordinator: NSObject, NSTextFieldDelegate {}
}

// MARK: - NSTextField-Subklasse

final class HotkeyTextField: NSTextField {
    var onRecorded: ((Hotkey) -> Void)?
    private var isRecording = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        commonSetup()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonSetup()
    }

    private func commonSetup() {
        isEditable = false
        isSelectable = false
        alignment = .center
        font = .monospacedSystemFont(ofSize: 12.5, weight: .semibold)
        isBordered = false
        drawsBackground = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
    }

    // Klick → Aufnahme-Modus starten
    override func mouseDown(with event: NSEvent) {
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    /// Ein NSTextField ist nur so hoch wie seine Zeile: Das Feld wirkte gequetscht. Höhe vorgeben, Text mittig.
    override var intrinsicContentSize: NSSize { NSSize(width: 140, height: 28) }
    override class var cellClass: AnyClass? { get { CenteredTextCell.self } set {} }

    private func startRecording() {
        isRecording = true
        stringValue = L("Taste drücken …")
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        layer?.borderWidth = 2
        window?.makeFirstResponder(self)
        // Globale Hotkeys sind Carbon-Registrierungen, die unabhängig vom Fokus dieser Zeile
        // weiterlaufen – ohne dieses Suspendieren würde z.B. das aktuell für "Fenster
        // ein-/ausblenden" registrierte ⌘⇧L beim Versuch, GENAU DIESE Aktion neu zu belegen,
        // sofort real feuern und das Fenster (inkl. des Einstellungen-Sheets darauf)
        // verschwinden lassen, noch bevor die Aufnahme abgeschlossen werden konnte.
        GlobalHotkeyManager.shared.unregisterAll()
    }

    private func stopRecording() {
        isRecording = false
        layer?.borderWidth = 0
        // Stellt in JEDEM Fall (erfolgreiche Aufnahme, ESC-Abbruch, Fokusverlust) sicher, dass die
        // globalen Hotkeys wieder aktiv sind. Bei erfolgreicher Aufnahme hat `onRecorded` bereits
        // denselben Notification-Trigger ausgelöst – hier zusätzlich, damit ein Abbruch (der
        // `onRecorded` NICHT aufruft) die zuvor suspendierten Hotkeys nicht dauerhaft deaktiviert
        // lässt.
        NotificationCenter.default.post(name: .hotkeySettingsChanged, object: nil)
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        guard isRecording else { super.keyDown(with: event); return }

        // ESC → Abbrechen
        if event.keyCode == 53 { stopRecording(); return }

        // ⌫ allein → ausschalten
        if event.keyCode == 51, event.modifierFlags.isDisjoint(with: [.command, .option, .control]) {
            update(hotkey: .off)
            onRecorded?(.off)
            stopRecording()
            return
        }

        // Mindestens ⌘, ⌥ oder ⌃ nötig – reine ⇧-Kombinationen sind Großbuchstaben und
        // würden als globaler Hotkey normales Tippen in allen Apps blockieren.
        let mods = carbonModifiers(from: event.modifierFlags)
        guard mods & (Int(cmdKey) | Int(optionKey) | Int(controlKey)) != 0 else { return }

        let hk = Hotkey(keyCode: Int(event.keyCode), modifiers: mods)
        update(hotkey: hk)
        onRecorded?(hk)
        stopRecording()
    }

    /// Wandelt NSEvent.ModifierFlags in Carbon-Modifier-Maske um.
    private func carbonModifiers(from flags: NSEvent.ModifierFlags) -> Int {
        var m = 0
        if flags.contains(.command) { m |= Int(cmdKey) }
        if flags.contains(.shift)   { m |= Int(shiftKey) }
        if flags.contains(.option)  { m |= Int(optionKey) }
        if flags.contains(.control) { m |= Int(controlKey) }
        return m
    }

    func update(hotkey: Hotkey) {
        if hotkey.keyCode < 0 || hotkey.modifiers == 0 {
            stringValue = L("Nicht belegt")
            textColor = .secondaryLabelColor
        } else {
            stringValue = hotkey.displayString
            textColor = .labelColor
        }
    }

    // Fokus verloren → Aufnahme abbrechen
    override func resignFirstResponder() -> Bool {
        stopRecording()
        return super.resignFirstResponder()
    }
}

/// Zeile senkrecht mittig im Feld.
private final class CenteredTextCell: NSTextFieldCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        let height = cellSize(forBounds: rect).height
        return super.drawingRect(forBounds: NSRect(x: rect.minX, y: rect.minY + max(0, (rect.height - height) / 2), width: rect.width, height: min(height, rect.height)))
    }
}
