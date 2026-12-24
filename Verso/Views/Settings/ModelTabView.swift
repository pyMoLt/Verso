import SwiftUI

// MARK: - ModelTabView
// Modellname + Generierungs-Parameter für das aktuell aktive Endpunkt-Profil.

struct ModelTabView: View {
    @ObservedObject var viewModel: ChatViewModel
    @State private var isLoadingModels = false
    @State private var loadError: String?

    private var activeIndex: Int? {
        viewModel.profiles.firstIndex(where: { $0.id == viewModel.activeProfileID })
    }

    private var cachedModels: [(id: String, contextWindow: Int?)] {
        guard let idx = activeIndex else { return [] }
        return viewModel.cachedModelsByProfile[viewModel.profiles[idx].id] ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            if let idx = activeIndex {
                let profile = viewModel.profiles[idx]

                settingsSection(
                    icon: "cpu.fill",
                    title: L("Haupt-Modell (\(profile.name))"),
                    tint: DS.Accent.indigo,
                    trailing: {
                        Button {
                            loadModels(for: profile)
                        } label: {
                            HStack(spacing: 4) {
                                if isLoadingModels {
                                    ProgressView().controlSize(.mini).scaleEffect(0.75)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .uiFont(size: 11, weight: .semibold)
                                }
                                Text(L("Modelle abrufen"))
                            }
                        }
                        .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.indigo))
                        .disabled(isLoadingModels)
                    }
                ) {
                    VStack(alignment: .leading, spacing: DS.Space.m) {
                        HStack(alignment: .top, spacing: DS.Space.m) {
                            labeledField(L("Aktives Chat-Modell")) {
                                ModelNameField(
                                    text: $viewModel.profiles[idx].model,
                                    placeholder: "local-model",
                                    models: cachedModels,
                                    onPick: { m in
                                        if let cw = m.contextWindow {
                                            viewModel.profiles[idx].contextSizeOverride = cw
                                        }
                                    }
                                )
                                .settingHelp(L("Modell-Liste vom Server laden (GET /v1/models bzw. /api/v0/models). Sobald ein Server gepingt wurde, steht das Ausklapp-Menü direkt bereit."))
                            }
                            .frame(maxWidth: .infinity)

                            labeledField(L("Kontext-Fenster (Tokens)")) {
                                TextField(L("Auto / 32768"), value: $viewModel.profiles[idx].contextSizeOverride, format: .number)
                                    .modifier(SettingsFieldStyle(monospaced: true))
                                    .settingHelp(L("Erzwingt ein spezifisches Kontextfenster (Token-Limit) für die UI-Anzeige.\n• Ideal: Leer lassen (Auto)\n• Wenn voll: Exakte Größe (z.B. 8192 oder 32768) eintragen.\n• Ollama: Ohne Angabe fordert Verso 16384 an, weil Ollama lange Anfragen sonst still kürzt."))
                            }
                            .frame(width: 170)
                        }

                        if let loadError {
                            Label(loadError, systemImage: "exclamationmark.circle.fill")
                                .uiFont(.caption2)
                                .foregroundStyle(DS.Accent.rose)
                        }
                    }
                }

                AnswerModeSection(viewModel: viewModel)

                HelperModelsSection(viewModel: viewModel)

                // LM Studio-spezifische Felder: nur bei lokalem LM Studio-Endpunkt
                if profile.provider == .lmStudioNative ||
                   (profile.provider == .openAICompatible &&
                    (profile.baseURL.contains("localhost") || profile.baseURL.contains("127.0.0.1"))) {
                    settingsSection(icon: "arrow.up.arrow.down.circle.fill", title: L("LM Studio Auto-Load / Unload"), tint: DS.Accent.cyan) {
                        VStack(alignment: .leading, spacing: DS.Space.m) {
                            Text(L("Lädt Modelle bei Bedarf automatisch über die LM Studio API nach. Das Haupt-Modell bleibt aktiv im Speicher; ein separates Hintergrund-Modell wird nach 3 Sekunden Leerlauf wieder entladen."))
                                .uiFont(.caption)
                                .foregroundStyle(.secondary)

                            labeledField(L("LM Studio Modell-ID (Haupt-Modell)")) {
                                ModelNameField(
                                    text: $viewModel.profiles[idx].lmStudioModelId,
                                    placeholder: L("Leer = Modellname oben verwenden"),
                                    models: cachedModels,
                                    emptyOptionLabel: L("Automatisch (Modellname oben)")
                                )
                            }

                            if !viewModel.profiles[idx].backgroundJobModel.isEmpty {
                                labeledField(L("LM Studio Modell-ID (Hintergrund-Modell)")) {
                                    ModelNameField(
                                        text: $viewModel.profiles[idx].backgroundJobModelLMStudioId,
                                        placeholder: L("Leer = Hintergrund-Modellname oben"),
                                        models: cachedModels,
                                        emptyOptionLabel: L("Automatisch (Hintergrund-Modellname)")
                                    )
                                }
                            }
                        }
                    }
                }

                settingsSection(
                    icon: "slider.horizontal.3",
                    title: L("Generierungs-Parameter"),
                    tint: DS.Accent.amber,
                    trailing: {
                        if viewModel.profiles[idx].params != .empty {
                            Button(L("Zurücksetzen")) {
                                viewModel.profiles[idx].params = .empty
                            }
                            .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.amber))
                        } else {
                            EmptyView()
                        }
                    }
                ) {
                    VStack(alignment: .leading, spacing: DS.Space.m) {
                        SettingsRow(title: L("Nur Server-Standard"),
                                    subtitle: L("Verso schickt an diesen Server keine eigenen Modellwerte, auch keine aus „Pro Modell“. Deine Werte bleiben gespeichert.")) {
                            Toggle("", isOn: $viewModel.profiles[idx].serverDefaultsOnly).toggleStyle(.switch).labelsHidden()
                                .accessibilityLabel(L("Nur Server-Standard"))
                        }

                        VStack(alignment: .leading, spacing: DS.Space.m) {
                            SettingsHairline()

                            let temperature = viewModel.profiles[idx].params.temperature
                            labeledField(L("Temperature (Kreativität vs. Präzision)"), isModified: temperature != nil) {
                                HStack(spacing: DS.Space.m) {
                                    Slider(
                                        value: Binding(
                                            get: { viewModel.profiles[idx].params.temperature ?? 1 },
                                            set: { viewModel.profiles[idx].params.temperature = $0 }
                                        ),
                                        in: 0...2,
                                        step: 0.05
                                    )
                                    .tint(temperature == nil ? Color.secondary.opacity(0.4) : DS.Accent.indigo)

                                    Text(temperature.map { String(format: "%.2f", $0) } ?? L("Server-Standard"))
                                        .uiFont(.caption, weight: .semibold, design: .monospaced)
                                        .foregroundStyle(temperature == nil ? Color.secondary : DS.Accent.indigo)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(DS.Surface.control))
                                    if temperature != nil {
                                        Button { viewModel.profiles[idx].params.temperature = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                                            .buttonStyle(.plain)
                                            .help(L("Zurück zum Server-Standard"))
                                            .accessibilityLabel(L("Zurück zum Server-Standard"))
                                    }
                                }
                                .settingHelp(L("Bestimmt die Kreativität/Zufälligkeit.\n• Ideal für Code/Logik: 0.0 - 0.3\n• Ideal für Erklärungen: 0.6 - 0.8"))
                            }

                            SettingsHairline()

                            // Sauberes 2-Spalten-Raster für alle numerischen Parameter (gleiche Breite & Höhe)
                            HStack(alignment: .top, spacing: DS.Space.m) {
                                optionalDoubleField("Top P", value: $viewModel.profiles[idx].params.topP, placeholder: L("Server-Standard (z.B. 0.9)"))
                                optionalIntField("Top K", value: $viewModel.profiles[idx].params.topK, placeholder: L("Server-Standard (z.B. 40)"))
                            }

                            HStack(alignment: .top, spacing: DS.Space.m) {
                                optionalIntField("Max Tokens", value: $viewModel.profiles[idx].params.maxTokens, placeholder: L("Unbegrenzt / Auto"))
                                optionalIntField("Seed", value: $viewModel.profiles[idx].params.seed, placeholder: L("Zufällig"))
                            }

                            HStack(alignment: .top, spacing: DS.Space.m) {
                                optionalDoubleField("Presence Penalty", value: $viewModel.profiles[idx].params.presencePenalty, placeholder: L("Server-Standard"))
                                optionalDoubleField("Frequency Penalty", value: $viewModel.profiles[idx].params.frequencyPenalty, placeholder: L("Server-Standard"))
                            }
                        }
                        .disabled(viewModel.profiles[idx].serverDefaultsOnly)
                        .opacity(viewModel.profiles[idx].serverDefaultsOnly ? 0.45 : 1)
                    }
                    .settingHelp(L("Diese Parameter steuern die Textgenerierung. Leer lassen nutzt den Server-Default."))
                }
            } else {
                Text(L("Kein aktives Profil ausgewählt – lege eines im Tab „Endpunkte“ an."))
                    .foregroundStyle(.secondary)
            }

            settingsSection(icon: "photo.on.rectangle.angled", title: L("Multimodaler Bild-Verlauf"), tint: DS.Accent.blue) {
                SettingsRow(
                    title: L("Alle Screenshots im Chat erneut mitschicken"),
                    subtitle: L("Standardmäßig wird nur der neueste Screenshot gesendet, um Prompt-Tokens zu sparen."),
                    icon: "photo.stack",
                    tint: DS.Accent.blue
                ) {
                    Toggle("", isOn: $viewModel.keepMultipleImagesInHistory)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .settingHelp(L("Aktivieren, um Rückfragen zu älteren Screenshots im selben Chat zu ermöglichen."))
                }
                SettingsHairline()
                SettingsRow(title: L("Größe erzeugter Bilder fürs Modell"),
                            subtitle: L("Längste Seite von Diagrammen, die das Modell zur Kontrolle ansieht. Kleiner spart Zeit und Tokens."),
                            icon: "photo.badge.checkmark", tint: DS.Accent.blue) {
                    TuningStepper(viewModel, \.modelImageSide, "modelImageSide", step: 100, unit: "px")
                }
            }

            SettingsDisclosureSection(
                title: L("Erweitert (Modell & KI)"),
                subtitle: L("Automatisches Nachschärfen von Chat-Titeln anhand des Verlaufs"),
                icon: "slider.horizontal.3",
                tint: DS.Accent.indigo
            ) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SettingsRow(
                        title: L("Chat-Titel nachschärfen"),
                        subtitle: L("Aktualisiert Titel und Fachgebiet automatisch, sobald mehr Kontext vorliegt."),
                        icon: "character.textbox",
                        tint: DS.Accent.indigo,
                        help: L("Nach wie vielen Nutzerfragen der Chat-Titel und das Fachgebiet anhand des bisherigen Dialogs präzisiert werden (2–10, Standard 3).")
                    ) {
                        stepperBadge(L("nach \(viewModel.titleRefinementTurns) Fragen"), value: $viewModel.titleRefinementTurns, range: 2...10, step: 1)
                    }
                }
            }
        }
        .task(id: viewModel.activeProfileID) {
            if let idx = activeIndex, cachedModels.isEmpty {
                _ = await viewModel.loadModelsForProfile(viewModel.profiles[idx])
            }
        }
    }

    // MARK: - Modell-Liste laden

    private func loadModels(for profile: EndpointProfile) {
        isLoadingModels = true
        loadError = nil
        Task {
            let models = await viewModel.loadModelsForProfile(profile)
            await MainActor.run {
                isLoadingModels = false
                if models.isEmpty {
                    loadError = L("Server hat keine Modelle gemeldet.")
                }
            }
        }
    }

    // MARK: - Optionale Zahlenfelder (leer = nil = Server-Default)

    private func optionalDoubleField(_ label: String, value: Binding<Double?>, placeholder: String) -> some View {
        labeledField(label, isModified: value.wrappedValue != nil) {
            TextField(placeholder, text: Binding<String>(
                get: { value.wrappedValue.map { String($0) } ?? "" },
                set: { newVal in
                    let trimmed = newVal.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
                    value.wrappedValue = trimmed.isEmpty ? nil : Double(trimmed)
                }
            ))
            .modifier(SettingsFieldStyle(monospaced: true))
        }
        .frame(maxWidth: .infinity)
    }

    private func optionalIntField(_ label: String, value: Binding<Int?>, placeholder: String) -> some View {
        labeledField(label, isModified: value.wrappedValue != nil) {
            TextField(placeholder, text: Binding<String>(
                get: { value.wrappedValue.map { String($0) } ?? "" },
                set: { newVal in
                    let trimmed = newVal.trimmingCharacters(in: .whitespaces)
                    value.wrappedValue = trimmed.isEmpty ? nil : Int(trimmed)
                }
            ))
            .modifier(SettingsFieldStyle(monospaced: true))
        }
        .frame(maxWidth: .infinity)
    }
}
