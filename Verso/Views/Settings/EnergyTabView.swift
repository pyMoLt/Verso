import SwiftUI

/// Einstellungen → Leistung & Energie: Energiemodus der Hilfsmodelle, RAM-Profil und Leistungslimit für oMLX.
struct EnergyTabView: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject private var power = PowerManager.shared

    private var hardware: VersoHardwareProfile { power.hardware }
    private var hasLocalOMLX: Bool { viewModel.profiles.contains(where: \.isLocalOMLX) }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            modeSection
            macSection
            if hasLocalOMLX { omlxSection }
            automaticSection
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Energiemodus

    private var modeSection: some View {
        settingsSection(icon: "bolt.batteryblock", title: L("Energiemodus"), trailing: { PowerBadge(hardware: hardware, conditions: power.conditions) }) {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                FlowModeStrip(options: VersoEnergyMode.availableCases(isDesktop: hardware.isDesktop),
                              selection: Binding(get: { viewModel.energy.resolvedMode(for: hardware) }, set: { viewModel.energy.energyMode = $0 }),
                              label: \.title, symbol: { $0.symbol }, explanation: \.explanation)
                    .accessibilityLabel(L("Energiemodus"))
                SettingsHairline()
                HStack(spacing: DS.Space.s) {
                    Image(systemName: power.resolution.tier.mode.symbol).foregroundStyle(DS.Ink.accent)
                    Text(L("Jetzt: \(power.resolution.text)")).uiFont(size: 13, weight: .medium, design: .rounded)
                }
                Text(L("Gilt für Vorlesen, Transkription, Reranker und das Hintergrundmodell auf diesem Mac. Dein Hauptmodell läuft wie bisher."))
                    .uiFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Dieser Mac

    private var macSection: some View {
        settingsSection(icon: hardware.isDesktop ? "desktopcomputer" : "laptopcomputer", title: L("Dieser Mac")) {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                Label(hardware.summaryLabel, systemImage: hardware.isDesktop ? "desktopcomputer" : "laptopcomputer")
                    .uiFont(size: 13.5, weight: .medium, design: .rounded)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                SettingsHairline()
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SettingsHeading(text: L("RAM-Profil"))
                    FlowModeStrip(options: HardwareMemoryTierSetting.allCases, selection: $viewModel.energy.hardwareMemoryTier, label: \.title, explanation: memoryNote)
                        .accessibilityLabel(L("RAM-Profil"))
                }
                SettingsHairline()
                SettingsRow(title: L("Empfohlene Werte"), subtitle: isRecommended ? L("Alles passt schon zu diesem Mac.") : L("Setzt Energiemodus, RAM-Profil und eigene Werte auf die Empfehlung für diesen Mac.")) {
                    Button(L("Empfehlungen anwenden")) { viewModel.energy.applyRecommendations(for: hardware) }
                        .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
                        .disabled(isRecommended)
                }
            }
        }
    }

    private var isRecommended: Bool { viewModel.energy.usesRecommendations(for: hardware) }

    private func memoryNote(_ setting: HardwareMemoryTierSetting) -> String {
        guard let chosen = setting.memoryClass else { return L("Erkannt: \(hardware.detectedMemoryClass.title). Danach richten sich Puffer und wie viele Modelle zugleich rechnen.") }
        return chosen > hardware.detectedMemoryClass
            ? L("Mehr, als dieser Mac hat: Der Arbeitsspeicher kann knapp werden.")
            : L("Rechnet so sparsam wie auf einem Mac mit \(chosen.title).")
    }

    // MARK: oMLX

    private var omlxSection: some View {
        settingsSection(icon: "cpu", title: L("Leistungslimit für oMLX")) {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                FlowModeStrip(options: OMLXPowerLimitMode.allCases, selection: $viewModel.energy.omlxPowerLimitMode, label: \.title, explanation: omlxNote)
                    .accessibilityLabel(L("Leistungslimit für oMLX"))
                if viewModel.energy.omlxPowerLimitMode != .off {
                    SettingsHairline()
                    SettingsRow(title: L("Höchste GPU-Leistung"), subtitle: L("Weniger Watt heißt leiser und kühler. Lange Fragen liest das Modell dann langsamer ein.")) {
                        stepperBadge(L("\(viewModel.energy.omlxPowerLimitWatts) W"), value: $viewModel.energy.omlxPowerLimitWatts, range: EnergySettings.wattRange, step: 5)
                    }
                }
            }
        }
    }

    private func omlxNote(_ mode: OMLXPowerLimitMode) -> String {
        switch mode {
        case .off: L("oMLX auf diesem Mac nutzt die volle Leistung der GPU.")
        case .saverOnly: L("Das Limit gilt nur, solange „Energiesparen“ aktiv ist, auch durch den Stromsparmodus oder Hitze.")
        case .always: L("Jede Anfrage an oMLX auf diesem Mac bekommt das Limit mit. Andere Rechner bleiben unberührt.")
        }
    }

    // MARK: Erweitert

    private var automaticSection: some View {
        SettingsDisclosureSection(title: L("Erweitert (Energie)"), subtitle: L("Automatik, leiser Dauerbetrieb und eigene Werte")) {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                SettingsRow(title: L("Stromsparmodus von macOS folgen"), subtitle: L("Ist er an, gilt „Energiesparen“.")) {
                    Toggle("", isOn: $viewModel.energy.followSystemLowPower).toggleStyle(.switch).labelsHidden()
                        .accessibilityLabel(L("Stromsparmodus von macOS folgen"))
                }
                SettingsHairline()
                SettingsRow(title: L("Bei Hitze herunterschalten"), subtitle: L("Wird der Mac heiß, geht es eine Stufe sparsamer weiter.")) {
                    Toggle("", isOn: $viewModel.energy.stepDownWhenHot).toggleStyle(.switch).labelsHidden()
                        .accessibilityLabel(L("Bei Hitze herunterschalten"))
                }
                SettingsHairline()
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SettingsHeading(text: L("Dauerlast beim Energiesparen"))
                    FlowModeStrip(options: SaverPowerBudget.allCases, selection: $viewModel.energy.saverPowerBudget, label: \.title,
                                  explanation: { $0 == .full ? L("Rechnet ohne Pausen.") : L("Legt kurze Pausen zwischen die Rechenschritte. Lange Aufträge dauern länger, der Mac bleibt leiser.") })
                        .accessibilityLabel(L("Dauerlast beim Energiesparen"))
                }
                .padding(.vertical, 5)
                if hasOverrides {
                    SettingsHairline()
                    SettingsHeading(text: L("Eigene Werte"))
                    if SpeechModelPaths.isInstalled(.supertonic3) {
                        workers(L("Sätze zugleich (Vorlesen)"), L("So viele Sätze erzeugt Supertonic 3 nebeneinander."), \.manualTTSWorkers, automatic: automatic.ttsWorkers)
                    }
                    if SpeechModelID.transcription.contains(where: { SpeechModelPaths.parakeetFolder($0) != nil && SpeechModelPaths.isInstalled($0) }) {
                        workers(L("Abschnitte zugleich (Transkription)"), L("So viele Teile einer langen Aufnahme erkennt Parakeet nebeneinander."), \.manualASRWorkers, automatic: automatic.asrWorkers)
                    }
                    if hasNeuralReranker {
                        workers(L("Texte zugleich (Reranker)"), L("So viele Textstellen bewertet ein Reranker auf der Neural Engine nebeneinander."), \.manualRerankerConcurrency, automatic: automatic.coreMLConcurrency)
                    }
                }
            }
        }
    }

    private var hasNeuralReranker: Bool { LocalRerankerID.allCases.contains { $0.runtime == .coreMLANE && $0.isInstalled } }

    /// Eigene Werte nur für Modelle, die es auf diesem Mac gibt.
    private var hasOverrides: Bool {
        hasNeuralReranker || SpeechModelPaths.isInstalled(.supertonic3)
            || SpeechModelID.transcription.contains { SpeechModelPaths.parakeetFolder($0) != nil && SpeechModelPaths.isInstalled($0) }
    }

    /// Was ohne eigene Werte gälte.
    private var automatic: EffectiveEnergyProfile {
        var settings = viewModel.energy
        (settings.manualTTSWorkers, settings.manualASRWorkers, settings.manualRerankerConcurrency) = (0, 0, 0)
        return EffectiveEnergyProfile(tier: power.resolution.tier, settings: settings, hardware: hardware)
    }

    private func workers(_ title: String, _ subtitle: String, _ value: WritableKeyPath<EnergySettings, Int>, automatic: Int) -> some View {
        let current = viewModel.energy[keyPath: value]
        return SettingsRow(title: title, subtitle: subtitle) {
            stepperBadge(current == 0 ? L("Auto (\(automatic))") : "\(current)",
                         value: Binding(get: { viewModel.energy[keyPath: value] }, set: { viewModel.energy[keyPath: value] = $0 }), range: EnergySettings.workerRange)
        }
    }
}

/// Netzteil, Akku oder ein Mac ohne Akku.
private struct PowerBadge: View {
    let hardware: VersoHardwareProfile
    let conditions: PowerConditions

    var body: some View {
        let (text, symbol): (String, String) = hardware.isDesktop ? (L("Desktop"), "desktopcomputer")
            : conditions.isOnBattery ? (L("Akku"), "battery.75percent") : (L("Netzteil"), "powerplug")
        ModelBadge(text: text, symbol: symbol)
    }
}
