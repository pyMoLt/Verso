import SwiftUI

// MARK: - LearningModeTabView
//
// Lernmodus-Auswahl + Custom-Prompts pro Modus.
//
// Der TextEditor arbeitet auf einem lokalen Draft (@State), nicht direkt auf dem
// @Published-Dictionary des ViewModels: Unter macOS ruft TextEditor sein Binding-Set auch während
// des eigenen Layouts auf; ein Schreiben in @Published würde dabei eine endlose Re-Render-Schleife
// auslösen. Der Draft wird nur bei echter Eingabe (onChange mit Wertvergleich) zurückgeschrieben.

struct LearningModeTabView: View {
    @ObservedObject var viewModel: ChatViewModel
    @State private var selectedPromptStyle: LearningStyle = .beginner
    /// Lokaler Text-Puffer des Editors: Kein @Published-Feedback während des Layouts.
    @State private var promptDraft: String = ""
    @State private var reminderDenied = false

    private var reminderTime: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(byAdding: .minute, value: viewModel.reminderMinutes,
                                      to: Calendar.current.startOfDay(for: Date())) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                viewModel.reminderMinutes = (parts.hour ?? 18) * 60 + (parts.minute ?? 0)
            })
    }

    private var reminderToggle: Binding<Bool> {
        Binding(
            get: { viewModel.reminderEnabled },
            set: { on in
                guard on else { viewModel.reminderEnabled = false; return }
                LearningReminder.requestAuthorization { granted in
                    reminderDenied = !granted
                    viewModel.reminderEnabled = granted
                }
            })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            settingsSection(icon: "brain.head.profile", title: L("Aktiver Lernmodus"), tint: DS.Accent.amber) {
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    ForEach(LearningStyle.allCases, id: \.self) { style in
                        let isSelected = viewModel.learningStyle == style
                        Button {
                            viewModel.learningStyle = style
                            selectedPromptStyle = style
                        } label: {
                            HStack(spacing: DS.Space.s) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .uiFont(size: 15, weight: .semibold)
                                    .foregroundStyle(isSelected ? DS.Ink.accent : .secondary.opacity(0.5))
                                Text(L(dynamic: style.rawValue))
                                    .uiFont(.subheadline, weight: isSelected ? .semibold : .regular, design: .rounded)
                                    .foregroundStyle(DS.Ink.primary)
                                Spacer()
                            }
                            .padding(.horizontal, DS.Space.m)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                                    .fill(isSelected ? DS.Surface.selection : DS.Surface.control.opacity(0.55))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            settingsSection(icon: "rectangle.on.rectangle.angled", title: L("Karteikarten"), tint: DS.Accent.indigo) {
                SettingsRow(
                    title: L("Ziel-Behaltensrate"),
                    subtitle: L("Wie sicher du dich bei einer Wiederholung erinnern sollst. Höher = häufiger wiederholen."),
                    icon: "target",
                    tint: DS.Accent.indigo
                ) {
                    HStack(spacing: DS.Space.s) {
                        Slider(value: $viewModel.flashcardRetention, in: 0.80...0.97, step: 0.01)
                            .frame(width: 140)
                        Text("\(Int((viewModel.flashcardRetention * 100).rounded())) %")
                            .uiFont(size: 12, weight: .medium, design: .monospaced)
                            .lineLimit(1).fixedSize().frame(minWidth: 40, alignment: .trailing)
                    }
                    .settingHelp(L("Wiederholungsplanung nach FSRS-5 (wie Anki). 90 % ist der empfohlene Standard; 85 % spart Zeit, 95 % verdoppelt etwa die Wiederholungen."))
                }
                SettingsRow(
                    title: L("Erinnerung ans Lernen"),
                    subtitle: L("Eine Mitteilung zur gewählten Uhrzeit – nur an Tagen, an denen Karten fällig sind."),
                    icon: "bell",
                    tint: DS.Accent.indigo
                ) {
                    HStack(spacing: DS.Space.s) {
                        DatePicker("", selection: reminderTime, displayedComponents: .hourAndMinute)
                            .labelsHidden()
                            .disabled(!viewModel.reminderEnabled)
                        Toggle("", isOn: reminderToggle)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .settingHelp(L("Verso plant die nächsten sieben Tage vor und plant neu, wenn sich deine Karten ändern."))
                }
                if reminderDenied {
                    Text(L("Mitteilungen sind für Verso ausgeschaltet. Erlaube sie in den Systemeinstellungen unter Mitteilungen."))
                        .uiFont(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            settingsSection(icon: "folder", title: L("Themen"), tint: DS.Accent.amber) {
                ForEach(Topic.similarPairs(viewModel.topics) { id in viewModel.sessions(inTopic: id).count }, id: \.from.id) { pair in
                    SettingsRow(
                        title: L("„\(pair.from.name)“ und „\(pair.into.name)“ heißen fast gleich"),
                        subtitle: L("Chats, Karten und Glossar wandern nach „\(pair.into.name)“."),
                        icon: "arrow.triangle.merge",
                        tint: DS.Accent.amber
                    ) {
                        Button(L("Zusammenlegen")) { viewModel.mergeTopic(pair.from.id, into: pair.into.id) }
                            .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.amber))
                    }
                }
                SettingsRow(
                    title: L("Chats automatisch zuordnen"),
                    subtitle: L("Das Modell ordnet neue Chats einem passenden Thema zu oder schlägt ein neues vor."),
                    icon: "folder.badge.gearshape",
                    tint: DS.Accent.amber
                ) {
                    Toggle("", isOn: $viewModel.autoAssignTopics)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .settingHelp(L("Läuft zusammen mit der automatischen Beschriftung. Eine Wahl von Hand bleibt immer stehen."))
                }
                SettingsRow(
                    title: L("Zuletzt genutzte Themen oben"),
                    subtitle: L("So viele Themen zeigt die Seitenleiste automatisch oben. Angepinnte Themen kommen dazu."),
                    icon: "clock.arrow.circlepath",
                    tint: DS.Accent.amber
                ) {
                    stepperBadge("\(viewModel.recentTopicSlots)", value: $viewModel.recentTopicSlots, range: 0...10)
                        .settingHelp(L("0 = nur angepinnte Themen. Anpinnen per Rechtsklick auf ein Thema."))
                }
                SettingsRow(
                    title: L("Nach der Prüfung archivieren"),
                    subtitle: L("Themen mit vergangenem Prüfungsdatum wandern ins Archiv, ihre Karten pausieren."),
                    icon: "archivebox",
                    tint: DS.Accent.amber
                ) {
                    Picker("", selection: $viewModel.topicArchiveAfterExamDays) {
                        Text(L("aus")).tag(0)
                        Text(L("nach 7 Tagen")).tag(7)
                        Text(L("nach 30 Tagen")).tag(30)
                    }
                    .labelsHidden()
                    .frame(width: 150)
                    .settingHelp(L("Wird beim App-Start geprüft. Themen, die du in der letzten Woche benutzt hast, und angepinnte Themen bleiben."))
                }
                SettingsRow(
                    title: L("Themen ohne Aktivität archivieren"),
                    subtitle: L("Ohne Chat, Lernrunde oder Planschritt in dieser Zeit. Vor einer Prüfung nie."),
                    icon: "clock.badge.xmark",
                    tint: DS.Accent.amber
                ) {
                    Picker("", selection: $viewModel.topicArchiveInactiveDays) {
                        Text(L("aus")).tag(0)
                        Text(L("nach 30 Tagen")).tag(30)
                        Text(L("nach 90 Tagen")).tag(90)
                        Text(L("nach 180 Tagen")).tag(180)
                    }
                    .labelsHidden()
                    .frame(width: 150)
                    .settingHelp(L("Unabhängig vom Archivieren einzelner Chats. Angepinnte Themen bleiben immer."))
                }
                SettingsRow(
                    title: L("Glossar im Hintergrund sammeln"),
                    subtitle: L("Nach einigen Antworten sammelt Verso Fachbegriffe des Themas, wenn das Modell frei ist."),
                    icon: "character.book.closed",
                    tint: DS.Accent.amber
                ) {
                    Toggle("", isOn: $viewModel.autoGlossary)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .settingHelp(L("Aus: Das Glossar füllt sich nur über „Aktualisieren“ in der Glossar-Ansicht."))
                }
            }

            settingsSection(icon: "dial.medium", title: L("Schwierigkeit"), tint: DS.Accent.rose) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SettingsRow(
                        title: L("Abfragen im Chat"),
                        subtitle: L(dynamic: viewModel.quizDifficulty.quizGuidance),
                        icon: "questionmark.bubble",
                        tint: DS.Accent.rose,
                        help: L("Gilt für Quizkarten im Chat („teste mich“, /quiz). Mit „/quiz 10 schwer Niere“ lässt sich die Stufe für ein einzelnes Quiz überschreiben.")
                    ) {
                        difficultyMenu(selection: $viewModel.quizDifficulty)
                    }

                    SettingsHairline()

                    SettingsRow(
                        title: L("Karteikarten"),
                        subtitle: L(dynamic: viewModel.flashcardDifficulty.cardGuidance),
                        icon: "rectangle.on.rectangle.angled",
                        tint: DS.Accent.indigo,
                        help: L("Gilt für neu erzeugte Karteikarten („Als Karte merken“ und „Karten erzeugen“). Bestehende Karten bleiben unverändert.")
                    ) {
                        difficultyMenu(selection: $viewModel.flashcardDifficulty)
                    }
                }
            }

            SettingsDisclosureSection(
                title: L("Erweitert (Karteikarten)"),
                subtitle: L("Wiederholung nach Fehlschlägen, Karten je Antwort, Bildkarten und Papierkorb"),
                icon: "slider.horizontal.3",
                tint: DS.Accent.indigo
            ) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SettingsRow(
                        title: L("Wiederholung nach „Nochmal“"),
                        subtitle: L("Zeitabstand, nach dem eine vergessene Karteikarte erneut abgefragt wird."),
                        icon: "arrow.uturn.backward.circle",
                        tint: DS.Accent.rose,
                        help: L("Pause bis zur erneuten Abfrage einer vergessenen Karte in derselben Sitzung (Lapse, 1–60 min, Standard 10 min).")
                    ) {
                        stepperBadge(L("\(viewModel.flashcardAgainDelayMinutes) min"), value: $viewModel.flashcardAgainDelayMinutes, range: 1...60, step: 1)
                    }

                    SettingsHairline()

                    SettingsRow(
                        title: L("Karten pro Antwort („Als Karte merken“)"),
                        subtitle: L("Wie viele Karten das Modell aus einer Erklärung extrahiert."),
                        icon: "rectangle.stack.badge.plus",
                        tint: DS.Accent.indigo,
                        help: L("Obergrenze für generierte Karten bei der Aktion „Als Karte merken“ (1–5 Karten, Standard 3).")
                    ) {
                        stepperBadge("\(viewModel.flashcardCardsPerResponse)", value: $viewModel.flashcardCardsPerResponse, range: 1...5, step: 1)
                    }

                    SettingsHairline()

                    SettingsRow(title: L("Bildkarten je Chat"),
                                subtitle: L("So viele Karten mit Bild legt das Modell von selbst höchstens an."),
                                icon: "photo.on.rectangle", tint: DS.Accent.indigo) {
                        TuningStepper(viewModel, \.imageCardsPerChat, "imageCardsPerChat")
                    }

                    SettingsHairline()

                    SettingsRow(title: L("Gelöschte Karten aufheben"),
                                subtitle: L("So lange liegen sie mit Lernstand im Papierkorb."),
                                icon: "trash", tint: DS.Accent.rose) {
                        TuningStepper(viewModel, \.trashDays, "trashDays", unit: L("Tage"))
                    }
                }
            }

            settingsSection(icon: "text.bubble.fill", title: L("System-Prompts anpassen"), tint: DS.Accent.indigo) {
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    SettingsRow(
                        title: L("Lernmodus-Prompt bearbeiten"),
                        subtitle: L("Wähle den Modus aus, dessen Instruktion unten angepasst werden soll."),
                        icon: selectedPromptStyle.symbol,
                        tint: DS.Accent.indigo
                    ) {
                        SoftDropdownMenu(
                            label: L(dynamic: selectedPromptStyle.rawValue),
                            icon: selectedPromptStyle.symbol,
                            iconTint: DS.Accent.indigo,
                            width: 250
                        ) {
                            ForEach(LearningStyle.allCases, id: \.self) { style in
                                Button {
                                    selectedPromptStyle = style
                                } label: {
                                    if selectedPromptStyle == style {
                                        Label(L(dynamic: style.rawValue), systemImage: "checkmark")
                                    } else {
                                        Label(L(dynamic: style.rawValue), systemImage: style.symbol)
                                    }
                                }
                            }
                        }
                        .settingHelp(L("Bearbeite die Prompts für jeden Lernmodus. Leer lassen = Werkseinstellung."))
                    }

                    TextEditor(text: $promptDraft)
                        .uiFont(.caption, design: .default)
                        .scrollContentBackground(.hidden)
                        .frame(height: 155)
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                                .fill(DS.Surface.control)
                        )

                    HStack {
                        if isCustom {
                            Label(L("Eigener System-Prompt aktiv"), systemImage: "pencil.circle.fill")
                                .uiFont(.caption)
                                .foregroundStyle(DS.Accent.indigo)
                        } else {
                            Label(L("Werkseinstellung aktiv"), systemImage: "checkmark.circle.fill")
                                .uiFont(.caption)
                                .foregroundStyle(DS.Accent.emerald)
                        }
                        Spacer()
                        if isCustom {
                            Button(L("Auf Standard zurücksetzen")) {
                                viewModel.customPrompts.removeValue(forKey: selectedPromptStyle.rawValue)
                                promptDraft = selectedPromptStyle.defaultPrompt
                            }
                            .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.rose))
                        }
                    }
                }
            }
        }
        .onAppear {
            selectedPromptStyle = viewModel.learningStyle
            promptDraft = currentStoredPrompt
        }
        // Modus-Wechsel im Editor: Draft auf den (Custom- oder Werk-)Prompt des Modus umstellen.
        .onChange(of: selectedPromptStyle) { _, _ in
            promptDraft = currentStoredPrompt
        }
        // Echte Eingabe: Draft zurückschreiben – NUR wenn er sich inhaltlich vom gespeicherten
        // Zustand unterscheidet (Guard verhindert auch hier jedes überflüssige @Published-Feuern).
        .onChange(of: promptDraft) { _, draft in
            guard draft != currentStoredPrompt else { return }
            viewModel.customPrompts[selectedPromptStyle.rawValue] = draft
        }
    }

    /// Der aktuell GESPEICHERTE Prompt des gewählten Modus (Custom falls gesetzt, sonst Werk).
    private var currentStoredPrompt: String {
        viewModel.customPrompts[selectedPromptStyle.rawValue] ?? selectedPromptStyle.defaultPrompt
    }

    private var isCustom: Bool {
        !(viewModel.customPrompts[selectedPromptStyle.rawValue] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

private extension LearningModeTabView {
    func difficultyMenu(selection: Binding<StudyDifficulty>) -> some View {
        SoftDropdownMenu(label: selection.wrappedValue.label, icon: "dial.medium", iconTint: DS.Accent.rose, width: 150) {
            ForEach(StudyDifficulty.allCases) { level in
                Button {
                    selection.wrappedValue = level
                } label: {
                    if selection.wrappedValue == level {
                        Label(level.label, systemImage: "checkmark")
                    } else {
                        Text(level.label)
                    }
                }
            }
        }
    }
}
