import Foundation
import AVFoundation

// MARK: - Wiedergabe
//
// AVAudioEngine + AVAudioPlayerNode + AVAudioUnitTimePitch (Tempo ohne Tonhöhe). Alle Sätze
// werden auf ein gemeinsames Format gebracht und nacheinander eingeplant; Springen plant ab
// Satz n mit Versatz neu ein.

/// Zeitleiste der Sätze (reine Logik, testbar).
nonisolated struct ReadAloudTimeline: Equatable, Sendable {
    /// Dauer je Satz (nil = noch nicht erzeugt).
    var durations: [Double?]

    var count: Int { durations.count }

    func start(of index: Int) -> Double {
        durations.prefix(max(0, index)).reduce(0) { $0 + ($1 ?? Self.estimate) }
    }

    var total: Double { durations.reduce(0) { $0 + ($1 ?? Self.estimate) } }

    /// Erster noch fehlender Satz nach dem letzten fertigen.
    var readyEnd: Int { (durations.lastIndex { $0 != nil } ?? -1) + 1 }

    /// Satz und Versatz zu einer Zeit (über das Ende hinaus: letzter Satz am Ende).
    func position(at time: Double) -> (index: Int, offset: Double) {
        guard count > 0 else { return (0, 0) }
        var remaining = max(0, time)
        for index in 0..<count {
            let duration = durations[index] ?? Self.estimate
            if remaining < duration || index == count - 1 { return (index, min(remaining, duration)) }
            remaining -= duration
        }
        return (count - 1, 0)
    }

    /// Wort im Satz zur Zeit `offset`.
    static func wordIndex(at offset: Double, starts: [Double]) -> Int {
        guard !starts.isEmpty else { return 0 }
        var index = 0
        for (i, start) in starts.enumerated() where start <= offset { index = i }
        return index
    }

    /// Schätzwert für noch nicht erzeugte Sätze (Sekunden).
    static let estimate = 3.0
}

@MainActor
final class ReadAloudPlayer {
    static let sampleRate: Double = 24_000

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private let format = AVAudioFormat(standardFormatWithSampleRate: ReadAloudPlayer.sampleRate, channels: 1)!
    private var isConfigured = false

    /// Fertige Sätze. Die Felder teilen sich den Speicher mit dem Vorlese-Speicher; Puffer entstehen erst beim Einplanen.
    private var audios: [Int: SynthesizedAudio] = [:]
    /// So viele Sätze liegen höchstens eingeplant bereit.
    private static let scheduleAhead = 3
    private var scheduledUpTo = -1
    private var playingIndex = 0
    private var segmentStartSample: AVAudioFramePosition = 0
    private var segmentOffset: Double = 0
    private var generation = 0
    private(set) var isPlaying = false
    /// Angehalten liefert der Player keine Zeit mehr: die Stelle vom Anhalten merken.
    private var pausedAt: (index: Int, offset: Double)?
    /// Satz fertig abgespielt (letzter Satz → Ende der Nachricht).
    var onSegmentFinished: ((Int) -> Void)?

    /// Stumm für Messungen: Zeitablauf wie sonst, nur ohne Ton.
    var isMuted = false { didSet { engine.mainMixerNode.outputVolume = isMuted ? 0 : 1 } }

    var rate: Float {
        get { pitch.rate }
        set { pitch.rate = min(2, max(0.5, newValue)) }
    }

    private func configure() throws {
        guard !isConfigured else { return }
        engine.attach(node)
        engine.attach(pitch)
        engine.connect(node, to: pitch, format: format)
        engine.connect(pitch, to: engine.mainMixerNode, format: format)
        engine.prepare()
        isConfigured = true
    }

    /// Bringt erzeugte Samples auf das Abspielformat.
    func makeBuffer(_ audio: SynthesizedAudio) -> AVAudioPCMBuffer? {
        guard !audio.samples.isEmpty else { return AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1).map { $0.frameLength = 1; return $0 } }
        guard let source = AVAudioFormat(standardFormatWithSampleRate: audio.sampleRate, channels: 1),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(audio.samples.count)) else { return nil }
        input.frameLength = AVAudioFrameCount(audio.samples.count)
        audio.samples.withUnsafeBufferPointer { pointer in
            input.floatChannelData![0].update(from: pointer.baseAddress!, count: audio.samples.count)
        }
        if audio.sampleRate == Self.sampleRate { return input }
        guard let converter = AVAudioConverter(from: source, to: format) else { return nil }
        let capacity = AVAudioFrameCount(Double(audio.samples.count) * Self.sampleRate / audio.sampleRate + 64)
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return input
        }
        return error == nil ? output : nil
    }

    /// Auf das Abspielformat gebracht (einmal beim Eintreffen, damit nur eine Fassung im Speicher liegt).
    func normalized(_ audio: SynthesizedAudio) -> SynthesizedAudio {
        guard audio.sampleRate != Self.sampleRate, let buffer = makeBuffer(audio), let data = buffer.floatChannelData else { return audio }
        return SynthesizedAudio(samples: Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength))),
                                sampleRate: Self.sampleRate, wordStarts: audio.wordStarts)
    }

    func reset() {
        pausedAt = nil
        generation += 1
        node.stop()
        audios.removeAll()
        scheduledUpTo = -1
        playingIndex = 0
        isPlaying = false
    }

    /// Neuer Satz verfügbar: einplanen, wenn er als Nächstes dran ist.
    func add(_ audio: SynthesizedAudio, index: Int) {
        audios[index] = audio
        if isPlaying, index == scheduledUpTo + 1 { scheduleFollowing() }
    }

    func remove(_ index: Int) { audios[index] = nil }

    func has(_ index: Int) -> Bool { audios[index] != nil }

    /// Spielt ab Satz `index` mit Versatz `offset` Sekunden.
    func play(from index: Int, offset: Double = 0) throws {
        try configure()
        pausedAt = nil
        generation += 1
        node.stop()
        playingIndex = index
        scheduledUpTo = index - 1
        segmentOffset = offset
        if !engine.isRunning { try engine.start() }
        node.play()
        isPlaying = true
        segmentStartSample = currentSample()
        scheduleFollowing(firstOffset: offset)
    }

    func pause() {
        guard isPlaying else { return }
        pausedAt = position
        node.pause()
        isPlaying = false
    }

    func resume() {
        guard !isPlaying, isConfigured else { return }
        pausedAt = nil
        if !engine.isRunning { try? engine.start() }
        node.play()
        isPlaying = true
    }

    func stop() {
        pausedAt = nil
        generation += 1
        node.stop()
        isPlaying = false
        if engine.isRunning { engine.pause() }
    }

    /// Satz und Versatz, die gerade zu hören sind.
    var position: (index: Int, offset: Double) {
        if let pausedAt { return pausedAt }
        let elapsed = Double(max(0, currentSample() - segmentStartSample)) / Self.sampleRate
        let duration = audios[playingIndex]?.duration ?? 0
        return (playingIndex, min(segmentOffset + elapsed, max(duration, segmentOffset)))
    }

    private func currentSample() -> AVAudioFramePosition {
        guard let renderTime = node.lastRenderTime, let playerTime = node.playerTime(forNodeTime: renderTime) else { return 0 }
        return playerTime.sampleTime
    }

    private func scheduleFollowing(firstOffset: Double = 0) {
        var index = scheduledUpTo + 1
        let token = generation
        while index <= playingIndex + Self.scheduleAhead, let audio = audios[index], let buffer = makeBuffer(audio) {
            let toSchedule: AVAudioPCMBuffer
            if index == playingIndex, firstOffset > 0, let trimmed = Self.slice(buffer, from: firstOffset) {
                toSchedule = trimmed
            } else {
                toSchedule = buffer
            }
            let finished = index
            let owner = WeakPlayerRef(self)
            node.scheduleBuffer(toSchedule, completionCallbackType: .dataPlayedBack) { _ in
                Task { @MainActor in owner.value?.segmentDidFinish(finished, token: token) }
            }
            scheduledUpTo = index
            index += 1
        }
    }

    private func segmentDidFinish(_ index: Int, token: Int) {
        guard token == generation else { return }
        onSegmentFinished?(index)
        if index == playingIndex {
            playingIndex = index + 1
            segmentOffset = 0
            segmentStartSample = currentSample()
            scheduleFollowing()
        }
    }

    /// Wartet der Player auf den nächsten Satz, beginnt die Zählung beim Eintreffen neu.
    func resyncIfStarved() {
        if isPlaying, scheduledUpTo < playingIndex, audios[playingIndex] != nil {
            segmentStartSample = currentSample()
            segmentOffset = 0
            scheduleFollowing()
        }
    }

    private static func slice(_ buffer: AVAudioPCMBuffer, from seconds: Double) -> AVAudioPCMBuffer? {
        let start = AVAudioFrameCount(seconds * buffer.format.sampleRate)
        guard start < buffer.frameLength,
              let output = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength - start) else { return nil }
        output.frameLength = buffer.frameLength - start
        output.floatChannelData![0].update(from: buffer.floatChannelData![0].advanced(by: Int(start)), count: Int(output.frameLength))
        return output
    }
}

/// Schwacher Verweis für Rückrufe aus dem Audio-Thread.
private nonisolated final class WeakPlayerRef: @unchecked Sendable {
    weak var value: ReadAloudPlayer?
    init(_ value: ReadAloudPlayer) { self.value = value }
}
