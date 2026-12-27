import Foundation
import AVFoundation
import Combine

// MARK: - Stimmenkatalog

/// Eine Karte der Galerie: Stimme und was man über sie wissen will, auch wenn ihr Modell noch fehlt.
nonisolated struct VoiceEntry: Identifiable, Hashable, Sendable {
    var voice: SpeechVoice
    var note: String = ""
    /// 0 = bester Klang, 2 = einfach.
    var tier = 1
    var isRecommended = false

    var id: String { voice.id }
}

nonisolated enum VoiceCatalog {
    private struct PhononVoice: Decodable {
        var name: String, language: String, locale: String, gender: String, description: String
        var rank: Int?
    }

    private static let phonon: [PhononVoice] = {
        guard let url = Bundle.main.url(forResource: "phonon_voices", withExtension: "json"), let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([PhononVoice].self, from: data)) ?? []
    }()

    /// Alle Stimmen einer Sprache, ob geladen oder nicht; empfohlene zuerst.
    static func entries(_ language: SpeechLanguage) -> [VoiceEntry] {
        var result: [VoiceEntry] = []
        for item in phonon where item.language == language.rawValue {
            let rank = item.rank ?? 99
            result.append(VoiceEntry(voice: SpeechVoice(engine: .phonon40m, language: language, name: item.name, displayName: item.name,
                                                        isFemale: item.gender == "female"),
                                     note: region(item.locale, language), tier: rank <= 3 ? 0 : 1, isRecommended: rank <= 1))
        }
        let native = PocketVoices.native(language)
        result += PocketEngine.voices(language).map {
            VoiceEntry(voice: $0, note: $0.name == native ? L("Muttersprache") : "", tier: $0.name == native ? 0 : 1, isRecommended: $0.name == native)
        }
        result += SupertonicEngine.voices(language).map { VoiceEntry(voice: $0, tier: 1, isRecommended: ["F1", "M1"].contains($0.name)) }
        result += KokoroEngine.voices(language).map {
            VoiceEntry(voice: $0, tier: ["af_heart", "af_bella"].contains($0.name) ? 0 : 1, isRecommended: ["af_heart", "am_michael"].contains($0.name))
        }
        if language == .en {
            let names = PhononEngine.voices(.phonon31m, .en)
            result += (names.isEmpty ? phonon.filter { $0.language == "en" }.map {
                SpeechVoice(engine: .phonon31m, language: .en, name: $0.name, displayName: $0.name, isFemale: $0.gender == "female")
            } : names).map { VoiceEntry(voice: $0, tier: 1) }
        }
        result += AppleSpeechEngine.voices(language).enumerated().map { index, voice in
            VoiceEntry(voice: voice, note: L("ohne Download"), tier: 2, isRecommended: index == 0)
        }
        return result.enumerated().sorted {
            ($0.element.isRecommended ? 0 : 1, $0.element.tier, $0.offset) < ($1.element.isRecommended ? 0 : 1, $1.element.tier, $1.offset)
        }.map(\.element)
    }

    private static func region(_ locale: String, _ language: SpeechLanguage) -> String {
        let code = locale.suffix(2).uppercased()
        guard code != language.systemLocale.suffix(2) else { return "" }
        return Loc.locale.localizedString(forRegionCode: code) ?? code
    }

    /// Modell hinter einer Engine; `nil` = macOS.
    static func model(_ engine: SpeechEngineID) -> SpeechModelID? {
        SpeechModelID.speaking.first { $0.engine == engine }
    }

    /// Mitgelieferte Hörprobe – spielt sofort, auch bevor das Modell geladen ist.
    static func sampleURL(_ voice: SpeechVoice) -> URL? {
        let name = slug(voice.name), language = voice.language.rawValue
        let file: String
        switch voice.engine {
        case .phonon40m: file = "sample_phonon_\(language)_\(name)"
        case .pocket: file = "sample_pocketTTS_\(language)_\(name)"
        case .supertonic3: file = voice.language == .de ? "sample_supertonic3_\(name)" : "sample_supertonic3_\(language)_\(name)"
        case .kokoro: file = "sample_kokoro_\(name)"
        case .phonon31m, .apple: return nil
        }
        return Bundle.main.url(forResource: file, withExtension: "m4a")
    }

    static func slug(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined()
    }
}

/// Spielt Hörproben: mitgeliefert oder, bei geladenem Modell, frisch erzeugt. Läuft gerade das Vorlesen, pausiert es
/// so lange.
@MainActor
final class VoiceSamplePlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var playing: String?
    @Published var errorMessage: String?
    private var player: AVAudioPlayer?
    private var task: Task<Void, Never>?
    private var hasPausedReading = false

    static func canPlay(_ voice: SpeechVoice) -> Bool {
        VoiceCatalog.sampleURL(voice) != nil || voice.engine == .apple || isReady(voice)
    }

    static func isReady(_ voice: SpeechVoice) -> Bool {
        guard let model = VoiceCatalog.model(voice.engine) else { return true }
        return SpeechModelPaths.isInstalled(model, language: model.installsPerLanguage ? voice.language : nil)
    }

    func toggle(_ voice: SpeechVoice) {
        let wasPlaying = playing == voice.id
        stop()
        if wasPlaying { return }
        errorMessage = nil
        playing = voice.id
        if ReadAloudController.shared.state == .playing {
            ReadAloudController.shared.togglePause()
            hasPausedReading = true
        }
        if let url = VoiceCatalog.sampleURL(voice), let player = try? AVAudioPlayer(contentsOf: url) { return play(player) }
        task = Task { [weak self] in
            do {
                let audio = try await SpeechEngineHost.shared.synthesize(ReadAloudSettingsView.sampleText(voice.language), voice: voice, speed: 1)
                if !ReadAloudController.shared.isActive { SpeechEngineHost.shared.finishedSpeaking() }
                try Task.checkCancellation()
                self?.play(try AVAudioPlayer(data: audio.wavData))
            } catch is CancellationError {
            } catch {
                self?.stop()
                self?.errorMessage = (error as? LocalizedError)?.errorDescription ?? UserFacingError.reason(error)
            }
        }
    }

    private func play(_ player: AVAudioPlayer) {
        player.delegate = self
        self.player = player
        player.play()
    }

    /// - continuesReading: Ein angehaltenes Vorlesen geht weiter. Nicht, wenn gleich eine neue Stimme übernimmt.
    func stop(continuesReading: Bool = true) {
        player?.stop()
        player = nil
        task?.cancel()
        task = nil
        playing = nil
        if hasPausedReading, continuesReading, ReadAloudController.shared.state == .paused { ReadAloudController.shared.togglePause() }
        hasPausedReading = false
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in if self.player === player { self.stop() } }
    }
}
