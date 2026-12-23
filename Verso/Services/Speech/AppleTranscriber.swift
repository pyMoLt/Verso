import AVFoundation
import Foundation
import Speech

/// Spracherkennung von macOS (`SpeechAnalyzer`). Die Sprachdaten verwaltet das System; geladen
/// werden sie nur auf Knopfdruck.
nonisolated enum AppleTranscriber {
    enum AppleError: LocalizedError {
        case unsupported, notInstalled

        var errorDescription: String? {
            switch self {
            case .unsupported: L("Die Spracherkennung von macOS unterstützt diese Sprache auf diesem Mac nicht.")
            case .notInstalled: L("Die Sprachdaten von macOS fehlen noch. Lade sie unter Einstellungen → Transkription.")
            }
        }
    }

    private static func module(_ language: SpeechLanguage) -> DictationTranscriber {
        DictationTranscriber(locale: Locale(identifier: language.systemLocale), contentHints: [], transcriptionOptions: [.punctuation],
                             reportingOptions: [], attributeOptions: [.audioTimeRange])
    }

    static func install(_ languages: [SpeechLanguage]) async throws {
        for language in languages {
            let module = module(language)
            guard await AssetInventory.status(forModules: [module]) != .unsupported else { throw AppleError.unsupported }
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) { try await request.downloadAndInstall() }
        }
    }

    /// Erkannte Wörter mit Startzeit.
    static func transcribe(_ samples: [Float], language: SpeechLanguage) async throws -> [(String, TimeInterval)] {
        let module = module(language)
        if await AssetInventory.status(forModules: [module]) != .installed { try await install([language]) }
        guard await AssetInventory.status(forModules: [module]) == .installed else { throw AppleError.notInstalled }
        guard let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false) else { throw AppleError.unsupported }
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) ?? source
        let buffer = try convert(samples, from: source, to: format)
        let analyzer = SpeechAnalyzer(modules: [module])
        try await analyzer.prepareToAnalyze(in: format)
        let collector = Task { () -> [(String, TimeInterval)] in
            var words: [(String, TimeInterval)] = []
            for try await result in module.results where result.isFinal {
                for run in result.text.runs {
                    let text = String(result.text[run.range].characters)
                    let start = run.audioTimeRange?.start.seconds ?? words.last?.1 ?? 0
                    words += text.split(whereSeparator: \.isWhitespace).map { (String($0), start) }
                }
            }
            return words
        }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        continuation.yield(AnalyzerInput(buffer: buffer))
        continuation.finish()
        try await analyzer.start(inputSequence: stream)
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await collector.value
    }

    private static func convert(_ samples: [Float], from source: AVAudioFormat, to format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        guard let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)) else { throw AppleError.unsupported }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { if let base = $0.baseAddress { input.floatChannelData?[0].update(from: base, count: samples.count) } }
        if format == source { return input }
        let capacity = AVAudioFrameCount(Double(samples.count) * format.sampleRate / 16_000) + 1_024
        guard let converter = AVAudioConverter(from: source, to: format), let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { throw AppleError.unsupported }
        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed { status.pointee = .endOfStream; return nil }
            consumed = true
            status.pointee = .haveData
            return input
        }
        if let error { throw error }
        return output
    }
}
