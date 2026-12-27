import SwiftUI

// MARK: - ModelsTabView

/// Einstellungen pro Modell: Denken, Denkstärke, Preserve Thinking, Sampling, Kontextfenster und
/// Schalter der Chat-Vorlage. Sie hängen am Modellnamen und gelten über alle Profile und Anbieter.
struct ModelsTabView: View {
    @ObservedObject var viewModel: ChatViewModel
    @State private var selectedModel: String = ""

    /// Alle bekannten Modelle: aus Profilen, Server-Listen und bereits gespeicherten Einstellungen.
    private var knownModels: [String] {
        var names = Set<String>()
        var result: [String] = []
        func add(_ name: String) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, names.insert(ModelSettings.key(for: trimmed)).inserted else { return }
            result.append(trimmed)
        }
        if let active = viewModel.activeProfile?.model { add(active) }
        viewModel.profiles.forEach { add($0.model); add($0.backgroundJobModel) }
        viewModel.cachedModelsByProfile.values.flatMap { $0 }.forEach { add($0.id) }
        viewModel.modelSettings.keys.forEach { add($0) }
        return result
    }

    private var key: String { ModelSettings.key(for: selectedModel) }
    private var current: ModelSettings { viewModel.modelSettings[key] ?? ModelSettings() }
    private var preset: ModelPreset? { ModelPreset.matching(selectedModel) }

    private func update(_ change: (inout ModelSettings) -> Void) {
        var entry = current
        change(&entry)
        viewModel.modelSettings[key] = entry.isEmpty ? nil : entry
    }

    private func binding<T>(_ keyPath: WritableKeyPath<ModelSettings, T>) -> Binding<T> {
        Binding(get: { current[keyPath: keyPath] }, set: { value in update { $0[keyPath: keyPath] = value } })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            modelPicker
            if let profile = viewModel.activeProfile, profile.serverDefaultsOnly {
                Label(L("„\(profile.name)“ nutzt nur den Server-Standard. Denken, Sampling und eigene Parameter von hier gelten dort nicht (Server & KI → Generierungs-Parameter)."),
                      systemImage: "info.circle")
                    .uiFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, DS.Space.m)
            }
            if !selectedModel.isEmpty {
                thinkingSection
                behaviourSection
                samplingSection
                templateSection
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            if selectedModel.isEmpty { selectedModel = viewModel.activeProfile?.model ?? knownModels.first ?? "" }
        }
    }

    // MARK: Modell

    private var modelPicker: some View {
        settingsSection(icon: "cube", title: L("Modell")) {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                SettingsRow(title: L("Modell"),
                            subtitle: L("Einstellungen gelten für dieses Modell – über alle Profile und Anbieter hinweg.")) {
                    SoftDropdownMenu(label: selectedModel.isEmpty ? L("Modell wählen") : selectedModel) {
                        ForEach(knownModels, id: \.self) { model in
                            Button {
                                selectedModel = model
                            } label: {
                                let configured = viewModel.modelSettings[ModelSettings.key(for: model)] != nil
                                if ModelSettings.key(for: model) == key {
                                    Label(model, systemImage: "checkmark")
                                } else if configured {
                                    Label(model, systemImage: "slider.horizontal.3")
                                } else {
                                    Text(model)
                                }
                            }
                        }
                    }
                    .frame(minWidth: 160, idealWidth: 280, maxWidth: 280)
                }

                if let preset {
                    SettingsHairline()
                    VStack(alignment: .leading, spacing: 4) {
                        Label(L("Erkannt: \(preset.name)"), systemImage: "sparkles")
                            .uiFont(size: 12.5, weight: .semibold, design: .rounded)
                            .foregroundStyle(DS.Ink.accent)
                        Text(preset.summary)
                            .uiFont(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                SettingsHairline()
                HStack(spacing: DS.Space.s) {
                    if let preset, !preset.recommended.isEmpty {
                        Button(L("Empfohlene Werte übernehmen")) {
                            update { entry in
                                let r = preset.recommended
                                entry.temperature = r.temperature ?? entry.temperature
                                entry.topP = r.topP ?? entry.topP
                                entry.topK = r.topK ?? entry.topK
                                entry.minP = r.minP ?? entry.minP
                            }
                        }
                        .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
                        .help(L("Sampling-Werte, die der Hersteller für dieses Modell empfiehlt"))
                    }
                    Spacer()
                    Button(L("Zurücksetzen")) { viewModel.modelSettings[key] = nil }
                        .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.rose))
                        .disabled(current.isEmpty)
                        .help(L("Alle Einstellungen dieses Modells entfernen – dann gelten Profil und Server-Standard"))
                }
            }
        }
    }

    // MARK: Denken

    private var thinkingSection: some View {
        settingsSection(icon: "brain.head.profile", title: L("Denken")) {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                SettingsRow(title: L("Denken (Thinking)"),
                            subtitle: L("„Standard“: wie bei der Arbeitsweise eingestellt, sonst entscheidet der Server. An und Aus gelten für dieses Modell immer.")) {
                    PillPicker(options: [ThinkingMode.serverDefault, .on, .off],
                               selection: Binding(get: { current.thinking ?? .serverDefault },
                                                  set: { mode in update { $0.thinking = mode == .serverDefault ? nil : mode } }),
                               label: { mode in
                                   switch mode {
                                   case .serverDefault: return L("Standard")
                                   case .on: return L("An")
                                   case .off: return L("Aus")
                                   }
                               }, compact: true)
                }

                if current.thinking == .on {
                    SettingsHairline()
                    SettingsRow(title: L("Denk-Budget"), subtitle: L("Maximale Denk-Tokens (leer = unbegrenzt). Empfehlung: 2.000–4.000.")) {
                        OptionalNumberField(placeholder: L("unbegrenzt"), value: binding(\.thinkingBudget))
                    }
                }

                SettingsHairline()
                SettingsRow(title: L("Denkstärke"),
                            subtitle: preset?.effortLevels.isEmpty == false
                                ? L("„reasoning_effort“: wie gründlich das Modell nachdenkt.")
                                : L("„reasoning_effort“ – nur für Modelle, die Stufen kennen (z. B. low, medium, high). Leer = nicht senden.")) {
                    if let levels = preset?.effortLevels, !levels.isEmpty {
                        PillPicker(options: [""] + levels,
                                   selection: Binding(get: { current.reasoningEffort ?? "" },
                                                      set: { value in update { $0.reasoningEffort = value.isEmpty ? nil : value } }),
                                   label: { $0.isEmpty ? L("Standard") : $0 }, compact: true)
                    } else {
                        TextField(L("z. B. medium"), text: Binding(get: { current.reasoningEffort ?? "" },
                                                                 set: { value in update { $0.reasoningEffort = value.isEmpty ? nil : value } }))
                            .modifier(SettingsFieldStyle(monospaced: true))
                            .frame(width: 140)
                    }
                }

                SettingsHairline()
                SettingsRow(title: L("Gedankengang an das Modell zurückgeben"),
                            subtitle: L("Preserve Thinking: Das Thinking früherer Antworten geht unverändert mit. Hilft bei Folgefragen und Tool-Runden und nutzt den Cache des Servers."),
                            help: L("Sendet das Thinking früherer Antworten als „reasoning_content“ mit. Ob es im Verlauf bleibt, entscheidet die Chat-Vorlage des Modells (Qwen 3.6 über oMLX: ja). Modelle ohne diese Funktion ignorieren das Feld. Kostet etwas mehr Kontext; die Anzeige in der App ist davon unabhängig.")) {
                    Toggle("", isOn: Binding(get: { current.preserveThinking ?? true },
                                             set: { on in update { $0.preserveThinking = on ? nil : false } }))
                        .toggleStyle(.switch)
                        .labelsHidden()
                }

                if preset?.supportsVerification == true {
                    SettingsHairline()
                    SettingsRow(title: L("Verification-Modus"),
                                subtitle: L("Selbstprüfung im Gedankengang: Das Modell prüft zwischendurch, was belegt ist und was nicht, und korrigiert seinen Weg. Etwas längeres Denken."),
                                help: L("Sage-A1.5: chat_template_kwargs.verification = true. Die Vorlage hängt dann „Verification protocol: enabled“ an den System-Prompt.")) {
                        Toggle("", isOn: Binding(get: { current.verification ?? false },
                                                 set: { on in update { $0.verification = on ? true : nil } }))
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }
                }
            }
        }
    }

    // MARK: Antwort & Bilder

    private var behaviourSection: some View {
        settingsSection(icon: "waveform", title: L("Antwort & Bilder")) {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                SettingsRow(title: L("Arbeitsweise"),
                            subtitle: (current.answerMode ?? viewModel.defaultAnswerMode).explanation) {
                    PillPicker(options: [AnswerMode?.none] + AnswerMode.allCases.map { $0 },
                               selection: Binding(get: { current.answerMode }, set: { value in update { $0.answerMode = value } }),
                               label: { $0?.title ?? L("Wie allgemein") }, compact: true)
                }
                SettingsHairline()
                SettingsRow(title: L("Bilder an das Modell senden (Vision)"),
                            subtitle: L("Aus für Modelle ohne Bildeingabe: Screenshots gehen dann als Textbeschreibung mit, sobald eine vorliegt.")) {
                    Toggle("", isOn: Binding(get: { current.vision ?? true },
                                             set: { on in update { $0.vision = on ? nil : false } }))
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
            }
        }
    }

    // MARK: Sampling

    private var samplingSection: some View {
        SettingsDisclosureSection(title: L("Sampling & Kontext"), subtitle: L("Streamen, Temperatur, Auswahl der Wörter und Kontextfenster")) {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                SettingsRow(title: L("Antworten streamen"),
                            subtitle: L("Text erscheint, während das Modell schreibt. Aus: Die Antwort kommt am Stück – nur nötig, wenn ein Server beim Streamen Probleme macht.")) {
                    Toggle("", isOn: Binding(get: { current.streaming ?? true },
                                             set: { on in update { $0.streaming = on ? nil : false } }))
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                SettingsHairline()
                Text(L("Leere Felder: Es gilt der Wert des Profils bzw. der Standard des Servers."))
                    .uiFont(.caption)
                    .foregroundStyle(.secondary)
                // Schmal zwei Spalten statt drei.
                ViewThatFits(in: .horizontal) {
                    samplingGrid(columns: 3).frame(minWidth: 480)
                    samplingGrid(columns: 2).frame(minWidth: 280)
                    samplingGrid(columns: 1)
                }
            }
        }
    }

    private func samplingGrid(columns: Int) -> some View {
        let cells: [AnyView] = [
            AnyView(numberCell("temperature", binding(\.temperature))), AnyView(numberCell("top_p", binding(\.topP))), AnyView(numberCell("top_k", binding(\.topK))),
            AnyView(numberCell("min_p", binding(\.minP))), AnyView(numberCell("presence_penalty", binding(\.presencePenalty))), AnyView(numberCell("repetition_penalty", binding(\.repetitionPenalty))),
            AnyView(numberCell("max_tokens", binding(\.maxTokens))), AnyView(numberCell(L("Kontextfenster (Tokens)"), binding(\.contextWindow))),
        ]
        return Grid(alignment: .leading, horizontalSpacing: DS.Space.m, verticalSpacing: DS.Space.s) {
            ForEach(Array(stride(from: 0, to: cells.count, by: columns)), id: \.self) { start in
                GridRow { ForEach(start..<min(cells.count, start + columns), id: \.self) { cells[$0] } }
            }
        }
    }

    private func numberCell<T: LosslessStringConvertible>(_ label: String, _ value: Binding<T?>) -> some View {
        labeledField(label, isModified: value.wrappedValue != nil) {
            OptionalNumberField(placeholder: L("Profil/Server"), value: value)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Zusatzparameter

    private var templateSection: some View {
        SettingsDisclosureSection(title: L("Erweitert (eigene Parameter)"),
                                  subtitle: L("Für neue Modelle und Server mit Sonderschaltern"),
                                  icon: "curlybraces") {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                ParameterEditor(title: L("Schalter der Chat-Vorlage"), note: L("Gehen als „chat_template_kwargs“ an die Vorlage des Modells."),
                                example: L("Name, z. B. enable_thinking"), values: binding(\.templateKwargs))
                SettingsHairline()
                ParameterEditor(title: L("Felder der Anfrage"), note: L("Stehen neben „temperature“ und „top_p“ direkt in der Anfrage an den Server."),
                                example: L("Name, z. B. typical_p"), values: binding(\.extraParameters))
                Text(L("„true“, „false“, Zahlen, Listen und Objekte werden als JSON gesendet. Lehnt ein Server die Anfrage ab, fragt Verso einmal ohne Zusatzwerte nach."))
                    .uiFont(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func binding(_ keyPath: WritableKeyPath<ModelSettings, [String: String]>) -> Binding<[String: String]> {
        Binding(get: { current[keyPath: keyPath] }, set: { value in update { $0[keyPath: keyPath] = value } })
    }
}

/// Liste aus Name und Wert zum Ergänzen und Entfernen.
private struct ParameterEditor: View {
    let title: String, note: String, example: String
    @Binding var values: [String: String]
    @State private var newName = ""
    @State private var newValue = ""

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text(title).uiFont(size: 13, weight: .medium, design: .rounded)
            Text(note).uiFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(values.keys.sorted(), id: \.self) { name in
                HStack {
                    Text(name).uiFont(size: 12.5, design: .monospaced)
                    Text("=").foregroundStyle(.tertiary)
                    Text(values[name] ?? "").uiFont(size: 12.5, design: .monospaced)
                    Spacer()
                    Button { values[name] = nil } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("Schalter \(name) entfernen"))
                }
            }
            AdaptiveColumns(breakpoint: 420, trailingWidth: 104, alignment: .center) {
                TextField(example, text: $newName)
                    .modifier(SettingsFieldStyle(monospaced: true))
                TextField(L("Wert, z. B. true"), text: $newValue)
                    .modifier(SettingsFieldStyle(monospaced: true))
                Button(L("Hinzufügen")) {
                    let name = newName.trimmingCharacters(in: .whitespaces)
                    guard !name.isEmpty else { return }
                    values[name] = newValue.trimmingCharacters(in: .whitespaces)
                    newName = ""; newValue = ""
                }
                .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}

/// Zahlenfeld mit „leer = nicht gesetzt“ (Komma oder Punkt als Dezimaltrenner).
struct OptionalNumberField<T: LosslessStringConvertible>: View {
    let placeholder: String
    @Binding var value: T?

    var body: some View {
        TextField(placeholder, text: Binding<String>(
            get: { value.map { String(describing: $0) } ?? "" },
            set: { text in
                let trimmed = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
                value = trimmed.isEmpty ? nil : T(trimmed)
            }))
            .modifier(SettingsFieldStyle(monospaced: true))
            .frame(minWidth: 90)
    }
}
