import Foundation
import AVFoundation
import Combine
import WebKit
import os

// MARK: - Vorlesen im Chat

/// Erzeugte Sätze einer Nachricht (im Arbeitsspeicher, verworfen beim Chat-Wechsel).
struct ReadAloudMessageAudio {
    var segments: [ReadAloudSegment]
    var audio: [Int: SynthesizedAudio] = [:]
    var lastUsed = Date()
    /// Dauer auch der wieder verworfenen Sätze, damit die Zeitleiste stehen bleibt.
    var durations: [Int: Double] = [:]

    var seconds: Double { audio.values.reduce(0) { $0 + $1.duration } }

    /// Wortbeginne eines Satzes (exakt oder nach Silben geschätzt).
    func wordStarts(_ index: Int) -> [Double] {
        guard let audio = audio[index], segments.indices.contains(index) else { return [] }
        if let exact = audio.wordStarts, !exact.isEmpty { return exact }
        return SyllableEstimator.wordStarts(words: segments[index].words, duration: audio.duration)
    }
}

/// Speicher der erzeugten Nachrichten mit Obergrenze (reine Logik, testbar).
struct ReadAloudCache {
    private(set) var messages: [UUID: ReadAloudMessageAudio] = [:]
    private(set) var sessionId: UUID?

    subscript(id: UUID) -> ReadAloudMessageAudio? {
        get { messages[id] }
        set { messages[id] = newValue }
    }

    /// Anderer Chat: alles verwerfen.
    mutating func switchSession(_ id: UUID?) {
        guard id != sessionId else { return }
        messages.removeAll()
        sessionId = id
    }

    var seconds: Double { messages.values.reduce(0) { $0 + $1.seconds } }

    /// Älteste Nachrichten verwerfen, bis die Grenze (Sekunden Audio) passt; die laufende bleibt.
    mutating func trim(keeping current: UUID?, limit: Double) {
        var total = seconds
        for (id, _) in messages.sorted(by: { $0.value.lastUsed < $1.value.lastUsed }) where total > limit && id != current {
            total -= messages[id]?.seconds ?? 0
            messages[id] = nil
        }
    }

    /// Macht in einer langen Nachricht Platz für `wanted`: erst Gehörtes, dann was am weitesten voraus liegt.
    mutating func evict(in id: UUID, playing position: Int, for wanted: Int) -> Int? {
        guard let stored = messages[id]?.audio.keys, wanted >= position - 3 else { return nil }
        let victim = stored.filter { $0 < position - 3 }.min() ?? stored.max().flatMap { $0 > wanted + 3 ? $0 : nil }
        if let victim { messages[id]?.audio[victim] = nil }
        return victim
    }

    mutating func removeAll() { messages.removeAll() }
}

/// Laufzeit der Vorlese-Leiste, getrennt vom Controller: Den beobachtet der ganze Chat, und jede
/// Meldung baut ihn neu auf (beim Vorlesen lief die App so auf über 100 % CPU).
@MainActor
final class ReadAloudClock: ObservableObject {
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var total: Double = 0
    /// Anteil der fertigen Sätze ab der Startstelle (für „Erst ganz erzeugen“ und die Leiste).
    @Published private(set) var prepared: Double = 0

    /// Viermal pro Sekunde genügt der Anzeige.
    func update(elapsed: Double, total: Double) {
        if abs(self.elapsed - elapsed) >= 0.25 { self.elapsed = elapsed }
        if abs(self.total - total) >= 0.05 { self.total = total }
    }

    func update(prepared: Double) { if abs(self.prepared - prepared) >= 0.01 || prepared == 0 || prepared == 1 { self.prepared = prepared } }
}

@MainActor
final class ReadAloudController: ObservableObject {
    static let shared = ReadAloudController()

    enum State: Equatable { case idle, preparing, playing, paused }

    @Published private(set) var state: State = .idle
    @Published private(set) var messageId: UUID?
    @Published private(set) var sessionId: UUID?
    /// Bewusst nicht @Published (siehe `ReadAloudClock`).
    private(set) var currentSegment = 0
    let clock = ReadAloudClock()
    @Published var speed: Double = 1.0 { didSet { player.rate = Float(speed) } }
    @Published var errorMessage: String?

    var settings = ReadAloudSettings()
    var appLanguage: SpeechLanguage = .de

    private let player = ReadAloudPlayer()
    private var cache = ReadAloudCache()
    private var generationTask: Task<Void, Never>?
    private var ticker: Timer?
    private var lastHighlight: (segment: Int, word: Int)?
    private var pendingSpeak: CheckedContinuation<Void, Never>?
    private let log = Logger(subsystem: "com.pymolt.Verso", category: "ReadAloud")

    private init() {
        player.onSegmentFinished = { [weak self] index in self?.segmentFinished(index) }
        ReadAloudHighlighter.shared.onTap = { [weak self] messageId, segment, word in
            guard self?.messageId == messageId else { return }
            self?.jump(toSegment: segment, word: word)
        }
    }

    var isActive: Bool { state != .idle }
    /// Nur Tests: ohne Ton vorlesen.
    var isMuted: Bool { get { player.isMuted } set { player.isMuted = newValue } }

    /// Sätze der laufenden Nachricht (der Startsatz kann geteilt sein).
    var segments: [ReadAloudSegment] { messageId.flatMap { cache[$0]?.segments } ?? [] }

    var timeline: ReadAloudTimeline {
        guard let messageId, let entry = cache[messageId] else { return ReadAloudTimeline(durations: []) }
        return ReadAloudTimeline(durations: entry.segments.indices.map { entry.durations[$0] })
    }

    // MARK: Start und Steuerung

    /// Liest eine Nachricht vor (ab Satz `segment`).
    func start(messageId: UUID, sessionId: UUID, markdown: String, segment: Int = 0) {
        errorMessage = nil
        cache.switchSession(sessionId)
        if self.messageId != messageId { stopPlayback(clearHighlight: true) }
        self.messageId = messageId
        self.sessionId = sessionId
        if cache[messageId] == nil {
            var segments = ReadAloudPreparer.segments(from: markdown, fixedLanguage: settings.fixedLanguage,
                                                      fallback: appLanguage, formulaMode: settings.formulaMode)
            guard !segments.isEmpty else {
                errorMessage = L("In dieser Antwort gibt es nichts vorzulesen.")
                return
            }
            if settings.start == .instant { segments = ReadAloudPreparer.splittingStart(segments, at: segment) }
            cache[messageId] = ReadAloudMessageAudio(segments: segments)
        }
        guard let entry = cache[messageId] else { return }
        player.reset()
        player.rate = Float(speed)
        for (index, audio) in entry.audio { player.add(audio, index: index) }
        ReadAloudHighlighter.shared.prepare(messageId: messageId, probes: entry.segments.map(\.display))
        let first = min(max(0, segment), entry.segments.count - 1)
        currentSegment = first
        state = .preparing
        clock.update(elapsed: timeline.start(of: first), total: timeline.total)
        generate(messageId: messageId, from: first)
        beginIfReady()
        startTicker()
    }

    /// Vorbereitung vor dem ersten Satz (Formeln umschreiben): Die Leiste zeigt schon „lädt“.
    func prepare(messageId: UUID, sessionId: UUID) {
        stopPlayback(clearHighlight: true)
        self.messageId = messageId
        self.sessionId = sessionId
        cache[messageId] = nil
        state = .preparing
    }

    /// Sprache des laufenden Satzes (für die Stimmwahl in der Leiste).
    var currentLanguage: SpeechLanguage {
        guard let messageId, let entry = cache[messageId], entry.segments.indices.contains(currentSegment) else { return appLanguage }
        return entry.segments[currentSegment].language
    }

    /// Neue Stimme: Erzeugtes verwerfen und ab dem laufenden Satz neu sprechen.
    func voiceChanged() {
        guard isActive, let messageId, cache[messageId] != nil else { return }
        cache[messageId]?.audio = [:]
        cache[messageId]?.durations = [:]
        player.reset()
        player.rate = Float(speed)
        lastHighlight = nil
        state = .preparing
        generate(messageId: messageId, from: currentSegment)
    }

    func togglePause() {
        switch state {
        case .playing:
            player.pause()
            state = .paused
        case .paused:
            player.resume()
            state = .playing
        default: break
        }
    }

    /// Index des Satzes, in dem eine Markierung beginnt.
    static func segmentIndex(of selection: String, in segments: [ReadAloudSegment]) -> Int {
        func norm(_ text: String) -> String { String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init)) }
        let wanted = norm(selection)
        guard !wanted.isEmpty else { return 0 }
        var all = "", starts: [Int] = []
        for segment in segments { starts.append(all.count); all += norm(segment.display) }
        for length in [40, 20, 10] {
            guard let range = all.range(of: String(wanted.prefix(length))) else { continue }
            let position = all.distance(from: all.startIndex, to: range.lowerBound)
            return starts.lastIndex { $0 <= position } ?? 0
        }
        return 0
    }

    /// ±Sekunden springen.
    func skip(by seconds: Double) {
        guard isActive else { return }
        let line = timeline
        let position = player.position
        let target = line.start(of: position.index) + position.offset + seconds
        let destination = line.position(at: max(0, target))
        seek(to: destination.index, offset: destination.offset)
    }

    /// Zu einem Satz (und Wort) springen, z. B. nach Tippen in die Nachricht.
    func jump(toSegment segment: Int, word: Int = 0) {
        guard let messageId, let entry = cache[messageId], entry.segments.indices.contains(segment) else { return }
        let starts = entry.wordStarts(segment)
        let spokenWord = entry.segments[segment].spokenWord(forDisplay: word)
        let offset = starts.indices.contains(spokenWord) ? starts[spokenWord] : 0
        seek(to: segment, offset: offset)
    }

    /// Fortschrittsleiste: Anteil 0…1.
    func seek(fraction: Double) {
        let line = timeline
        let destination = line.position(at: line.total * min(1, max(0, fraction)))
        seek(to: destination.index, offset: destination.offset)
    }

    private func seek(to index: Int, offset: Double) {
        guard let messageId else { return }
        currentSegment = index
        if player.has(index) {
            beginPlayback(at: index, offset: offset, keepPaused: state == .paused)
        } else {
            player.stop()
            state = .preparing
            generate(messageId: messageId, from: index)
            beginIfReady()
        }
    }

    func stop() {
        stopPlayback(clearHighlight: true)
        messageId = nil
        state = .idle
        SpeechEngineHost.shared.finishedSpeaking()
    }

    /// Chat gewechselt: Audio verwerfen, Wiedergabe beenden.
    func sessionChanged(to id: UUID?) {
        guard id != sessionId else { return }
        if isActive { stop() }
        cache.switchSession(id)
        sessionId = id
    }

    private func stopPlayback(clearHighlight: Bool) {
        generationTask?.cancel()
        generationTask = nil
        player.stop()
        ticker?.invalidate()
        ticker = nil
        if clearHighlight, let messageId { ReadAloudHighlighter.shared.clear(messageId: messageId) }
        lastHighlight = nil
    }

    private func beginPlayback(at index: Int, offset: Double, keepPaused: Bool = false) {
        do {
            try player.play(from: index, offset: offset)
            if keepPaused {
                player.pause()
                state = .paused
            } else {
                state = .playing
            }
        } catch {
            errorMessage = UserFacingError.reason(error)
            state = .idle
        }
    }

    // MARK: Erzeugung

    /// Fehlende Sätze ab der laufenden Stelle, solange lückenlos fertig: (fertige Sekunden, fehlende Sätze).
    private func outlook(_ entry: ReadAloudMessageAudio) -> (ahead: Double, missing: [Int]) {
        var ahead = 0.0, index = currentSegment
        while index < entry.segments.count, let audio = entry.audio[index] { ahead += audio.duration; index += 1 }
        return (ahead, (index..<entry.segments.count).filter { entry.audio[$0] == nil })
    }

    /// Losspielen, sobald es die gewählte Startart erlaubt.
    private func beginIfReady() {
        guard state == .preparing, let messageId, let entry = cache[messageId] else { return }
        let (ahead, missing) = outlook(entry)
        let count = entry.segments.count - currentSegment
        clock.update(prepared: count > 0 ? Double(count - missing.count) / Double(count) : 1)
        guard entry.audio[currentSegment] != nil else { return }
        // Mehr als die Speichergrenze lässt sich nicht vorhalten.
        let isFull = entry.seconds >= keepSeconds
        let ready = switch settings.start {
        case .instant: true
        case .complete: missing.isEmpty || isFull
        case .buffered:
            isFull || ReadAloudLead.isEnough(ahead: ahead, missing: missing.map { ReadAloudLead.estimate(entry.segments[$0]) },
                                             factor: generationFactor(entry.segments[currentSegment].language) * 0.8, speed: speed)
        }
        if ready { beginPlayback(at: currentSegment, offset: 0) }
    }

    private var keepSeconds: Double { Double(settings.keepMinutes) * 60 }

    private func generationFactor(_ language: SpeechLanguage) -> Double {
        SpeechEngineHost.shared.voice(for: language, settings: settings)
            .flatMap { SpeechModelStore.shared.realtimeFactors[$0.engine.rawValue] } ?? 2
    }

    /// Wartet, bis im Speicher Platz für den nächsten Satz ist. `false`: dieser Satz wird nicht mehr gebraucht.
    private func makeRoom(for index: Int, messageId: UUID) async -> Bool {
        while !Task.isCancelled, let entry = cache[messageId], entry.seconds >= keepSeconds {
            if let evicted = cache.evict(in: messageId, playing: currentSegment, for: index) { player.remove(evicted); continue }
            guard index > currentSegment else { return false }
            beginIfReady()
            try? await Task.sleep(for: .milliseconds(500))
        }
        return !Task.isCancelled
    }

    /// Erzeugt zuerst rund um die Startstelle, dann bis zum Ende, dann den Anfang (`ReadAloudPreparer.order`).
    private func generate(messageId: UUID, from start: Int) {
        generationTask?.cancel()
        guard let entry = cache[messageId] else { return }
        let order = ReadAloudPreparer.order(from: start, count: entry.segments.count)
        let settings = self.settings
        generationTask = Task { [weak self] in
            for index in order {
                guard !Task.isCancelled, let self else { return }
                guard self.cache[messageId]?.audio[index] == nil, let segment = self.cache[messageId]?.segments[index] else { continue }
                guard let voice = SpeechEngineHost.shared.voice(for: segment.language, settings: settings) else {
                    self.errorMessage = SpeechEngineError.noVoice.localizedDescription
                    self.stop()
                    return
                }
                guard await self.makeRoom(for: index, messageId: messageId) else { continue }
                do {
                    let audio = try await SpeechEngineHost.shared.synthesize(segment.spoken, voice: voice, speed: settings.speed)
                    guard !Task.isCancelled, self.messageId == messageId else { return }
                    self.store(audio, index: index, messageId: messageId)
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    self.log.error("Vorlesen: \(error.localizedDescription, privacy: .public)")
                    self.errorMessage = (error as? SpeechEngineError)?.localizedDescription
                        ?? SpeechEngineError.failed(UserFacingError.reason(error)).localizedDescription
                    if self.state == .preparing { self.stop() }
                    return
                }
            }
        }
    }

    private func store(_ audio: SynthesizedAudio, index: Int, messageId: UUID) {
        let audio = player.normalized(audio)
        cache[messageId]?.audio[index] = audio
        cache[messageId]?.durations[index] = audio.duration
        cache[messageId]?.lastUsed = Date()
        cache.trim(keeping: messageId, limit: keepSeconds)
        player.add(audio, index: index)
        if state == .preparing {
            beginIfReady()
        } else {
            if let entry = cache[messageId] {
                clock.update(prepared: Double(entry.audio.count) / Double(max(1, entry.segments.count)))
            }
            player.resyncIfStarved()
        }
    }

    private func segmentFinished(_ index: Int) {
        guard let messageId, let entry = cache[messageId] else { return }
        if index >= entry.segments.count - 1 {
            // Ende der Nachricht.
            stop()
        } else if !player.has(index + 1) {
            state = .preparing
            currentSegment = index + 1
            beginIfReady()
        }
    }

    // MARK: Markierung und Fortschritt

    private func startTicker() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        guard let messageId, let entry = cache[messageId] else { return }
        let line = timeline
        guard state == .playing || state == .paused else { return }
        let position = player.position
        currentSegment = position.index
        clock.update(elapsed: line.start(of: position.index) + position.offset, total: line.total)
        let spokenWord = ReadAloudTimeline.wordIndex(at: position.offset, starts: entry.wordStarts(position.index))
        let word = entry.segments[position.index].displayWord(forSpoken: spokenWord)
        if lastHighlight?.segment != position.index || lastHighlight?.word != word {
            lastHighlight = (position.index, word)
            ReadAloudHighlighter.shared.show(messageId: messageId, segment: position.index, word: word)
        }
    }

    // MARK: Einzelne Texte (Karten anhören, Hörprobe)

    /// Spricht einen Text und wartet, bis er zu Ende ist (ohne Nachricht, ohne Markierung).
    func speakAndWait(_ text: String, language: SpeechLanguage? = nil) async throws {
        let lang = language ?? settings.fixedLanguage ?? SpeechLanguageDetector.detect(text, previous: nil, fallback: appLanguage)
        guard let voice = SpeechEngineHost.shared.voice(for: lang, settings: settings) else { throw SpeechEngineError.noVoice }
        try await speakAndWait(text, voice: voice)
    }

    func speakAndWait(_ text: String, voice: SpeechVoice) async throws {
        if isActive { stop() }
        if pendingSpeak != nil { stopSpeaking() }
        let clean = ReadAloudPreparer.plainText(text, formulas: .keep)
        let spoken = FormulaSpeaker.speak(clean, mode: settings.formulaMode, language: voice.language)
        let audio = try await SpeechEngineHost.shared.synthesize(spoken, voice: voice, speed: speed)
        player.reset()
        player.rate = Float(speed)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            pendingSpeak = continuation
            player.onSegmentFinished = { [weak self] _ in self?.finishSpeaking() }
            player.add(player.normalized(audio), index: 0)
            do { try player.play(from: 0) } catch { finishSpeaking() }
        }
        SpeechEngineHost.shared.finishedSpeaking()
    }

    /// Beendet ein laufendes `speakAndWait` (Abbruch oder Ende).
    func stopSpeaking() {
        player.stop()
        finishSpeaking()
    }

    private func finishSpeaking() {
        player.onSegmentFinished = { [weak self] index in self?.segmentFinished(index) }
        let continuation = pendingSpeak
        pendingSpeak = nil
        continuation?.resume()
    }
}

// MARK: - Markierung in der gerenderten Nachricht (WKWebView, CSS Custom Highlights)

@MainActor
final class ReadAloudHighlighter: ObservableObject {
    static let shared = ReadAloudHighlighter()

    private final class WeakWebView { weak var view: WKWebView?; init(_ view: WKWebView) { self.view = view } }
    /// Dieselbe Antwort kann zweimal zu sehen sein (Hauptfenster und Mini-Fenster): alle markieren.
    private var webViews: [UUID: [WeakWebView]] = [:]
    private var pending: [UUID: [String]] = [:]
    private var lastShown: [UUID: (Int, Int)] = [:]
    var onTap: ((UUID, Int, Int) -> Void)?
    /// „Ab hier vorlesen“: Nachricht und markierter Text.
    var onReadFrom: ((UUID, String) -> Void)?
    /// Mitscrollen: aus, sobald der Nutzer selbst scrollt; „Zur Stelle“ schaltet es wieder ein.
    @Published var isFollowing = true
    private var places: [ObjectIdentifier: (view: WeakWebView, top: CGFloat, height: CGFloat)] = [:]
    private var scrollObservers: [ObjectIdentifier: NSObjectProtocol] = [:]

    func register(_ webView: WKWebView, messageId: UUID) {
        var list = (webViews[messageId] ?? []).filter { $0.view != nil && $0.view !== webView }
        list.append(WeakWebView(webView))
        webViews[messageId] = list
        // Neu erzeugte Ansicht einer laufenden Nachricht: Sätze erneut suchen.
        if let probes = pending[messageId] { send(messageId, probes: probes, to: [webView]) }
    }

    func unregister(messageId: UUID, webView: WKWebView) {
        webViews[messageId]?.removeAll { $0.view == nil || $0.view === webView }
        if webViews[messageId]?.isEmpty == true { webViews[messageId] = nil }
    }

    func prepare(messageId: UUID, probes: [String]) {
        pending[messageId] = probes
        send(messageId, probes: probes)
    }

    func views(_ messageId: UUID) -> [WKWebView] { (webViews[messageId] ?? []).compactMap(\.view) }

    private func send(_ messageId: UUID, probes: [String], to targets: [WKWebView]? = nil) {
        guard let data = try? JSONEncoder().encode(probes), let json = String(data: data, encoding: .utf8) else { return }
        for webView in targets ?? views(messageId) {
            webView.evaluateJavaScript("window.versoReader && versoReader.prepare(\(json));", completionHandler: nil)
            if let (segment, word) = lastShown[messageId] {
                webView.evaluateJavaScript("window.versoReader && versoReader.show(\(segment), \(word));", completionHandler: nil)
            }
        }
    }

    func show(messageId: UUID, segment: Int, word: Int) {
        lastShown[messageId] = (segment, word)
        for view in views(messageId) { view.evaluateJavaScript("window.versoReader && versoReader.show(\(segment), \(word));", completionHandler: nil) }
    }

    func clear(messageId: UUID) {
        stopFollowing()
        pending[messageId] = nil
        lastShown[messageId] = nil
        for view in views(messageId) { view.evaluateJavaScript("window.versoReader && versoReader.clear();", completionHandler: nil) }
    }

    /// Der laufende Satz liegt bei `top` (Seitenkoordinaten der Nachricht).
    func handlePlace(in webView: WKWebView, top: CGFloat, height: CGFloat) {
        places[ObjectIdentifier(webView)] = (WeakWebView(webView), top, height)
        if isFollowing { scroll(webView, top: top, height: height) }
    }

    func resumeFollowing() {
        isFollowing = true
        for place in places.values { if let view = place.view.view { scroll(view, top: place.top, height: place.height) } }
    }

    /// Holt den Satz in die Mitte, wenn er nicht ohnehin bequem zu sehen ist.
    private func scroll(_ webView: WKWebView, top: CGFloat, height: CGFloat) {
        guard webView.window?.isVisible == true, let scroll = webView.enclosingScrollView, let document = scroll.documentView else { return }
        if scrollObservers[ObjectIdentifier(scroll)] == nil {
            scrollObservers[ObjectIdentifier(scroll)] = NotificationCenter.default.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if ReadAloudController.shared.isActive { self?.isFollowing = false } }
            }
        }
        let y = webView.isFlipped ? top : webView.bounds.height - top - height
        let rect = webView.convert(NSRect(x: 0, y: y, width: 10, height: max(height, 10)), to: document)
        let visible = scroll.documentVisibleRect
        let margin = visible.height * 0.18
        guard rect.minY < visible.minY + margin || rect.maxY > visible.maxY - margin else { return }
        let limit = max(0, document.bounds.height - visible.height)
        let target = min(limit, max(0, rect.midY - visible.height * (document.isFlipped ? 0.4 : 0.6)))
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.35
            context.allowsImplicitAnimation = true
            scroll.contentView.animator().setBoundsOrigin(NSPoint(x: visible.minX, y: target))
        }
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func stopFollowing() {
        scrollObservers.values.forEach { NotificationCenter.default.removeObserver($0) }
        scrollObservers = [:]
        places = [:]
        isFollowing = true
    }

    func handleTap(messageId: UUID, segment: Int, word: Int) {
        onTap?(messageId, segment, word)
    }

    /// Wird jeder Nachrichten-Ansicht mitgegeben.
    static let script = #"""
    (function(){
      if (window.versoReader) return;
      var spans = [], map = [], nodeStart = new Map(), text = "";
      var style = document.createElement('style');
      style.textContent = '::highlight(verso-sentence){background-color:rgba(124,92,237,0.16);}' +
        '::highlight(verso-word){background-color:rgba(124,92,237,0.34);text-decoration:underline;text-decoration-thickness:2px;}';
      document.head.appendChild(style);
      function isWord(c){ return /[\p{L}\p{N}]/u.test(c); }
      function index(){
        map = []; text = ""; nodeStart = new Map();
        var root = document.getElementById('content') || document.body;
        var walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
          acceptNode: function(n){
            var p = n.parentElement;
            if (!p) return NodeFilter.FILTER_REJECT;
            // Formeln stehen nicht im Satztext (stripFormulas), also auch hier nicht.
            if (p.closest('pre, code, script, style, .katex')) return NodeFilter.FILTER_REJECT;
            return NodeFilter.FILTER_ACCEPT;
          }});
        var n;
        while ((n = walker.nextNode())) {
          nodeStart.set(n, text.length);
          var s = n.nodeValue;
          for (var i = 0; i < s.length; i++) {
            var c = s[i];
            if (isWord(c)) { text += c.toLowerCase(); map.push([n, i]); }
          }
        }
      }
      function norm(s){ var r = ""; for (var i = 0; i < s.length; i++) { if (isWord(s[i])) r += s[i].toLowerCase(); } return r; }
      function prepare(probes){
        index(); spans = []; var pos = 0;
        for (var i = 0; i < probes.length; i++) {
          var p = norm(probes[i] || "");
          if (p.length < 2) { spans.push(null); continue; }
          var key = p.substring(0, Math.min(28, p.length));
          var at = text.indexOf(key, pos);
          if (at < 0) at = text.indexOf(key);
          if (at < 0) { spans.push(null); continue; }
          var end = Math.min(text.length, at + p.length);
          spans.push([at, end]); pos = end;
        }
        document.body.dataset.reading = "1";
      }
      function rangeFor(a, b){
        if (a >= map.length || b <= a) return null;
        var r = document.createRange();
        var s = map[a], e = map[Math.min(b, map.length) - 1];
        r.setStart(s[0], s[1]); r.setEnd(e[0], e[1] + 1);
        return r;
      }
      function words(a, b){
        var list = [], start = a;
        for (var i = a + 1; i <= b; i++) {
          var gap = i === b || map[i][0] !== map[i-1][0] || map[i][1] !== map[i-1][1] + 1;
          if (gap) { list.push([start, i]); start = i; }
        }
        return list;
      }
      // Eine Markierung bleibt angemeldet und bekommt nur neue Bereiche: Beim Austauschen im
      // Verzeichnis (CSS.highlights.set/delete) zeichnet WebKit nicht neu.
      var sentenceMark = null, wordMark = null;
      if (window.CSS && CSS.highlights) {
        sentenceMark = new Highlight(); wordMark = new Highlight(); wordMark.priority = 1;
        CSS.highlights.set('verso-sentence', sentenceMark); CSS.highlights.set('verso-word', wordMark);
      }
      function paint(mark, range){
        if (!mark) return;
        mark.clear();
        if (range) mark.add(range);
      }
      var lastSeg = -1;
      function show(seg, word){
        if (!window.CSS || !CSS.highlights) return;
        var span = spans[seg];
        if (span && seg !== lastSeg) { lastSeg = seg; report(span); }
        if (!span) { paint(sentenceMark, null); paint(wordMark, null); return; }
        paint(sentenceMark, rangeFor(span[0], span[1]));
        var w = words(span[0], span[1]);
        var pick = w[Math.min(word, w.length - 1)];
        paint(wordMark, pick ? rangeFor(pick[0], pick[1]) : null);
      }
      // Lage des Satzes an die App, damit der Chat mitscrollt.
      function report(span){
        var r = rangeFor(span[0], span[1]);
        if (!r) return;
        var b = r.getBoundingClientRect();
        try { window.webkit.messageHandlers.readerTap.postMessage({top: b.top + window.scrollY, height: b.height}); } catch (err) {}
      }
      function clear(){
        lastSeg = -1;
        spans = []; delete document.body.dataset.reading;
        paint(sentenceMark, null); paint(wordMark, null);
      }
      document.addEventListener('click', function(e){
        if (document.body.dataset.reading !== "1") return;
        var r = document.caretRangeFromPoint(e.clientX, e.clientY);
        if (!r || r.startContainer.nodeType !== 3) return;
        var base = nodeStart.get(r.startContainer);
        if (base === undefined) return;
        var s = r.startContainer.nodeValue, idx = base;
        for (var i = 0; i < Math.min(r.startOffset, s.length); i++) { if (isWord(s[i])) idx++; }
        for (var k = 0; k < spans.length; k++) {
          var sp = spans[k];
          if (sp && idx >= sp[0] && idx < sp[1]) {
            var w = words(sp[0], sp[1]), wi = 0;
            for (var j = 0; j < w.length; j++) { if (idx >= w[j][0]) wi = j; }
            try { window.webkit.messageHandlers.readerTap.postMessage({segment: k, word: wi}); } catch (err) {}
            return;
          }
        }
      }, true);
      function current(){
        function first(mark){ return mark && mark.size ? [...mark][0].toString() : null; }
        return JSON.stringify({ spans: spans, sentence: first(sentenceMark), word: first(wordMark) });
      }
      window.versoReader = { prepare: prepare, show: show, clear: clear, current: current };
    })();
    """#
}
