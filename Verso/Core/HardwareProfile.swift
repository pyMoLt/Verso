import Foundation

/// Eine Leistungsstufe des Prozessors, wie macOS sie meldet (z. B. „Super“, „Performance“, „Efficiency“).
nonisolated struct CoreTier: Equatable, Sendable {
    let name: String
    let count: Int
}

/// Ausbaustufe des Chips, unabhängig von der Generation.
nonisolated enum AppleSiliconTier: String, Equatable, Sendable {
    case base, pro, max, ultra

    init(chipName: String) {
        let name = chipName.lowercased()
        self = name.contains("ultra") ? .ultra : name.contains("max") ? .max : name.contains("pro") ? .pro : .base
    }
}

/// RAM-Profil: automatisch erkannt oder von Hand gewählt.
nonisolated enum HardwareMemoryTierSetting: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto, gb16, gb24, gb48, gb64
    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: L("Automatisch")
        case .gb16: "16 GB"
        case .gb24: "24 GB"
        case .gb48: "48 GB"
        case .gb64: "64 GB+"
        }
    }

    var memoryClass: HardwareMemoryClass? {
        switch self {
        case .auto: nil
        case .gb16: .gb16
        case .gb24: .gb24
        case .gb48: .gb48
        case .gb64: .gb64
        }
    }
}

/// Speicherklasse, nach der sich Worker, Puffer und Kontextgrößen richten.
nonisolated enum HardwareMemoryClass: Int, Comparable, CaseIterable, Sendable {
    case gb16 = 16, gb24 = 24, gb48 = 48, gb64 = 64

    init(physicalMemoryGB: Int) {
        self = switch physicalMemoryGB {
        case ..<19: .gb16
        case 19...36: .gb24
        case 37...56: .gb48
        default: .gb64
        }
    }

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    var title: String { self == .gb64 ? "64 GB+" : "\(rawValue) GB" }
}

/// Was dieser Mac kann. Die Kerne kommen aus den gemeldeten Leistungsstufen: Neuere Chips haben Stufen
/// ohne Effizienzkerne (z. B. „Super“ und „Performance“), feste Annahmen wären dort falsch.
nonisolated struct VersoHardwareProfile: Equatable, Sendable {
    var chipName: String
    var physicalMemoryGB: Int
    /// Schnellste Stufe zuerst.
    var coreTiers: [CoreTier]
    var totalCores: Int
    var isDesktop: Bool

    static let current = VersoHardwareProfile.read()

    private static func read() -> VersoHardwareProfile {
        let levels = min(8, max(0, integer("hw.nperflevels") ?? 0))
        let tiers = (0..<levels).compactMap { level -> CoreTier? in
            guard let name = text("hw.perflevel\(level).name"), let count = integer("hw.perflevel\(level).physicalcpu"), count > 0 else { return nil }
            return CoreTier(name: name, count: count)
        }
        return VersoHardwareProfile(
            chipName: text("machdep.cpu.brand_string") ?? "Apple Silicon",
            physicalMemoryGB: max(8, Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824).rounded())),
            coreTiers: tiers,
            totalCores: max(1, ProcessInfo.processInfo.activeProcessorCount),
            isDesktop: !PowerSource.hasInternalBattery())
    }

    private static func integer(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? Int(value) : nil
    }

    private static func text(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return nil }
        let value = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        return value.isEmpty ? nil : value
    }

    var chipTier: AppleSiliconTier { AppleSiliconTier(chipName: chipName) }
    var detectedMemoryClass: HardwareMemoryClass { HardwareMemoryClass(physicalMemoryGB: physicalMemoryGB) }

    /// Nur dann darf die Oberfläche von Effizienzkernen sprechen.
    var hasEfficiencyTier: Bool { coreTiers.contains { $0.name.localizedCaseInsensitiveContains("efficiency") } }

    /// Kerne der sparsamsten Stufe. Begrenzt Threads im Sparmodus, damit keine schnellen Kerne aufwachen.
    var lowestTierCoreCount: Int { coreTiers.last?.count ?? max(1, totalCores) }

    /// Zum Beispiel „Apple M5 Pro · 48 GB · 5 Super + 10 Performance“.
    var summaryLabel: String {
        let cores = coreTiers.isEmpty ? L("\(totalCores) Kerne") : coreTiers.map { "\($0.count) \($0.name)" }.joined(separator: " + ")
        return [chipName, "\(physicalMemoryGB) GB", cores].joined(separator: " · ")
    }

    func resolvedMemoryClass(for setting: HardwareMemoryTierSetting) -> HardwareMemoryClass {
        setting.memoryClass ?? detectedMemoryClass
    }

    /// Arbeitsspeicher, den alle Hilfsmodelle zusammen höchstens belegen sollen. Automatisch zählt auch der
    /// wirklich vorhandene Speicher: Ein Mac mit 8 GB fällt sonst in die Klasse „16 GB“ und läuft voll.
    func safeRAMBudgetGB(for memoryClass: HardwareMemoryClass, isAutoTier: Bool) -> Double {
        let classLimit = (Double(memoryClass.rawValue) * 0.72).rounded()
        guard isAutoTier else { return classLimit }
        return min(classLimit, max(4.5, (Double(physicalMemoryGB) * 0.72).rounded()))
    }
}
