import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Anhang-Menü mit Continuity Camera
//
// Die Büroklammer öffnet ein kleines Menü: „Datei auswählen …“ und – wenn ein iPhone oder iPad mit
// derselben Apple-ID in der Nähe ist – „Foto aufnehmen“, „Dokumente scannen“, „Skizze hinzufügen“.
// Die Gerätepunkte fügt AppKit selbst ein (`NSMenuItem.importFromDeviceIdentifier`); dafür muss ein
// Empfänger in der Responder-Kette stehen, der Bilder annimmt. Das ist die unsichtbare
// `ContinuityCameraView` hinter der Büroklammer: Sie wird für die Dauer des Menüs Ersthelfer.

/// Was vom Gerät kommt: ein Foto/eine Skizze (Bild) oder ein Scan (PDF).
enum ContinuityImport {
    case image(NSImage)
    case scan(Data)

    /// Liest das Ergebnis vom Pasteboard. Ein Scan kommt als PDF, Fotos und Skizzen als Bild.
    static func read(from pasteboard: NSPasteboard) -> ContinuityImport? {
        if let pdf = pasteboard.data(forType: .pdf), !pdf.isEmpty { return .scan(pdf) }
        if let image = NSImage(pasteboard: pasteboard), image.isValid { return .image(image) }
        return nil
    }

    /// Dateiname für einen Scan, z. B. „Scan 2026-12-22 14.05.pdf“.
    static func scanFileName(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return L("Scan") + " " + formatter.string(from: date) + ".pdf"
    }
}

/// Unsichtbarer Anker hinter der Büroklammer. `request` hochzählen öffnet das Menü.
struct AttachmentMenuAnchor: NSViewRepresentable {
    let request: Int
    /// Dokumente anderer Chats desselben Themas („Material“).
    let documents: () -> [DocumentAttachment]
    let templates: [ChatTemplate]
    let onReuse: (DocumentAttachment) -> Void
    let onChooseFile: () -> Void
    let onTemplate: (ChatTemplate) -> Void
    let onImport: (ContinuityImport) -> Void

    func makeNSView(context: Context) -> ContinuityCameraView {
        let view = ContinuityCameraView()
        view.lastRequest = request
        return view
    }

    func updateNSView(_ view: ContinuityCameraView, context: Context) {
        view.documents = documents
        view.templates = templates
        view.onReuse = onReuse
        view.onChooseFile = onChooseFile
        view.onTemplate = onTemplate
        view.onImport = onImport
        guard request != view.lastRequest else { return }
        view.lastRequest = request
        // Nicht während des SwiftUI-Updates ein modales Menü öffnen.
        DispatchQueue.main.async { view.showMenu() }
    }
}

final class ContinuityCameraView: NSView, NSMenuDelegate, NSServicesMenuRequestor {
    var documents: () -> [DocumentAttachment] = { [] }
    var templates = ChatTemplate.allCases
    var onReuse: (DocumentAttachment) -> Void = { _ in }
    private var offered: [DocumentAttachment] = []
    var onChooseFile: () -> Void = {}
    var onTemplate: (ChatTemplate) -> Void = { _ in }
    var onImport: (ContinuityImport) -> Void = { _ in }
    var lastRequest = 0
    private weak var previousResponder: NSResponder?
    private weak var highlighted: NSMenuItem?
    private var fileItem: NSMenuItem?

    override var acceptsFirstResponder: Bool { true }

    /// Bildtypen und PDF (Dokumentscan).
    static let acceptedTypes: Set<NSPasteboard.PasteboardType> = {
        var types = Set(NSImage.imageTypes.map { NSPasteboard.PasteboardType($0) })
        types.formUnion([.pdf, .tiff, .png, NSPasteboard.PasteboardType(UTType.jpeg.identifier),
                         NSPasteboard.PasteboardType(UTType.heic.identifier)])
        return types
    }()

    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? {
        if let returnType, Self.acceptedTypes.contains(returnType), sendType == nil || sendType?.rawValue.isEmpty == true {
            return self
        }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    func readSelection(from pboard: NSPasteboard) -> Bool {
        guard let result = ContinuityImport.read(from: pboard) else { return false }
        onImport(result)
        restoreFocus()
        return true
    }

    func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool { false }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = true
        menu.allowsContextMenuPlugIns = false
        let file = NSMenuItem(title: L("Datei auswählen …"), action: #selector(chooseFile), keyEquivalent: "")
        file.target = self
        file.image = NSImage(systemSymbolName: "doc", accessibilityDescription: nil)
        menu.addItem(file)
        fileItem = file
        offered = Array(documents().prefix(15))
        if !offered.isEmpty {
            let topic = NSMenuItem(title: L("Aus diesem Thema"), action: nil, keyEquivalent: "")
            topic.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            let sub = NSMenu()
            for (index, document) in offered.enumerated() {
                let item = NSMenuItem(title: document.url.lastPathComponent, action: #selector(reuse(_:)), keyEquivalent: "")
                item.target = self
                item.tag = index
                sub.addItem(item)
            }
            topic.submenu = sub
            menu.addItem(topic)
        }
        let templates = NSMenuItem(title: L("Vorlage"), action: nil, keyEquivalent: "")
        templates.image = NSImage(systemSymbolName: "text.badge.plus", accessibilityDescription: nil)
        let choices = NSMenu()
        for template in self.templates {
            let item = ClosureMenuItem(title: template.title) { [weak self] in self?.restoreFocus(); self?.onTemplate(template) }
            item.image = NSImage(systemSymbolName: template.symbol, accessibilityDescription: nil)
            choices.addItem(item)
        }
        templates.submenu = choices
        menu.addItem(templates)
        menu.addItem(.separator())
        // Platzhalter: AppKit ersetzt ihn durch die Geräte (oder blendet ihn aus, wenn keines da ist).
        let device = NSMenuItem(title: L("Vom iPhone oder iPad importieren"), action: nil, keyEquivalent: "")
        device.identifier = NSMenuItem.importFromDeviceIdentifier
        device.subtitle = L("Gerät entsperrt in der Nähe, gleicher Apple-Account, WLAN und Bluetooth an")
        menu.addItem(device)
        return menu
    }

    func showMenu() {
        guard let window else { return }
        previousResponder = window.firstResponder
        window.makeFirstResponder(self)
        highlighted = nil
        let menu = makeMenu()
        // Über der Büroklammer öffnen (die Eingabe steht unten im Fenster). Die Ansicht ist nicht
        // gespiegelt: y wächst nach oben, der Punkt ist die linke obere Ecke des Menüs.
        // Als Kontextmenü: Nur dabei fragt AppKit den Ersthelfer, ob er Bilder annimmt, und trägt iPhone und
        // iPad ein. Mit `popUp(positioning:)` blieb der Punkt immer leer.
        let point = convert(NSPoint(x: -8, y: bounds.height + menu.size.height + 6), to: nil)
        guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        // Datei gewählt oder nichts: Fokus zurück. Gerätepunkt: Fokus bleibt, bis das Bild kommt.
        if highlighted == nil || highlighted === fileItem { restoreFocus() }
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        if let item { highlighted = item }
    }

    @objc private func reuse(_ sender: NSMenuItem) {
        restoreFocus()
        if offered.indices.contains(sender.tag) { onReuse(offered[sender.tag]) }
    }

    @objc private func chooseFile() {
        restoreFocus()
        onChooseFile()
    }

    private func restoreFocus() {
        guard let window, window.firstResponder === self else { return }
        window.makeFirstResponder(previousResponder)
        previousResponder = nil
    }
}
