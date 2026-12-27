import SwiftUI

/// Einstellungen → Overlay.
struct OverlaySettingsView: View {
    @ObservedObject var viewModel: ChatViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            SimplifiedModeBanner(viewModel: viewModel, text: L("In der schlichten Oberfläche ruht das Overlay. Deine Einstellungen gelten wieder, sobald du zurückschaltest."))
            permissionNote
            settingsSection(icon: "bubble.left.and.text.bubble.right.fill", title: L("Antworten"), tint: DS.Accent.brand) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SettingsRow(title: L("Antworten im Overlay"),
                                subtitle: viewModel.readAloudEnabled ? L("Gesprochen heißt: mit Untertiteln, ab dem ersten fertigen Satz. Lässt sich im Overlay am Lautsprecher umschalten.")
                                    : L("Zum Sprechen muss „Vorlesen“ eingeschaltet sein.")) {
                        PillPicker(options: [false, true], selection: $viewModel.overlaySettings.speaksAnswers, label: { $0 ? L("Gesprochen") : L("Text") }, compact: true)
                            .disabled(!viewModel.readAloudEnabled)
                    }
                    SettingsHairline()
                    toggle(L("Denken"), L("Aus: Die Antwort kommt schneller, bei schwierigen Fragen aber mit mehr Fehlern. Gilt nur für Fragen aus dem Overlay."), \.thinks)
                    SettingsHairline()
                    SettingsRow(title: L("Bild mitschicken"), subtitle: L("Automatisch: bei Formeln, Abbildungen, Zeichnungen und wenn kaum Text zu erkennen ist.")) {
                        PillPicker(options: OverlaySettings.ImageMode.allCases, selection: $viewModel.overlaySettings.image, label: \.title, compact: true)
                    }
                    SettingsHairline()
                    SettingsRow(title: L("„Auswahl erklären“ öffnet"), subtitle: L("Für Text, den du in einer anderen App markiert hast.")) {
                        PillPicker(options: OverlaySettings.ExplainTarget.allCases, selection: $viewModel.overlaySettings.explainTarget, label: \.title, compact: true)
                    }
                }
            }
            settingsSection(icon: "viewfinder", title: L("Rahmen"), tint: DS.Accent.brand) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    toggle(L("An das vorderste Fenster anpassen"), L("Aus: Der Rahmen öffnet dort, wo er zuletzt war."), \.fitsWindow)
                    SettingsHairline()
                    toggle(L("Gelesenen Satz zeigen"), L("Hinterlegt im Dokument den Satz, der gerade vorgelesen wird."), \.showsSentence)
                    SettingsHairline()
                    toggle(L("Kleingedrucktes überspringen"), L("Kopf- und Fußzeilen und Fußnoten nicht vorlesen."), \.skipsSmallPrint)
                    SettingsHairline()
                    toggle(L("Automatisch weiterscrollen"), L("Verso scrollt das Dokument beim Vorlesen selbst. Braucht die Berechtigung „Bedienungshilfen“ und klappt nicht in jeder App."), \.autoScroll)
                }
            }
            SettingsDisclosureSection(title: L("So benutzt du es"), subtitle: L("Öffnen, markieren und Rahmen anpassen")) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    Label(L("Öffnen: \(viewModel.shortcut(.overlay) ?? L("(aus)")) oder Rechtsklick auf das Menüleisten-Symbol."), systemImage: "viewfinder")
                    Label(L("Durchgreifen: im Dokument scrollen und klicken. Markieren: auf einem Standbild malen."), systemImage: "hand.point.up.left")
                    Label(L("Rahmen: an den Griffen ziehen, Doppelklick passt ihn ans Fenster an."), systemImage: "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left")
                    Label(L("In anderen Apps: Text markieren, Rechtsklick, Dienste, „Verso fragen“."), systemImage: "contextualmenu.and.cursorarrow")
                    Label(viewModel.activeProfile?.isRemote == true
                        ? L("Der Text wird auf dem Mac erkannt. Wenn du fragst, gehen Frage, Text und eventuell das Bild an dein entferntes Modell.")
                        : L("Der Text wird auf dem Mac erkannt. Ans Modell geht etwas erst, wenn du fragst."), systemImage: "lock")
                }
                .uiFont(size: 12.5)
            }
        }
    }

    /// Nur wenn etwas fehlt: was, wofür, und der Weg zum einen Ort dafür.
    @ViewBuilder
    private var permissionNote: some View {
        let screen = AppPermissions.screenRecording.isGranted(), access = AppPermissions.accessibility.isGranted()
        if !screen || !access {
            HStack(spacing: DS.Space.m) {
                Image(systemName: "lock.shield").uiFont(size: 16, weight: .medium).foregroundStyle(screen ? Color.secondary : .orange)
                Text(screen ? L("Ohne „Bedienungshilfen“ geht alles außer Autoscroll und den Kurzbefehlen für markierten Text.")
                            : L("Zum Lesen und Markieren fehlt die Berechtigung „Bildschirmaufnahme“."))
                    .uiFont(size: 12.5).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                Button(L("Zu den Berechtigungen")) { viewModel.openSettings(tab: SettingsTab.advancedAndData.rawValue) }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: !screen)).fixedSize()
            }
            .padding(DS.Space.m)
            .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
        }
    }

    private func toggle(_ title: String, _ subtitle: String, _ value: WritableKeyPath<OverlaySettings, Bool>) -> some View {
        SettingsRow(title: title, subtitle: subtitle) {
            Toggle("", isOn: Binding(get: { viewModel.overlaySettings[keyPath: value] }, set: { viewModel.overlaySettings[keyPath: value] = $0 }))
                .toggleStyle(.switch).labelsHidden().accessibilityLabel(title)
        }
    }
}
