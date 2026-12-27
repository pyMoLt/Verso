import SwiftUI

// MARK: - Stimme wechseln

/// Ausklappmenü der Vorlese-Leiste: erst anhören, dann wählen. Die Hörprobe pausiert das Vorlesen; eine neue Stimme
/// spricht ab dem laufenden Satz weiter.
struct VoicePicker: View {
    let language: SpeechLanguage
    let current: SpeechVoice?
    let choose: (SpeechVoice) -> Void
    let openSettings: () -> Void
    @StateObject private var player = VoiceSamplePlayer()
    @State private var groups: [Group] = []
    @Environment(\.uiScale) private var scale

    private struct Group: Identifiable {
        let engine: SpeechEngineID
        let voices: [SpeechVoice]
        var id: SpeechEngineID { engine }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("Stimme")).uiFont(size: 13.5, weight: .semibold, design: .rounded)
                Spacer(minLength: DS.Space.s)
                Text(language.title)
                    .uiFont(size: 11, weight: .medium, design: .rounded)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(DS.Surface.control))
            }
            .padding(.horizontal, DS.Space.m)
            .padding(.top, DS.Space.m)
            .padding(.bottom, DS.Space.s)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(groups) { group in
                            Text(group.engine.title)
                                .uiFont(size: 11, weight: .semibold, design: .rounded)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, DS.Space.s)
                                .padding(.top, group.id == groups.first?.id ? 0 : DS.Space.s)
                                .padding(.bottom, 2)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(group.voices) { voice in
                                VoiceRow(voice: voice, isSelected: voice.id == current?.id, isPlaying: player.playing == voice.id) {
                                    player.toggle(voice)
                                } choose: {
                                    let isNew = voice.id != current?.id
                                    player.stop(continuesReading: !isNew)
                                    choose(voice)
                                }
                                .id(voice.id)
                            }
                        }
                    }
                    .padding(.horizontal, DS.Space.s)
                    .padding(.bottom, DS.Space.s)
                }
                .frame(height: min(326, listHeight) * max(1, scale))
                .onChange(of: groups.count) { if let current { proxy.scrollTo(current.id, anchor: .center) } }
            }

            if let message = player.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .uiFont(.caption).foregroundStyle(DS.Accent.rose)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, DS.Space.m).padding(.bottom, DS.Space.s)
            }
            Rectangle().fill(DS.Ink.hairline).frame(height: 0.75)
            Button(action: openSettings) {
                HStack(spacing: 6) {
                    Image(systemName: "square.grid.2x2").uiFont(size: 11, weight: .semibold)
                    Text(L("Alle Stimmen und Modelle …")).uiFont(size: 12, weight: .medium, design: .rounded)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(DS.Ink.accent)
                .padding(.horizontal, DS.Space.m)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(width: 270 * max(1, scale))
        // Die Leiste färbt ihren Inhalt in der Akzentfarbe; das Menü hat normale Schriftfarben.
        .foregroundStyle(Color.primary)
        .task {
            await AppleVoiceCache.shared.load()
            // Beste Modelle zuerst, die Stimmen von macOS zuletzt: dieselbe Reihenfolge wie bei der Standardstimme.
            let voices = SpeechEngineHost.shared.voices(language)
            var engines: [SpeechEngineID] = []
            for voice in voices where !engines.contains(voice.engine) { engines.append(voice.engine) }
            groups = engines.map { engine in Group(engine: engine, voices: voices.filter { $0.engine == engine }) }
        }
        .onDisappear { player.stop() }
    }

    private var listHeight: Double {
        groups.isEmpty ? 120 : groups.reduce(10) { $0 + 30 + Double($1.voices.count) * 36 }
    }
}

private struct VoiceRow: View {
    let voice: SpeechVoice
    let isSelected: Bool
    let isPlaying: Bool
    let play: () -> Void
    let choose: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Button(action: play) {
                Image(systemName: isPlaying ? "stop.circle.fill" : "play.circle.fill")
                    .uiFont(size: 20)
                    .foregroundStyle(DS.Ink.accent)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(isPlaying ? L("Hörprobe beenden") : L("Hörprobe"))
            .accessibilityLabel(L("Hörprobe \(voice.displayName)"))

            Button(action: choose) {
                HStack(spacing: 6) {
                    Text(voice.shortName).uiFont(size: 13, weight: isSelected ? .semibold : .medium, design: .rounded).lineLimit(1)
                    if let isFemale = voice.isFemale {
                        Text(isFemale ? L("weiblich") : L("männlich")).uiFont(size: 11).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if isSelected { Image(systemName: "checkmark").uiFont(size: 11, weight: .bold).foregroundStyle(DS.Ink.accent) }
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(voice.displayName)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        .padding(.horizontal, DS.Space.s)
        .frame(minHeight: 34)
        .background(RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
            .fill(isSelected ? DS.Surface.selection : isHovered || isPlaying ? DS.Surface.control : .clear))
        .onHover { isHovered = $0 }
    }
}
