import Combine
import SwiftUI
import AppKit

// MARK: - Vorlesen und Transkription

struct ReadAloudSettingsView: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject private var store = SpeechModelStore.shared

    private var settings: Binding<ReadAloudSettings> { $viewModel.readAloudSettings }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            VoiceGalleryView(viewModel: viewModel, store: store)

            settingsSection(icon: "speaker.wave.2.fill", title: L("Verhalten"), tint: DS.Accent.indigo) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SettingsHeading(text: L("Start"))
                    FlowModeStrip(options: ReadAloudStart.allCases, selection: settings.start, label: \.title, explanation: \.explanation)
                        .accessibilityLabel(L("Start"))
                        .settingHelp(L("Erzeugt wird Satz für Satz: zuerst ab der Startstelle, dann im Voraus. Wie weit, bestimmt der Energiemodus."))
                }
                .padding(.vertical, 5)
                SettingsHairline()
                SettingsRow(title: L("Tempo"), subtitle: L("Gilt auch für die Vorlese-Leiste."), icon: "speedometer", tint: DS.Accent.indigo) {
                    HStack {
                        Slider(value: settings.speed, in: 0.5...2, step: 0.25).frame(width: 140)
                        Text(ReaderBar.speedLabel(viewModel.readAloudSettings.speed)).monospacedDigit().lineLimit(1).fixedSize().frame(minWidth: 44)
                    }
                }
                SettingsHairline()
                SettingsRow(title: L("Formeln"), subtitle: L("Wie Formeln vorgelesen werden."), icon: "function", tint: DS.Accent.indigo) {
                    SettingsPicker(options: ReadAloudFormulaMode.allCases, selection: settings.formulaMode, label: \.title)
                }
            }

            if usesPhonon { HuggingFaceTokenSection(store: store) }

            SettingsDisclosureSection(title: L("Erweitert (Vorlesen)"), subtitle: L("Sprache, Speicher und Kartenpause")) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SettingsRow(title: L("Sprache"), subtitle: L("Automatisch erkennt Verso die Sprache je Absatz."),
                                icon: "globe", tint: DS.Accent.indigo) {
                        SettingsPicker(options: [nil] + SpeechLanguage.allCases.map(Optional.some), selection: settings.fixedLanguage,
                                       label: { $0?.title ?? L("Automatisch je Absatz") })
                    }
                    SettingsHairline()
                    SettingsRow(title: L("Im Arbeitsspeicher behalten"),
                                subtitle: L("Höchstens so viel fertiges Audio, etwa 6 MB je Minute. Beim Chatwechsel wird alles verworfen."),
                                icon: "memorychip", tint: DS.Accent.indigo) {
                        stepperBadge(L("\(viewModel.readAloudSettings.keepMinutes) min"), value: settings.keepMinutes, range: 2...60)
                    }
                    SettingsHairline()
                    SettingsRow(title: L("Modell entladen"), subtitle: L("Gibt den Speicher der Sprachmodelle wieder frei."),
                                icon: "memorychip", tint: DS.Accent.indigo) {
                        SettingsPicker(options: ModelUnloadPolicy.allCases, selection: settings.unloadPolicy, label: \.title)
                    }
                    SettingsHairline()
                    SettingsRow(title: L("Pause beim Anhören von Karten"), subtitle: L("Zeit zwischen Frage und Antwort."),
                                icon: "rectangle.on.rectangle.angled", tint: DS.Accent.indigo) {
                        stepperBadge(L("\(Int(viewModel.readAloudSettings.cardPauseSeconds)) s"), value: settings.cardPauseSeconds, range: 1...15)
                    }
                }
            }

            SettingsDisclosureSection(title: L("Sprachmodelle"), subtitle: L("Modelle laden, vergleichen und löschen")) {
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    Text(L("Alle Modelle laufen auf diesem Mac. Geladen wird nur, was du hier auswählst."))
                        .uiFont(.caption).foregroundStyle(.secondary)
                    CardGrid(items: SpeechModelID.speaking.map(SpeakingCard.model) + [.apple], minWidth: 250) { card in
                        switch card {
                        case .model(let model): SpeechModelCard(model: model, store: store)
                        case .apple: AppleVoicesCard()
                        }
                    }
                }
            }

            if !usesPhonon { HuggingFaceTokenSection(store: store, isCollapsed: true) }
        }
    }

    /// Phonon 40m ist gewählt, geladen oder wartet auf den Zugang: Dann gehört der Token nach oben.
    private var usesPhonon: Bool {
        viewModel.readAloudSettings.voices.values.contains { SpeechVoice.parse($0)?.engine == .phonon40m }
            || SpeechModelPaths.isInstalled(.phonon40m)
            || SpeechModelID.phonon40m.languages.contains { [.noToken].contains(store.state(.phonon40m, language: $0)) }
    }

    /// Hörprobe in der Sprache der Stimme. Die mitgelieferten Dateien sprechen denselben Text.
    static func sampleText(_ language: SpeechLanguage) -> String {
        switch language {
        case .de: "Willkommen bei deinem Lernassistenten. Ich bin bereit."
        case .en: "Welcome to your study assistant. I'm ready."
        case .fr: "Bienvenue dans ton assistant d'étude. C'est parti."
        case .es: "Te doy la bienvenida a tu asistente de estudio. Empecemos."
        case .it: "Ti do il benvenuto nel tuo assistente di studio. Cominciamo."
        }
    }
}

// MARK: - Hugging Face

struct HuggingFaceTokenSection: View {
    @ObservedObject var store: SpeechModelStore
    /// Zugeklappt, solange kein Modell den Token braucht.
    var isCollapsed = false
    @State private var tokenDraft = ""

    var body: some View {
        if isCollapsed {
            SettingsDisclosureSection(title: L("Hugging Face"), subtitle: L("Zugang für geschützte Stimmen")) { form }
        } else {
            settingsSection(icon: "key.fill", title: L("Hugging Face"), tint: DS.Accent.amber) { form }
        }
    }

    @ViewBuilder
    private var form: some View {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text(L("Nur für Phonon 40m nötig. Der Token liegt im Schlüsselbund; Verso liest auch den der hf-Kommandozeile."))
                    .uiFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: DS.Space.s) {
                    if let source = HuggingFaceAccount.tokenSource {
                        Label(L("Angemeldet über \(source)"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(DS.Accent.emerald).uiFont(.callout)
                    } else {
                        Label(L("Kein Token"), systemImage: "xmark.circle").foregroundStyle(.secondary).uiFont(.callout)
                    }
                    Spacer()
                    Link(L("Token erstellen"), destination: HuggingFaceAccount.tokenSettingsURL).uiFont(.callout)
                }
                HStack(spacing: DS.Space.s) {
                    SecureField(L("Token (hf_…)"), text: $tokenDraft).modifier(SettingsFieldStyle())
                    Button(L("Sichern")) {
                        HuggingFaceAccount.save(tokenDraft)
                        tokenDraft = ""
                        store.refresh()
                    }
                    .buttonStyle(SoftActionButtonStyle())
                    .disabled(!tokenDraft.hasPrefix("hf_"))
                    if HuggingFaceAccount.tokenSource == L("Schlüsselbund") {
                        Button(L("Entfernen"), role: .destructive) {
                            HuggingFaceAccount.delete()
                            store.refresh()
                        }
                        .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.rose))
                    }
                }
                .id("hf-token")
            }
    }
}

// MARK: - Modellkarte

struct SpeechModelCard: View {
    let model: SpeechModelID
    @ObservedObject var store: SpeechModelStore
    /// Einrichtung: nur das Sprachpaket der gewählten Sprache anbieten.
    var onlyLanguage: SpeechLanguage?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.title).uiFont(size: 14, weight: .semibold, design: .rounded)
            Text(model.languages.map { $0.rawValue.uppercased() }.joined(separator: " ") + " · " + model.sizeNote)
                .uiFont(.caption).foregroundStyle(.secondary)
            Text(model.summary).uiFont(.caption).fixedSize(horizontal: false, vertical: true)
            SpeechModelBadges(model: model, store: store)
            Spacer(minLength: 0)
            Divider().opacity(0.4)
            if model.installsPerLanguage {
                ForEach(model.languages.filter { onlyLanguage == nil || $0 == onlyLanguage }) { language in
                    HStack {
                        Text(language.title).uiFont(.caption, weight: .medium).lineLimit(1).fixedSize().frame(minWidth: 90, alignment: .leading)
                        stateControls(language: language)
                    }
                }
            } else {
                stateControls(language: nil)
            }
            LicenseLine(text: model.license)
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
    }

    @ViewBuilder
    private func stateControls(language: SpeechLanguage?) -> some View {
        let state = store.state(model, language: language)
        HStack(spacing: DS.Space.s) {
            switch state {
            case .notInstalled:
                Button(L("Laden")) { store.install(model, language: language) }
            case .downloading(let progress, let step):
                ProgressView(value: progress).frame(width: 80)
                Text(step).uiFont(.caption2).foregroundStyle(.secondary).lineLimit(1)
                Button(L("Abbrechen")) { store.cancel(model, language: language) }
            case .ready:
                Label(L("bereit"), systemImage: "checkmark.circle.fill").foregroundStyle(DS.Accent.emerald).uiFont(.caption)
                Button(L("Löschen"), role: .destructive) { Task { await store.remove(model, language: language) } }
            case .termsRequired(let repo):
                Text(L("Bedingungen fehlen")).uiFont(.caption).foregroundStyle(DS.Accent.amber)
                Button(L("Auf Hugging Face akzeptieren")) { NSWorkspace.shared.open(HuggingFaceAccount.modelPageURL(repo)) }
                Button(L("Erneut")) { store.install(model, language: language) }
            case .noToken:
                Text(L("Kein Token")).uiFont(.caption).foregroundStyle(DS.Accent.amber)
                Button(L("Erneut")) { store.install(model, language: language) }
            case .failed(let message):
                Text(message).uiFont(.caption2).foregroundStyle(DS.Accent.rose).lineLimit(2).help(message)
                Button(L("Erneut")) { store.install(model, language: language) }
            }
            Spacer(minLength: 0)
        }
        .buttonStyle(.plain)
        .uiFont(.caption, weight: .semibold)
        .foregroundStyle(DS.Ink.accent)
    }
}

/// Tempo und Neural Engine eines Sprachmodells.
struct SpeechModelBadges: View {
    let model: SpeechModelID
    @ObservedObject var store: SpeechModelStore

    var body: some View {
        let speed = SpeechSpeed.shown(model.speed, measuredFactor: model.engine.flatMap { store.realtimeFactors[$0.rawValue] })
        FlowRow(spacing: 5) {
            ModelBadge(text: speed.title, symbol: speed.symbol, tint: speed == .underRealtime ? DS.Accent.amber : nil, help: speed.explanation)
            if model.usesNeuralEngine {
                ModelBadge(text: L("Neural Engine"), symbol: "leaf", help: L("Rechnet auf der Neural Engine: schont den Akku und lässt die GPU frei."))
            }
            if model == .nemotron { ModelBadge(text: L("Live"), symbol: "waveform", help: L("Zeigt den Text schon, während du sprichst.")) }
        }
    }
}

/// Name der Lizenz, dezent unten rechts auf einer Karte.
struct LicenseLine: View {
    let text: String
    var body: some View {
        Text(text).uiFont(.caption2).foregroundStyle(.tertiary).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .help(text.contains("-NC") ? L("Lizenz: \(text). Keine gewerbliche Nutzung.") : L("Lizenz: \(text)"))
            .accessibilityLabel(L("Lizenz: \(text)"))
    }
}

private enum SpeakingCard: Identifiable {
    case model(SpeechModelID), apple
    var id: String { if case .model(let model) = self { model.rawValue } else { "apple" } }
}

/// macOS-Stimmen: immer da, bessere Stimmen lädt macOS selbst.
private struct AppleVoicesCard: View {
    @State private var counts = Self.count()

    private static func count() -> [Int] { SpeechLanguage.allCases.map { AppleSpeechEngine.voices($0).count } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("macOS-Stimmen")).uiFont(size: 14, weight: .semibold, design: .rounded)
            Text(zip(SpeechLanguage.allCases, counts).map { "\($0.rawValue.uppercased()) \($1)" }.joined(separator: " · "))
                .uiFont(.caption).foregroundStyle(.secondary)
            Text(L("Immer verfügbar, mit genauen Wortzeiten. Bessere Stimmen („Premium“) lädst du in den Systemeinstellungen."))
                .uiFont(.caption).fixedSize(horizontal: false, vertical: true)
            Divider().opacity(0.4)
            Button(L("Systemeinstellungen öffnen")) {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.plain)
            .uiFont(.caption, weight: .semibold)
            .foregroundStyle(DS.Ink.accent)
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
        .task { await AppleVoiceCache.shared.load(); counts = Self.count() }
        .onReceive(NotificationCenter.default.publisher(for: .appleVoicesChanged).receive(on: RunLoop.main)) { _ in counts = Self.count() }
    }
}
