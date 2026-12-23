import SwiftUI

// MARK: - Transkription

struct TranscriptionSettingsView: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject private var store = SpeechModelStore.shared

    private var active: SpeechModelID? { TranscriptionService.active(preferred: viewModel.transcriptionModel) }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            settingsSection(icon: "square.stack.3d.down.right.fill", title: L("Spracherkenner"), tint: DS.Accent.cyan) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    ForEach(SpeechModelID.transcription) { model in
                        TranscriberCard(model: model, store: store, isActive: active == model) { choose(model) }
                    }
                    Text(L("Alles läuft auf diesem Mac. Modelle, die eine andere App schon geladen hat, übernimmt Verso ohne neuen Download."))
                        .uiFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            settingsSection(icon: "waveform", title: L("Verhalten"), tint: DS.Accent.cyan) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SettingsRow(title: L("Gesprochene Sprache"), subtitle: L("Eine feste Sprache hilft bei kurzen Diktaten."),
                                icon: "globe", tint: DS.Accent.cyan) {
                        Picker("", selection: $viewModel.transcriptionLanguage) {
                            Text(L("Automatisch")).tag(SpeechLanguage?.none)
                            ForEach(SpeechLanguage.allCases) { Text($0.title).tag(SpeechLanguage?.some($0)) }
                        }
                        .labelsHidden()
                        .frame(width: 200)
                    }
                    SettingsHairline()
                    SettingsRow(title: L("Modell entladen"), subtitle: L("Wann der Spracherkenner den Speicher wieder freigibt."),
                                icon: "memorychip", tint: DS.Accent.cyan) {
                        Picker("", selection: $viewModel.transcriptionUnloadPolicy) {
                            Text(L("Nach jeder Nutzung")).tag(ModelUnloadPolicy.afterEach)
                            Text(ModelUnloadPolicy.afterIdle.title).tag(ModelUnloadPolicy.afterIdle)
                            Text(ModelUnloadPolicy.never.title).tag(ModelUnloadPolicy.never)
                        }
                        .labelsHidden()
                        .frame(width: 200)
                    }
                }
            }
            settingsSection(icon: "mic.fill", title: L("So benutzt du es"), tint: DS.Accent.cyan) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    Label(L("Diktat: Mikrofon links in der Eingabe. Klick startet, zweiter Klick schreibt den Text."), systemImage: "mic")
                    Label(L("Datei: Aufnahme über die Büroklammer anhängen oder in den Chat ziehen (m4a, mp3, wav, mp4, mov)."), systemImage: "paperclip")
                    Label(L("Danach stehen Kernpunkte, Zusammenfassung und Karten zum Transkript bereit."), systemImage: "sparkles")
                }
                .uiFont(size: 12.5)
            }
        }
    }

    private func choose(_ model: SpeechModelID) {
        viewModel.transcriptionModel = model
        switch store.state(model) {
        case .ready, .downloading: break
        default: store.install(model)
        }
    }
}

private struct TranscriberCard: View {
    let model: SpeechModelID
    @ObservedObject var store: SpeechModelStore
    let isActive: Bool
    let choose: () -> Void

    var body: some View {
        let state = store.state(model)
        HStack(alignment: .center, spacing: DS.Space.m) {
            Button(action: choose) {
                HStack(spacing: DS.Space.m) {
                    Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                        .uiFont(size: 17).foregroundStyle(isActive ? DS.Ink.accent : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.title).uiFont(size: 13.5, weight: .semibold, design: .rounded)
                        Text(model.summary).uiFont(size: 12).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Text([model.languages.map { $0.rawValue.uppercased() }.joined(separator: " "), model.speedNote, model.sizeNote, model.license].joined(separator: " · "))
                            .uiFont(size: 11).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isActive ? .isSelected : [])
            control(state)
        }
        .padding(DS.Space.m)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(isActive ? DS.Accent.brand.opacity(0.10) : DS.Surface.chip))
    }

    @ViewBuilder private func control(_ state: SpeechModelState) -> some View {
        switch state {
        case .ready:
            Button(L("Löschen"), role: .destructive) { Task { await store.remove(model) } }.smallControl()
        case .downloading(let progress, let step):
            HStack { ProgressView(value: progress).frame(width: 80).help(step); Button(L("Abbrechen")) { store.cancel(model) }.controlSize(.small) }
        case .failed(let message):
            VStack(alignment: .trailing) {
                Text(message).uiFont(.caption2).foregroundStyle(DS.Accent.rose).lineLimit(2).frame(maxWidth: 170).help(message)
                Button(L("Erneut"), action: choose).smallControl()
            }
        case .notInstalled, .termsRequired, .noToken:
            Button(store.isOnThisMac(model) ? L("Übernehmen") : L("Laden"), action: choose)
                .smallControl()
                .help(store.isOnThisMac(model) ? L("Liegt schon auf diesem Mac") : model.sizeNote)
        }
    }
}
