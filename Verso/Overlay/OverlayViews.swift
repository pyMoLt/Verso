import AppKit
import SwiftUI

// MARK: - Rahmen

/// Innenfläche: durchsichtig mit hinterlegtem Satz, oder das Standbild zum Markieren und Malen.
struct OverlayFrameView: View {
    @ObservedObject var controller: OverlayController
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject private var place = ReadAloudController.shared.place
    var perform: (SelectionAction) -> Void = { _ in }

    private var isMarking: Bool { controller.mode == .mark }

    var body: some View {
        ZStack {
            if isMarking { OverlayStillView(controller: controller, viewModel: viewModel, perform: perform) } else { reading }
        }
        .padding(OverlayWindows.border)
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(DS.Ink.accent.opacity(isMarking ? 1 : 0.6), lineWidth: isMarking ? OverlayWindows.border : 2)
        }
        .overlay(alignment: .topLeading) {
            if isMarking {
                Label(L("Standbild"), systemImage: "pause.rectangle").uiFont(size: 10.5, weight: .semibold, design: .rounded)
                    .foregroundStyle(.white).padding(.horizontal, 8).padding(.vertical, 3)
                    .background(DS.Ink.accent, in: Capsule())
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
    }

    private var reading: some View {
        Canvas { context, size in
            if let marks = controller.highlight(place.spot) {
                OverlayDrawing.fill(marks.sentence, in: size, color: DS.Ink.accent.opacity(0.17), context: &context)
                OverlayDrawing.fill(marks.word, in: size, color: DS.Ink.accent.opacity(0.32), context: &context)
            }
            // Die Zeichnung bleibt stehen, bis das Dokument scrollt.
            if controller.isPageCurrent { for stroke in controller.strokes { stroke.draw(into: &context) } }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

enum OverlayDrawing {
    static func scaled(_ rect: CGRect, to size: CGSize) -> CGRect {
        CGRect(x: rect.minX * size.width, y: rect.minY * size.height, width: rect.width * size.width, height: rect.height * size.height)
    }

    static func fill(_ rects: [CGRect], in size: CGSize, color: Color, context: inout GraphicsContext) {
        for rect in rects { context.fill(Path(roundedRect: scaled(rect, to: size).insetBy(dx: -2, dy: -1), cornerRadius: 3), with: .color(color)) }
    }

    /// Wort an oder nahe bei einem Punkt.
    static func word(at point: CGPoint, in page: PageText, size: CGSize, reach: CGFloat = 60) -> Int? {
        var best: (index: Int, distance: CGFloat)?
        for (index, word) in page.words.enumerated() {
            for rect in word.rects.map({ scaled($0, to: size) }) {
                let dx = max(rect.minX - point.x, 0, point.x - rect.maxX), dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
                // Die eigene Zeile zählt mehr als die Nähe zur Nachbarzeile.
                let distance = dx + dy * 3
                if distance < best?.distance ?? reach { best = (index, distance) }
            }
        }
        return best?.index
    }
}

/// Eingefrorenes Bild: Text markieren (ziehen, Doppelklick, Dreifachklick) oder malen.
struct OverlayStillView: View {
    @ObservedObject var controller: OverlayController
    @ObservedObject var viewModel: ChatViewModel
    var perform: (SelectionAction) -> Void
    @State private var current: MarkupStroke?
    @State private var anchor: Int?
    @State private var clicks: (count: Int, time: Date, point: CGPoint) = (0, .distantPast, .zero)
    @State private var isDragging = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                if let still = controller.still {
                    Image(decorative: still, scale: 1).resizable().interpolation(.high)
                }
                Canvas { context, size in
                    if let selection = controller.selection {
                        OverlayDrawing.fill(controller.page.rects(selection), in: size, color: DS.Ink.accent.opacity(0.28), context: &context)
                    }
                    for stroke in controller.strokes { stroke.draw(into: &context) }
                    current?.draw(into: &context)
                }
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(drag(in: geometry.size))
            .background(ScrollCatcher { controller.leaveMarking() })
            .overlay(alignment: .topLeading) { bar(in: geometry.size) }
        }
    }

    // MARK: Leiste an der Markierung

    private var actions: [SelectionAction] {
        [.explain, .ask] + (viewModel.readAloudEnabled ? [.read] : []) + [.card, .copy]
    }

    @ViewBuilder
    private func bar(in size: CGSize) -> some View {
        if let selection = controller.selection, !isDragging {
            let area = controller.page.rects(selection).map { OverlayDrawing.scaled($0, to: size) }.reduce(CGRect.null) { $0.union($1) }
            let width = SelectionBar.width(actions.count, scale: viewModel.chatFontSize)
            SelectionBar(actions: actions, perform: perform)
                .offset(x: min(max(area.midX - width / 2, 6), max(6, size.width - width - 6)),
                        y: SelectionBar.top(for: area, visible: CGRect(origin: .zero, size: size)))
        }
    }

    // MARK: Maus

    private func drag(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if controller.tool == .eraser { return controller.erase(at: value.location) }
                if let tool = controller.tool {
                    if current == nil { current = MarkupStroke(tool: tool, points: [value.location], color: controller.color, lineWidth: 4) } else { current?.extend(to: value.location) }
                    return
                }
                let moved = hypot(value.translation.width, value.translation.height) > 3
                if !moved, anchor == nil { anchor = OverlayDrawing.word(at: value.startLocation, in: controller.page, size: size); return }
                guard moved, let from = anchor ?? OverlayDrawing.word(at: value.startLocation, in: controller.page, size: size),
                      let to = OverlayDrawing.word(at: value.location, in: controller.page, size: size, reach: .infinity) else { return }
                isDragging = true
                anchor = from
                controller.selection = min(from, to)..<(max(from, to) + 1)
            }
            .onEnded { value in
                defer { anchor = nil; isDragging = false }
                if controller.tool != nil {
                    if let current, current.points.count > 1 { controller.add(current) }
                    current = nil
                    return
                }
                guard !isDragging else { return }
                click(at: value.location, in: size)
            }
    }

    /// Ein Klick löscht die Markierung, zwei wählen das Wort, drei den Satz.
    private func click(at point: CGPoint, in size: CGSize) {
        let isSeries = Date().timeIntervalSince(clicks.time) < NSEvent.doubleClickInterval && hypot(point.x - clicks.point.x, point.y - clicks.point.y) < 6
        clicks = (isSeries ? clicks.count + 1 : 1, Date(), point)
        guard let word = OverlayDrawing.word(at: point, in: controller.page, size: size, reach: 12) else { controller.selection = nil; return }
        switch clicks.count {
        case 1: controller.selection = nil
        case 2: controller.selection = word..<(word + 1)
        default: controller.selection = controller.page.sentences.first { $0.words.contains(word) }?.words
        }
    }
}

/// Scrollen im Standbild taut es auf.
private struct ScrollCatcher: NSViewRepresentable {
    let action: () -> Void
    func makeNSView(context: Context) -> Catcher { Catcher(action: action) }
    func updateNSView(_ nsView: Catcher, context: Context) {}

    final class Catcher: NSView {
        private let action: () -> Void
        private var monitor: Any?
        init(action: @escaping () -> Void) { self.action = action; super.init(frame: .zero) }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:)") }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                // Ein Zittern auf dem Trackpad zählt nicht.
                if abs(event.scrollingDeltaY) > 2 { MainActor.assumeIsolated { self.action() } }
                return nil
            }
        }
    }
}

// MARK: - Griff

struct OverlayGripView: View {
    @ObservedObject var controller: OverlayController
    @ObservedObject var viewModel: ChatViewModel
    var perform: (SelectionAction) -> Void = { _ in }
    var resized: (CGSize) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 5) {
            main.modifier(Pill(controller: controller))
            if controller.mode == .mark { tools.modifier(Pill(controller: controller)) }
        }
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { resized($0) }
    }

    /// Jede freie Stelle der Leiste verschiebt den Rahmen.
    private struct Pill: ViewModifier {
        let controller: OverlayController
        func body(content: Content) -> some View {
            content.padding(4)
                .background { FrameDragArea(controller: controller) }
                .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)))
                .overlay(Capsule().strokeBorder(DS.Ink.hairline, lineWidth: 0.75).allowsHitTesting(false))
        }
    }

    private var main: some View {
        HStack(spacing: 2) {
            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right").uiFont(size: 11.5, weight: .semibold).foregroundStyle(.secondary)
                .frame(width: 34, height: 24)
                .allowsHitTesting(false)   // die Fläche dahinter nimmt das Ziehen an
                .accessibilityLabel(L("Rahmen verschieben"))
            mode(.pass, "hand.point.up.left", L("Durchgreifen"), L("Klicks und Scrollen gehen ans Dokument"))
            mode(.mark, "highlighter", L("Markieren"), L("Standbild: Text markieren oder malen"))
            separator
            icon("arrow.up.left.and.down.right.magnifyingglass", L("An das vorderste Fenster anpassen")) { Task { await controller.fit() } }
            Menu {
                Button(L("Text kopieren"), systemImage: "text.alignleft") { controller.copyPage() }.disabled(controller.page.isEmpty)
                Button(L("Bild kopieren"), systemImage: "photo") { Task { await controller.copyPicture() } }
            } label: { Image(systemName: "doc.on.doc").uiFont(size: 11.5, weight: .semibold) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).foregroundStyle(.secondary)
                .frame(width: 26, height: 24).help(L("Inhalt des Rahmens kopieren")).accessibilityLabel(L("Inhalt des Rahmens kopieren"))
            icon("xmark", L("Overlay schließen")) { controller.close() }
        }
    }

    private var tools: some View {
        HStack(spacing: 2) {
            tool(nil, "character.cursor.ibeam", L("Text markieren"))
            ForEach([MarkupTool.pen, .rectangle, .ellipse, .arrow, .eraser], id: \.self) { tool($0, $0.icon, $0.label) }
            if let current = controller.tool, current != .eraser {
                separator
                ForEach(MarkupStroke.palette.prefix(4), id: \.self) { shade in
                    let isOn = controller.color == shade
                    Button { controller.color = shade } label: {
                        Circle().fill(shade).frame(width: 14, height: 14)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(isOn ? 0.8 : 0.15), lineWidth: isOn ? 2 : 1))
                            .frame(width: 20, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel(L("Farbe")).accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
            separator
            icon("arrow.uturn.backward", L("Rückgängig") + " (⌘Z)") { controller.undo() }.disabled(!controller.canUndo)
            icon("arrow.uturn.forward", L("Wiederholen") + " (⇧⌘Z)") { controller.redo() }.disabled(!controller.canRedo)
            icon("trash", L("Alle Zeichnungen löschen")) { controller.eraseAll() }.disabled(controller.strokes.isEmpty)
            icon("doc.on.doc", controller.selection == nil ? L("Bild mit Zeichnung kopieren") + " (⌘C)" : L("Markierten Text kopieren") + " (⌘C)") { Task { await controller.copy() } }
            if !controller.strokes.isEmpty {
                separator
                Button(L("Erklären")) { perform(.explain) }.buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
                Button(L("Nachfragen")) { perform(.ask) }.buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent)).padding(.trailing, 3)
            }
        }
    }

    private var separator: some View { Divider().frame(height: 16).padding(.horizontal, 3) }

    private func tool(_ value: MarkupTool?, _ symbol: String, _ help: String) -> some View {
        let isOn = controller.tool == value
        return Button { controller.tool = value } label: {
            Image(systemName: symbol).uiFont(size: 12, weight: .semibold).foregroundStyle(isOn ? Color.white : .primary)
                .frame(width: 27, height: 24).background(Capsule().fill(isOn ? DS.Ink.accent : .clear)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help).accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func mode(_ value: OverlayController.Mode, _ symbol: String, _ title: String, _ help: String) -> some View {
        let isOn = controller.mode == value
        return Button { if !isOn { Task { await controller.toggleMode() } } } label: {
            Label(title, systemImage: symbol).uiFont(size: 11.5, weight: .semibold, design: .rounded)
                .foregroundStyle(isOn ? Color.white : .primary)
                .padding(.horizontal, 9).frame(height: 24)
                .background(Capsule().fill(isOn ? DS.Ink.accent : .clear)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func icon(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View { GripIcon(symbol: symbol, help: help, action: action) }

    private struct GripIcon: View {
        let symbol: String, help: String, action: () -> Void
        @Environment(\.isEnabled) private var isEnabled
        var body: some View {
            Button(action: action) {
                Image(systemName: symbol).uiFont(size: 11.5, weight: .semibold).foregroundStyle(.secondary).opacity(isEnabled ? 1 : 0.35)
                    .frame(width: 26, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(help).accessibilityLabel(help)
        }
    }
}

// MARK: - Fenster zum Hören und Fragen

struct OverlayPanelView: View {
    struct Actions {
        var openMain: () -> Void = {}
        var capture: () -> Void = {}
        var perform: (SelectionAction) -> Void = { _ in }
        var barsChanged: (CGFloat) -> Void = { _ in }
    }

    @ObservedObject var controller: OverlayController
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject var input: MiniChatInput
    @ObservedObject private var reader = ReadAloudController.shared
    var actions = Actions()
    @State private var heights: [Int: CGFloat] = [:]

    var body: some View {
        VStack(spacing: 0) {
            header.modifier(Measured(id: 0, heights: $heights))
            if controller.isExpanded {
                if viewModel.activeSession?.messages.isEmpty == false {
                    CompactConversation(viewModel: viewModel, input: input)
                } else {
                    Text(L("Frag etwas zu dem, was im Rahmen steht. Der Verlauf erscheint hier und im Hauptfenster."))
                        .uiFont(size: 13).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(DS.Space.xl)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            VStack(spacing: DS.Space.s) {
                if let quote = controller.quote { quoteRow(quote) }
                if showsReader { OverlayReaderRow(controller: controller, viewModel: viewModel, reader: reader, place: reader.place) } else if let text = statusText { statusRow(text) }
                InputArea(viewModel: viewModel, inputText: $input.text, lastCapturedImage: $input.image,
                          send: submit, enqueue: submit, capture: actions.capture,
                          cancel: { viewModel.cancelStreaming() }, addSystemMessage: { controller.status = .message($0) })
            }
            .modifier(Measured(id: 1, heights: $heights))
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background { ColorFieldBackground(accent: viewModel.appearance.accent, background: viewModel.appearance.background).ignoresSafeArea() }
        .ignoresSafeArea()
        .appAppearance(viewModel.appearance, language: viewModel.appLanguage, scale: viewModel.chatFontSize)
        .onChange(of: heights) { _, new in actions.barsChanged(new.values.reduce(0, +)) }
    }

    private struct Measured: ViewModifier {
        let id: Int
        @Binding var heights: [Int: CGFloat]
        func body(content: Content) -> some View {
            content.fixedSize(horizontal: false, vertical: true).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[id] = $0 }
        }
    }

    private func submit() {
        let text = input.text, image = input.image
        input.text = ""
        input.image = nil
        Task { await controller.ask(text, image: image) }
    }

    // MARK: Kopf

    private var header: some View {
        HStack(spacing: 4) {
            VersoBrandIcon(size: 18)
            sourceMenu
            PanelDragHandle().frame(maxWidth: .infinity).frame(height: 26)
                .help(L("Ziehen zum Verschieben, Doppelklick setzt es zurück"))
            if viewModel.readAloudEnabled {
                let speaks = viewModel.overlaySettings.speaksAnswers
                button(speaks ? "speaker.wave.2.fill" : "speaker.slash", speaks ? L("Antworten werden gesprochen. Klick: nur als Text") : L("Antworten nur als Text. Klick: auch sprechen"), isOn: speaks) {
                    viewModel.overlaySettings.speaksAnswers.toggle()
                }
            }
            // Rahmen an und aus; das Fenster zum Fragen bleibt.
            button("viewfinder", controller.hasFrame ? L("Rahmen ausblenden") : L("Rahmen um das vorderste Fenster legen"), isOn: controller.hasFrame) {
                if controller.hasFrame { controller.closeFrame() } else { Task { await controller.addFrame() } }
            }
            button(controller.isExpanded ? "chevron.up" : "chevron.down", controller.isExpanded ? L("Verlauf zuklappen") : L("Verlauf aufklappen")) { controller.isExpanded.toggle() }
            button("arrow.up.left.and.arrow.down.right", L("Im Hauptfenster öffnen"), action: actions.openMain)
            button("xmark", L("Overlay schließen")) { controller.close() }
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.top, 7)
        .padding(.bottom, 2)
    }

    /// Zu welchem Dokument gefragt wird und in welchem Chat das landet.
    private var sourceMenu: some View {
        Menu {
            Section(L("Fragen gehen in den Chat")) {
                ForEach(chats) { chat in
                    Button { controller.use(chat: chat.id) } label: {
                        if chat.id == viewModel.activeSessionId { Label(chat.displayTitle, systemImage: "checkmark") } else { Text(chat.displayTitle) }
                    }
                }
            }
            Button(L("Neuer Chat"), systemImage: "square.and.pencil") { controller.newChat() }
        } label: {
            Text(controller.source?.name ?? L("Overlay")).uiFont(size: 12.5, weight: .semibold, design: .rounded).lineLimit(1).truncationMode(.middle)
        }
        .menuStyle(.borderlessButton)
        .frame(maxWidth: 190 * viewModel.chatFontSize, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
        .help(L("Dokument und Chat, in dem die Fragen landen"))
    }

    private var chats: [ChatSession] {
        let recent = MenuBarController.recentChats(viewModel)
        guard let active = viewModel.activeSession, !recent.contains(where: { $0.id == active.id }) else { return recent }
        return [active] + recent
    }

    private func button(_ symbol: String, _ help: String, isOn: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).uiFont(size: 11.5, weight: .semibold).frame(width: 23, height: 23).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(isOn ? DS.Ink.accent : .secondary).help(help).accessibilityLabel(help)
    }

    // MARK: Zitat und Meldungen

    private func quoteRow(_ quote: String) -> some View {
        HStack(alignment: .top, spacing: DS.Space.s) {
            RoundedRectangle(cornerRadius: 1.5).fill(DS.Ink.accent).frame(width: 3)
            Text(quote).uiFont(size: 12).foregroundStyle(.secondary).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
            button("xmark", L("Zitat entfernen")) { controller.quote = nil }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, DS.Space.l)
    }

    /// Mit Vorlesen gibt es immer eine Zeile zum Abspielen; ohne nur, was gerade zu melden ist.
    private var showsReader: Bool { viewModel.readAloudEnabled && (controller.hasFrame || !controller.page.isEmpty || reader.isActive) }

    private var statusText: String? { controller.status.text }

    private func statusRow(_ text: String) -> some View {
        HStack(spacing: DS.Space.s) {
            Text(text).uiFont(size: 12, design: .rounded).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            if controller.status == .needsScreenAccess { ScreenAccessButton() }
        }
        .padding(.horizontal, DS.Space.l)
    }
}

extension OverlayController.Status {
    var text: String? {
        switch self {
        case .idle: nil
        case .recognizing: L("Lese, was im Rahmen steht …")
        case .settingUp: L("Die Texterkennung wird einmalig eingerichtet, das dauert etwa 30 Sekunden …")
        case .waitingForScroll: L("Weiterscrollen, dann lese ich weiter.")
        case .endOfDocument: L("Ende des Dokuments.")
        case .cannotScroll: L("Diese App lässt sich nicht von Verso scrollen. Scroll selbst, dann lese ich weiter.")
        case .needsScreenAccess:
            // Schon in den Einstellungen gewesen und es fehlt noch immer: Der Eintrag gehört meist zu einer älteren Fassung.
            ScreenAccessButton.wasOpened
                ? L("Steht Verso dort schon auf „ein“? Dann gehört der Eintrag zu einer älteren Fassung: mit „−“ entfernen, neu erlauben, Verso neu öffnen.")
                : L("Um zu lesen, was im Rahmen steht, braucht Verso die Bildschirmaufnahme.")
        case .waitingForModel: L("Wartet, bis die andere Antwort fertig ist …")
        case .message(let text): text
        }
    }
}

/// Öffnet die Rückfrage von macOS oder, wenn die schon einmal kam, die passende Einstellung.
struct ScreenAccessButton: View {
    static var wasOpened = false

    var body: some View {
        Button(L("Einstellung öffnen")) {
            Self.wasOpened = true
            AppPermissions.screenRecording.request()
        }
        .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
        .help(L("Systemeinstellungen → Datenschutz & Sicherheit → Bildschirmaufnahme. Danach Verso neu öffnen."))
        .fixedSize()
    }
}

/// Abspielen und Untertitel. Eigene Ansicht: Das Wort wechselt mehrmals je Sekunde.
struct OverlayReaderRow: View {
    @ObservedObject var controller: OverlayController
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject var reader: ReadAloudController
    @ObservedObject var place: ReadAloudPlace

    private var isMine: Bool { reader.isActive }

    var body: some View {
        HStack(alignment: .center, spacing: DS.Space.m) {
            Button { play() } label: {
                Group {
                    if reader.state == .preparing, !reader.isWaitingForText { ProgressView().controlSize(.small) }
                    else { Image(systemName: reader.state == .playing ? "pause.fill" : "play.fill").uiFont(size: 14, weight: .bold) }
                }
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(Circle().fill(DS.Accent.brandGradient))
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(playHelp).accessibilityLabel(playHelp)
            // Immer Platz für drei Zeilen: Sonst änderte das Fenster mit jedem Satz seine Höhe.
            subtitle.frame(maxWidth: .infinity, minHeight: 50 * max(1, viewModel.chatFontSize), alignment: .leading)
            if controller.status == .needsScreenAccess, !reader.isActive {
                ScreenAccessButton()
            } else if controller.canResume {
                // Nach einer Frage geht es erst auf Knopfdruck weiter.
                Button(L("Weiterlesen")) { Task { await controller.resume() } }.buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
            } else if reader.isActive {
                HStack(spacing: 2) {
                    small("backward.end.fill", L("Satz zurück")) { jump(-1) }
                    small("forward.end.fill", L("Satz vor")) { jump(1) }
                    speed
                }
            }
        }
        .padding(.horizontal, DS.Space.l)
    }

    private var playHelp: String {
        if reader.state == .playing { return L("Pause") }
        return controller.canResume || reader.state == .paused ? L("Weiterlesen") : L("Vorlesen, was im Rahmen steht")
    }

    private func play() {
        if reader.isActive, !controller.isReadingDocument { return reader.togglePause() }   // gesprochene Antwort
        Task { await controller.toggleReading() }
    }

    private func jump(_ step: Int) { reader.jump(toSegment: max(0, place.spot.segment + step)) }

    @ViewBuilder
    private var subtitle: some View {
        if reader.isActive, !reader.isWaitingForText, reader.segments.indices.contains(place.spot.segment) {
            let segment = reader.segments[place.spot.segment]
            Text(Self.marked(segment.display.isEmpty ? segment.spoken : segment.display, word: reader.state == .preparing ? nil : place.spot.word))
                .uiFont(size: 13, design: .rounded).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(segment.display)
        } else if let text = controller.status.text {
            Text(text).uiFont(size: 12, design: .rounded).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if controller.isReadingDocument, reader.isWaitingForText {
            Text(L("Lese, was im Rahmen steht …")).uiFont(size: 12, design: .rounded).foregroundStyle(.secondary)   // Autoscroll ist unterwegs
        } else if viewModel.isStreaming {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Verso denkt nach …")).uiFont(size: 12.5, weight: .medium, design: .rounded).foregroundStyle(.secondary)
                if let thought = viewModel.activeSession?.messages.last(where: { $0.role == "assistant" })?.thinking, !thought.isEmpty {
                    Text(ReadableText.clean(ThinkingText.livePreview(thought, maxCharacters: 80))).uiFont(size: 11, design: .rounded).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
                }
            }
        } else if controller.canResume {
            Text(L("Weiterlesen")).uiFont(size: 13, weight: .semibold, design: .rounded).foregroundStyle(DS.Ink.accent)
        } else {
            Text(controller.hasFrame ? L("Vorlesen, was im Rahmen steht") : L("Vorlesen")).uiFont(size: 12.5, design: .rounded).foregroundStyle(.secondary)
        }
    }

    /// Das laufende Wort hervorgehoben. Gezählt wird wie beim Vorlesen nach Wortteilen.
    static func marked(_ text: String, word: Int?) -> AttributedString {
        var result = AttributedString(text)
        guard let word else { return result }
        var index = -1, start: String.Index?
        for position in text.indices {
            let isLetter = text[position].isLetter || text[position].isNumber
            if isLetter, start == nil { index += 1; start = position }
            let next = text.index(after: position)
            let ends = next == text.endIndex || !(text[next].isLetter || text[next].isNumber)
            guard isLetter, ends, let from = start else { continue }
            start = nil
            if index == word, let range = Range(from..<next, in: result) {
                result[range].swiftUI.foregroundColor = DS.Ink.accent
                result[range].swiftUI.underlineStyle = .single
                break
            }
        }
        return result
    }

    private func small(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).uiFont(size: 11, weight: .semibold).frame(width: 24, height: 26).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(DS.Ink.accent).help(help).accessibilityLabel(help)
    }

    private var speed: some View {
        Menu {
            ForEach([0.75, 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { value in
                Button { viewModel.readAloudSettings.speed = value; viewModel.applyReadAloudSettings() } label: {
                    if abs(reader.speed - value) < 0.01 { Label(ReaderBar.speedLabel(value), systemImage: "checkmark") } else { Text(ReaderBar.speedLabel(value)) }
                }
            }
        } label: {
            Text(ReaderBar.speedLabel(reader.speed)).uiFont(size: 11, weight: .semibold, design: .rounded).monospacedDigit()
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(L("Tempo"))
    }
}

/// Zu welchem Dokument ein Chat gehört; ein Klick öffnet es wieder.
struct DocumentSourceChip: View {
    let document: DocumentSource

    private var url: URL? {
        guard let url = document.location.flatMap(URL.init(string:)) else { return nil }
        return url.isFileURL && !FileManager.default.fileExists(atPath: url.path) ? nil : url
    }

    var body: some View {
        Button { if let url { NSWorkspace.shared.open(url) } } label: {
            Label {
                Text(document.name).lineLimit(1).truncationMode(.middle)
                if document.name != document.appName { Text(document.appName).foregroundStyle(.tertiary).lineLimit(1) }
            } icon: { Image(systemName: "viewfinder").foregroundStyle(DS.Ink.accent) }
                .uiFont(size: 12, weight: .medium, design: .rounded)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(DS.Surface.chip))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(url == nil)
        .frame(maxWidth: 420, alignment: .leading)
        .frame(maxWidth: .infinity)
        .help(url == nil ? L("Zu diesem Dokument wurde im Overlay gefragt") : L("Dokument öffnen, zu dem im Overlay gefragt wurde"))
    }
}
