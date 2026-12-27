import Combine
import Foundation
import IOKit.ps
import os

// MARK: - Stromquelle

nonisolated enum PowerSource {
    private static func descriptions() -> [[String: Any]] {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return [] }
        return list.compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] }
    }

    /// Eine USV meldet sich ebenfalls als Stromquelle mit Akku. Nur der eingebaute macht den Mac zum MacBook.
    private static func isInternal(_ description: [String: Any]) -> Bool {
        description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
    }

    /// `VERSO_FAKE_DESKTOP=1` und `VERSO_FAKE_BATTERY=1` stellen für Tests und Bilder die jeweils andere Bauart nach.
    static func hasInternalBattery(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if environment["VERSO_FAKE_DESKTOP"] == "1" { return false }
        if environment["VERSO_FAKE_BATTERY"] == "1" { return true }
        return descriptions().contains(where: isInternal)
    }

    static func isOnBattery() -> Bool {
        descriptions().first(where: isInternal).map { $0[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue } ?? false
    }
}

/// Umstände, von denen der geltende Modus abhängt.
nonisolated struct PowerConditions: Equatable, Sendable {
    var isOnBattery = false
    var isLowPowerMode = false
    var thermalState: ProcessInfo.ThermalState = .nominal

    static func current() -> PowerConditions {
        PowerConditions(isOnBattery: PowerSource.isOnBattery(), isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                        thermalState: ProcessInfo.processInfo.thermalState)
    }
}

/// Warum gerade welcher Modus gilt.
nonisolated struct EnergyResolution: Equatable, Sendable {
    enum Reason: Equatable, Sendable { case chosen, powerAdapter, battery, lowPowerMode, heat }
    var tier: ResolvedEnergyTier
    var reason: Reason

    static func resolve(_ settings: EnergySettings, hardware: VersoHardwareProfile, conditions: PowerConditions) -> EnergyResolution {
        var result = switch settings.resolvedMode(for: hardware) {
        case .saver: EnergyResolution(tier: .saver, reason: .chosen)
        case .balanced: EnergyResolution(tier: .balanced, reason: .chosen)
        case .maximum: EnergyResolution(tier: .maximum, reason: .chosen)
        case .auto: conditions.isOnBattery ? EnergyResolution(tier: .balanced, reason: .battery) : EnergyResolution(tier: .maximum, reason: .powerAdapter)
        }
        if settings.followSystemLowPower, conditions.isLowPowerMode { result = EnergyResolution(tier: .saver, reason: .lowPowerMode) }
        guard settings.stepDownWhenHot, result.tier > .saver else { return result }
        switch conditions.thermalState {
        case .critical: return EnergyResolution(tier: .saver, reason: .heat)
        case .serious: return EnergyResolution(tier: result.tier.oneStepDown, reason: .heat)
        default: return result
        }
    }

    var text: String {
        let mode = tier.mode.title
        return switch reason {
        case .chosen: mode
        case .powerAdapter: L("Netzteil → \(mode)")
        case .battery: L("Akku → \(mode)")
        case .lowPowerMode: L("Stromsparmodus → \(mode)")
        case .heat: L("Mac ist heiß → \(mode)")
        }
    }
}

// MARK: - Geltende Werte

/// Geltende Energiewerte für alle Threads. `PowerManager` hält sie aktuell.
nonisolated enum EnergyState {
    private struct Values { var profile = EffectiveEnergyProfile(tier: .balanced); var omlxWatts: Int? }
    private static let box = OSAllocatedUnfairLock(initialState: Values())

    static var profile: EffectiveEnergyProfile { box.withLock { $0.profile } }
    /// GPU-Limit für lokale oMLX-Server; `nil` = keines.
    static var omlxWatts: Int? { box.withLock { $0.omlxWatts } }

    static func update(_ profile: EffectiveEnergyProfile, omlxWatts: Int?) {
        box.withLock { $0 = Values(profile: profile, omlxWatts: omlxWatts) }
    }
}

// MARK: - Speicherdruck

/// Wird der Arbeitsspeicher knapp, rechnen die Hilfsmodelle nur noch nacheinander.
nonisolated enum PressureGate {
    private static let box = OSAllocatedUnfairLock(initialState: (level: Int32(1), checked: Date.distantPast))
    /// Nur Tests: feste Stufe statt der von macOS (1 normal, 2 Warnung, 4 kritisch).
    nonisolated(unsafe) static var levelOverride: Int32?

    static var isUnderPressure: Bool { (levelOverride ?? level()) >= 2 }

    private static func level() -> Int32 {
        box.withLock { state in
            guard Date().timeIntervalSince(state.checked) > 1.5 else { return state.level }
            var value: Int32 = 1
            var size = MemoryLayout<Int32>.size
            if sysctlbyname("kern.memorystatus_vm_pressure_level", &value, &size, nil, 0) != 0 { value = 1 }
            state = (value, Date())
            return value
        }
    }

    /// `wanted` gleichzeitige Rechenschritte, bei knappem Speicher einer.
    static func workers(_ wanted: Int) -> Int { isUnderPressure ? 1 : max(1, wanted) }
}

// MARK: - Überwachung

/// Verfolgt Stromquelle, Stromsparmodus, Temperatur und Speicherdruck und leitet daraus ab, wie viel die
/// Hilfsmodelle leisten dürfen. Hört nur auf Meldungen von macOS, es läuft kein Timer.
@MainActor
final class PowerManager: ObservableObject {
    static let shared = PowerManager()

    let hardware: VersoHardwareProfile
    @Published private(set) var conditions: PowerConditions
    @Published private(set) var resolution: EnergyResolution
    var settings = EnergySettings() { didSet { if settings != oldValue { refresh() } } }

    private var observers: [NSObjectProtocol] = []
    private var powerSource: CFRunLoopSource?
    private var memoryPressure: DispatchSourceMemoryPressure?

    private init() {
        let now = PowerConditions.current()
        hardware = .current
        conditions = now
        resolution = .resolve(EnergySettings(), hardware: .current, conditions: now)
        refresh()
    }

    var profile: EffectiveEnergyProfile { EffectiveEnergyProfile(tier: resolution.tier, settings: settings, hardware: hardware) }

    /// Einmal beim Start der App.
    func startMonitoring() {
        guard observers.isEmpty else { return }
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.conditionsChanged() }
            })
        }
        if !hardware.isDesktop, let source = IOPSNotificationCreateRunLoopSource({ _ in
            MainActor.assumeIsolated { PowerManager.shared.conditionsChanged() }
        }, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            powerSource = source
        }
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { MainActor.assumeIsolated { HelperMemory.releaseIdleModels() } }
        pressure.resume()
        memoryPressure = pressure
        conditionsChanged()
    }

    private func conditionsChanged() {
        let now = PowerConditions.current()
        guard now != conditions else { return }
        conditions = now
        refresh()
    }

    private func refresh() {
        let new = EnergyResolution.resolve(settings, hardware: hardware, conditions: conditions)
        if new != resolution { resolution = new }
        EnergyState.update(profile, omlxWatts: settings.omlxWatts(tier: new.tier))
    }
}

/// Gibt den Speicher geladener Hilfsmodelle frei, die gerade nichts zu tun haben.
@MainActor
enum HelperMemory {
    static func releaseIdleModels() {
        if !ReadAloudController.shared.isActive { SpeechEngineHost.shared.unloadAll() }
        Task {
            await TranscriptionService.shared.unloadIfIdle()
            await LocalRerankerEngine.shared.unload()
            await LocalBackgroundLLMEngine.shared.unload()
        }
    }
}
