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
                SettingsRow(title: L("Start"), subtitle: viewModel.readAloudSettings.start.explanation, icon: "bolt", tint: DS.Accent.indigo,
                            help: L("Erzeugt wird Satz für Satz: zuerst rund um die Startstelle, dann der Rest im Hintergrund.")) {
                    PillPicker(options: ReadAloudStart.allCases, selection: settings.start, label: \.title, compact: true)
                }
                SettingsHairline()
                SettingsRow(title: L("Im Arbeitsspeicher behalten"),
                            subtitle: L("Höchstens so viel fertiges Audio, etwa 6 MB je Minute. Beim Chatwechsel wird alles verworfen."),
                            icon: "memorychip", tint: DS.Accent.indigo) {
                    stepperBadge(L("\(viewModel.readAloudSettings.keepMinutes) min"), value: settings.keepMinutes, range: 2...60)
                }
                SettingsHairline()
                SettingsRow(title: L("Sprache"), subtitle: L("Automatisch erkennt Verso die Sprache je Absatz."),
                            icon: "globe", tint: DS.Accent.indigo) {
                    Picker("", selection: settings.fixedLanguage) {
                        Text(L("Automatisch je Absatz")).tag(SpeechLanguage?.none)
                        ForEach(SpeechLanguage.allCases) { language in Text(language.title).tag(SpeechLanguage?.some(language)) }
                    }
                    .labelsHidden()
                    .frame(width: 200)
                }
                SettingsHairline()
                SettingsRow(title: L("Formeln"), subtitle: L("Wie Formeln vorgelesen werden."), icon: "function", tint: DS.Accent.indigo) {
                    Picker("", selection: settings.formulaMode) {
                        ForEach(ReadAloudFormulaMode.allCases) { mode in Text(mode.title).tag(mode) }
                    }
                    .labelsHidden()
                    .frame(width: 200)
                }
                SettingsHairline()
                SettingsRow(title: L("Modell entladen"), subtitle: L("Gibt den Speicher der Sprachmodelle wieder frei."),
                            icon: "memorychip", tint: DS.Accent.indigo) {
                    Picker("", selection: settings.unloadPolicy) {
                        ForEach(ModelUnloadPolicy.allCases) { policy in Text(policy.title).tag(policy) }
                    }
                    .labelsHidden()
                    .frame(width: 200)
                }
                SettingsHairline()
                SettingsRow(title: L("Tempo"), subtitle: L("Gilt auch für die Vorlese-Leiste."), icon: "speedometer", tint: DS.Accent.indigo) {
                    HStack {
                        Slider(value: settings.speed, in: 0.5...2, step: 0.25).frame(width: 140)
                        Text(ReaderBar.speedLabel(viewModel.readAloudSettings.speed)).monospacedDigit().lineLimit(1).fixedSize().frame(minWidth: 44)
                    }
                }
                SettingsHairline()
                SettingsRow(title: L("Pause beim Anhören von Karten"), subtitle: L("Zeit zwischen Frage und Antwort."),
                            icon: "rectangle.on.rectangle.angled", tint: DS.Accent.indigo) {
                    Stepper(value: settings.cardPauseSeconds, in: 1...15, step: 1) {
                        Text(L("\(Int(viewModel.readAloudSettings.cardPauseSeconds)) s")).monospacedDigit()
                    }
                }
            }

            settingsSection(icon: "square.stack.3d.down.right.fill", title: L("Sprachmodelle"), tint: DS.Accent.indigo) {
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    Text(L("Alle Modelle laufen auf diesem Mac. Geladen wird nur, was du hier auswählst."))
                        .uiFont(.caption).foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: DS.Space.m, alignment: .top)], spacing: DS.Space.m) {
                        ForEach(SpeechModelID.speaking) { SpeechModelCard(model: $0, store: store) }
                        AppleVoicesCard()
                    }
                }
            }

            HuggingFaceTokenSection(store: store)
        }
    }

    static func sampleText(_ language: SpeechLanguage) -> String {
        switch language {
        case .de: "Die Glykolyse baut Glucose in zehn Schritten zu zwei Molekülen Pyruvat ab."
        case .en: "Glycolysis breaks one molecule of glucose down into two molecules of pyruvate."
        case .fr: "La glycolyse dégrade une molécule de glucose en deux molécules de pyruvate."
        case .es: "La glucólisis descompone una molécula de glucosa en dos moléculas de piruvato."
        case .it: "La glicolisi scompone una molecola di glucosio in due molecole di piruvato."
        }
    }
}

// MARK: - Hugging Face

struct HuggingFaceTokenSection: View {
    @ObservedObject var store: SpeechModelStore
    @State private var tokenDraft = ""

    var body: some View {
        settingsSection(icon: "key.fill", title: L("Hugging Face"), tint: DS.Accent.amber) {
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
                    SecureField(L("Token (hf_…)"), text: $tokenDraft).textFieldStyle(.roundedBorder)
                    Button(L("Sichern")) {
                        HuggingFaceAccount.save(tokenDraft)
                        tokenDraft = ""
                        store.refresh()
                    }
                    .disabled(!tokenDraft.hasPrefix("hf_"))
                    if HuggingFaceAccount.tokenSource == L("Schlüsselbund") {
                        Button(L("Entfernen"), role: .destructive) {
                            HuggingFaceAccount.delete()
                            store.refresh()
                        }
                    }
                }
                .id("hf-token")
            }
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
            HStack {
                Text(model.title).uiFont(size: 14, weight: .semibold, design: .rounded)
                Spacer()
                if let engine = model.engine, store.isSlow(engine) {
                    Label(L("langsamer als Echtzeit"), systemImage: "tortoise").uiFont(.caption2).foregroundStyle(DS.Accent.amber)
                }
            }
            Text(model.languages.map { $0.rawValue.uppercased() }.joined(separator: " ") + " · " + model.speedNote + " · " + model.sizeNote)
                .uiFont(.caption).foregroundStyle(.secondary)
            Text(model.summary).uiFont(.caption).fixedSize(horizontal: false, vertical: true)
            Text(model.license).uiFont(.caption2).foregroundStyle(.secondary)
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
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
    }

    @ViewBuilder
    private func stateControls(language: SpeechLanguage?) -> some View {
        let state = store.state(model, language: language)
        HStack(spacing: DS.Space.s) {
            switch state {
            case .notInstalled:
                Button(store.isOnThisMac(model, language: language) ? L("Übernehmen (liegt schon auf diesem Mac)") : L("Laden")) {
                    store.install(model, language: language)
                }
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

/// macOS-Stimmen: immer da, bessere Stimmen lädt macOS selbst.
private struct AppleVoicesCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("macOS-Stimmen")).uiFont(size: 14, weight: .semibold, design: .rounded)
            Text(SpeechLanguage.allCases.map { "\($0.rawValue.uppercased()) \(AppleSpeechEngine.voices($0).count)" }.joined(separator: " · "))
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
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
    }
}

