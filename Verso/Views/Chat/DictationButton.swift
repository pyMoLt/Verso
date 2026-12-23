import SwiftUI

/// Mikrofon-Knopf für Textfelder (Eingabe im Chat, Probeklausur): Klick startet, zweiter Klick
/// liefert den erkannten Text.
struct DictationButton: View {
    let model: SpeechModelID?
    var disabled = false
    let onError: (String) -> Void
    let onText: (String) -> Void
    @ObservedObject private var dictation = DictationRecorder.shared

    static func append(_ text: String, to existing: String) -> String {
        existing.isEmpty ? text : existing + (existing.last?.isWhitespace == true ? "" : " ") + text
    }

    var body: some View {
        if dictation.isTranscribing {
            ProgressView().controlSize(.small).frame(width: 28, height: 28)
                .help(L("Diktat wird in Text umgewandelt …"))
        } else if dictation.isRecording {
            Button(action: toggle) {
                Image(systemName: "mic.fill")
                    .uiFont(size: 14, weight: .semibold)
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(DS.Accent.rose))
                    .overlay(Circle().strokeBorder(DS.Accent.rose.opacity(0.5), lineWidth: 2)
                        .scaleEffect(1 + CGFloat(min(dictation.level * 4, 0.5))))
            }
            .buttonStyle(.plain)
            .help(L("Diktat beenden"))
            .accessibilityLabel(L("Diktat beenden"))
        } else {
            ComposerIconButton(systemImage: "mic", help: L("Diktieren (auf dem Gerät)"),
                               accessibilityLabel: L("Diktat starten"), tint: DS.Accent.rose,
                               disabled: disabled, action: toggle)
        }
    }

    private func toggle() {
        Task {
            do {
                if dictation.isRecording {
                    let text = try await dictation.stop()
                    if !text.isEmpty { onText(text) }
                } else {
                    guard TranscriptionService.active(preferred: model) != nil else {
                        onError(TranscriptionService.TranscriptionError.notInstalled.localizedDescription)
                        return
                    }
                    try await dictation.start()
                }
            } catch {
                dictation.cancel()
                onError((error as? LocalizedError)?.errorDescription ?? UserFacingError.reason(error))
            }
        }
    }
}
