import SwiftUI

/// Einstellungen → Modelle → Modell & KI → „Arbeitsweise“.
struct AnswerModeSection: View {
    @ObservedObject var viewModel: ChatViewModel
    @State private var isChecking = false
    @State private var result: ModelCheck?
    @State private var failure: String?

    var body: some View {
        settingsSection(icon: "wand.and.sparkles", title: L("Arbeitsweise"), tint: DS.Accent.indigo) {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                PillPicker(options: AnswerMode.allCases, selection: $viewModel.defaultAnswerMode, label: \.title, symbol: \.symbol)
                    .accessibilityLabel(L("Arbeitsweise"))
                Text(viewModel.defaultAnswerMode.explanation)
                    .uiFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                SettingsHairline()
                let mode = viewModel.defaultAnswerMode
                SettingsRow(title: L("Denken bei „\(mode.title)“"),
                            subtitle: L("Aus: Das Modell antwortet sofort, macht bei schwierigen Aufgaben aber mehr Fehler. Je Modell lässt es sich unter „Pro Modell“ anders einstellen.")) {
                    Toggle("", isOn: Binding(get: { !viewModel.modesWithoutThinking.contains(mode) }, set: { viewModel.setThinking($0, for: mode) }))
                        .toggleStyle(.switch).labelsHidden().accessibilityLabel(L("Denken bei „\(mode.title)“"))
                }
                SettingsRow(title: L("Denken bei „Text erklären“"),
                            subtitle: L("Aus: Die Erklärung zu markiertem Text erscheint sofort. „Wie Modell“ nimmt die Einstellung des Modells.")) {
                    PillPicker(options: [ThinkingMode.serverDefault, .on, .off], selection: $viewModel.explainThinking,
                               label: { $0 == .serverDefault ? L("Wie Modell") : $0.label }, compact: true)
                        .accessibilityLabel(L("Denken bei „Text erklären“"))
                }
                if let profile = viewModel.activeProfile {
                    let own = ModelSettingsRegistry.shared.settings(for: profile.model).answerMode
                    if let own, own != viewModel.defaultAnswerMode {
                        Label(L("Für „\(profile.model)“ ist „\(own.title)“ eingestellt (Reiter „Pro Modell“)."), systemImage: "info.circle")
                            .uiFont(.caption).foregroundStyle(.secondary)
                    }
                    SettingsHairline()
                    HStack(alignment: .top, spacing: DS.Space.m) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("Modell prüfen")).uiFont(size: 13, weight: .medium, design: .rounded)
                            Text(result?.summary ?? failure ?? L("Drei kurze Anfragen zeigen, ob „\(profile.model)“ mit Werkzeugen umgehen kann. Umgestellt wird nichts von selbst."))
                                .uiFont(.caption).foregroundStyle(failure == nil ? Color.secondary : DS.Accent.rose)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if let result, result.recommendation != viewModel.answerMode(for: profile) {
                            Button(L("Für dieses Modell übernehmen")) { viewModel.setAnswerMode(result.recommendation, forModel: profile.model) }
                                .buttonStyle(SoftActionButtonStyle(prominent: true))
                        }
                        Button { check(profile) } label: {
                            HStack(spacing: 5) {
                                if isChecking { ProgressView().controlSize(.mini) }
                                Text(isChecking ? L("Prüft …") : L("Prüfen"))
                            }
                        }
                        .buttonStyle(SoftActionButtonStyle())
                        .disabled(isChecking || viewModel.isStreaming)
                    }
                }
            }
        }
        .onChange(of: viewModel.activeProfile?.model) { _, _ in result = nil; failure = nil }
    }

    private func check(_ profile: EndpointProfile) {
        isChecking = true
        failure = nil
        Task {
            do { result = try await viewModel.checkModel(profile) } catch {
                failure = L("Prüfung nicht möglich: \(UserFacingError.message(error))")
            }
            isChecking = false
        }
    }
}
