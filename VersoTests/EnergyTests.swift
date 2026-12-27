import XCTest
@testable import Verso

/// Hardware-Erkennung, Energiemodus und die Werte, die sich daraus ergeben.
final class EnergyTests: XCTestCase {
    private func mac(_ chip: String, _ gigabytes: Int, _ tiers: [(String, Int)] = [("Performance", 8), ("Efficiency", 4)], desktop: Bool = false) -> VersoHardwareProfile {
        VersoHardwareProfile(chipName: chip, physicalMemoryGB: gigabytes, coreTiers: tiers.map { CoreTier(name: $0.0, count: $0.1) },
                             totalCores: tiers.reduce(0) { $0 + $1.1 }, isDesktop: desktop)
    }

    private func resolve(_ mode: VersoEnergyMode, on hardware: VersoHardwareProfile, _ change: (inout EnergySettings, inout PowerConditions) -> Void = { _, _ in }) -> EnergyResolution {
        var settings = EnergySettings(), conditions = PowerConditions()
        settings.energyMode = mode
        change(&settings, &conditions)
        return .resolve(settings, hardware: hardware, conditions: conditions)
    }

    // MARK: Hardware

    func testCurrentMacIsRead() {
        let current = VersoHardwareProfile.current
        XCTAssertFalse(current.chipName.isEmpty)
        XCTAssertGreaterThanOrEqual(current.physicalMemoryGB, 8)
        XCTAssertFalse(current.coreTiers.isEmpty)
        XCTAssertGreaterThan(current.totalCores, 1)
        XCTAssertTrue(current.summaryLabel.contains("GB"))
    }

    func testCoreTiersWithoutEfficiencyCores() {
        let m5 = mac("Apple M5 Pro", 48, [("Super", 5), ("Performance", 10)])
        XCTAssertFalse(m5.hasEfficiencyTier)
        XCTAssertEqual(m5.lowestTierCoreCount, 10)
        XCTAssertEqual(m5.summaryLabel, "Apple M5 Pro · 48 GB · 5 Super + 10 Performance")
        let m4 = mac("Apple M4 Pro", 24, [("Performance", 10), ("Efficiency", 4)])
        XCTAssertTrue(m4.hasEfficiencyTier)
        XCTAssertEqual(m4.lowestTierCoreCount, 4)
        XCTAssertEqual(mac("Apple M7", 32, [("Super", 4), ("Performance", 4), ("Efficiency", 6)]).lowestTierCoreCount, 6)
    }

    func testChipAndMemoryClasses() {
        for (name, tier) in [("Apple M1", AppleSiliconTier.base), ("Apple M5 Pro", .pro), ("Apple M4 Max", .max), ("Apple M3 Ultra", .ultra), ("Apple M6", .base)] {
            XCTAssertEqual(AppleSiliconTier(chipName: name), tier, name)
        }
        for (gigabytes, expected) in [(8, HardwareMemoryClass.gb16), (16, .gb16), (18, .gb16), (24, .gb24), (32, .gb24), (36, .gb24), (48, .gb48), (64, .gb64), (512, .gb64)] {
            XCTAssertEqual(HardwareMemoryClass(physicalMemoryGB: gigabytes), expected, "\(gigabytes) GB")
        }
        XCTAssertEqual(mac("Apple M4", 16).resolvedMemoryClass(for: .gb48), .gb48)
        XCTAssertEqual(mac("Apple M4", 16).resolvedMemoryClass(for: .auto), .gb16)
    }

    func testSmallMacStaysWithinItsMemory() {
        let small = mac("Apple M2", 8)
        XCTAssertEqual(small.safeRAMBudgetGB(for: .gb16, isAutoTier: true), 6)
        let profile = EffectiveEnergyProfile(tier: .maximum, hardware: small)
        XCTAssertEqual([profile.ttsWorkers, profile.asrWorkers, profile.coreMLConcurrency], [1, 1, 1])
        XCTAssertEqual(profile.backgroundContext, 2_048)
    }

    func testBatteryDetectionCanBeFaked() {
        XCTAssertFalse(PowerSource.hasInternalBattery(environment: ["VERSO_FAKE_DESKTOP": "1"]))
        XCTAssertTrue(PowerSource.hasInternalBattery(environment: ["VERSO_FAKE_BATTERY": "1"]))
    }

    // MARK: Modus

    func testAutomaticFollowsPowerSource() {
        let book = mac("Apple M4", 24)
        XCTAssertEqual(resolve(.auto, on: book), EnergyResolution(tier: .maximum, reason: .powerAdapter))
        XCTAssertEqual(resolve(.auto, on: book) { $1.isOnBattery = true }, EnergyResolution(tier: .balanced, reason: .battery))
        XCTAssertEqual(resolve(.maximum, on: book) { $1.isOnBattery = true }.tier, .maximum, "Eine feste Wahl gilt auch im Akkubetrieb")
    }

    func testDesktopHasNoAutomaticMode() {
        let mini = mac("Apple M4", 16, desktop: true)
        XCTAssertEqual(VersoEnergyMode.availableCases(isDesktop: true), [.saver, .balanced, .maximum])
        XCTAssertEqual(VersoEnergyMode.availableCases(isDesktop: false).count, 4)
        XCTAssertEqual(resolve(.auto, on: mini), EnergyResolution(tier: .maximum, reason: .chosen))
        XCTAssertEqual(resolve(.auto, on: mac("Apple M2", 8, desktop: true)).tier, .balanced)
        XCTAssertEqual(VersoEnergyMode.recommended(for: mac("Apple M4", 16)), .auto)
    }

    func testLowPowerModeAndHeat() {
        let book = mac("Apple M4 Pro", 48)
        XCTAssertEqual(resolve(.maximum, on: book) { $1.isLowPowerMode = true }, EnergyResolution(tier: .saver, reason: .lowPowerMode))
        XCTAssertEqual(resolve(.maximum, on: book) { $0.followSystemLowPower = false; $1.isLowPowerMode = true }.tier, .maximum)
        XCTAssertEqual(resolve(.maximum, on: book) { $1.thermalState = .serious }, EnergyResolution(tier: .balanced, reason: .heat))
        XCTAssertEqual(resolve(.balanced, on: book) { $1.thermalState = .serious }.tier, .saver)
        XCTAssertEqual(resolve(.maximum, on: book) { $1.thermalState = .critical }.tier, .saver)
        XCTAssertEqual(resolve(.maximum, on: book) { $1.thermalState = .fair }.tier, .maximum)
        XCTAssertEqual(resolve(.maximum, on: book) { $0.stepDownWhenHot = false; $1.thermalState = .critical }.tier, .maximum)
        XCTAssertEqual(resolve(.saver, on: book) { $1.thermalState = .critical }.reason, .chosen)
    }

    // MARK: Werte je Modus

    func testScalingTable() {
        func values(_ tier: ResolvedEnergyTier, _ chip: String, _ gigabytes: Int) -> [Int] {
            let p = EffectiveEnergyProfile(tier: tier, hardware: mac(chip, gigabytes))
            return [p.ttsWorkers, p.ttsLookahead, p.asrWorkers, p.rerankBatchTokens, p.rerankMaxSequences, p.coreMLConcurrency, p.backgroundContext]
        }
        XCTAssertEqual(values(.saver, "Apple M4 Max", 64), [1, 2, 1, 2_048, 4, 1, 2_048])
        XCTAssertEqual(values(.balanced, "Apple M4", 16), [1, 4, 1, 4_096, 8, 2, 2_048])
        XCTAssertEqual(values(.balanced, "Apple M4 Pro", 24), [2, 4, 2, 4_096, 8, 2, 3_072])
        XCTAssertEqual(values(.maximum, "Apple M4", 16), [2, 8, 2, 4_096, 8, 2, 2_048])
        XCTAssertEqual(values(.maximum, "Apple M1 Pro", 16), [3, 8, 2, 4_096, 8, 2, 2_048])
        XCTAssertEqual(values(.maximum, "Apple M4", 24), [3, 8, 2, 8_192, 16, 4, 4_096])
        XCTAssertEqual(values(.maximum, "Apple M4 Pro", 24), [4, 8, 3, 8_192, 16, 4, 4_096])
        XCTAssertEqual(values(.maximum, "Apple M5 Pro", 48), [4, 8, 4, 8_192, 16, 4, 4_096])
        XCTAssertEqual(values(.maximum, "Apple M3 Ultra", 256), [6, 8, 6, 8_192, 16, 4, 4_096])
    }

    func testThreadsPrioritiesAndIdleTimes() {
        let m1 = mac("Apple M1 Pro", 16, [("Performance", 8), ("Efficiency", 2)])
        XCTAssertEqual(EffectiveEnergyProfile(tier: .saver, hardware: m1).llamaThreads, 2)
        XCTAssertEqual(EffectiveEnergyProfile(tier: .balanced, hardware: m1).llamaThreads, 5)
        XCTAssertEqual(EffectiveEnergyProfile(tier: .maximum, hardware: m1).llamaThreads, 10)
        let big = mac("Apple M5 Pro", 48, [("Super", 5), ("Performance", 10)])
        let saver = EffectiveEnergyProfile(tier: .saver, hardware: big), balanced = EffectiveEnergyProfile(tier: .balanced, hardware: big), maximum = EffectiveEnergyProfile(tier: .maximum, hardware: big)
        XCTAssertEqual([saver.ttsIdleSeconds, balanced.ttsIdleSeconds, maximum.ttsIdleSeconds], [60, 180, 600])
        XCTAssertEqual([saver.rerankerIdleSeconds, balanced.rerankerIdleSeconds, maximum.rerankerIdleSeconds], [60, 180, 600])
        XCTAssertEqual([saver.backgroundIdleSeconds, balanced.backgroundIdleSeconds, maximum.backgroundIdleSeconds], [60, 120, 300])
        XCTAssertEqual(maximum.llamaThreads, 12)
        XCTAssertEqual([saver.qos.qosClass, balanced.qos.qosClass, maximum.qos.qosClass], [.background, .default, .userInitiated])
        XCTAssertNotEqual(balanced.priority, .utility)
        XCTAssertEqual([saver.ttsPrewarms, balanced.ttsPrewarms, maximum.ttsPrewarms], [false, true, true])
    }

    func testManualValuesAndRecommendations() {
        let hardware = mac("Apple M4 Pro", 24)
        var settings = EnergySettings()
        XCTAssertTrue(settings.usesRecommendations(for: hardware))
        settings.energyMode = .saver; settings.hardwareMemoryTier = .gb64
        settings.manualTTSWorkers = 5; settings.manualASRWorkers = 2; settings.manualRerankerConcurrency = 3
        settings.omlxPowerLimitMode = .always
        let profile = EffectiveEnergyProfile(tier: .saver, settings: settings, hardware: hardware)
        XCTAssertEqual([profile.ttsWorkers, profile.asrWorkers, profile.coreMLConcurrency], [5, 2, 3])
        XCTAssertFalse(settings.usesRecommendations(for: hardware))
        settings.applyRecommendations(for: hardware)
        XCTAssertTrue(settings.usesRecommendations(for: hardware))
        XCTAssertEqual(settings.energyMode, .auto)
        XCTAssertEqual(settings.hardwareMemoryTier, .auto)
        XCTAssertEqual(settings.omlxPowerLimitMode, .always, "Das Limit für den Server ist keine Empfehlung")
    }

    func testPausesOnlyWhenSavingEnergy() {
        var settings = EnergySettings()
        settings.saverPowerBudget = .ultraQuiet
        let hardware = mac("Apple M4", 24)
        XCTAssertEqual(EffectiveEnergyProfile(tier: .saver, settings: settings, hardware: hardware).pause(afterWork: 0.4), 0.6, accuracy: 0.001)
        XCTAssertEqual(EffectiveEnergyProfile(tier: .saver, settings: settings, hardware: hardware).pause(afterWork: 30), 1.5)
        XCTAssertEqual(EffectiveEnergyProfile(tier: .balanced, settings: settings, hardware: hardware).pause(afterWork: 1), 0)
        settings.saverPowerBudget = .full
        XCTAssertEqual(EffectiveEnergyProfile(tier: .saver, settings: settings, hardware: hardware).pause(afterWork: 1), 0)
    }

    func testMemoryPressureLeavesOneWorker() {
        defer { PressureGate.levelOverride = nil }
        PressureGate.levelOverride = 1
        XCTAssertEqual(PressureGate.workers(4), 4)
        XCTAssertEqual(PressureGate.workers(0), 1)
        for level: Int32 in [2, 4] {
            PressureGate.levelOverride = level
            XCTAssertEqual(PressureGate.workers(4), 1)
        }
    }

    // MARK: Speichern und oMLX

    func testSettingsSurviveSavingAndOldFiles() throws {
        var settings = PersistedSettings.defaults
        settings.energy.energyMode = .saver
        settings.energy.omlxPowerLimitMode = .saverOnly
        settings.energy.omlxPowerLimitWatts = 35
        let saved = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(PersistedSettings.self, from: saved).energy, settings.energy)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        old["energy"] = nil
        XCTAssertEqual(try JSONDecoder().decode(PersistedSettings.self, from: JSONSerialization.data(withJSONObject: old)).energy, EnergySettings())
        old["energy"] = ["energyMode": "turbo", "omlxPowerLimitWatts": 900, "manualTTSWorkers": -3]
        let repaired = try JSONDecoder().decode(PersistedSettings.self, from: JSONSerialization.data(withJSONObject: old)).energy
        XCTAssertEqual([repaired.omlxPowerLimitWatts, repaired.manualTTSWorkers], [60, 0])
        XCTAssertEqual(repaired.energyMode, .auto)
    }

    func testPowerLimitGoesOnlyToLocalOMLX() {
        let before = EnergyState.profile
        defer { EnergyState.update(before, omlxWatts: nil) }
        func watts(_ profile: EndpointProfile, _ limit: Int?) -> Int? {
            EnergyState.update(before, omlxWatts: limit)
            return ChatRequestBuilder(profile: profile).payload(messages: [], purpose: .chat, stream: true)["gpu_power_limit_w"] as? Int
        }
        var local = EndpointProfile.omlxLocal()
        XCTAssertEqual(watts(local, 25), 25)
        XCTAssertNil(watts(local, nil))
        local.serverDefaultsOnly = true
        XCTAssertEqual(watts(local, 30), 30, "Schutz der Hardware, kein Modellwert")
        XCTAssertNil(watts(.omlxRemote(host: "studio"), 25))
        XCTAssertNil(watts(EndpointProfile(name: "LM Studio", baseURL: "http://127.0.0.1:1234", provider: .lmStudioNative), 25))
        XCTAssertNil(watts(EndpointProfile(name: "Fern", baseURL: "http://192.168.1.4:8072", provider: .omlx), 25), "Adresse im Netz ist nicht dieser Mac")
        XCTAssertEqual(watts(EndpointProfile(name: "IPv6", baseURL: "http://[::1]:8072", provider: .omlx), 25), 25)

        var settings = EnergySettings()
        settings.omlxPowerLimitMode = .saverOnly
        XCTAssertNil(settings.omlxWatts(tier: .maximum))
        XCTAssertEqual(settings.omlxWatts(tier: .saver), 25)
        settings.omlxPowerLimitMode = .always
        XCTAssertEqual(settings.omlxWatts(tier: .maximum), 25)
    }
}
