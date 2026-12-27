import Foundation
import NaturalLanguage

// MARK: - Vorlesen: Grundtypen

/// Sprachen, die Verso vorliest.
nonisolated enum SpeechLanguage: String, CaseIterable, Codable, Identifiable, Sendable {
    case de, en, it, es, fr

    var id: String { rawValue }

    var title: String {
        switch self {
        case .de: L("Deutsch")
        case .en: L("Englisch")
        case .it: L("Italienisch")
        case .es: L("Spanisch")
        case .fr: L("Französisch")
        }
    }

    var nlLanguage: NLLanguage {
        switch self {
        case .de: .german
        case .en: .english
        case .it: .italian
        case .es: .spanish
        case .fr: .french
        }
    }

    /// Locale-Präfix der macOS-Stimmen.
    var localePrefix: String { rawValue }

    /// Übliche Region der Sprache (Standardstimme von macOS).
    var systemLocale: String {
        switch self {
        case .de: "de-DE"
        case .en: "en-US"
        case .it: "it-IT"
        case .es: "es-ES"
        case .fr: "fr-FR"
        }
    }
}

/// Sprach-Engines.
nonisolated enum SpeechEngineID: String, CaseIterable, Codable, Identifiable, Sendable {
    case apple
    case supertonic3
    case phonon40m
    case phonon31m
    case pocket
    case kokoro

    var id: String { rawValue }

    var title: String {
        switch self {
        case .apple: L("macOS-Stimmen")
        case .supertonic3: "Supertonic 3"
        case .phonon40m: "Phonon 40m"
        case .phonon31m: "Phonon 31m"
        case .pocket: "Pocket TTS"
        case .kokoro: "Kokoro"
        }
    }
}

/// Eine Stimme: Engine, Sprache und Name der Stimme in der Engine.
nonisolated struct SpeechVoice: Hashable, Identifiable, Codable, Sendable {
    var engine: SpeechEngineID
    var language: SpeechLanguage
    var name: String
    var displayName: String
    var isFemale: Bool?

    /// Gespeicherte Form „engine/sprache/name“.
    var id: String { "\(engine.rawValue)/\(language.rawValue)/\(name)" }

    /// Name ohne Sprachkürzel: „Anna“ statt „Anna (de-DE)“.
    var shortName: String { displayName.components(separatedBy: " (").first ?? displayName }

    static func parse(_ id: String) -> (engine: SpeechEngineID, language: SpeechLanguage, name: String)? {
        let parts = id.split(separator: "/", maxSplits: 2).map(String.init)
        guard parts.count == 3, let engine = SpeechEngineID(rawValue: parts[0]),
              let language = SpeechLanguage(rawValue: parts[1]) else { return nil }
        return (engine, language, parts[2])
    }
}

/// Ergebnis einer Erzeugung: Mono-Float32 und, wenn bekannt, Wortzeiten.
nonisolated struct SynthesizedAudio: Sendable {
    var samples: [Float]
    var sampleRate: Double
    /// Beginn je Wort in Sekunden (nur macOS-Stimmen liefern sie exakt).
    var wordStarts: [Double]?

    var duration: Double { sampleRate > 0 ? Double(samples.count) / sampleRate : 0 }

    /// Als WAV-Datei im Speicher (16 Bit, ein Kanal), für die Hörprobe.
    var wavData: Data {
        func bytes(_ value: some FixedWidthInteger) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let rate = UInt32(sampleRate), size = UInt32(samples.count * 2)
        var data = Data("RIFF".utf8) + bytes(36 + size) + Data("WAVEfmt ".utf8) + bytes(UInt32(16))
        data += bytes(UInt16(1)) + bytes(UInt16(1)) + bytes(rate) + bytes(rate * 2) + bytes(UInt16(2)) + bytes(UInt16(16))
        data += Data("data".utf8) + bytes(size)
        for sample in samples { data += bytes(Int16(max(-1, min(1, sample)) * 32_767)) }
        return data
    }
}

// MARK: - Einstellungen

nonisolated enum ReadAloudFormulaMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case skip, simple, model
    var id: String { rawValue }
    var title: String {
        switch self {
        case .skip: L("Überspringen")
        case .simple: L("Einfach umschreiben")
        case .model: L("Durch das KI-Modell")
        }
    }
}

/// Wann das Vorlesen losgeht. Erzeugt wird immer Satz für Satz, der Rest läuft im Hintergrund weiter.
nonisolated enum ReadAloudStart: String, Codable, CaseIterable, Identifiable, Sendable {
    case instant, buffered, complete
    var id: String { rawValue }
    var title: String {
        switch self {
        case .instant: L("Sofort")
        case .buffered: L("Mit Vorlauf")
        case .complete: L("Erst ganz erzeugen")
        }
    }
    var explanation: String {
        switch self {
        case .instant: L("Beginnt schon nach dem ersten Halbsatz. Bei langsamen Stimmen kann es zwischendurch kurz stocken.")
        case .buffered: L("Erzeugt so viel im Voraus, dass es ohne Pausen durchläuft. Meist genügt der erste Satz.")
        case .complete: L("Wartet, bis alles fertig ist. Danach springst du ohne Wartezeit an jede Stelle.")
        }
    }
}

nonisolated enum ModelUnloadPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    case afterEach, afterIdle, never
    var id: String { rawValue }
    var title: String {
        switch self {
        case .afterEach: L("Nach jedem Vorlesen")
        case .afterIdle: L("Nach kurzem Leerlauf")
        case .never: L("Geladen lassen")
        }
    }
}

nonisolated struct ReadAloudSettings: Codable, Equatable, Sendable {
    /// `nil` = automatisch je Absatz, sonst fest.
    var fixedLanguage: SpeechLanguage?
    /// Stimme je Sprache (`SpeechVoice.id`); fehlt eine, nimmt Verso die beste installierte.
    var voices: [String: String] = [:]
    var formulaMode: ReadAloudFormulaMode = .simple
    var unloadPolicy: ModelUnloadPolicy = .afterIdle
    var speed: Double = 1.0
    /// Pause zwischen Vorder- und Rückseite beim Anhören von Karten (Sekunden).
    var cardPauseSeconds: Double = 4
    var start: ReadAloudStart = .buffered
    /// So viele Minuten erzeugtes Audio bleiben höchstens im Arbeitsspeicher (bis der Chat wechselt).
    var keepMinutes: Int = 10

    init() {}

    private enum CodingKeys: String, CodingKey {
        case fixedLanguage, voices, formulaMode, unloadPolicy, speed, cardPauseSeconds, start, keepMinutes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fixedLanguage = try? c.decodeIfPresent(SpeechLanguage.self, forKey: .fixedLanguage)
        voices = (try? c.decodeIfPresent([String: String].self, forKey: .voices)) ?? [:]
        formulaMode = (try? c.decodeIfPresent(ReadAloudFormulaMode.self, forKey: .formulaMode)) ?? .simple
        unloadPolicy = (try? c.decodeIfPresent(ModelUnloadPolicy.self, forKey: .unloadPolicy)) ?? .afterIdle
        speed = min(2, max(0.5, (try? c.decodeIfPresent(Double.self, forKey: .speed)) ?? 1))
        cardPauseSeconds = min(15, max(1, (try? c.decodeIfPresent(Double.self, forKey: .cardPauseSeconds)) ?? 4))
        start = (try? c.decodeIfPresent(ReadAloudStart.self, forKey: .start)) ?? .buffered
        keepMinutes = min(60, max(2, (try? c.decodeIfPresent(Int.self, forKey: .keepMinutes)) ?? 10))
    }
}

// MARK: - Spracherkennung je Absatz

nonisolated enum SpeechLanguageDetector {
    /// Erkennt die Sprache eines Absatzes; kurze Absätze erben die vorige Sprache.
    static func detect(_ text: String, previous: SpeechLanguage?, fallback: SpeechLanguage, minimumLength: Int = 24) -> SpeechLanguage {
        let letters = text.filter(\.isLetter)
        guard letters.count >= minimumLength else { return previous ?? fallback }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = SpeechLanguage.allCases.map(\.nlLanguage)
        recognizer.processString(text)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 2)
        guard let best = hypotheses.max(by: { $0.value < $1.value }),
              best.value >= 0.5,
              let language = SpeechLanguage.allCases.first(where: { $0.nlLanguage == best.key }) else {
            return previous ?? fallback
        }
        return language
    }
}

// MARK: - Silben schätzen (Wortzeiten ohne exakte Daten)

nonisolated enum SyllableEstimator {
    private static let vowels = Set("aeiouyäöüàâéèêëîïôûùœæáíóúñ")

    /// Grobe Silbenzahl: Vokalgruppen, mindestens 1; Zahlen zählen je Ziffer.
    static func syllables(in word: String) -> Int {
        let lower = word.lowercased()
        let digits = lower.filter(\.isNumber).count
        var count = 0
        var inVowel = false
        for character in lower where character.isLetter {
            let isVowel = vowels.contains(character)
            if isVowel && !inVowel { count += 1 }
            inVowel = isVowel
        }
        return max(1, count + digits)
    }

    /// Wortbeginne in Sekunden, verteilt nach Silben über die Dauer.
    static func wordStarts(words: [String], duration: Double) -> [Double] {
        guard !words.isEmpty, duration > 0 else { return [] }
        let weights = words.map { Double(syllables(in: $0)) + 0.3 }
        let total = weights.reduce(0, +)
        var starts: [Double] = []
        var position = 0.0
        for weight in weights {
            starts.append(position)
            position += duration * weight / total
        }
        return starts
    }
}
