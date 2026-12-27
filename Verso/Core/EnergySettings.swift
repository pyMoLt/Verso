import Foundation

// MARK: - Auswahl

/// Energiemodus der Hilfsmodelle auf diesem Mac: Vorlesen, Transkription, Reranker, Hintergrundmodell.
nonisolated enum VersoEnergyMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto, saver, balanced, maximum
    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: L("Automatisch")
        case .saver: L("Energiesparen")
        case .balanced: L("Ausgewogen")
        case .maximum: L("Maximal")
        }
    }

    var symbol: String {
        switch self {
        case .auto: "wand.and.stars"
        case .saver: "leaf"
        case .balanced: "scale.3d"
        case .maximum: "bolt"
        }
    }

    var explanation: String {
        switch self {
        case .auto: L("Am Netzteil volle Leistung, im Akkubetrieb ausgewogen.")
        case .saver: L("Ein Modell rechnet nach dem anderen und gibt den Speicher schnell wieder frei. Am leisesten und sparsamsten.")
        case .balanced: L("Zügig, ohne den Mac auszulasten.")
        case .maximum: L("So schnell wie möglich: mehrere Sätze und Abschnitte gleichzeitig, größere Puffer.")
        }
    }

    /// Ohne Akku gibt es nichts umzuschalten, „Automatisch“ entfällt dort.
    static func availableCases(isDesktop: Bool) -> [VersoEnergyMode] { isDesktop ? [.saver, .balanced, .maximum] : allCases }

    static func recommended(for hardware: VersoHardwareProfile) -> VersoEnergyMode {
        guard hardware.isDesktop else { return .auto }
        return hardware.physicalMemoryGB < 12 ? .balanced : .maximum
    }
}

/// Der Modus, der gerade gilt, nach Akku, Stromsparmodus und Temperatur.
nonisolated enum ResolvedEnergyTier: Int, Comparable, Sendable, CaseIterable {
    case saver, balanced, maximum

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    var mode: VersoEnergyMode {
        switch self {
        case .saver: .saver
        case .balanced: .balanced
        case .maximum: .maximum
        }
    }

    var oneStepDown: ResolvedEnergyTier { self == .maximum ? .balanced : .saver }
}

/// Dauerlast im Modus „Energiesparen“: Zwischen den Rechenschritten liegen Pausen.
nonisolated enum SaverPowerBudget: String, Codable, CaseIterable, Identifiable, Sendable {
    case full, quiet, ultraQuiet
    var id: String { rawValue }

    var percent: Int {
        switch self {
        case .full: 100
        case .quiet: 65
        case .ultraQuiet: 40
        }
    }

    var title: String {
        switch self {
        case .full: L("Voll · 100 %")
        case .quiet: L("Leise · 65 %")
        case .ultraQuiet: L("Sehr leise · 40 %")
        }
    }
}

/// Wann oMLX ein GPU-Leistungslimit bekommt.
nonisolated enum OMLXPowerLimitMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off, saverOnly, always
    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: L("Aus")
        case .saverOnly: L("Nur beim Energiesparen")
        case .always: L("Immer")
        }
    }
}

// MARK: - Einstellungen

nonisolated struct EnergySettings: Codable, Equatable, Sendable {
    var energyMode: VersoEnergyMode = .auto
    var hardwareMemoryTier: HardwareMemoryTierSetting = .auto
    /// Der Stromsparmodus von macOS schaltet auf „Energiesparen“.
    var followSystemLowPower = true
    /// Wird der Mac heiß, geht es eine Stufe herunter.
    var stepDownWhenHot = true
    var saverPowerBudget: SaverPowerBudget = .full
    var omlxPowerLimitMode: OMLXPowerLimitMode = .off
    var omlxPowerLimitWatts = 25
    /// Gleichzeitige Rechenschritte von Hand; 0 = nach Modus und Mac.
    var manualTTSWorkers = 0
    var manualASRWorkers = 0
    var manualRerankerConcurrency = 0

    static let wattRange = 10...60
    static let workerRange = 0...8

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        energyMode = (try? c.decodeIfPresent(VersoEnergyMode.self, forKey: .energyMode)) ?? .auto
        hardwareMemoryTier = (try? c.decodeIfPresent(HardwareMemoryTierSetting.self, forKey: .hardwareMemoryTier)) ?? .auto
        followSystemLowPower = (try? c.decodeIfPresent(Bool.self, forKey: .followSystemLowPower)) ?? true
        stepDownWhenHot = (try? c.decodeIfPresent(Bool.self, forKey: .stepDownWhenHot)) ?? true
        saverPowerBudget = (try? c.decodeIfPresent(SaverPowerBudget.self, forKey: .saverPowerBudget)) ?? .full
        omlxPowerLimitMode = (try? c.decodeIfPresent(OMLXPowerLimitMode.self, forKey: .omlxPowerLimitMode)) ?? .off
        func number(_ key: CodingKeys, _ standard: Int, _ range: ClosedRange<Int>) -> Int {
            min(range.upperBound, max(range.lowerBound, (try? c.decodeIfPresent(Int.self, forKey: key)) ?? standard))
        }
        omlxPowerLimitWatts = number(.omlxPowerLimitWatts, 25, Self.wattRange)
        manualTTSWorkers = number(.manualTTSWorkers, 0, Self.workerRange)
        manualASRWorkers = number(.manualASRWorkers, 0, Self.workerRange)
        manualRerankerConcurrency = number(.manualRerankerConcurrency, 0, Self.workerRange)
    }

    /// Auf einem Mac ohne Akku steht „Automatisch“ für die Empfehlung.
    func resolvedMode(for hardware: VersoHardwareProfile) -> VersoEnergyMode {
        hardware.isDesktop && energyMode == .auto ? .recommended(for: hardware) : energyMode
    }

    /// „Empfehlungen anwenden“: Modus und RAM-Profil passend zum Mac, keine Werte von Hand.
    mutating func applyRecommendations(for hardware: VersoHardwareProfile) {
        energyMode = .recommended(for: hardware)
        hardwareMemoryTier = .auto
        manualTTSWorkers = 0
        manualASRWorkers = 0
        manualRerankerConcurrency = 0
    }

    func usesRecommendations(for hardware: VersoHardwareProfile) -> Bool {
        var recommended = self
        recommended.applyRecommendations(for: hardware)
        recommended.energyMode = recommended.resolvedMode(for: hardware)
        var mine = self
        mine.energyMode = resolvedMode(for: hardware)
        return mine == recommended
    }

    /// Limit in Watt für lokale oMLX-Server; `nil` = keines.
    func omlxWatts(tier: ResolvedEnergyTier) -> Int? {
        switch omlxPowerLimitMode {
        case .off: nil
        case .saverOnly: tier == .saver ? omlxPowerLimitWatts : nil
        case .always: omlxPowerLimitWatts
        }
    }
}

// MARK: - Werte je Modus und Mac

/// Wie viel die Hilfsmodelle gerade gleichzeitig rechnen, puffern und im Speicher halten dürfen.
nonisolated struct EffectiveEnergyProfile: Equatable, Sendable {
    var tier: ResolvedEnergyTier
    var memoryClass: HardwareMemoryClass
    /// Vorlesen
    var ttsWorkers: Int
    var ttsLookahead: Int
    var ttsPrewarms: Bool
    var ttsIdleSeconds: Double
    /// Transkription
    var asrWorkers: Int
    var asrIdleSeconds: Double
    /// Reranker
    var rerankBatchTokens: Int
    var rerankMaxSequences: Int
    var coreMLConcurrency: Int
    var rerankerIdleSeconds: Double
    /// llama.cpp (Reranker und Hintergrundmodell)
    var llamaThreads: Int
    var backgroundContext: Int
    var backgroundIdleSeconds: Double
    /// Anteil der Zeit, in dem gerechnet wird (100 = ohne Pausen).
    var dutyPercent: Int

    init(tier: ResolvedEnergyTier, settings: EnergySettings = EnergySettings(), hardware: VersoHardwareProfile = .current) {
        let memory = hardware.resolvedMemoryClass(for: settings.hardwareMemoryTier)
        let isBase = hardware.chipTier == .base, isUltra = hardware.chipTier == .ultra
        let cores = hardware.totalCores
        self.tier = tier
        memoryClass = memory
        switch tier {
        case .saver:
            (ttsWorkers, ttsLookahead, ttsPrewarms, ttsIdleSeconds) = (1, 2, false, 60)
            (asrWorkers, asrIdleSeconds) = (1, 45)
            (rerankBatchTokens, rerankMaxSequences, coreMLConcurrency, rerankerIdleSeconds) = (2_048, 4, 1, 60)
            llamaThreads = max(1, min(2, hardware.lowestTierCoreCount))
            (backgroundContext, backgroundIdleSeconds) = (2_048, 60)
            dutyPercent = settings.saverPowerBudget.percent
        case .balanced:
            (ttsWorkers, ttsLookahead, ttsPrewarms, ttsIdleSeconds) = (memory == .gb16 && isBase ? 1 : 2, 4, true, 180)
            (asrWorkers, asrIdleSeconds) = (memory == .gb16 ? 1 : 2, 90)
            (rerankBatchTokens, rerankMaxSequences, coreMLConcurrency, rerankerIdleSeconds) = (4_096, 8, 2, 180)
            llamaThreads = min(6, max(4, cores / 2))
            (backgroundContext, backgroundIdleSeconds) = (memory == .gb16 ? 2_048 : 3_072, 120)
            dutyPercent = 100
        case .maximum:
            ttsWorkers = switch memory {
            case .gb16: isBase ? 2 : 3
            case .gb24: isBase ? 3 : 4
            case .gb48: 4
            case .gb64: isUltra ? 6 : 4
            }
            (ttsLookahead, ttsPrewarms, ttsIdleSeconds) = (8, true, memory >= .gb48 ? 600 : 300)
            asrWorkers = switch memory {
            case .gb16: 2
            case .gb24: isBase ? 2 : 3
            case .gb48: 4
            case .gb64: isUltra ? 6 : 4
            }
            asrIdleSeconds = 180
            let isSmall = memory == .gb16
            (rerankBatchTokens, rerankMaxSequences, coreMLConcurrency, rerankerIdleSeconds) = (isSmall ? 4_096 : 8_192, isSmall ? 8 : 16, isSmall ? 2 : 4, 600)
            llamaThreads = max(4, min(12, cores))
            (backgroundContext, backgroundIdleSeconds) = (isSmall ? 2_048 : 4_096, 300)
            dutyPercent = 100
        }
        // Zu wenig Speicher für mehrere geladene Modelle nebeneinander.
        if hardware.safeRAMBudgetGB(for: memory, isAutoTier: settings.hardwareMemoryTier == .auto) < 8 {
            (ttsWorkers, asrWorkers, coreMLConcurrency, backgroundContext) = (1, 1, 1, 2_048)
        }
        if settings.manualTTSWorkers > 0 { ttsWorkers = settings.manualTTSWorkers }
        if settings.manualASRWorkers > 0 { asrWorkers = settings.manualASRWorkers }
        if settings.manualRerankerConcurrency > 0 { coreMLConcurrency = settings.manualRerankerConcurrency }
    }

    var priority: TaskPriority {
        switch tier {
        case .saver: .background
        case .balanced: .medium
        case .maximum: .userInitiated
        }
    }

    var qos: DispatchQoS {
        switch tier {
        case .saver: .background
        case .balanced: .default
        case .maximum: .userInitiated
        }
    }

    /// Pause nach einem Rechenschritt, damit im Schnitt nur `dutyPercent` der Zeit gerechnet wird.
    func pause(afterWork seconds: Double) -> Double {
        guard dutyPercent < 100, seconds > 0 else { return 0 }
        return min(1.5, seconds * Double(100 - dutyPercent) / Double(dutyPercent))
    }
}
