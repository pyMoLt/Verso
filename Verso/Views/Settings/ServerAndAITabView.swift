import SwiftUI

// MARK: - Server & KI

/// Server, Arbeitsweise und Hilfsmodelle. Das Modell und sein Kontextfenster stehen nur am Profil.
struct ServerAndAITabView: View {
    @ObservedObject var viewModel: ChatViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            settingsSection(icon: "bolt.horizontal.circle.fill", title: L("Aktives Profil & Fallback"), tint: DS.Accent.emerald) {
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    SettingsRow(
                        title: L("Aktives Server-Profil"),
                        subtitle: L("Wird für neue Nachrichten, Screenshots und Schnell-Aktionen verwendet."),
                        icon: "checkmark.circle.fill",
                        tint: DS.Accent.emerald
                    ) {
                        SoftDropdownMenu(
                            label: viewModel.activeProfile?.name ?? L("Auswählen"),
                            width: 210
                        ) {
                            ForEach(viewModel.profiles) { profile in
                                Button {
                                    viewModel.activeProfileID = profile.id
                                } label: {
                                    if profile.id == viewModel.activeProfileID {
                                        Label(profile.name, systemImage: "checkmark")
                                    } else {
                                        Text(profile.name)
                                    }
                                }
                            }
                        }
                    }

                    SettingsHairline()

                    SettingsRow(
                        title: L("Fallback bei Nichterreichbarkeit"),
                        subtitle: L("Springt einmalig ein, falls der Hauptserver beim Senden nicht antwortet."),
                        icon: "arrow.triangle.2.circlepath",
                        tint: DS.Accent.amber
                    ) {
                        SoftDropdownMenu(
                            label: viewModel.profiles.first(where: { $0.id == viewModel.fallbackProfileID })?.name ?? L("Kein Fallback"),
                            width: 210
                        ) {
                            Button {
                                viewModel.fallbackProfileID = nil
                            } label: {
                                if viewModel.fallbackProfileID == nil {
                                    Label(L("Kein Fallback"), systemImage: "checkmark")
                                } else {
                                    Text(L("Kein Fallback"))
                                }
                            }
                            Divider()
                            ForEach(viewModel.profiles) { profile in
                                Button {
                                    viewModel.fallbackProfileID = profile.id
                                } label: {
                                    if profile.id == viewModel.fallbackProfileID {
                                        Label(profile.name, systemImage: "checkmark")
                                    } else {
                                        Text(profile.name)
                                    }
                                }
                            }
                        }
                        .settingHelp(L("Ist das aktive Profil nicht erreichbar, wird automatisch einmalig auf dieses Profil ausgewichen – ohne Polling, nur beim tatsächlichen Senden."))
                    }

                    if viewModel.isUsingFallback {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(DS.Accent.amber)
                            Text(L("Aktuell im Fallback-Betrieb"))
                                .uiFont(.caption, weight: .medium)
                                .foregroundStyle(DS.Accent.amber)
                        }
                        .padding(.horizontal, DS.Space.s)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(DS.Accent.amber.opacity(0.12)))
                    }
                }
            }

            settingsSection(
                icon: "server.rack",
                title: L("Server-Profile (\(viewModel.profiles.count))"),
                tint: DS.Accent.blue,
                trailing: {
                    Button(action: addProfile) {
                        HStack(spacing: 5) {
                            Image(systemName: "plus")
                                .uiFont(size: 11, weight: .bold)
                            Text(L("Profil hinzufügen"))
                        }
                    }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.indigo, prominent: true))
                }
            ) {
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    ForEach($viewModel.profiles) { $profile in
                        ProfileEditorRow(
                            profile: $profile,
                            isActive: profile.id == viewModel.activeProfileID,
                            canDelete: viewModel.profiles.count > 1,
                            cachedModels: viewModel.cachedModelsByProfile[profile.id] ?? [],
                            onSelectActive: { viewModel.activeProfileID = profile.id },
                            onDelete: { viewModel.deleteProfile(id: profile.id) },
                            onPing: { await viewModel.diagnoseConnection(profile: profile) },
                            onLoadModels: { await viewModel.loadModelsForProfile(profile) }
                        )
                    }
                }
            }

            AnswerModeSection(viewModel: viewModel)
            HelperModelsSection(viewModel: viewModel)

            if let profile = viewModel.activeProfile {
                GenerationSection(profile: viewModel.binding(for: profile))
                if Self.offersLMStudio(profile) {
                    LMStudioSection(profile: viewModel.binding(for: profile), cachedModels: viewModel.cachedModelsByProfile[profile.id] ?? [])
                }
            }
            advanced
        }
        .task(id: viewModel.activeProfileID) {
            guard let profile = viewModel.activeProfile, (viewModel.cachedModelsByProfile[profile.id] ?? []).isEmpty else { return }
            _ = await viewModel.loadModelsForProfile(profile)
        }
    }

    /// LM Studio lädt Modelle über seine eigene Schnittstelle nach, auch wenn es als OpenAI-kompatibel eingetragen ist.
    static func offersLMStudio(_ profile: EndpointProfile) -> Bool {
        profile.provider == .lmStudioNative || (profile.provider == .openAICompatible && EndpointProfile.looksLikeLoopback(profile.baseURL))
    }

    private var advanced: some View {
        SettingsDisclosureSection(
            title: L("Erweitert (Modell & KI)"),
            subtitle: L("Ältere Screenshots, Bildgröße und Chat-Titel")
        ) {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                SettingsHeading(text: L("Multimodaler Bild-Verlauf"))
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
                SettingsHairline()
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

    private func addProfile() {
        let new = EndpointProfile(name: "Neues Profil", baseURL: "http://127.0.0.1:1234",
                                  model: "local-model", isRemote: false)
        viewModel.addProfile(new, makeActive: false)
    }
}

// MARK: - Generierungs-Parameter und LM Studio

private struct GenerationSection: View {
    @Binding var profile: EndpointProfile

    private var summary: String {
        if profile.serverDefaultsOnly { return L("Nur Server-Standard für „\(profile.name)“") }
        return profile.params == .empty ? L("Alles nach Server-Standard") : L("Eigene Werte für „\(profile.name)“")
    }

    var body: some View {
        SettingsDisclosureSection(title: L("Generierungs-Parameter"), subtitle: summary) {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                SettingsRow(title: L("Nur Server-Standard"),
                            subtitle: L("Verso schickt an diesen Server keine eigenen Modellwerte, auch keine aus „Pro Modell“. Deine Werte bleiben gespeichert.")) {
                    Toggle("", isOn: $profile.serverDefaultsOnly).toggleStyle(.switch).labelsHidden()
                        .accessibilityLabel(L("Nur Server-Standard"))
                }

                VStack(alignment: .leading, spacing: DS.Space.m) {
                    SettingsHairline()

                    let temperature = profile.params.temperature
                    labeledField(L("Temperature (Kreativität vs. Präzision)"), isModified: temperature != nil) {
                        HStack(spacing: DS.Space.m) {
                            Slider(
                                value: Binding(
                                    get: { profile.params.temperature ?? 1 },
                                    set: { profile.params.temperature = $0 }
                                ),
                                in: 0...2,
                                step: 0.05
                            )
                            .tint(temperature == nil ? Color.secondary.opacity(0.4) : DS.Accent.indigo)

                            Text(temperature.map { String(format: "%.2f", $0) } ?? L("Server-Standard"))
                                .uiFont(.caption, weight: .semibold, design: .monospaced)
                                .foregroundStyle(temperature == nil ? Color.secondary : DS.Ink.text(DS.Accent.indigo))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(DS.Surface.control))
                            if temperature != nil {
                                Button { profile.params.temperature = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                                    .buttonStyle(.plain)
                                    .help(L("Zurück zum Server-Standard"))
                                    .accessibilityLabel(L("Zurück zum Server-Standard"))
                            }
                        }
                        .settingHelp(L("Bestimmt die Kreativität/Zufälligkeit.\n• Ideal für Code/Logik: 0.0–0.3\n• Ideal für Erklärungen: 0.6–0.8"))
                    }

                    SettingsHairline()

                    // Sauberes 2-Spalten-Raster für alle numerischen Parameter (gleiche Breite & Höhe)
                    AdaptiveColumns {
                        optionalDoubleField("Top P", value: $profile.params.topP, placeholder: L("Server-Standard (z. B. 0.9)"))
                        optionalIntField("Top K", value: $profile.params.topK, placeholder: L("Server-Standard (z. B. 40)"))
                    }

                    AdaptiveColumns {
                        optionalIntField("Max Tokens", value: $profile.params.maxTokens, placeholder: L("Unbegrenzt / Auto"))
                        optionalIntField("Seed", value: $profile.params.seed, placeholder: L("Zufällig"))
                    }

                    AdaptiveColumns {
                        optionalDoubleField("Presence Penalty", value: $profile.params.presencePenalty, placeholder: L("Server-Standard"))
                        optionalDoubleField("Frequency Penalty", value: $profile.params.frequencyPenalty, placeholder: L("Server-Standard"))
                    }
                }
                .disabled(profile.serverDefaultsOnly)
                .opacity(profile.serverDefaultsOnly ? 0.45 : 1)
                if profile.params != .empty {
                    Button(L("Zurücksetzen")) { profile.params = .empty }
                        .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.amber))
                }
            }
            .settingHelp(L("Diese Parameter steuern die Textgenerierung. Leer lassen nutzt den Server-Default."))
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

private struct LMStudioSection: View {
    @Binding var profile: EndpointProfile
    let cachedModels: [(id: String, contextWindow: Int?)]

    var body: some View {
        SettingsDisclosureSection(title: L("LM Studio Auto-Load / Unload"), subtitle: L("Modelle über LM Studio laden und wieder freigeben")) {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                Text(L("Lädt Modelle bei Bedarf automatisch über die LM Studio API nach. Das Haupt-Modell bleibt aktiv im Speicher; ein separates Hintergrund-Modell wird nach 3 Sekunden Leerlauf wieder entladen."))
                    .uiFont(.caption)
                    .foregroundStyle(.secondary)

                labeledField(L("LM Studio Modell-ID (Haupt-Modell)")) {
                    ModelNameField(
                        text: $profile.lmStudioModelId,
                        placeholder: L("Leer = Modellname oben verwenden"),
                        models: cachedModels,
                        emptyOptionLabel: L("Automatisch (Modellname oben)")
                    )
                }

                if !profile.backgroundJobModel.isEmpty {
                    labeledField(L("LM Studio Modell-ID (Hintergrund-Modell)")) {
                        ModelNameField(
                            text: $profile.backgroundJobModelLMStudioId,
                            placeholder: L("Leer = Hintergrund-Modellname oben"),
                            models: cachedModels,
                            emptyOptionLabel: L("Automatisch (Hintergrund-Modellname)")
                        )
                    }
                }
            }
        }
    }
}

// MARK: - ProfileEditorRow

private struct ProfileEditorRow: View {
    @Binding var profile: EndpointProfile
    let isActive: Bool
    let canDelete: Bool
    let cachedModels: [(id: String, contextWindow: Int?)]
    let onSelectActive: () -> Void
    let onDelete: () -> Void
    let onPing: () async -> ConnectionDiagnosis
    let onLoadModels: () async -> [(id: String, contextWindow: Int?)]

    @State private var pingStatus: String? = nil
    @State private var pingDetail: String? = nil
    @State private var isPinging: Bool = false
    @State private var showProviderHelp: Bool = false
    @State private var showPresets: Bool = false
    @State private var isLoadingModels = false
    @State private var modelLoadError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {

            // 1. Kopfzeile: voll, nur Symbole oder zwei Zeilen, je nach Platz. Nichts bricht mitten im Wort um.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Space.s) {
                    identity(minNameWidth: 90)
                    Spacer(minLength: DS.Space.s)
                    actions(isCompact: false)
                }
                HStack(spacing: DS.Space.s) {
                    identity(minNameWidth: 80)
                    Spacer(minLength: DS.Space.s)
                    actions(isCompact: true)
                }
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    HStack(spacing: DS.Space.s) { identity(minNameWidth: 60); Spacer(minLength: 0) }
                    HStack(spacing: DS.Space.s) { actions(isCompact: true); Spacer(minLength: 0) }
                }
            }

            SettingsHairline()

            // 2. Zeile: Anbieter & API-Key
            AdaptiveColumns(breakpoint: 500) {
                labeledField(L("Anbieter / Protokoll")) {
                    HStack(spacing: 6) {
                        SoftDropdownMenu(
                            label: profile.provider.displayName,
                            icon: profile.provider.systemImage,
                            iconTint: DS.Accent.indigo
                        ) {
                            ForEach(EndpointProvider.allCases, id: \.self) { p in
                                Button {
                                    let oldProvider = profile.provider
                                    profile.provider = p
                                    if oldProvider != p {
                                        let allDefaults = EndpointProvider.allCases.map {
                                            EndpointManager.normalizedBase($0.defaultBaseURL)
                                        }
                                        let normalizedCurrent = EndpointManager.normalizedBase(profile.baseURL)
                                        if allDefaults.contains(normalizedCurrent) || profile.baseURL.isEmpty {
                                            profile.baseURL = p.defaultBaseURL
                                        }
                                    }
                                } label: {
                                    if profile.provider == p {
                                        Label(p.displayName, systemImage: "checkmark")
                                    } else {
                                        Label(p.displayName, systemImage: p.systemImage)
                                    }
                                }
                            }
                        }

                        Button {
                            showProviderHelp.toggle()
                        } label: {
                            Image(systemName: "info.circle")
                                .uiFont(size: 13, weight: .medium)
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 30)
                                .background(
                                    RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                                        .fill(DS.Surface.control)
                                )
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: $showProviderHelp, arrowEdge: .trailing) {
                            ProviderHelpPopover(provider: profile.provider)
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                labeledField(L("API-Schlüssel (optional)")) {
                    SecureField(profile.provider.apiKeyLabel, text: $profile.apiKey)
                        .modifier(SettingsFieldStyle())
                        .settingHelp(L("API-Key. Bei lokalen Modellen (LM Studio, Ollama, oMLX) leer lassen."))
                }
                .frame(maxWidth: .infinity)
            }

            // 3. Zeile: Server-URL & Kontextfenster
            VStack(alignment: .leading, spacing: 4) {
                AdaptiveColumns(trailingWidth: 140) {
                    labeledField(L("Server-URL")) {
                        TextField(profile.provider.defaultBaseURL, text: $profile.baseURL)
                            .modifier(SettingsFieldStyle(monospaced: true))
                            .settingHelp(L("Die Basis-URL deines Servers.\n• LM Studio: http://127.0.0.1:1234\n• Ollama: http://localhost:11434\n• oMLX: http://127.0.0.1:8000\n• OpenAI: https://api.openai.com"))
                    }
                    .frame(maxWidth: .infinity)

                    labeledField(L("Kontext (Tokens)")) {
                        TextField(L("Auto"), value: $profile.contextSizeOverride, format: .number)
                            .modifier(SettingsFieldStyle(monospaced: true))
                            .settingHelp(L("Kontextgröße (Tokens).\n• Ideal: Leer lassen (Auto)\n• Lokale Modelle: Häufig 8192–32768\n• Ollama: Ohne Angabe fordert Verso 16384 an, weil Ollama lange Anfragen sonst still kürzt."))
                    }
                }

                if let url = EndpointManager.chatCompletionsURL(for: profile) {
                    Text(L("Endpunkt: \(url.absoluteString)"))
                        .uiFont(size: 10.5, design: .monospaced)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            // 4. Zeile: Modell-Auswahl (mit Pfeil-Dropdown direkt im selben Feld nach Ping / Abruf!)
            labeledField(L("Modell")) {
                AdaptiveColumns(breakpoint: 300, trailingWidth: 104, alignment: .center) {
                    // Kombiniertes Modell-Eingabefeld + Ausklapp-Menü auf exakt gleicher Höhe
                    HStack(spacing: 6) {
                        Image(systemName: "cpu")
                            .uiFont(size: 11, weight: .medium)
                            .foregroundStyle(DS.Accent.indigo)

                        TextField(L("Modellname"), text: $profile.model)
                            .textFieldStyle(.plain)
                            .uiFont(size: 12.5, design: .monospaced)

                        if !cachedModels.isEmpty {
                            Menu {
                                Section(L("Verfügbare Server-Modelle (\(cachedModels.count))")) {
                                    ForEach(cachedModels, id: \.id) { m in
                                        Button {
                                            profile.model = m.id
                                            if let cw = m.contextWindow {
                                                profile.contextSizeOverride = cw
                                            }
                                        } label: {
                                            HStack {
                                                if profile.model == m.id {
                                                    Image(systemName: "checkmark")
                                                }
                                                if let cw = m.contextWindow {
                                                    Text(L("\(m.id) (\(cw / 1024)k ctx)"))
                                                } else {
                                                    Text(m.id)
                                                }
                                            }
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text("\(cachedModels.count)")
                                        .uiFont(size: 10, weight: .bold, design: .rounded)
                                    Image(systemName: "chevron.down")
                                        .uiFont(size: 10, weight: .bold)
                                }
                                .foregroundStyle(DS.Accent.indigo)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(DS.Accent.indigo.opacity(0.14)))
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                            .help(L("Modell direkt aus der Server-Liste auswählen"))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(minHeight: 30)
                    .background(
                        RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                            .fill(DS.Surface.control)
                    )

                    Button {
                        loadModels()
                    } label: {
                        HStack(spacing: 4) {
                            if isLoadingModels {
                                ProgressView().controlSize(.mini).scaleEffect(0.75)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .uiFont(size: 11, weight: .semibold)
                            }
                            Text(L("Modelle"))
                        }
                    }
                    .buttonStyle(SoftActionButtonStyle())
                    .disabled(isLoadingModels)
                    .help(L("Modell-Liste vom Server aktualisieren"))
                }
            }

            // 5. Zeile: Timeout. Denken an/aus und Budget gehören zum Modell (Einstellungen → Pro Modell).
            AdaptiveColumns(trailingWidth: 140) {
                Text(L("Denken, Denkstärke und Preserve Thinking stellst du unter „Pro Modell“ ein."))
                    .uiFont(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                labeledField(L("Timeout (Sek.)")) {
                    TextField(profile.isRemote ? "300" : "180", value: $profile.requestTimeout, format: .number)
                        .modifier(SettingsFieldStyle(monospaced: true))
                        .settingHelp(L("Sekunden ohne neue Daten, bevor eine Anfrage abbricht. Leer = Standard (lokal 180 s, remote 300 s)."))
                }
            }

            if let err = modelLoadError {
                Label(err, systemImage: "exclamationmark.circle.fill")
                    .uiFont(.caption2)
                    .foregroundStyle(DS.Accent.rose)
            }
            if let pingDetail {
                HStack(spacing: 6) {
                    Image(systemName: (pingStatus?.hasPrefix("OK") == true) ? "checkmark.circle.fill" : "info.circle.fill")
                        .foregroundStyle((pingStatus?.hasPrefix("OK") == true) ? DS.Accent.emerald : DS.Accent.amber)
                    Text(pingDetail)
                        .uiFont(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }
        }
        .padding(DS.Space.m)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous)
                .fill(isActive ? DS.Accent.indigo.opacity(0.05) : DS.Surface.control.opacity(0.45))
        )
    }

    // MARK: Kopfzeile

    @ViewBuilder
    private func identity(minNameWidth: CGFloat) -> some View {
        Button(action: onSelectActive) {
            Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                .uiFont(size: 15, weight: .semibold)
                .foregroundStyle(isActive ? DS.Accent.emerald : .secondary.opacity(0.55))
                .frame(width: 22, height: 22)
        }
        .buttonStyle(.plain)
        .help(isActive ? L("Aktives Profil") : L("Als aktives Profil auswählen"))
        .accessibilityLabel(isActive ? L("Aktives Profil") : L("Als aktives Profil auswählen"))

        TextField(L("Profilname"), text: $profile.name)
            .textFieldStyle(.plain)
            .uiFont(.subheadline, weight: .semibold, design: .rounded)
            .foregroundStyle(DS.Ink.primary)
            .frame(minWidth: minNameWidth)

        if isActive {
            Text(L("AKTIV"))
                .uiFont(size: 9.5, weight: .bold, design: .rounded)
                .foregroundStyle(DS.Accent.emerald)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Capsule().fill(DS.Accent.emerald.opacity(0.14)))
                .lineLimit(1)
                .fixedSize()
        }
    }

    /// Schmal nur Symbole; was sie tun, steht im Tooltip.
    @ViewBuilder
    private func actions(isCompact: Bool) -> some View {
        Group {
            if isCompact {
                Button { profile.isRemote.toggle() } label: { Image(systemName: profile.isRemote ? "globe" : "laptopcomputer").frame(width: 16) }
                    .buttonStyle(SoftActionButtonStyle(tint: profile.isRemote ? DS.Accent.blue : .secondary))
                    .help(profile.isRemote ? L("Remote-Server: längeres Warten, bis die Anfrage abbricht") : L("Server auf diesem Mac oder im selben Netz"))
                    .accessibilityLabel(L("Remote"))
                    .accessibilityAddTraits(profile.isRemote ? .isSelected : [])
            } else {
                Toggle(L("Remote"), isOn: $profile.isRemote)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .uiFont(.caption)
                    .foregroundStyle(.secondary)
            }

            Button {
                showPresets.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .uiFont(size: 10, weight: .semibold)
                    if !isCompact { Text(L("Vorlagen")) }
                }
            }
            .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.indigo))
            .help(L("Vorlagen"))
            .accessibilityLabel(L("Vorlagen"))
            .popover(isPresented: $showPresets, arrowEdge: .bottom) {
                PresetsPopover(profile: $profile)
            }

            // Lädt bei Erfolg gleich die Modell-Liste für das Ausklappmenü.
            Button(action: ping) {
                HStack(spacing: 5) {
                    if isPinging {
                        ProgressView().controlSize(.mini).scaleEffect(0.75)
                    } else {
                        Circle()
                            .fill(pingStatusColor)
                            .frame(width: 6, height: 6)
                    }
                    if isCompact {
                        Image(systemName: "antenna.radiowaves.left.and.right").uiFont(size: 10, weight: .semibold)
                    } else {
                        Text(pingStatus ?? L("Ping"))
                    }
                }
            }
            .buttonStyle(SoftActionButtonStyle(tint: pingButtonTint))
            .disabled(isPinging)
            .help(L("Verbindung prüfen und verfügbare Modelle vom Server laden"))
            .accessibilityLabel(L("Verbindung prüfen"))

            if canDelete {
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .uiFont(size: 12, weight: .medium)
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(DS.Surface.control))
                }
                .buttonStyle(.plain)
                .help(L("Profil löschen"))
                .accessibilityLabel(L("Profil löschen"))
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var pingStatusColor: Color {
        guard let status = pingStatus else { return DS.Accent.emerald }
        return status.hasPrefix("OK") ? DS.Accent.emerald : DS.Accent.rose
    }

    private var pingButtonTint: Color {
        guard let status = pingStatus else { return DS.Ink.primary }
        return status.hasPrefix("OK") ? DS.Accent.emerald : DS.Accent.rose
    }

    private func loadModels() {
        isLoadingModels = true
        modelLoadError = nil
        Task {
            let models = await onLoadModels()
            await MainActor.run {
                isLoadingModels = false
                if models.isEmpty {
                    modelLoadError = L("Keine Modelle vom Server gemeldet.")
                }
            }
        }
    }

    private func ping() {
        isPinging = true
        pingStatus = nil
        modelLoadError = nil
        Task {
            let diagnosis = await onPing()
            await MainActor.run {
                self.isPinging = false
                self.pingStatus = diagnosis.isOK ? "OK ✓" : L("Fehler")
                self.pingDetail = diagnosis.message
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    if self.pingStatus != nil { self.pingStatus = nil }
                }
            }
        }
    }
}

// MARK: - Provider Help Popover

private struct ProviderHelpPopover: View {
    let provider: EndpointProvider

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: provider.systemImage)
                    .foregroundStyle(DS.Accent.indigo)
                    .uiFont(.title3)
                Text(provider.displayName)
                    .uiFont(.headline, design: .rounded)
            }
            SettingsHairline()
            ScrollView {
                Text(provider.helpText)
                    .uiFont(.caption)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(14)
        .frame(width: 340, height: 260)
    }
}

// MARK: - Presets Popover

private struct PresetsPopover: View {
    @Binding var profile: EndpointProfile

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Schnell-Vorlagen"))
                .uiFont(.caption, weight: .semibold, design: .rounded)
                .foregroundStyle(.secondary)
                .padding(.bottom, 2)

            ForEach(EndpointProfile.presets, id: \.name) { preset in
                Button {
                    profile.provider = preset.provider
                    profile.baseURL = preset.baseURL
                    profile.model = preset.model
                    profile.name = preset.name
                    if preset.provider == .omlx {
                        let template = EndpointProfile.looksLikeLoopback(preset.baseURL)
                            ? EndpointProfile.omlxLocal() : EndpointProfile.omlxRemote()
                        profile.params = template.params
                        profile.isRemote = template.isRemote
                    }
                } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(DS.Accent.indigo.opacity(0.12))
                                .frame(width: 24, height: 24)
                            Image(systemName: preset.provider.systemImage)
                                .uiFont(size: 11, weight: .semibold)
                                .foregroundStyle(DS.Accent.indigo)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(preset.name)
                                .uiFont(.caption, weight: .semibold, design: .rounded)
                            Text(preset.baseURL)
                                .uiFont(size: 10.5, design: .monospaced)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(width: 310)
    }
}
