import AppKit
import SwiftUI

// MARK: - Fenster des Overlays
//
// Durchlässig ist auf dem Mac immer ein ganzes Fenster. Deshalb liegen Innenfläche, Ränder, Griff und das
// Fenster zum Fragen getrennt: Nur die Innenfläche lässt Klicks und Scrollen durch.

/// Randloses Fenster, das über allem liegt und die App dahinter vorn lässt.
final class OverlayPanel: NSPanel {
    var takesKeyboard = false
    var onCancel: () -> Void = {}
    /// ⌘Z, ⌘C, Entf im Standbild. `true`: verarbeitet.
    var onKey: (NSEvent) -> Bool = { _ in false }

    init(view: NSView) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        contentView = view
    }

    override var canBecomeKey: Bool { takesKeyboard }
    override func cancelOperation(_ sender: Any?) { onCancel() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { onKey(event) || super.performKeyEquivalent(with: event) }
    override func keyDown(with event: NSEvent) { if !onKey(event) { super.keyDown(with: event) } }
}

/// Hält die Fenster und ordnet sie um den Rahmen an.
@MainActor
final class OverlayWindows {
    private let controller: OverlayController
    private var inner: OverlayPanel?
    private var grip: OverlayPanel?
    private var edges: [(FrameSide, OverlayPanel)] = []
    private var gripSize = NSSize(width: 330, height: 34)
    private(set) var panel: MiniPanel?
    private var barsHeight: CGFloat = 170
    private var actions: OverlayPanelView.Actions
    /// Höhe des aufgeklappten Verlaufs.
    private var chatHeight: CGFloat = 330
    private static let placeKey = "overlayPanelPlace"

    static let border: CGFloat = 3
    static let panelWidth: CGFloat = 420

    init(controller: OverlayController, actions: OverlayPanelView.Actions) {
        self.controller = controller
        self.actions = actions
        controller.onVisibility = { [weak self] in self?.updateVisibility() }
        controller.onLayout = { [weak self] in self?.layout() }
        NotificationCenter.default.addObserver(forName: .panelDragged, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, note.object as? NSPanel === panel else { return }
                // Halb hinausgezogen: ganz auf den Bildschirm rücken und diese Stelle merken.
                if let visible = (panel.screen ?? NSScreen.main)?.visibleFrame { panel.setFrameOrigin(Self.inside(panel.frame, visible)) }
                self.storedPlace = NSPoint(x: panel.frame.midX, y: panel.frame.minY)
                self.resizePanel()   // was während des Ziehens warten musste
            }
        }
        NotificationCenter.default.addObserver(forName: .panelResetPlace, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, note.object as? NSPanel === panel else { return }
                self.storedPlace = nil
                self.placePanel(animated: true)
            }
        }
    }

    /// Wo der Nutzer das Fenster hingezogen hat (Mitte der Unterkante).
    private var storedPlace: NSPoint? {
        get { UserDefaults.standard.string(forKey: Self.placeKey).map(NSPointFromString) }
        set { UserDefaults.standard.set(newValue.map(NSStringFromPoint), forKey: Self.placeKey) }
    }

    // MARK: Zeigen und verstecken

    private func updateVisibility() {
        if controller.isOpen { show() } else { hide() }
    }

    private func show() {
        let panel = panel ?? makePanel()
        self.panel = panel
        layout()
        placePanel()
        panel.orderFrontRegardless()
    }

    private func hide() {
        ([inner, grip] + edges.map { $0.1 }).forEach { $0?.orderOut(nil) }
        inner = nil; grip = nil; edges = []
        panel?.orderOut(nil)
        panel = nil
    }

    /// Alles kurz weg, z. B. für einen Bildausschnitt.
    func setHidden(_ hidden: Bool) {
        guard controller.isOpen else { return }
        for window in [inner, grip, panel] + edges.map(\.1) { hidden ? window?.orderOut(nil) : window?.orderFrontRegardless() }
    }

    var isKey: Bool { panel?.isKeyWindow == true }

    /// Cursor ins Eingabefeld.
    func focusInput(attempt: Int = 0) {
        guard let panel else { return }
        panel.makeKeyAndOrderFront(nil)
        func editor(_ view: NSView?) -> NSTextView? {
            guard let view else { return nil }
            if let text = view as? NSTextView, text.isEditable, !text.isFieldEditor { return text }
            for child in view.subviews { if let found = editor(child) { return found } }
            return nil
        }
        if let text = editor(panel.contentView), panel.makeFirstResponder(text) { return }
        guard attempt < 10 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.focusInput(attempt: attempt + 1) }
    }

    // MARK: Anordnen

    private func layout() {
        guard controller.isOpen else { return }
        if controller.hasFrame {
            if inner == nil { makeFrame() }
            layoutFrame()
        } else {
            ([inner, grip] + edges.map { $0.1 }).forEach { $0?.orderOut(nil) }
            inner = nil; grip = nil; edges = []
        }
        resizePanel()
    }

    private func layoutFrame() {
        guard let inner, let grip else { return }
        // Andere App vorn: Rahmen aus dem Weg, das Fenster zum Hören und Fragen bleibt.
        guard !controller.isAway else { return ([inner, grip] + edges.map(\.1)).forEach { $0.orderOut(nil) } }
        let rect = controller.rect, isMarking = controller.mode == .mark
        // Ausdrücklich setzen: Ohne Angabe fängt auch ein durchsichtiges Fenster Klicks ab.
        inner.ignoresMouseEvents = !isMarking
        inner.takesKeyboard = isMarking
        inner.setFrame(rect.insetBy(dx: -Self.border, dy: -Self.border), display: true)
        let screen = ScreenReader.screen(for: rect) ?? NSScreen.main, visible = screen?.visibleFrame ?? rect
        for (side, window) in edges { window.setFrame(side.strip(around: rect, on: screen?.frame ?? rect), display: true) }
        let size = gripSize
        // Über dem Rahmen; ist da kein Platz, innen am oberen Rand.
        let y = rect.maxY + 6 + size.height <= visible.maxY ? rect.maxY + 6 : rect.maxY - size.height - 6
        grip.setFrame(NSRect(x: min(max(rect.midX - size.width / 2, visible.minX), visible.maxX - size.width), y: y, width: size.width, height: size.height), display: true)
        if !inner.isVisible {
            inner.orderFrontRegardless()
            edges.forEach { $0.1.orderFrontRegardless() }
            grip.orderFrontRegardless()
            panel?.orderFrontRegardless()
        }
        if isMarking { inner.makeKey() }
    }

    private func makeFrame() {
        let scale = controller.viewModel.chatFontSize
        let frameView = NSHostingView(rootView: OverlayFrameView(controller: controller, viewModel: controller.viewModel, perform: { [weak self] in self?.actions.perform($0) })
            .appAppearance(controller.viewModel.appearance, language: controller.viewModel.appLanguage, scale: scale))
        frameView.sizingOptions = []
        let inner = OverlayPanel(view: frameView)
        inner.onCancel = { [weak controller] in
            guard let controller else { return }
            if controller.selection != nil { controller.selection = nil } else { controller.leaveMarking() }
        }
        inner.onKey = { [weak controller] event in
            guard let controller, controller.mode == .mark else { return false }
            let isCommand = event.modifierFlags.contains(.command)
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "z" where isCommand: event.modifierFlags.contains(.shift) ? controller.redo() : controller.undo()
            case "c" where isCommand: Task { await controller.copy() }
            case "\u{7F}" where !isCommand: controller.undo()
            default: return false
            }
            return true
        }
        inner.title = L("Verso – Rahmen")
        self.inner = inner
        edges = FrameSide.allCases.map { side in
            let window = OverlayPanel(view: FrameSideView(side: side, controller: controller))
            // Fast unsichtbar, aber greifbar.
            window.backgroundColor = NSColor.black.withAlphaComponent(0.01)
            window.ignoresMouseEvents = false
            window.title = L("Verso – Rand")
            return (side, window)
        }
        let host = NSHostingView(rootView: OverlayGripView(controller: controller, viewModel: controller.viewModel, perform: { [weak self] in self?.actions.perform($0) }, resized: { [weak self] in self?.gripResized($0) })
            .appAppearance(controller.viewModel.appearance, language: controller.viewModel.appLanguage, scale: scale))
        host.sizingOptions = []
        gripSize = host.fittingSize
        let grip = OverlayPanel(view: host)
        grip.ignoresMouseEvents = false
        grip.hasShadow = true
        grip.title = L("Verso – Griff")
        self.grip = grip
    }

    private func gripResized(_ size: CGSize) {
        guard size.width > 40, abs(size.width - gripSize.width) > 0.5 || abs(size.height - gripSize.height) > 0.5 else { return }
        gripSize = size
        if controller.hasFrame { layoutFrame() }
    }

    // MARK: Fenster zum Fragen

    private func makePanel() -> MiniPanel {
        let panel = MiniPanel(contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: barsHeight),
                              styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.title = L("Verso – Overlay")
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.becomesKeyOnlyIfNeeded = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(button)?.isHidden = true }
        panel.onCancel = { [weak controller] in
            guard let controller else { return }
            if controller.mode == .mark { controller.leaveMarking() } else { controller.close() }
        }
        var actions = actions
        actions.barsChanged = { [weak self] height in
            guard let self, abs(self.barsHeight - height) > 0.5 else { return }
            self.barsHeight = height
            self.resizePanel()
        }
        let host = NSHostingView(rootView: OverlayPanelView(controller: controller, viewModel: controller.viewModel, input: controller.input, actions: actions))
        host.sizingOptions = []
        host.safeAreaRegions = []
        panel.contentView = host
        return panel
    }

    private var panelSize: NSSize {
        let scale = max(1, controller.viewModel.chatFontSize)
        let limit = ((panel?.screen ?? NSScreen.main)?.visibleFrame.height ?? 900) - 40
        return NSSize(width: Self.panelWidth * scale, height: min(limit, barsHeight + (controller.isExpanded ? chatHeight * scale : 0)))
    }

    /// Liegt das Fenster unten auf dem Bildschirm, wächst es nach oben, sonst nach unten.
    private func resizePanel() {
        guard let panel, !PanelDragHandleView.isDragging, abs(panel.frame.height - panelSize.height) > 0.5 || abs(panel.frame.width - panelSize.width) > 0.5 else { return }
        let visible = (panel.screen ?? NSScreen.main)?.visibleFrame ?? panel.frame, size = panelSize
        let growsUp = panel.frame.midY < visible.midY
        let origin = NSPoint(x: panel.frame.midX - size.width / 2, y: growsUp ? panel.frame.minY : panel.frame.maxY - size.height)
        panel.setFrame(NSRect(origin: Self.inside(NSRect(origin: origin, size: size), visible), size: size), display: true)
    }

    private func placePanel(animated: Bool = false) {
        guard let panel else { return }
        let size = panelSize
        let origin: NSPoint
        if let stored = storedPlace, let screen = NSScreen.screens.first(where: { $0.frame.contains(stored) }) {
            origin = Self.inside(NSRect(x: stored.x - size.width / 2, y: stored.y, width: size.width, height: size.height), screen.visibleFrame)
        } else {
            let screen = (controller.hasFrame ? ScreenReader.screen(for: controller.rect) : NSScreen.main) ?? NSScreen.main
            guard let visible = screen?.visibleFrame else { return }
            origin = Self.place(size, beside: controller.hasFrame ? controller.rect : nil, visible: visible)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true, animate: animated)
    }

    private static func inside(_ rect: NSRect, _ visible: NSRect) -> NSPoint {
        NSPoint(x: min(max(rect.minX, visible.minX + 8), visible.maxX - rect.width - 8), y: min(max(rect.minY, visible.minY + 8), visible.maxY - rect.height - 8))
    }

    /// Neben den Rahmen, wo Platz ist: rechts, links, darunter. Sonst unten rechts im Rahmen.
    static func place(_ size: NSSize, beside rect: NSRect?, visible: NSRect) -> NSPoint {
        let gap: CGFloat = 12
        guard let rect else { return NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 60) }
        let bottom = min(max(rect.minY, visible.minY + 8), visible.maxY - size.height - 8)
        if rect.maxX + gap + size.width <= visible.maxX { return NSPoint(x: rect.maxX + gap, y: bottom) }
        if rect.minX - gap - size.width >= visible.minX { return NSPoint(x: rect.minX - gap - size.width, y: bottom) }
        if rect.minY - gap - size.height >= visible.minY { return inside(NSRect(x: rect.midX - size.width / 2, y: rect.minY - gap - size.height, width: size.width, height: size.height), visible) }
        return inside(NSRect(x: rect.maxX - size.width - 18, y: rect.minY + 18, width: size.width, height: size.height), visible)
    }
}

// MARK: - Ränder zum Ziehen
//
// Wie beim Bildschirmfoto von macOS: Sichtbare Griffe an Ecken und Kantenmitten ändern die Größe, der Rand
// dazwischen verschiebt den ganzen Rahmen.

/// Was sich beim Ziehen bewegt.
struct FrameDrag: Equatable {
    var left = false, right = false, top = false, bottom = false

    static let move = FrameDrag(left: true, right: true, top: true, bottom: true)
    private var isMove: Bool { self == .move }

    func apply(_ rect: NSRect, _ delta: NSPoint, minimum: NSSize) -> NSRect {
        if isMove { return rect.offsetBy(dx: delta.x, dy: delta.y) }
        var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        if left { minX = min(minX + delta.x, maxX - minimum.width) }
        if right { maxX = max(maxX + delta.x, minX + minimum.width) }
        if bottom { minY = min(minY + delta.y, maxY - minimum.height) }
        if top { maxY = max(maxY + delta.y, minY + minimum.height) }
        return NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    var cursor: NSCursor {
        if isMove { return .openHand }
        let position: NSCursor.FrameResizePosition = top ? (left ? .topLeft : right ? .topRight : .top)
            : bottom ? (left ? .bottomLeft : right ? .bottomRight : .bottom) : left ? .left : .right
        return .frameResize(position: position, directions: .all)
    }
}

enum FrameSide: CaseIterable {
    case top, bottom, left, right

    static let outside: CGFloat = 12, inside: CGFloat = 6
    /// Länge der Eckgriffe.
    static let corner: CGFloat = 26
    static let middle: CGFloat = 44

    var isHorizontal: Bool { self == .top || self == .bottom }

    /// Streifen um eine Kante. Läge er außerhalb des Bildschirms, rückt er nach innen, damit er greifbar bleibt.
    func strip(around rect: NSRect, on screen: NSRect) -> NSRect {
        let thickness = Self.outside + Self.inside, outer = rect.insetBy(dx: -Self.outside, dy: -Self.outside)
        switch self {
        case .top: return NSRect(x: outer.minX, y: min(rect.maxY - Self.inside, screen.maxY - thickness), width: outer.width, height: thickness)
        case .bottom: return NSRect(x: outer.minX, y: max(outer.minY, screen.minY), width: outer.width, height: thickness)
        case .left: return NSRect(x: max(outer.minX, screen.minX), y: outer.minY + thickness, width: thickness, height: max(0, outer.height - 2 * thickness))
        case .right: return NSRect(x: min(rect.maxX - Self.inside, screen.maxX - thickness), y: outer.minY + thickness, width: thickness, height: max(0, outer.height - 2 * thickness))
        }
    }

    /// Was ein Griff an der Stelle `offset` (entlang der Kante, von links bzw. unten) bewegt.
    func drag(at offset: CGFloat, length: CGFloat) -> FrameDrag {
        let reach = isHorizontal ? Self.corner + Self.outside : Self.corner - Self.inside
        if offset < reach || offset > length - reach {
            let isStart = offset < reach
            switch self {
            case .top: return FrameDrag(left: isStart, right: !isStart, top: true)
            case .bottom: return FrameDrag(left: isStart, right: !isStart, bottom: true)
            case .left: return FrameDrag(left: true, top: !isStart, bottom: isStart)
            case .right: return FrameDrag(right: true, top: !isStart, bottom: isStart)
            }
        }
        if abs(offset - length / 2) < Self.middle / 2 + 6 {
            switch self {
            case .top: return FrameDrag(top: true)
            case .bottom: return FrameDrag(bottom: true)
            case .left: return FrameDrag(left: true)
            case .right: return FrameDrag(right: true)
            }
        }
        return .move
    }
}

final class FrameSideView: NSView {
    let side: FrameSide
    private weak var controller: OverlayController?
    private var start: (mouse: NSPoint, rect: NSRect, drag: FrameDrag)?
    private var hovered: FrameDrag? { didSet { if hovered != oldValue { needsDisplay = true } } }
    var mouse: () -> NSPoint = { NSEvent.mouseLocation }

    init(side: FrameSide, controller: OverlayController) {
        self.side = side
        self.controller = controller
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel(L("Rahmen: Griffe ändern die Größe, der Rand dazwischen verschiebt"))
        toolTip = L("Griffe ändern die Größe, der Rand dazwischen verschiebt")
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:)") }

    private func drag(at point: NSPoint) -> FrameDrag {
        side.isHorizontal ? side.drag(at: point.x, length: bounds.width) : side.drag(at: point.y, length: bounds.height)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .cursorUpdate], owner: self))
    }
    override func cursorUpdate(with event: NSEvent) { hover(event) }
    override func mouseEntered(with event: NSEvent) { hover(event) }
    override func mouseMoved(with event: NSEvent) { hover(event) }
    override func mouseExited(with event: NSEvent) { if start == nil { hovered = nil }; NSCursor.arrow.set() }

    private func hover(_ event: NSEvent) {
        let drag = drag(at: convert(event.locationInWindow, from: nil))
        hovered = drag
        drag.cursor.set()
    }

    override func mouseDown(with event: NSEvent) {
        let drag = drag(at: convert(event.locationInWindow, from: nil))
        if event.clickCount == 2, drag == .move { Task { await controller?.fit() }; return }
        start = controller.map { (mouse(), $0.rect, drag) }
        if drag == .move { NSCursor.closedHand.set() }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start, let controller else { return }
        let delta = NSPoint(x: mouse().x - start.mouse.x, y: mouse().y - start.mouse.y)
        controller.drag(to: start.drag.apply(start.rect, delta, minimum: OverlayController.minimumSize))
    }
    override func mouseUp(with event: NSEvent) {
        if start != nil { controller?.endDrag() }
        start = nil
        hovered = nil
    }

    // MARK: Griffe zeichnen

    override func draw(_ dirtyRect: NSRect) {
        guard let controller, let window else { return }
        let rect = controller.rect.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)
        let accent = NSColor(DS.Ink.accent)
        func stroke(_ points: [NSPoint], _ isHot: Bool) {
            let path = NSBezierPath()
            path.move(to: points[0])
            points.dropFirst().forEach { path.line(to: $0) }
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            // Heller Saum, damit der Griff auf jedem Untergrund zu sehen ist.
            path.lineWidth = isHot ? 9 : 7
            NSColor.white.withAlphaComponent(0.9).setStroke()
            path.stroke()
            path.lineWidth = isHot ? 6 : 4
            accent.setStroke()
            path.stroke()
        }
        let long = FrameSide.corner - 6, half = FrameSide.middle / 2
        func isHot(_ drag: FrameDrag) -> Bool { hovered == drag }
        if side.isHorizontal {
            // Ecken gehören zu den waagerechten Streifen; die senkrechten zeichnen nur ihre Mitte.
            let y = min(max(side == .top ? rect.maxY : rect.minY, 5), bounds.height - 5), down: CGFloat = side == .top ? -1 : 1
            let left = max(rect.minX, 5), right = min(rect.maxX, bounds.width - 5)
            stroke([NSPoint(x: left, y: y + down * 5), NSPoint(x: left, y: y), NSPoint(x: left + long, y: y)], isHot(side.drag(at: 0, length: bounds.width)))
            stroke([NSPoint(x: right, y: y + down * 5), NSPoint(x: right, y: y), NSPoint(x: right - long, y: y)], isHot(side.drag(at: bounds.width, length: bounds.width)))
            stroke([NSPoint(x: bounds.midX - half, y: y), NSPoint(x: bounds.midX + half, y: y)], isHot(side.drag(at: bounds.midX, length: bounds.width)))
        } else {
            let x = min(max(side == .left ? rect.minX : rect.maxX, 5), bounds.width - 5)
            stroke([NSPoint(x: x, y: bounds.midY - half), NSPoint(x: x, y: bounds.midY + half)], isHot(side.drag(at: bounds.midY, length: bounds.height)))
        }
    }
}

/// Fläche im Griff, an der sich der ganze Rahmen verschieben lässt. Doppelklick passt ihn ans Fenster an.
struct FrameDragArea: NSViewRepresentable {
    let controller: OverlayController
    func makeNSView(context: Context) -> FrameDragView { FrameDragView(controller: controller) }
    func updateNSView(_ nsView: FrameDragView, context: Context) {}
}

final class FrameDragView: NSView {
    private weak var controller: OverlayController?
    private var start: (mouse: NSPoint, rect: NSRect)?
    var mouse: () -> NSPoint = { NSEvent.mouseLocation }

    init(controller: OverlayController) { self.controller = controller; super.init(frame: .zero) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:)") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { Task { await controller?.fit() }; start = nil; return }
        start = controller.map { (mouse(), $0.rect) }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        controller?.drag(to: start.rect.offsetBy(dx: mouse().x - start.mouse.x, dy: mouse().y - start.mouse.y))
    }
    override func mouseUp(with event: NSEvent) {
        if start != nil { controller?.endDrag() }
        start = nil
    }
}
