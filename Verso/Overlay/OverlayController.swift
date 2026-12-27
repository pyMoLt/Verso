import AppKit
import Combine
import SwiftUI

// MARK: - Overlay

/// Verso über einem Dokument: ein Rahmen um das, was gerade gelesen wird, und ein kleines Fenster zum
/// Hören, Fragen und Antworten. Fragen landen in normalen Chats; verwaltet wird alles im Hauptfenster.
@MainActor
final class OverlayController: ObservableObject {
    /// `pass`: Klicks und Scrollen gehen ans Dokument. `mark`: Standbild zum Markieren und Malen.
    enum Mode { case pass, mark }

    enum Status: Equatable {
        case idle, recognizing, settingUp, waitingForScroll, endOfDocument, cannotScroll, waitingForModel, needsScreenAccess
        case message(String)
    }

    let viewModel: ChatViewModel
    let input = MiniChatInput()

    @Published private(set) var isOpen = false
    @Published private(set) var hasFrame = false
    @Published private(set) var mode = Mode.pass
    /// Innenfläche des Rahmens, AppKit-Koordinaten.
    /// Bewusst nicht @Published: Beim Ziehen änderte es sich hundertmal je Sekunde und baute jedes Mal alle Ansichten neu.
    private(set) var rect = NSRect.zero
    @Published private(set) var page = PageText()
    /// Passt `page` noch zu dem, was zu sehen ist? Beim Scrollen kurz nicht.
    @Published private(set) var isPageCurrent = false
    @Published private(set) var source: DocumentSource?
    /// Eine andere App ist vorn: Der Rahmen ist weg, aufgenommen wird nichts. Vorlesen und Fragen gehen weiter.
    @Published private(set) var isAway = false
    @Published var status = Status.idle
    @Published var isExpanded = false { didSet { if isExpanded != oldValue { onLayout() } } }
    /// Unterbrochene Lesestelle.
    @Published private(set) var resumeAt: Int?
    /// Markierter Text aus einer anderen App oder aus dem Standbild.
    @Published var quote: String?
    // Standbild
    @Published private(set) var still: CGImage?
    @Published var selection: Range<Int>?
    @Published private(set) var strokes: [MarkupStroke] = []
    /// `nil`: Text markieren.
    @Published var tool: MarkupTool? { didSet { if tool != nil { selection = nil } } }
    @Published var color = Color.red
    private var undoSteps: [[MarkupStroke]] = []
    private var redoSteps: [[MarkupStroke]] = []
    /// Ansicht, zu der die Zeichnung gehört. Sie bleibt beim Durchgreifen erhalten, solange dieselbe Stelle zu sehen ist.
    private var drawnOn: (print: [UInt8]?, size: NSSize)?

    /// Fenster neu anordnen (Rahmen verschoben, Chat auf- oder zugeklappt).
    var onLayout: () -> Void = {}
    var onVisibility: () -> Void = {}

    // Austauschbar für Tests.
    var capture: (NSRect, CGFloat?) async throws -> CGImage
    var recognize: (CGImage) async throws -> [PageText.Block] = { try await PageRecognizer.blocks(in: $0) }
    var findWindow: (NSRect?) async -> TargetWindow? = { await WindowFinder.front(under: $0) }
    var scrollDocument: (TargetWindow, Double) async -> WindowFinder.ScrollResult = { await WindowFinder.scroll(pid: $0.pid, frame: $0.frame, share: $1) }

    private let reader = ReadAloudController.shared
    private let screenReader: ScreenReader
    private(set) var trail = PageTrail()
    private(set) var documentId = UUID()
    private var target: TargetWindow?
    private var previousChat: UUID?
    private var hasAsked = false
    private var lastAskedPage: (chat: UUID, page: String)?
    private var recognition: Task<Void, Never>?
    /// Ausschnitt, der gerade erkannt wird.
    private var recognizing: NSRect?
    private var settle: Task<Void, Never>?
    private var watch: Task<Void, Never>?
    private var spokenAnswer: Task<Void, Never>?
    private var seen: [UInt8]?
    /// Bremse für bewegte Inhalte (Video, Animation, Terminal): Bringt das neue Bild keinen neuen Text,
    /// verdoppelt sich der Abstand bis zur nächsten Erkennung. Scrollen hebt sie auf.
    private var restUntil = Date.distantPast
    private var rest: TimeInterval = 0
    private var scrollMonitor: Any?
    private var cancellables = Set<AnyCancellable>()

    var settings: OverlaySettings { viewModel.overlaySettings }
    var isReadingDocument: Bool { reader.messageId == documentId && reader.isActive }

    init(viewModel: ChatViewModel) {
        self.viewModel = viewModel
        let screenReader = ScreenReader()
        self.screenReader = screenReader
        capture = { try await screenReader.capture($0, scale: $1) }
        // Tippen oder Sprechen unterbricht das Vorlesen.
        input.$text.removeDuplicates().sink { [weak self] text in if !text.isEmpty { self?.interrupt() } }.store(in: &cancellables)
        DictationRecorder.shared.$isRecording.removeDuplicates().sink { [weak self] on in if on { self?.interrupt() } }.store(in: &cancellables)
        reader.$isWaitingForText.removeDuplicates().sink { [weak self] waiting in
            if waiting { Task { await self?.reachedEnd() } }
        }.store(in: &cancellables)
        reader.place.$spot.removeDuplicates().sink { [weak self] spot in self?.moved(to: spot) }.store(in: &cancellables)
        reader.$state.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in self?.watchWhileReading() }.store(in: &cancellables)
        viewModel.$overlayEnabled.combineLatest(viewModel.$interfaceMode).map { $0 && $1 == .full }.removeDuplicates()
            .sink { [weak self] on in if !on { self?.close() } }.store(in: &cancellables)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification).sink { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app != .current, !AppStorageLocation.isRunningUnitTests else { return }
            self?.appActivated(app.processIdentifier)
        }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).sink { [weak self] _ in self?.screenReader.reset() }.store(in: &cancellables)
    }

    /// Andere App nach vorn geholt oder zurück beim Dokument.
    func appActivated(_ pid: pid_t) {
        guard isOpen, hasFrame, let target, (pid != target.pid) != isAway else { return }
        isAway.toggle()
        recognition?.cancel()
        settle?.cancel()
        if [.recognizing, .settingUp].contains(status) { status = .idle }
        onLayout()
        if !isAway { scheduleRefresh() }
    }

    // MARK: Öffnen und schließen

    /// Mit Rahmen um das vorderste Fenster (oder an der letzten Stelle).
    func open() async {
        guard viewModel.isOverlayAvailable else { return }
        if isOpen, !hasFrame { startOver(); page = PageText() }
        quote = nil
        let window = await findWindow(nil)
        let stored = Self.storedRect
        if settings.fitsWindow || stored == nil {
            rect = Self.usable(window?.content ?? Self.defaultRect)
        } else { rect = Self.usable(stored!) }
        target = window
        hasFrame = true
        isAway = false
        show(source: window?.source)
        ScreenReader.requestAccessOnce()
        await refresh()
    }

    /// Ohne Rahmen, für Text, der in einer anderen App markiert ist.
    func open(text: String, reading: Bool) async {
        guard viewModel.isOverlayAvailable else { return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let window = await findWindow(nil)
        if hasFrame { closeFrame() }
        startOver()
        page = PageText(plain: text)
        isPageCurrent = false
        quote = reading ? nil : text
        show(source: window?.source)
        if reading { read(from: 0) }
    }

    private func show(source: DocumentSource?) {
        let wasOpen = isOpen
        if !wasOpen { previousChat = viewModel.activeSessionId; hasAsked = false }
        isOpen = true
        status = .idle
        adopt(source, isNew: !wasOpen)
        startMonitoring()
        onVisibility()
        onLayout()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        spokenAnswer?.cancel()
        recognition?.cancel()
        settle?.cancel()
        watch?.cancel()
        if isReadingDocument { reader.stop() }
        reader.forget(document: documentId)
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
        if hasFrame { Self.storedRect = rect }
        hasFrame = false
        isAway = false
        startOver()
        leaveMarking()
        dropDrawing()
        page = PageText()
        source = nil
        target = nil
        quote = nil
        input.text = ""
        input.image = nil
        isExpanded = false
        // Nichts gefragt: zurück zum Chat von vorher.
        if let previousChat, !hasAsked, viewModel.sessions.contains(where: { $0.id == previousChat }) {
            viewModel.activeSessionId = previousChat
        }
        previousChat = nil
        onVisibility()
    }

    /// Nur den Rahmen weglassen; das Fenster zum Fragen bleibt.
    func closeFrame() {
        guard hasFrame else { return }
        Self.storedRect = rect
        leaveMarking()
        hasFrame = false
        isAway = false
        isPageCurrent = false
        onLayout()
    }

    func addFrame() async { await open() }

    private func startOver() {
        reader.forget(document: documentId)
        documentId = UUID()
        trail.reset()
        resumeAt = nil
    }

    // MARK: Lage des Rahmens

    private static let rectKey = "overlayRect"
    static var storedRect: NSRect? {
        get { UserDefaults.standard.string(forKey: rectKey).map(NSRectFromString).flatMap { $0.width > 80 ? $0 : nil } }
        set { UserDefaults.standard.set(newValue.map(NSStringFromRect), forKey: rectKey) }
    }

    private static var defaultRect: NSRect {
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        return visible.insetBy(dx: visible.width * 0.2, dy: visible.height * 0.15)
    }

    static let minimumSize = NSSize(width: 220, height: 120)

    /// Ganz auf dem Bildschirm, nicht zu klein.
    static func usable(_ rect: NSRect, on visible: NSRect? = nil) -> NSRect {
        // Der ganze Bildschirm, nicht nur neben dem Dock: Fenster im Vollbild liegen auch darunter.
        guard let area = visible ?? ScreenReader.screen(for: rect)?.frame else { return rect }
        var result = rect
        result.size.width = min(max(rect.width, minimumSize.width), area.width)
        result.size.height = min(max(rect.height, minimumSize.height), area.height)
        result.origin.x = min(max(rect.minX, area.minX), area.maxX - result.width)
        result.origin.y = min(max(rect.minY, area.minY), area.maxY - result.height)
        return result
    }

    /// Während des Ziehens.
    func drag(to newRect: NSRect) {
        rect = newRect
        if isPageCurrent { isPageCurrent = false }
        if mode == .mark { leaveMarking() }
        onLayout()
    }

    func endDrag() {
        rect = Self.usable(rect)
        Self.storedRect = rect
        onLayout()
        scheduleRefresh()
    }

    /// Wieder genau um das vorderste Fenster legen.
    func fit() async {
        guard let window = await findWindow(nil) else { return }
        target = window
        rect = Self.usable(window.content)
        onLayout()
        await refresh()
    }

    // MARK: Text im Rahmen

    /// Bild aufnehmen und Text erkennen. Es zählt immer nur der letzte Aufruf.
    func refresh() async {
        guard hasFrame, mode == .pass, !isAway else { return }
        recognition?.cancel()
        let task = Task { await readFrame() }
        recognition = task
        recognizing = rect
        await task.value
        if recognition == task { recognizing = nil }
    }

    private func readFrame() async {
        let area = rect
        if !reader.isActive, page.isEmpty { status = OverlayWarmup.isReady ? .recognizing : .settingUp }
        do {
            let small = try? await capture(area, 160 / max(area.width, 1))
            let image = try await capture(area, nil)
            async let below = findWindow(area)
            let blocks = try await recognize(image)
            guard !Task.isCancelled, area == rect, !isAway else { return }
            OverlayWarmup.isReady = true
            seen = small.map(ScreenReader.fingerprint)
            if let window = await below { target = window; adopt(window.source, isNew: false) }
            let language = viewModel.appLanguage == .german ? "de" : "en"
            page = PageText(blocks: blocks, size: area.size, skipsSmallPrint: settings.skipsSmallPrint) { SpellCheck.isWord($0, language: language) }
            isPageCurrent = true
            forgetMovedDrawing()
            if page.isEmpty {
                status = .message(ScreenReader.isBlack(image) ? L("Diese App erlaubt keine Aufnahme.") : L("Hier ist kein Text zu erkennen. Du kannst trotzdem fragen, das Bild geht mit."))
            } else if !isBusy { status = .idle }
            continueReading()
        } catch is CancellationError {
        } catch ScreenReader.Failure.notAllowed {
            status = .needsScreenAccess
        } catch {
            guard !Task.isCancelled else { return }
            status = .message((error as? LocalizedError)?.errorDescription ?? UserFacingError.reason(error))
        }
    }

    private var isBusy: Bool { status == .waitingForModel }

    private func scheduleRefresh() {
        isPageCurrent = false
        settle?.cancel()
        settle = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    private func startMonitoring() {
        guard scrollMonitor == nil, !AppStorageLocation.isRunningUnitTests else { return }
        scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.hasFrame, !self.isAway, self.mode == .pass, self.rect.contains(NSEvent.mouseLocation) else { return }
                self.restUntil = .distantPast
                self.rest = 0
                self.scheduleRefresh()
            }
        }
    }

    /// Tastatur und Autoscroll lösen kein Scroll-Ereignis aus: Beim Vorlesen einmal je Sekunde auf ein winziges Bild schauen.
    private func watchWhileReading() {
        let isNeeded = isOpen && hasFrame && mode == .pass && isReadingDocument && reader.state != .paused
        guard isNeeded else { watch?.cancel(); watch = nil; return }
        guard watch == nil else { return }
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                let area = self.rect
                guard self.isPageCurrent, !self.isAway, let image = try? await self.capture(area, 160 / max(area.width, 1)), area == self.rect, !self.isAway else { continue }
                let now = ScreenReader.fingerprint(image)
                guard let seen = self.seen, ScreenReader.differs(seen, now) else { self.seen = now; continue }
                guard Date() >= self.restUntil else { continue }
                let before = self.page.plain
                await self.refresh()
                self.rest = self.page.plain == before ? min(max(self.rest * 2, 4), 30) : max(3, self.rest / 2)
                self.restUntil = Date().addingTimeInterval(self.rest)
            }
        }
    }

    // MARK: Vorlesen

    var canRead: Bool { viewModel.readAloudEnabled }

    /// Der Play-Knopf: anhalten, weiter oder von dem lesen, was zu sehen ist.
    func toggleReading() async {
        guard canRead else { return }
        if isReadingDocument, reader.state == .playing { return reader.togglePause() }
        if isReadingDocument, reader.isWaitingForText {
            await refresh()
            if reader.isWaitingForText { status = .idle; await reachedEnd() }
            return
        }
        await resume()
    }

    /// Weiter an der unterbrochenen Stelle, wenn sie noch zu sehen ist; sonst liest Verso, was jetzt da steht.
    func resume() async {
        guard canRead else { return }
        spokenAnswer?.cancel()
        // Inzwischen liegt etwas anderes vorn und es gibt keine Stelle zum Weiterlesen: dorthin legen und lesen.
        if isAway, resumeAt == nil, !isReadingDocument { await open() }
        // Play gleich nach dem Öffnen: auf die laufende Erkennung warten, statt sie von vorn zu beginnen.
        if page.isEmpty, recognizing == rect { await recognition?.value }
        if hasFrame, mode == .pass, !isPageCurrent || page.isEmpty { await refresh() }
        let stop = isReadingDocument ? reader.place.spot.segment : resumeAt
        if let stop, !hasFrame || trail.sentence(for: stop, on: page) != nil {
            resumeAt = nil
            if isReadingDocument, reader.state == .paused { reader.togglePause() } else { reader.start(document: documentId, segments: [], at: stop) }
        } else { read(from: 0) }
    }

    /// Liest die sichtbare Seite neu ab einem Satz.
    func read(from sentence: Int) {
        guard canRead, !page.isEmpty else { return }
        startOver()
        viewModel.applyReadAloudSettings()
        let new = trail.additions(from: page, isWaiting: true)
        guard !new.isEmpty else { return }
        status = .idle
        reader.start(document: documentId, segments: segments(new), at: min(sentence, new.count - 1))
        watchWhileReading()
    }

    private func segments(_ sentences: [PageText.Sentence]) -> [ReadAloudSegment] {
        page.segments(sentences, fixedLanguage: viewModel.readAloudSettings.fixedLanguage, fallback: viewModel.appLanguage == .german ? .de : .en)
    }

    /// Neu sichtbare Sätze anhängen.
    private func continueReading() {
        guard isReadingDocument else { return }
        let new = trail.additions(from: page, isWaiting: reader.isWaitingForText)
        guard !new.isEmpty else { return }
        status = .idle
        reader.append(segments(new), to: documentId)
    }

    private func moved(to spot: ReadAloudPlace.Spot) {
        // Der letzte bekannte Satz beginnt: rechtzeitig weiterscrollen, damit keine Pause entsteht.
        guard isReadingDocument, settings.autoScroll, reader.state == .playing, spot.word == 0, spot.segment == trail.keys.count - 1 else { return }
        Task { await scrollOn() }
    }

    private func reachedEnd() async {
        guard isReadingDocument else { return }
        guard hasFrame else { return stopReading() }   // markierter Text ist zu Ende
        if settings.autoScroll, ![.endOfDocument, .cannotScroll].contains(status) { await scrollOn() } else if status == .idle { status = .waitingForScroll }
    }

    private func scrollOn() async {
        guard hasFrame, let target, isPageCurrent else { return }
        switch await scrollDocument(target, 0.6) {
        case .moved: scheduleRefresh()
        case .atEnd: status = .endOfDocument
        case .impossible: status = .cannotScroll
        }
    }

    func stopReading() {
        guard isReadingDocument else { return }
        resumeAt = reader.isWaitingForText ? nil : reader.place.spot.segment
        reader.stop()
        if [.waitingForScroll, .endOfDocument, .cannotScroll].contains(status) { status = .idle }
    }

    /// Frage beginnt: anhalten und die Stelle merken.
    func interrupt() {
        guard isOpen, isReadingDocument, reader.state != .paused else { return }
        resumeAt = min(reader.place.spot.segment, max(0, trail.keys.count - 1))
        if reader.state == .playing { reader.togglePause() } else { reader.stop() }
    }

    /// Kann „Weiterlesen“ angeboten werden?
    var canResume: Bool { canRead && resumeAt != nil }

    // MARK: Markierung im Rahmen

    /// Flächen des gelesenen Satzes und Wortes (Anteile des Rahmens).
    func highlight(_ spot: ReadAloudPlace.Spot) -> (sentence: [CGRect], word: [CGRect])? {
        guard settings.showsSentence, isPageCurrent, isReadingDocument, let sentence = trail.sentence(for: spot.segment, on: page) else { return nil }
        let word = page.word(at: spot.word, in: sentence).map { page.words[$0].rects } ?? []
        return (page.rects(sentence.words), sentence.kind == .table || sentence.kind == .formula ? [] : word)
    }

    func toggleMode() async { mode == .pass ? await mark() : leaveMarking() }

    // MARK: Zeichnen

    var canUndo: Bool { !undoSteps.isEmpty }
    var canRedo: Bool { !redoSteps.isEmpty }

    private func change(_ new: [MarkupStroke]) {
        guard new.count != strokes.count else { return }
        undoSteps.append(strokes)
        redoSteps = []
        strokes = new
    }

    func add(_ stroke: MarkupStroke) { change(strokes + [stroke]) }

    func erase(at point: CGPoint) { change(strokes.filter { !$0.isHit(by: point) }) }

    func eraseAll() { change([]) }

    func undo() {
        guard let last = undoSteps.popLast() else { return }
        redoSteps.append(strokes)
        strokes = last
    }

    func redo() {
        guard let next = redoSteps.popLast() else { return }
        undoSteps.append(strokes)
        strokes = next
    }

    private func dropDrawing() {
        strokes = []
        undoSteps = []
        redoSteps = []
        drawnOn = nil
    }

    /// Nach dem Scrollen passt die Zeichnung nicht mehr zur Stelle.
    private func forgetMovedDrawing() {
        guard mode == .pass, !strokes.isEmpty, let drawnOn else { return }
        var moved = drawnOn.size != rect.size
        if let before = drawnOn.print, let now = seen { moved = moved || ScreenReader.differs(before, now) }
        if moved { dropDrawing() }
    }

    /// Kopiert die Markierung als Text, sonst den Ausschnitt samt Zeichnung als Bild.
    func copy() async {
        let board = NSPasteboard.general
        if let text = selectedText {
            board.clearContents()
            board.setString(text, forType: .string)
        } else { await copyPicture() }
        if status == .idle || status == .waitingForScroll { flash(L("Kopiert")) }
    }

    func copyPicture() async {
        guard let picture = await framePicture() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([picture])
        flash(L("Kopiert"))
    }

    func copyPage() {
        guard !page.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(page.plain, forType: .string)
        flash(L("Kopiert"))
    }

    /// Kurze Rückmeldung, danach wieder der normale Zustand.
    private func flash(_ text: String) {
        status = .message(text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in if self?.status == .message(text) { self?.status = .idle } }
    }

    /// Standbild: Der Rahmen nimmt jetzt selbst Klicks an.
    func mark() async {
        guard hasFrame, mode == .pass, !isAway else { return }
        if !isPageCurrent || page.isEmpty { await refresh() }
        guard let image = try? await capture(rect, nil) else { return }
        still = image
        drawnOn = (seen, rect.size)
        mode = .mark
        watchWhileReading()
        onLayout()
    }

    func leaveMarking() {
        guard mode == .mark || still != nil else { return }
        mode = .pass
        still = nil
        selection = nil
        guard isOpen else { return }
        onLayout()
        // Die Stelle ist noch dieselbe; wurde inzwischen gescrollt, merkt es die Erkennung.
        Task { await refresh() }
    }

    var selectedText: String? {
        guard let selection, !selection.isEmpty else { return nil }
        return page.words[selection.clamped(to: 0..<page.words.count)].map(\.text).joined(separator: " ")
    }

    /// Satz, in dem die Markierung beginnt.
    var selectedSentence: Int? { selection.flatMap { selection in page.sentences.firstIndex { $0.words.contains(selection.lowerBound) } } }

    // MARK: Fragen

    private var hasDrawing: Bool { !strokes.isEmpty }

    /// Schickt die Frage in den Chat des Dokuments. Eingabe, Werkzeuge und Antwort sind die des normalen Chats.
    func ask(_ question: String, image: NSImage? = nil) async {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty || image != nil || quote != nil || selectedText != nil else { return }
        interrupt()
        if hasFrame, mode == .pass, !isPageCurrent { await refresh() }
        var context = OverlayPrompt.Context(source: source, page: page.plain, quote: selectedText ?? quote, isSpoken: settings.speaksAnswers && canRead)
        if let resumeAt, trail.keys.indices.contains(resumeAt) { context.reading = reader.knownSegments(documentId).dropFirst(resumeAt).first?.display }
        // Bild: selbst angehängt, sonst bei Zeichnung, Formel oder wenig Text der Rahmen.
        var picture = image
        if picture == nil, hasFrame, OverlayPrompt.needsImage(settings.image, page: page, hasDrawing: hasDrawing) { picture = await framePicture() }
        context.hasImage = picture != nil
        if viewModel.isStreaming { status = .waitingForModel; await viewModel.waitUntilIdle(); status = .idle }
        let chat = viewModel.activeSessionId
        guard isOpen, let index = viewModel.sessions.firstIndex(where: { $0.id == chat }) else { return }
        if viewModel.sessions[index].document == nil { viewModel.sessions[index].document = source }
        context.isSamePage = lastAskedPage.map { $0 == (chat, page.plain) } ?? false
        lastAskedPage = (chat, page.plain)
        let text = question.isEmpty ? L("Erkläre mir das kurz und klar.") : question
        let shown = context.quote.map { "„\($0.count > 220 ? $0.prefix(220) + " …" : $0[...])“\n\n\(text)" } ?? text
        let encoded = await Task.detached(priority: .userInitiated) { picture.flatMap { ScreenshotManager.shared.imageToBase64($0) } }.value
        viewModel.sendMessage(text: OverlayPrompt.text(text, context), imageBase64: encoded, displayText: shown, withoutThinking: !settings.thinks)
        hasAsked = true
        quote = nil
        if mode == .mark { leaveMarking() }
        dropDrawing()
        if context.isSpoken { speakAnswer(in: chat) } else { isExpanded = true }
    }

    func framePicture() async -> NSImage? {
        guard hasFrame else { return nil }
        let image: CGImage?
        if let still { image = still } else if isAway { return nil } else { image = try? await capture(rect, nil) }
        guard let image else { return nil }
        let picture = NSImage(cgImage: image, size: rect.size)
        return MarkupStroke.flatten(strokes, onto: picture, shownIn: CGRect(origin: .zero, size: rect.size))
    }

    /// Spricht die Antwort mit, sobald der erste Satz fertig ist.
    private func speakAnswer(in chat: UUID) {
        spokenAnswer?.cancel()
        viewModel.applyReadAloudSettings()
        let before = Set(viewModel.sessions.first { $0.id == chat }?.messages.map(\.id) ?? [])
        let asked = viewModel.sessions.first { $0.id == chat }?.messages.last { $0.role == "user" }?.id
        spokenAnswer = Task { [weak self] in
            var current: UUID?
            while !Task.isCancelled, let self {
                let isRunning = self.viewModel.isStreaming
                let messages = self.viewModel.sessions.first { $0.id == chat }?.messages ?? []
                let answers = messages.reversed().prefix { $0.id != asked }.reversed().filter {
                    $0.role == "assistant" && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (!before.contains($0.id) || isRunning)
                }
                if let answer = answers.last {
                    if let previous = current, previous != answer.id, let text = answers.first(where: { $0.id == previous })?.content {
                        // Nach einem Werkzeug folgt eine neue Nachricht: die alte erst zu Ende sprechen.
                        self.reader.follow(messageId: previous, sessionId: chat, markdown: text, isFinal: true)
                        while self.reader.messageId == previous, self.reader.isActive, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
                    }
                    guard !Task.isCancelled else { return }
                    current = answer.id
                    self.reader.follow(messageId: answer.id, sessionId: chat, markdown: answer.content, isFinal: !isRunning)
                }
                guard isRunning else { return }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    // MARK: Ein Chat je Dokument

    /// Anderes Dokument unter dem Rahmen: dessen Chat öffnen oder einen neuen beginnen.
    private func adopt(_ new: DocumentSource?, isNew: Bool) {
        guard isNew || new?.key != source?.key else { return }
        // Wirklich ein anderes Dokument (nicht nur ein neuer Fenstertitel): Das alte nicht mit dem neuen weiterlesen.
        if !isNew, let new, let source, new.location != source.location || new.bundleID != source.bundleID {
            if isReadingDocument { reader.stop() }
            startOver()
        }
        source = new
        let known = new.flatMap { new in
            viewModel.sessions.filter { $0.document?.key == new.key }.max { $0.lastActivityDate < $1.lastActivityDate }
        }
        if let known { viewModel.activeSessionId = known.id }
        else if viewModel.activeSession?.messages.isEmpty != true { viewModel.startEmptyChat(topicId: nil) }
    }

    func newChat() {
        viewModel.startEmptyChat(topicId: nil)
        lastAskedPage = nil
    }

    /// Fragen zu diesem Dokument gehen ab jetzt in den gewählten Chat.
    func use(chat id: UUID) {
        hasAsked = true
        viewModel.activeSessionId = id
        guard let source else { return }
        for index in viewModel.sessions.indices where viewModel.sessions[index].document?.key == source.key { viewModel.sessions[index].document = nil }
        if let index = viewModel.sessions.firstIndex(where: { $0.id == id }) { viewModel.sessions[index].document = source }
    }

    // MARK: Sprechtaste

    func startTalking() {
        guard viewModel.transcriptionEnabled, isOpen else { return }
        interrupt()
        Task { do { try await DictationRecorder.shared.start() } catch { report(error) } }
    }

    /// Losgelassen: Der Text steht im Feld, gesendet wird mit Enter.
    func stopTalking() {
        guard DictationRecorder.shared.isRecording else { return }
        Task {
            do {
                let text = try await DictationRecorder.shared.stop()
                if !text.isEmpty { input.text = DictationButton.append(text, to: input.text) }
            } catch { DictationRecorder.shared.cancel(); report(error) }
        }
    }

    private func report(_ error: Error) { status = .message((error as? LocalizedError)?.errorDescription ?? UserFacingError.reason(error)) }
}

/// Die allererste Texterkennung richtet macOS einmalig ein (rund 25 Sekunden). Das passiert im Leerlauf nach dem Start.
@MainActor
enum OverlayWarmup {
    /// macOS richtet die Texterkennung je System und je Fassung der App einmal ein (rund 20 s).
    private static let stamp: String = {
        let changed = Bundle.main.executableURL.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        return "\(ProcessInfo.processInfo.operatingSystemVersionString) \(Int(changed?.timeIntervalSince1970 ?? 0))"
    }()

    static var isReady: Bool {
        get { UserDefaults.standard.string(forKey: "overlayRecognizerReady") == stamp }
        set { if newValue, !isReady { UserDefaults.standard.set(stamp, forKey: "overlayRecognizerReady") } }
    }

    static func runIfNeeded() {
        guard !isReady, !AppStorageLocation.isRunningUnitTests else { return }
        Task(priority: .utility) {
            try? await Task.sleep(for: .seconds(20))
            guard let image = sample() else { return }
            if (try? await PageRecognizer.blocks(in: image)) != nil { isReady = true }
        }
    }

    private static func sample() -> CGImage? {
        let image = NSImage(size: NSSize(width: 400, height: 120), flipped: true) { rect in
            NSColor.white.setFill(); rect.fill()
            NSAttributedString(string: "Verso liest diesen Text.", attributes: [.font: NSFont.systemFont(ofSize: 26), .foregroundColor: NSColor.black]).draw(at: NSPoint(x: 20, y: 40))
            return true
        }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}
