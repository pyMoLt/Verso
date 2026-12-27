import SwiftUI

// MARK: - Erweitert & Daten

struct AdvancedAndDataTabView: View {
    @ObservedObject var viewModel: ChatViewModel
    @State private var showResetConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            PermissionsSection(viewModel: viewModel)
            settingsSection(icon: "wand.and.stars", title: L("Einrichtung")) {
                SettingsRow(title: L("Einrichtung erneut starten"),
                            subtitle: L("Aussehen, Modelle, Funktionen und Berechtigungen Schritt für Schritt. Deine Werte sind schon eingetragen.")) {
                    Button(L("Starten")) { NotificationCenter.default.post(name: .showSetupAssistant, object: nil) }
                        .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
                        .settingHelp(L("Jeder Schritt lässt sich überspringen. Chats, Karten und Themen bleiben unberührt."))
                }
            }
            StorageLocationsSection(viewModel: viewModel)
            WorkspaceStorageSection(viewModel: viewModel)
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

            connection
            SettingsDisclosureSection(title: L("Chats"), subtitle: L("Ruhende Chats ins Archiv legen")) {
                SettingsRow(
                    title: L("Automatisch archivieren"),
                    subtitle: L("Chats ohne Aktivität wandern ins Archiv (Sidebar unten → Archiv) und bleiben dort lesbar."),
                    icon: "clock.arrow.circlepath",
                    tint: DS.Accent.blue
                ) {
                    SettingsPicker(options: [7, 14, 30, 90, 0], selection: $viewModel.autoArchiveDays, label: { $0 == 0 ? L("nie") : L("nach \($0) Tagen") }, width: 150)
                    .settingHelp(L("Wird beim App-Start geprüft. Karteikarten archivierter Chats bleiben in der Wiederholung."))
                }
            }
            SettingsDisclosureSection(title: L("Hintergrundprozesse"), subtitle: L("Titel, Bildbeschreibungen und Bilder aus Dokumenten")) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SettingsRow(
                        title: L("Automatische Chat-Titel (Auto-Labeling)"),
                        subtitle: L("Erstellt nach der ersten Antwort im Hintergrund einen prägnanten Titel."),
                        icon: "tag.fill",
                        tint: DS.Accent.indigo
                    ) {
                        Toggle("", isOn: $viewModel.autoLabelingEnabled)
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }

                    SettingsHairline()

                    SettingsRow(
                        title: L("Bild-zu-Text-Konvertierung im Hintergrund"),
                        subtitle: L("Wandelt ältere Screenshots in Textbeschreibungen um, um KV-Cache zu sparen."),
                        icon: "text.viewfinder",
                        tint: DS.Accent.cyan
                    ) {
                        Toggle("", isOn: $viewModel.autoImageToTextEnabled)
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }

                    SettingsHairline()

                    SettingsRow(
                        title: L("Eingebettete Bilder aus Dokumenten analysieren"),
                        subtitle: L("Beschreibt Folien und Abbildungen aus PDFs/Word/PowerPoint per Vision-Modell."),
                        icon: "doc.viewfinder",
                        tint: DS.Accent.amber
                    ) {
                        Toggle("", isOn: $viewModel.extractImagesFromPDF)
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }

                    if viewModel.extractImagesFromPDF {
                        SettingsRow(
                            title: L("Detailgrad der Bildextraktion"),
                            subtitle: L("Bestimmt die Ausführlichkeit der Bildbeschreibungen."),
                            icon: "slider.horizontal.below.rectangle",
                            tint: DS.Accent.amber
                        ) {
                            SoftDropdownMenu(
                                label: viewModel.imageExtractionDetail,
                                width: 195
                            ) {
                                ForEach([
                                    ("Kurz", "Kurz (Ressourcenschonend)"),
                                    ("Normal", "Normal"),
                                    ("Detailliert", "Detailliert (Mehr Tokens)")
                                ], id: \.0) { tag, title in
                                    Button {
                                        viewModel.imageExtractionDetail = tag
                                    } label: {
                                        if viewModel.imageExtractionDetail == tag {
                                            Label(title, systemImage: "checkmark")
                                        } else {
                                            Text(title)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    SettingsHairline()

                    SettingsRow(
                        title: L("Thinking bei Hintergrund-Jobs deaktivieren"),
                        subtitle: L("Schaltet den internen Denkprozess für Titel & Zusammenfassungen ab (sofern vom Server unterstützt)."),
                        icon: "bolt.fill",
                        tint: DS.Accent.amber
                    ) {
                        Toggle("", isOn: $viewModel.disableThinkingForBackgroundJobs)
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }
                }
            }
            SettingsDisclosureSection(title: L("Kontext-Kompaktierung (/compact)"), subtitle: L("Wann und wie lange Chats zusammengefasst werden")) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SettingsRow(
                        title: L("Kompakt-Vorschlag automatisch einblenden"),
                        subtitle: L("Zeigt einen „Zusammenfassen“-Hinweis, sobald sich das Kontextfenster füllt."),
                        icon: "sparkles.rectangle.stack",
                        tint: DS.Accent.blue
                    ) {
                        Toggle("", isOn: $viewModel.autoCompactSuggestionsEnabled)
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }

                    if viewModel.autoCompactSuggestionsEnabled {
                        HStack(spacing: DS.Space.m) {
                            Text(L("Schwellwert"))
                                .uiFont(.caption)
                                .foregroundStyle(.secondary)
                            Slider(value: $viewModel.autoCompactThreshold, in: 0.5...0.9, step: 0.05)
                                .tint(DS.Ink.accent)
                            Text(Loc.percent(Int(viewModel.autoCompactThreshold * 100)))
                                .uiFont(.caption, weight: .semibold, design: .monospaced)
                                .foregroundStyle(DS.Ink.text(DS.Accent.blue))
                                .lineLimit(1).fixedSize().frame(minWidth: 44, alignment: .trailing)
                        }
                    }

                    SettingsHairline()

                    SettingsRow(
                        title: L("Ziel-Länge der Zusammenfassung"),
                        subtitle: L("Richtwert in Tokens für die komprimierte Gesprächszusammenfassung."),
                        icon: "text.alignleft",
                        tint: DS.Accent.blue
                    ) {
                        HStack(spacing: DS.Space.s) {
                            Text(L("\(Loc.number(viewModel.compactSummaryTokens)) tok"))
                                .uiFont(.caption, weight: .semibold, design: .monospaced)
                                .foregroundStyle(DS.Ink.text(DS.Accent.indigo))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(DS.Surface.control))
                            Stepper("", value: $viewModel.compactSummaryTokens, in: 1_000...16_000, step: 500)
                                .labelsHidden()
                        }
                    }

                    SettingsHairline()

                    SettingsRow(
                        title: L("Letzte Nachrichten wörtlich behalten"),
                        subtitle: L("Anzahl der jüngsten Nachrichten, die unverändert erhalten bleiben."),
                        icon: "bubble.left.and.bubble.right",
                        tint: DS.Accent.blue
                    ) {
                        HStack(spacing: DS.Space.s) {
                            Text("\(viewModel.compactKeepLastMessages)")
                                .uiFont(.caption, weight: .semibold, design: .monospaced)
                                .foregroundStyle(DS.Ink.text(DS.Accent.indigo))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(DS.Surface.control))
                            Stepper("", value: $viewModel.compactKeepLastMessages, in: 0...6)
                                .labelsHidden()
                        }
                    }
                }
            }
            SettingsDisclosureSection(title: L("YouTube-Transkripte"), subtitle: L("Untertitel-Sprache und Länge")) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SettingsRow(
                        title: L("Bevorzugte Untertitel-Sprache"),
                        subtitle: L("Wird beim Importieren von YouTube-Lernvideos vorrangig geladen."),
                        icon: "captions.bubble",
                        tint: DS.Accent.rose
                    ) {
                        SoftDropdownMenu(
                            label: viewModel.youtubeSubtitleLanguage == "de" ? L("Deutsch") : (viewModel.youtubeSubtitleLanguage == "en" ? L("Englisch") : L("Erste verfügbare Spur")),
                            width: 185
                        ) {
                            ForEach([
                                ("de", L("Deutsch")),
                                ("en", L("Englisch")),
                                ("", L("Erste verfügbare Spur"))
                            ], id: \.0) { tag, title in
                                Button {
                                    viewModel.youtubeSubtitleLanguage = tag
                                } label: {
                                    if viewModel.youtubeSubtitleLanguage == tag {
                                        Label(title, systemImage: "checkmark")
                                    } else {
                                        Text(title)
                                    }
                                }
                            }
                        }
                    }

                    SettingsHairline()

                    SettingsRow(
                        title: L("Max. Zeichen pro YouTube-Transkript"),
                        subtitle: L("Schützt das Kontextfenster bei sehr langen Vorlesungsaufzeichnungen."),
                        icon: "character.cursor.ibeam",
                        tint: DS.Accent.rose
                    ) {
                        TextField("30000", value: $viewModel.youtubeTranscriptCharLimit, format: .number)
                            .modifier(SettingsFieldStyle(monospaced: true))
                            .frame(width: 110)
                    }
                }
            }
            SettingsDisclosureSection(
                title: L("Erweitert (Dokumente & Textauswahl)"),
                subtitle: L("Bild-Beschreibungsbudget für Dokumente und Kontextradius für „Text erklären“"),
                icon: "slider.horizontal.3",
                tint: DS.Accent.amber
            ) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SettingsRow(
                        title: L("Dokument-Bild-Budget"),
                        subtitle: L("Maximale Anzahl von Bildern pro Dokument, die per KI-Vision beschrieben werden."),
                        icon: "photo.badge.checkmark",
                        tint: DS.Accent.amber,
                        help: L("Verhindert übermäßige Vision-Aufrufe bei langen Skripten oder Präsentationen mit vielen Folien (0–50 Bilder, Standard 12).")
                    ) {
                        stepperBadge(L("\(viewModel.documentImageBudget) Bilder"), value: $viewModel.documentImageBudget, range: 0...50, step: 2)
                    }

                    SettingsHairline()

                    SettingsRow(
                        title: L("Kontextradius für „Text erklären“"),
                        subtitle: L("Zeichenmenge vor und nach der Textauswahl für präzise Begriffserklärungen."),
                        icon: "character.cursor.ibeam",
                        tint: DS.Accent.indigo,
                        help: L("Bestimmt, wie viel Textumfeld der markierten Textstelle an das Modell für die Erklärung übergeben wird (100–1200 Zeichen, Standard 400 Zeichen).")
                    ) {
                        stepperBadge(L("± \(viewModel.inlineExplainRadius) Zeichen"), value: $viewModel.inlineExplainRadius, range: 100...1200, step: 50)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .confirmationDialog(
            L("Standardwerte wiederherstellen?"),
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

    private var connection: some View {
        SettingsDisclosureSection(title: L("Verbindungswächter"), subtitle: L("Server im Leerlauf prüfen und abgebrochene Antworten wiederholen")) {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SettingsRow(
                        title: L("Verbindungen im Leerlauf prüfen"),
                        subtitle: L("Etwa eine Minute nach dem Start und dann regelmäßig: aktiver Endpunkt, Fallback und Such-Server. Probleme erscheinen als Hinweis im Chat."),
                        icon: "wifi.exclamationmark",
                        tint: DS.Accent.cyan
                    ) {
                        Toggle("", isOn: $viewModel.connectionWatchEnabled)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .settingHelp(L("Nicht während einer Antwort. Ein Fehler wird erst nach einer zweiten Prüfung gemeldet. Weggeklickte Hinweise kommen erst wieder, wenn die Verbindung zwischendurch funktioniert hat."))
                    }
                    if viewModel.connectionWatchEnabled {
                        SettingsHairline()
                        SettingsRow(title: L("Abstand der Prüfungen"), icon: "timer", tint: DS.Accent.cyan) {
                            TuningStepper(viewModel, \.connectionCheckMinutes, "connectionCheckMinutes", unit: "min")
                        }
                        SettingsHairline()
                        SettingsRow(
                            title: L("Mitteilungen von macOS"),
                            subtitle: L("Zusätzlich eine Mitteilung, wenn Verso gerade im Hintergrund ist."),
                            icon: "bell.badge",
                            tint: DS.Accent.cyan
                        ) {
                            Toggle("", isOn: $viewModel.connectionWatchSystemNotices)
                                .toggleStyle(.switch)
                                .labelsHidden()
                        }
                    }
                }
                if viewModel.connectionWatchEnabled {
                    Button(L("Jetzt prüfen")) { Task { await ConnectionWatch.shared.checkNow() } }
                        .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.cyan))
                }
                SettingsHairline()
                SettingsHeading(text: L("Abgebrochene Verbindung"))
                SettingsRow(title: L("Von selbst neu versuchen"),
                            subtitle: L("Bricht die Verbindung ab, bevor Text da ist, fragt Verso so oft erneut."),
                            icon: "arrow.clockwise", tint: DS.Accent.cyan) {
                    TuningStepper(viewModel, \.connectionRetries, "connectionRetries", unit: "×")
                }
            }
        }
    }
}
