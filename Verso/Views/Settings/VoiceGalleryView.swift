import Combine
import SwiftUI

// MARK: - Stimmen-Galerie

/// Alle Stimmen einer Sprache, auch solche, deren Modell noch nicht geladen ist: anhören, auswählen,
/// fehlende Modelle direkt laden.
struct VoiceGalleryView: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject var store: SpeechModelStore
    @StateObject private var player = VoiceSamplePlayer()
    @Environment(\.uiScale) private var scale

    private enum Scope: String, CaseIterable { case recommended, all }
    private enum Gender: String, CaseIterable { case any, female, male }

    @State private var language: SpeechLanguage = Loc.current == .english ? .en : .de
    @State private var scope: Scope = .recommended
    @State private var engine: SpeechEngineID?
    @State private var gender: Gender = .any
    @State private var onlyReady = false
    @State private var query = ""
    @State private var entries: [VoiceEntry] = []

    private var selected: SpeechVoice? { SpeechEngineHost.shared.voice(for: language, settings: viewModel.readAloudSettings) }
    /// Ausdrücklich gewählte Stimme, auch wenn ihr Modell noch lädt.
    private var chosen: String? { viewModel.readAloudSettings.voices[language.rawValue] }

    private var visible: [VoiceEntry] {
        guard scope == .all else {
            // Die gewählte Stimme steht immer mit in der kurzen Liste.
            let current = chosen ?? selected?.id
            return entries.filter { $0.isRecommended || $0.id == current }
        }
        let words = query.lowercased().split(separator: " ")
        return entries.filter { entry in
            let voice = entry.voice
            let text = "\(voice.displayName) \(voice.engine.title) \(entry.note)".lowercased()
            return (engine == nil || voice.engine == engine)
                && (gender == .any || voice.isFemale == (gender == .female))
                && (!onlyReady || VoiceSamplePlayer.isReady(voice))
                && words.allSatisfy { text.contains($0) }
        }
    }

    var body: some View {
        // Einmal für alle Karten: Die Suche nach der aktuellen Stimme fragt macOS nach seiner ganzen Liste.
        let current = chosen ?? selected?.id
        settingsSection(icon: "person.wave.2.fill", title: L("Stimmen"), tint: DS.Accent.indigo) {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                ViewThatFits(in: .horizontal) {
                    HStack { languagePicker; Spacer(minLength: DS.Space.s); scopePicker }
                    VStack(alignment: .leading, spacing: DS.Space.s) { languagePicker; scopePicker }
                }
                if scope == .all { filters }
                CardGrid(items: visible, minWidth: 220 * max(1, scale), spacing: DS.Space.s) { entry in
                    VoiceCard(entry: entry, state: state(entry.voice), isSelected: current == entry.id,
                              isPlaying: player.playing == entry.id,
                              canPlay: VoiceSamplePlayer.canPlay(entry.voice),
                              play: { player.toggle(entry.voice) }, choose: { choose(entry.voice) })
                }
                if visible.isEmpty {
                    Text(L("Keine Stimme passt zu den Filtern.")).uiFont(.callout).foregroundStyle(.secondary)
                }
                if let message = player.errorMessage {
                    Label(message, systemImage: "exclamationmark.triangle.fill").uiFont(.caption).foregroundStyle(DS.Accent.rose)
                }
                Text(scope == .recommended
                     ? L("Tippe auf eine Karte, um sie für \(language.title) zu nehmen. Fehlt das Modell, lädt Verso es gleich mit.")
                     : L("\(visible.count) von \(entries.count) Stimmen für \(language.title)"))
                    .uiFont(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: language) {
            entries = VoiceCatalog.entries(language)
            await AppleVoiceCache.shared.load()
        }
        .onReceive(NotificationCenter.default.publisher(for: .appleVoicesChanged).receive(on: RunLoop.main)) { _ in
            entries = VoiceCatalog.entries(language)
        }
        .onDisappear { player.stop() }
    }

    private var languagePicker: some View {
        PillPicker(options: SpeechLanguage.allCases, selection: $language, label: \.title, compact: true).fixedSize()
    }

    private var scopePicker: some View {
        PillPicker(options: Scope.allCases, selection: $scope, label: { $0 == .recommended ? L("Empfohlen") : L("Alle Stimmen") }, compact: true).fixedSize()
    }

    private var filters: some View {
        FlowRow {
            SettingsPicker(options: [nil] + SpeechEngineID.allCases.filter { id in entries.contains { $0.voice.engine == id } }.map(Optional.some),
                           selection: $engine, label: { $0?.title ?? L("Alle Modelle") }, width: 150)
                .accessibilityLabel(L("Modell"))
            SettingsPicker(options: [Gender.any, .female, .male], selection: $gender,
                           label: { $0 == .any ? L("Alle") : $0 == .female ? L("Weiblich") : L("Männlich") }, width: 110)
                .accessibilityLabel(L("Stimme"))
            Toggle(L("Nur geladene"), isOn: $onlyReady).toggleStyle(.switch).smallControl()
            TextField(L("Suchen"), text: $query).modifier(SettingsFieldStyle()).frame(width: 140)
        }
    }

    private func pack(_ voice: SpeechVoice) -> (SpeechModelID, SpeechLanguage?)? {
        VoiceCatalog.model(voice.engine).map { ($0, $0.installsPerLanguage ? voice.language : nil) }
    }

    private func state(_ voice: SpeechVoice) -> SpeechModelState {
        pack(voice).map { store.state($0.0, language: $0.1) } ?? .ready
    }

    private func choose(_ voice: SpeechVoice) {
        viewModel.readAloudSettings.voices[voice.language.rawValue] = voice.id
        guard let (model, language) = pack(voice) else { return }
        switch store.state(model, language: language) {
        case .ready, .downloading: break
        case .termsRequired(let repo): NSWorkspace.shared.open(HuggingFaceAccount.modelPageURL(repo)); store.install(model, language: language)
        default: store.install(model, language: language)
        }
    }
}

private struct VoiceCard: View {
    let entry: VoiceEntry
    let state: SpeechModelState
    let isSelected: Bool
    let isPlaying: Bool
    let canPlay: Bool
    let play: () -> Void
    let choose: () -> Void

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Button(action: play) {
                Image(systemName: isPlaying ? "stop.circle.fill" : "play.circle.fill")
                    .uiFont(size: 24)
                    .foregroundStyle(canPlay ? DS.Ink.accent : Color.secondary.opacity(0.35))
            }
            .buttonStyle(.plain)
            .disabled(!canPlay)
            .help(canPlay ? L("Hörprobe") : L("Hörprobe erst nach dem Laden"))
            .accessibilityLabel(L("Hörprobe \(entry.voice.displayName)"))

            Button(action: choose) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: DS.Space.s) {
                        Text(entry.voice.displayName).uiFont(size: 13, weight: .semibold, design: .rounded).lineLimit(1)
                        Spacer(minLength: 0)
                        if isSelected { Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.Ink.accent) }
                    }
                    if !entry.note.isEmpty { Text(entry.note).uiFont(size: 11).foregroundStyle(.secondary).lineLimit(1) }
                    status
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(origin).uiFont(size: 10.5).foregroundStyle(.secondary).lineLimit(1)
                        Text(license).uiFont(size: 10).foregroundStyle(.tertiary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("\(entry.voice.displayName), \(details)"))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(isSelected ? DS.Accent.brand.opacity(0.12) : DS.Surface.chip))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(isSelected ? DS.Accent.brand.opacity(0.6) : .clear, lineWidth: 1.5))
    }

    /// Zum Beispiel „Supertonic 3 · weiblich“.
    private var origin: String {
        [entry.voice.engine.title, entry.voice.isFemale.map { $0 ? L("weiblich") : L("männlich") }].compactMap { $0 }.joined(separator: " · ")
    }
    private var license: String { VoiceCatalog.model(entry.voice.engine)?.license ?? "macOS" }
    private var details: String { [origin, entry.note.isEmpty ? nil : entry.note].compactMap { $0 }.joined(separator: " · ") }

    @ViewBuilder private var status: some View {
        switch state {
        case .ready:
            EmptyView()
        case .notInstalled:
            Label(L("Wird beim Auswählen geladen"), systemImage: "arrow.down.circle")
                .uiFont(size: 10.5).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        case .downloading(let progress, _):
            ProgressView(value: progress).controlSize(.mini)
        case .termsRequired:
            Text(L("Bedingungen auf Hugging Face annehmen")).uiFont(size: 10.5).foregroundStyle(DS.Accent.amber).lineLimit(1)
        case .noToken:
            Text(L("Hugging-Face-Token nötig (unten)")).uiFont(size: 10.5).foregroundStyle(DS.Accent.amber).lineLimit(1)
        case .failed(let message):
            Text(message).uiFont(size: 10.5).foregroundStyle(DS.Accent.rose).lineLimit(1).help(message)
        }
    }
}
