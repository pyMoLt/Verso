import SwiftUI

// MARK: - Vorlese-Leiste

struct ReaderBar: View {
    @ObservedObject var controller: ReadAloudController
    /// Stimme wechseln; `openSettings` zeigt die ganze Galerie.
    var changeVoice: (SpeechVoice) -> Void = { _ in }
    var openSettings: () -> Void = {}
    @ObservedObject private var place = ReadAloudHighlighter.shared

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Button { controller.skip(by: -10) } label: { Image(systemName: "gobackward.10") }
                .help(L("10 Sekunden zurück"))
                .accessibilityLabel(L("10 Sekunden zurück"))
            Button { controller.togglePause() } label: {
                Group {
                    if controller.state == .preparing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: controller.state == .playing ? "pause.fill" : "play.fill")
                    }
                }
                .frame(width: 18)
            }
            .help(controller.state == .playing ? L("Pause") : L("Weiter"))
            .accessibilityLabel(controller.state == .playing ? L("Pause") : L("Weiter"))
            Button { controller.skip(by: 10) } label: { Image(systemName: "goforward.10") }
                .help(L("10 Sekunden vor"))
                .accessibilityLabel(L("10 Sekunden vor"))

            ReaderProgress(controller: controller, clock: controller.clock, isPreparing: controller.state == .preparing)

            Menu {
                ForEach([0.75, 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { value in
                    Button {
                        controller.speed = value
                    } label: {
                        if abs(controller.speed - value) < 0.01 { Label(Self.speedLabel(value), systemImage: "checkmark") } else { Text(Self.speedLabel(value)) }
                    }
                }
            } label: {
                Text(Self.speedLabel(controller.speed))
                    .uiFont(size: 11.5, weight: .semibold, design: .rounded)
                    .monospacedDigit()
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("Tempo"))

            if !place.isFollowing {
                Button { place.resumeFollowing() } label: { Label(L("Zur Stelle"), systemImage: "arrow.down.to.line").uiFont(size: 11.5, weight: .semibold, design: .rounded) }
                    .help(L("Zum gerade gelesenen Satz scrollen und wieder mitlaufen"))
            }
            voiceMenu

            Button { controller.stop() } label: { Image(systemName: "xmark") }
                .help(L("Vorlesen beenden"))
                .accessibilityLabel(L("Vorlesen beenden"))
        }
        .buttonStyle(.plain)
        .uiFont(size: 13, weight: .semibold)
        .foregroundStyle(DS.Ink.accent)
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, 7)
        .background(Capsule().fill(DS.Surface.pill))
        .overlay(Capsule().strokeBorder(DS.Ink.hairline, lineWidth: 0.75))
        .frame(maxWidth: DS.Layout.contentMaxWidth)
        .padding(.horizontal, DS.Space.l)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Vorlesen"))
    }

    private var voiceMenu: some View {
        let language = controller.currentLanguage
        let current = SpeechEngineHost.shared.voice(for: language, settings: controller.settings)
        return Menu {
            let voices = SpeechEngineHost.shared.voices(language)
            ForEach(SpeechEngineID.allCases) { engine in
                let group = voices.filter { $0.engine == engine }
                if !group.isEmpty {
                    Section(engine.title) {
                        ForEach(group.prefix(24)) { voice in
                            Button { changeVoice(voice) } label: {
                                if voice.id == current?.id { Label(voice.displayName, systemImage: "checkmark") } else { Text(voice.displayName) }
                            }
                        }
                    }
                }
            }
            Divider()
            Button(L("Alle Stimmen und Modelle …"), action: openSettings)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "person.wave.2")
                Text(current?.displayName.components(separatedBy: " (").first ?? "").lineLimit(1)
            }
            .uiFont(size: 11.5, weight: .semibold, design: .rounded)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("Stimme für \(language.title)"))
        .accessibilityLabel(L("Stimme für \(language.title)"))
    }

    static func clock(_ seconds: Double) -> String {
        let value = Int(max(0, seconds).rounded())
        return String(format: "%d:%02d", value / 60, value % 60)
    }

    static func speedLabel(_ value: Double) -> String {
        let text = value == value.rounded() ? String(format: "%.0f", value) : String(format: "%.2f", value).replacingOccurrences(of: "0$", with: "", options: .regularExpression)
        return (Loc.current == .german ? text.replacingOccurrences(of: ".", with: ",") : text) + "×"
    }
}

/// Fortschritt und Zeit. Eigene Ansicht, damit nur sie der Uhr folgt.
private struct ReaderProgress: View {
    let controller: ReadAloudController
    @ObservedObject var clock: ReadAloudClock
    var isPreparing = false
    @State private var dragFraction: Double?

    var body: some View {
        HStack(spacing: DS.Space.s) {
            progress
            Text(isPreparing && clock.prepared > 0 && clock.prepared < 1 ? L("\(Int(clock.prepared * 100)) % erzeugt")
                 : ReaderBar.clock(clock.elapsed) + " / " + ReaderBar.clock(clock.total))
                .uiFont(size: 11, design: .monospaced)
                .foregroundStyle(.secondary)
                .fixedSize()
        }
    }

    /// Fortschritt mit Satzmarken; ziehen oder tippen springt.
    private var progress: some View {
        GeometryReader { proxy in
            let line = controller.timeline
            let total = max(line.total, 0.1)
            let fraction = dragFraction ?? min(1, clock.elapsed / total)
            ZStack(alignment: .leading) {
                Capsule().fill(DS.Ink.hairline).frame(height: 4)
                // Heller Teil: schon erzeugt.
                Capsule().fill(DS.Ink.accent.opacity(0.28)).frame(width: proxy.size.width * min(1, line.start(of: line.readyEnd) / total), height: 4)
                Capsule().fill(DS.Ink.accent).frame(width: proxy.size.width * fraction, height: 4)
                ForEach(1..<max(1, line.count), id: \.self) { index in
                    Rectangle()
                        .fill(Color.primary.opacity(0.25))
                        .frame(width: 1, height: 8)
                        .offset(x: proxy.size.width * line.start(of: index) / total)
                }
                Circle().fill(DS.Ink.accent).frame(width: 10, height: 10)
                    .offset(x: proxy.size.width * fraction - 5)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in dragFraction = min(1, max(0, value.location.x / max(1, proxy.size.width))) }
                .onEnded { value in
                    controller.seek(fraction: min(1, max(0, value.location.x / max(1, proxy.size.width))))
                    dragFraction = nil
                })
        }
        .frame(height: 18)
        .frame(minWidth: 80)
        .accessibilityElement()
        .accessibilityLabel(L("Fortschritt"))
        .accessibilityValue(ReaderBar.clock(clock.elapsed))
    }
}
