import SwiftUI

// MARK: - AppearanceTabView

struct AppearanceTabView: View {
    @ObservedObject var viewModel: ChatViewModel
    @State private var hasStoredPlace = false

    /// Feste Stufen für die Schrift im Chat.
    static let textSizes: [(label: String, scale: Double)] = [
        ("XS", 0.85), ("S", 0.92), ("M", 1.0), ("L", 1.12), ("XL", 1.25), ("XXL", 1.4)
    ]

    static func textSizeBinding(_ viewModel: ChatViewModel) -> Binding<Double> {
        Binding(
            get: {
                let current = viewModel.chatFontSize
                return Self.textSizes.min { abs($0.scale - current) < abs($1.scale - current) }?.scale ?? 1
            },
            set: { viewModel.chatFontSize = $0 }
        )
    }

    private func appearanceBinding<T>(_ keyPath: WritableKeyPath<AppearanceSettings, T>) -> Binding<T> {
        Binding(get: { viewModel.appearance[keyPath: keyPath] },
                set: { viewModel.appearance[keyPath: keyPath] = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            interfaceSection
            settingsSection(icon: "circle.lefthalf.filled", title: L("Anzeige")) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    // Sprache bewusst zweisprachig beschriftet – so findet man sie in jeder Sprache.
                    SettingsRow(title: "Language · Sprache",
                                subtitle: L("Sprache der Oberfläche. Antworten des Modells richten sich nach deiner Frage.")) {
                        PillPicker(options: AppLanguage.allCases, selection: $viewModel.appLanguage, label: \.nativeName)
                    }

                    SettingsHairline()

                    SettingsRow(title: L("Erscheinungsbild"),
                                subtitle: L("System folgt der Hell-/Dunkel-Einstellung deines Macs.")) {
                        PillPicker(options: ["System", "Light", "Dark"], selection: $viewModel.appTheme,
                                   label: { ["System": L("System"), "Light": L("Hell"), "Dark": L("Dunkel")][$0] ?? $0 },
                                   symbol: { ["System": "circle.lefthalf.filled", "Light": "sun.max", "Dark": "moon"][$0] })
                            .settingHelp(L("Wechselt zwischen hellem und dunklem Modus oder folgt dem System."))
                    }

                    SettingsHairline()

                    SettingsRow(title: L("Schriftgröße"),
                                subtitle: L("Für die ganze App: Chat, Eingabe, Seitenleiste und Einstellungen.")) {
                        PillPicker(options: Self.textSizes.map(\.scale), selection: Self.textSizeBinding(viewModel),
                                   label: { scale in Self.textSizes.first { $0.scale == scale }?.label ?? "M" }, compact: true)
                            .settingHelp(L("Formeln und Diagramme wachsen mit. Auch über ⌘+ und ⌘− änderbar."))
                    }
                }
            }

            settingsSection(icon: "paintpalette", title: L("Akzentfarbe")) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    AccentSwatchPicker(selection: appearanceBinding(\.accent))
                        .settingHelp(L("Farbe für Auswahl, Schalter, Knöpfe, deine Nachrichten und das Farbfeld."))
                }
            }
            Text(L("Für Auswahl, Schalter, Knöpfe, deine Nachrichten und das Farbfeld. „Graphit“ mit „Deckend“ und Farbfeld „Aus“ ergibt den schlichten Schwarz-Weiß-Look."))
                .uiFont(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, DS.Space.m)
                .padding(.top, -DS.Space.s)

            settingsSection(icon: "square.on.square", title: L("Flächen")) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SettingsRow(title: L("Glas"), subtitle: viewModel.appearance.glass.help) {
                        PillPicker(options: AppearanceGlass.allCases, selection: appearanceBinding(\.glass),
                                   label: \.displayName)
                            .settingHelp(L("Wie stark Karten, Leisten und Eingabefeld durchscheinen."))
                    }

                    SettingsHairline()

                    SettingsRow(title: L("Farbfeld"), subtitle: L("Die weichen Farben hinter den Fenstern.")) {
                        PillPicker(options: AppearanceBackground.allCases, selection: appearanceBinding(\.background),
                                   label: \.displayName)
                            .settingHelp(L("Farbflecken in der Akzentfarbe hinter dem Inhalt. Sie bewegen sich nicht und kosten im Leerlauf keine Leistung."))
                    }
                }
            }

            SettingsDisclosureSection(title: L("Erweitert (Aussehen)"), subtitle: L("Themenfarbe im Hintergrund und Bewegung")) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SettingsRow(title: L("Farbfeld folgt dem Thema"),
                                subtitle: L("Im Chat und auf der Themenseite tönt sich der Hintergrund leicht in die Farbe des Themas.")) {
                        Toggle("", isOn: $viewModel.colorFieldFollowsTopic)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .settingHelp(L("Farbe hat Bedeutung: Du siehst auf einen Blick, in welchem Thema du gerade bist."))
                    }
                    SettingsHairline()
                    SettingsRow(title: L("Übergänge"),
                                subtitle: L("Farben und Auswahl gleiten ineinander. Ohne Bedienung bewegt sich nichts.")) {
                        PillPicker(options: AppearanceMotion.allCases, selection: appearanceBinding(\.motion),
                                   label: \.displayName)
                            .settingHelp(L("„Reduziert“ schaltet Animationen beim Wechseln, Ein- und Ausklappen ab."))
                    }
                }
            }

            SettingsDisclosureSection(title: L("Fenster & System"), subtitle: L("Im Vordergrund halten, Dock und Menüleiste")) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SettingsRow(
                        title: L("Immer im Vordergrund"),
                        subtitle: L("Das Fenster schwebt über allen anderen Fenstern und auf allen Schreibtischen. Aus: normales Fenster.")
                    ) {
                        Toggle("", isOn: $viewModel.alwaysOnTop)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .settingHelp(L("Praktisch in der Vorlesung neben Folien. Ausgeschaltet verhält sich Verso wie jedes andere Fenster und lässt sich in den Hintergrund legen."))
                    }

                    SettingsHairline()

                    SettingsRow(
                        title: L("Symbol im Dock"),
                        subtitle: L("Ausgeschaltet läuft Verso dezent im Hintergrund; du öffnest es über Menüleiste oder Kurzbefehl.")
                    ) {
                        Toggle("", isOn: Binding(get: { !viewModel.isMenuBarApp }, set: { viewModel.isMenuBarApp = !$0 }))
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .settingHelp(L("Eines von beiden bleibt immer an: Schaltest du das letzte Symbol aus, erscheint dafür das andere."))
                    }

                    SettingsHairline()

                    SettingsRow(
                        title: L("Symbol in der Menüleiste"),
                        subtitle: L("Schnellzugriff oben rechts. Dock oder Menüleiste: Eines bleibt immer an, damit du Verso wiederfindest.")
                    ) {
                        Toggle("", isOn: $viewModel.showMenuBarIcon)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .settingHelp(L("Eines von beiden bleibt immer an: Schaltest du das letzte Symbol aus, erscheint dafür das andere."))
                    }
                }
            }

            menuBarSection

            SettingsDisclosureSection(title: L("Startseite"), subtitle: L("Wie viele Chats und Themen dort stehen")) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SettingsRow(title: L("Letzte Chats auf der Startseite"), subtitle: L("0 blendet die Liste aus.")) {
                        TuningStepper(viewModel, \.startPageChats, "startPageChats")
                    }
                    SettingsHairline()
                    SettingsRow(title: L("Themen auf der Startseite"), subtitle: L("0 blendet die Auswahl aus.")) {
                        TuningStepper(viewModel, \.startPageTopics, "startPageTopics")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Vollständige oder schlichte Oberfläche; schlicht dazu, ob Chats gespeichert werden.
    private var interfaceSection: some View {
        settingsSection(icon: "macwindow.on.rectangle", title: L("Oberfläche")) {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                FlowModeStrip(options: InterfaceMode.allCases, selection: $viewModel.interfaceMode, label: \.title, symbol: { $0.symbol }, explanation: \.explanation)
                    .accessibilityLabel(L("Oberfläche"))
                if viewModel.isSimplified {
                    SettingsHairline()
                    VStack(alignment: .leading, spacing: DS.Space.s) {
                        SettingsHeading(text: L("Neue Chats"))
                        FlowModeStrip(options: SimplifiedChatMode.allCases, selection: $viewModel.simplifiedChatMode, label: \.title, symbol: { $0.symbol }, explanation: \.explanation)
                            .accessibilityLabel(L("Neue Chats"))
                    }
                }
            }
        }
    }

    /// Alles rund um Symbol, Übersicht und Mini-Chat an einer Stelle.
    private var menuBarSection: some View {
        SettingsDisclosureSection(title: L("Übersicht und Mini-Chat"), subtitle: L("Was die Menüleiste zeigt und wo ihre Fenster aufgehen")) {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                if viewModel.showMenuBarIcon {
                    SettingsRow(
                        title: L("Klick auf das Menüleisten-Symbol"),
                        subtitle: L("Rechtsklick öffnet immer das Menü, ⌥‑Klick das Mini-Fenster. Dateien und Bilder kannst du auf das Symbol ziehen.")
                    ) {
                        SettingsPicker(options: MenuBarClick.allCases, selection: $viewModel.menuBarClick, label: \.title, width: 220)
                    }
                    SettingsHairline()
                }
                SettingsRow(title: L("Kacheln der Übersicht"),
                            subtitle: L("Die erste ist hervorgehoben. Was keine Kachel ist, steht als Zeile darunter. Geht auch per Rechtsklick auf eine Kachel.")) {
                    VStack(alignment: .trailing, spacing: 6) {
                        ForEach(0..<3, id: \.self) { index in
                            SettingsPicker(options: OverviewItem.allCases,
                                           selection: Binding(get: { viewModel.tuning.overviewTiles[index] }, set: { viewModel.setOverviewTile($0, at: index) }),
                                           label: \.title, symbol: \.symbol, width: 220)
                            .accessibilityLabel(L("Kachel \(index + 1)"))
                        }
                    }
                }
                SettingsHairline()
                SettingsRow(title: L("Übersicht und Mini-Chat öffnen"),
                            subtitle: viewModel.tuning.panelPlace == .icon ? L("Immer unter dem Symbol in der Menüleiste.")
                                : L("Dort, wohin du sie zuletzt an der Oberkante gezogen hast; anfangs unter dem Symbol.")) {
                    VStack(alignment: .trailing, spacing: 6) {
                        PillPicker(options: PanelPlace.allCases, selection: $viewModel.tuning.panelPlace, label: \.title, compact: true)
                        if viewModel.tuning.panelPlace == .remembered, hasStoredPlace {
                            Button(L("Stelle vergessen")) { MenuBarController.storedPlace = nil; hasStoredPlace = false }
                                .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
                        }
                    }
                }
                SettingsHairline()
                SettingsRow(title: L("Letzte Chats in der Übersicht"), subtitle: L("0 blendet die Liste aus.")) {
                    TuningStepper(viewModel, \.overviewRecentChats, "overviewRecentChats")
                }
                SettingsHairline()
                SettingsRow(title: L("Neuer Chat nach"),
                            subtitle: L("So lange geht eine Frage aus der Menüleiste noch im letzten Chat weiter.")) {
                    TuningStepper(viewModel, \.freshChatMinutes, "freshChatMinutes", step: 5, unit: "min")
                }
                SettingsHairline()
                SettingsRow(title: L("Kurzbefehle"), subtitle: L("Für Übersicht, Mini-Chat, Screenshot, Zwischenablage, Auswahl und Vorlesen, jeder einzeln abschaltbar.")) {
                    Button(L("Festlegen …")) { viewModel.openSettings(tab: SettingsTab.hotkeys.rawValue) }
                        .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
                }
            }
            .onAppear { hasStoredPlace = MenuBarController.storedPlace != nil }
        }
    }
}
