import SwiftUI

/// Einstellungen → System → Daten & Speicher.
struct DataSettingsView: View {
    @ObservedObject var viewModel: ChatViewModel
    @State private var showResetConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            WorkspaceStorageSection(viewModel: viewModel)
            StorageLocationsSection(viewModel: viewModel)

            settingsSection(icon: "arrow.counterclockwise.circle.fill", title: L("Standardwerte"), tint: DS.Accent.rose) {
                SettingsRow(
                    title: L("Standardwerte wiederherstellen"),
                    subtitle: L("Setzt technische Grenzwerte, Timeouts und Budgets zurück. Endpunkte, Modelle samt Sampling, Prompts, Lernstil, Darstellung, Hotkeys, Schalter und Quellen bleiben."),
                    icon: "arrow.counterclockwise",
                    tint: DS.Accent.rose
                ) {
                    Button(L("Zurücksetzen …")) {
                        showResetConfirmation = true
                    }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.rose))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .confirmationDialog(
            "Standardwerte wiederherstellen?",
            isPresented: $showResetConfirmation,
            titleVisibility: .visible
        ) {
            Button(L("Standardwerte wiederherstellen"), role: .destructive) {
                viewModel.resetToDefaults()
            }
            Button(L("Abbrechen"), role: .cancel) {}
        } message: {
            Text(L("Zurückgesetzt werden nur technische Grenzwerte, Timeouts und Budgets (Tools, Recherche, Lernen, Dokumente). Unverändert bleiben Endpunkte, Profile und Modelle samt Sampling-Werten, API-Keys, eigene Prompts, Lernstil, Darstellung, Hotkeys, Ein/Aus-Schalter, Tool-Auswahl, Recherche-Quellen, Domainlisten und Kontakt-E-Mail."))
        }
    }
}
