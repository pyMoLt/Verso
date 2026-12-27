import SwiftUI

// MARK: - Einrichtung
//
// Erscheint einmal beim ersten Start, auch nach der Übernahme aus LernAssist, und jederzeit wieder
// über Einstellungen → Allgemein. Jeder Schritt lässt sich überspringen.

struct SetupAssistantView: View {
    @StateObject private var setup: SetupAssistantModel
    @ObservedObject private var viewModel: ChatViewModel
    @ObservedObject private var speech = SpeechModelStore.shared
    @State private var voiceLanguage: SpeechLanguage
    var onClose: (_ openSettings: Bool) -> Void

    static let size = NSSize(width: 680, height: 640)

    init(viewModel: ChatViewModel, onClose: @escaping (_ openSettings: Bool) -> Void) {
        self.init(setup: SetupAssistantModel(viewModel: viewModel), onClose: onClose)
    }

    init(setup: @autoclosure @escaping () -> SetupAssistantModel, onClose: @escaping (_ openSettings: Bool) -> Void) {
        let model = setup()
        _setup = StateObject(wrappedValue: model)
        _viewModel = ObservedObject(wrappedValue: model.viewModel)
        _voiceLanguage = State(initialValue: model.viewModel.appLanguage == .german ? .de : .en)
        self.onClose = onClose
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                Group {
                    switch setup.step {
                    case .welcome: welcomeStep
                    case .appearance: appearanceStep
                    case .models: modelsStep
                    case .features: featuresStep
                    case .research: researchStep
                    case .python: pythonStep
                    case .voices: voicesStep
                    case .permissions: permissionsStep
                    case .done: doneStep
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.horizontal, DS.Space.xl)
                .padding(.vertical, DS.Space.l)
            }
            .scrollBounceBehavior(.basedOnSize)
            .id(setup.step)
            Divider().opacity(0.5)
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(DS.Surface.canvas)
        .appAppearance(viewModel.appearance, language: viewModel.appLanguage, scale: viewModel.chatFontSize)
    }

    // MARK: Rahmen

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                ForEach(setup.steps) { item in
                    Capsule()
                        .fill(item.rawValue <= setup.step.rawValue ? DS.Ink.accent : DS.Surface.chipHover)
                        .frame(height: 4)
                }
            }
            Text(L("Schritt \(setup.stepNumber) von \(setup.steps.count)") + " · " + setup.step.title)
                .uiFont(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, DS.Space.xl)
        .padding(.top, DS.Space.l)
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        HStack(spacing: DS.Space.s) {
            if setup.step != .welcome {
                Button(L("Zurück")) { withAnimation(.snappy) { setup.back() } }.buttonStyle(SoftActionButtonStyle())
            }
            Spacer()
            switch setup.step {
            case .welcome:
                Button(L("Später einrichten")) { onClose(false) }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .padding(.trailing, DS.Space.s)
                primary(L("Los")) { withAnimation(.snappy) { setup.confirm() } }
            case .done:
                Button(L("Einstellungen öffnen")) { setup.finish(); onClose(true) }.buttonStyle(SoftActionButtonStyle())
                primary(L("Los geht’s")) { setup.finish(); onClose(false) }
            default:
                Button(L("Überspringen")) { withAnimation(.snappy) { setup.skip() } }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .padding(.trailing, DS.Space.s)
                primary(L("Weiter")) { withAnimation(.snappy) { setup.confirm() } }.disabled(!setup.canConfirm)
            }
        }
        .padding(DS.Space.l)
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
            .keyboardShortcut(.defaultAction)
    }

    private func intro(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).uiFont(.title2, weight: .semibold, design: .rounded).accessibilityAddTraits(.isHeader)
            Text(detail).uiFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, DS.Space.xs)
    }

    private func labeled(_ label: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: DS.Space.m) {
            Text(label).uiFont(.callout).frame(width: 120, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }

    private func field(_ prompt: String, text: Binding<String>) -> some View {
        TextField(prompt, text: text).textFieldStyle(.plain).modifier(SettingsFieldStyle())
    }

    private func result(_ text: String, ok: Bool) -> some View {
        Label(text, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .uiFont(.caption)
            .foregroundStyle(ok ? DS.Accent.emerald : DS.Accent.amber)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: 1 Willkommen

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            HStack(spacing: DS.Space.l) {
                VersoBrandIcon(size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Willkommen bei Verso")).uiFont(.title, weight: .semibold, design: .rounded)
                    Text(welcomeDetail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let counts = takenOver {
                HStack(spacing: DS.Space.m) {
                    countTile("bubble.left.and.bubble.right", counts.chats, L("Chats"))
                    countTile("rectangle.on.rectangle.angled", counts.cards, L("Karten"))
                    countTile("folder", counts.topics, L("Themen"))
                }
            }
            VStack(alignment: .leading, spacing: DS.Space.s) {
                welcomeRow("paintpalette", L("Aussehen, Modelle und Funktionen in wenigen Minuten"))
                welcomeRow("arrow.right.circle", L("Jeder Schritt lässt sich überspringen; dann bleibt alles, wie es ist"))
                welcomeRow("gearshape", L("Alles lässt sich später in den Einstellungen ändern"))
            }
        }
    }

    private var takenOver: (chats: Int, cards: Int, topics: Int)? {
        switch setup.origin {
        case .new: nil
        case .migrated(let chats, let cards, let topics), .existing(let chats, let cards, let topics): (chats, cards, topics)
        }
    }

    private var welcomeDetail: String {
        switch setup.origin {
        case .new: L("Fragen stellen, verstehen, üben – mit Modellen, die du selbst betreibst.")
        case .migrated: L("Aus LernAssist übernommen, samt Einstellungen. Deine Werte sind in jedem Schritt schon eingetragen.")
        case .existing: L("Deine Daten und Einstellungen bleiben. Deine Werte sind in jedem Schritt schon eingetragen.")
        }
    }

    private func countTile(_ icon: String, _ count: Int, _ title: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Image(systemName: icon).foregroundStyle(DS.Ink.accent).frame(height: 18)
            Text(count, format: .number).uiFont(size: 24, weight: .semibold, design: .rounded).monospacedDigit()
            Text(title).uiFont(.caption).foregroundStyle(.secondary)
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous).fill(DS.Surface.chip))
        .accessibilityElement(children: .combine)
    }

    private func welcomeRow(_ icon: String, _ text: String) -> some View {
        Label { Text(text) } icon: { Image(systemName: icon).foregroundStyle(DS.Ink.accent).frame(width: 22) }
            .uiFont(.callout)
    }

    // MARK: 2 Aussehen

    private var appearanceStep: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            intro(L("Aussehen"), L("Änderungen siehst du sofort, hier und im Hauptfenster."))
            AppLookPreview(appearance: viewModel.appearance, fontScale: viewModel.chatFontSize, followsTopic: viewModel.colorFieldFollowsTopic)
            labeled("Language · Sprache") {
                PillPicker(options: AppLanguage.allCases, selection: $viewModel.appLanguage, label: \.nativeName)
            }
            labeled(L("Erscheinungsbild")) {
                PillPicker(options: ["System", "Light", "Dark"], selection: $viewModel.appTheme,
                           label: { ["System": L("System"), "Light": L("Hell"), "Dark": L("Dunkel")][$0] ?? $0 },
                           symbol: { ["System": "circle.lefthalf.filled", "Light": "sun.max", "Dark": "moon"][$0] })
            }
            labeled(L("Akzentfarbe")) { AccentSwatchPicker(selection: $viewModel.appearance.accent) }
            labeled(L("Glas")) {
                PillPicker(options: AppearanceGlass.allCases, selection: $viewModel.appearance.glass, label: \.displayName)
            }
            labeled(L("Schriftgröße")) {
                PillPicker(options: AppearanceTabView.textSizes.map(\.scale),
                           selection: AppearanceTabView.textSizeBinding(viewModel),
                           label: { scale in AppearanceTabView.textSizes.first { $0.scale == scale }?.label ?? "M" }, compact: true)
            }
        }
    }

    // MARK: 3 Modelle

    private var modelsStep: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            intro(L("Wo laufen deine Modelle?"), L("Verso braucht einen Server, der ein Sprachmodell bereitstellt – auf diesem Mac oder einem anderen Rechner."))
            HStack(spacing: DS.Space.s) {
                ForEach(SetupPlace.allCases) { placeTile($0) }
            }
            if setup.place == .later {
                Text(L("Die Verbindung lässt sich jederzeit unter Einstellungen → Server & KI einrichten."))
                    .uiFont(.callout).foregroundStyle(.secondary)
            } else {
                connectionFields
            }
        }
    }

    private func placeTile(_ place: SetupPlace) -> some View {
        let isSelected = setup.place == place
        return Button { setup.choose(place) } label: {
            VStack(spacing: 6) {
                Image(systemName: place.icon).uiFont(size: 18, weight: .medium).foregroundStyle(DS.Ink.accent)
                Text(place.title).uiFont(size: 12.5, weight: .medium, design: .rounded).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, DS.Space.m)
            .background(RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous)
                .fill(isSelected ? DS.Surface.selection : DS.Surface.chip))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous)
                .stroke(isSelected ? DS.Ink.accent.opacity(0.6) : .clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var connectionFields: some View {
        labeled(L("Server")) {
            PillPicker(options: SetupServer.allCases, selection: Binding(get: { setup.server }, set: { setup.choose($0) }), label: \.title)
        }
        if setup.server == .custom {
            labeled(L("Adresse")) { field(L("http://hostname:port"), text: $setup.customURL) }
        } else {
            labeled(L("Adresse und Port")) {
                field(L("Hostname oder IP"), text: $setup.host)
                field("8072", text: $setup.port).frame(width: 90).accessibilityLabel(L("Port"))
            }
        }
        if setup.place == .remote {
            Text(L("Der Server muss Verbindungen von außen annehmen (nicht nur 127.0.0.1), im LAN oder über ein VPN wie Tailscale."))
                .uiFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        labeled(L("API-Key")) {
            SecureField(setup.place == .remote ? L("Pflicht, wenn der Server von außen erreichbar ist") : L("Optional"), text: $setup.apiKey)
                .textFieldStyle(.plain).modifier(SettingsFieldStyle())
        }
        HStack(spacing: DS.Space.m) {
            Button { Task { await setup.testConnection() } } label: {
                if setup.isTesting { ProgressView().controlSize(.small) } else { Label(L("Verbindung testen"), systemImage: "bolt.horizontal") }
            }
            .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
            .disabled(setup.isTesting || !setup.canConfirm)
            if let diagnosis = setup.connectionResult { result(diagnosis.message, ok: diagnosis.isOK) }
        }
        labeled(L("Modell")) {
            let ids = setup.modelNames
            if ids.isEmpty {
                field(L("Modellname"), text: $setup.model)
            } else {
                SettingsPicker(options: Array(Set(ids + [setup.model])).sorted(), selection: $setup.model, label: { $0 }, width: 320)
            }
        }
        labeled(L("Bildeingabe")) {
            Toggle("", isOn: $setup.sendsImages).toggleStyle(.switch).labelsHidden().accessibilityLabel(L("Bildeingabe"))
            Text(setup.sendsImages ? L("Das Modell bekommt Screenshots als Bild.") : L("Verso liest den Text aus Screenshots und schickt nur ihn."))
                .uiFont(.caption).foregroundStyle(.secondary)
        }
        labeled(L("Arbeitsweise")) {
            PillPicker(options: AnswerMode.allCases, selection: $setup.answerMode, label: \.title, compact: true)
            Button { Task { await setup.checkModel() } } label: {
                if setup.isCheckingModel { ProgressView().controlSize(.small) } else { Text(L("Modell prüfen")) }
            }
            .buttonStyle(SoftActionButtonStyle()).disabled(setup.isCheckingModel || !setup.canConfirm)
        }
        Text(setup.modelCheckFailed ? L("Der Server antwortet nicht – die Prüfung geht später in den Einstellungen.") : setup.modelCheck?.summary ?? setup.answerMode.explanation)
            .uiFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: 4 Funktionen

    private var featuresStep: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            intro(L("Was soll Verso können?"), L("Ausgeschaltete Funktionen verschwinden aus dem Chat. Einschalten geht jederzeit in den Einstellungen."))
            VStack(spacing: DS.Space.s) {
                ForEach(Feature.allCases) { feature in
                    SettingsRow(title: feature.title, subtitle: feature.summary, icon: feature.icon, tint: DS.Ink.accent) {
                        Toggle("", isOn: Binding(get: { setup.features.contains(feature) },
                                                 set: { on in if on { setup.features.insert(feature) } else { setup.features.remove(feature) } }))
                            .toggleStyle(.switch).labelsHidden().accessibilityLabel(feature.title)
                    }
                    if feature != Feature.allCases.last { SettingsHairline() }
                }
            }
        }
    }

    // MARK: 5 Websuche

    private var researchStep: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            intro(L("Websuche"), L("Verso belegt Aussagen mit Quellen. SearXNG ist eine eigene Suchmaschine auf deinem Rechner; ohne sie bleiben Wikipedia und die Fachdatenbanken."))
            labeled("SearXNG") {
                field(L("Hostname oder IP"), text: $setup.searxngHost)
                field("8082", text: $setup.searxngPort).frame(width: 90).accessibilityLabel(L("Port"))
                Button(L("Testen")) { Task { await setup.testSearxng() } }.buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
            }
            if let ok = setup.searxngReachable {
                result(ok ? L("SearXNG antwortet.") : L("SearXNG nicht erreichbar – die Suche nutzt dann nur Wikipedia und die Fachdatenbanken."), ok: ok)
            }
            Text(L("Quellen")).uiFont(.headline, design: .rounded).padding(.top, DS.Space.xs)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: DS.Space.s) {
                ForEach(ResearchSource.allCases) { source in
                    Toggle(isOn: Binding(get: { setup.sources.contains(source) },
                                         set: { on in if on { setup.sources.insert(source) } else { setup.sources.remove(source) } })) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: source.systemImage).frame(width: 20)
                            Text(source.label).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .help(source.help)
                }
            }
            .uiFont(.callout)
            labeled(L("Kontakt-E-Mail")) { field(L("Optional – Wikipedia & Europe PMC bitten darum"), text: $setup.contactEmail) }
                .padding(.top, DS.Space.xs)
            Text(L("Die E-Mail geht nur an Wikipedia, Europe PMC, arXiv und Stack Exchange (deren Nutzungsregeln), sonst nirgendwohin."))
                .uiFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: 6 Python

    private var pythonStep: some View {
        let status = viewModel.pythonEnvironmentStatus
        return VStack(alignment: .leading, spacing: DS.Space.m) {
            intro(L("Python"), L("Für Rechnungen, Diagramme und Datenauswertung richtet Verso eine eigene Umgebung ein (etwa 630 MB). Das läuft im Hintergrund weiter, wenn du weiterklickst."))
            VStack(alignment: .leading, spacing: DS.Space.m) {
                pythonPhase(0, L("Laufzeit"), L("Python \(PythonEnvironmentInstaller.pythonVersion), getrennt vom System"))
                pythonPhase(1, L("Umgebung"), L("eigener Ordner (venv) nur für Verso"))
                pythonPhase(2, L("Pakete"), "numpy, scipy, sympy, matplotlib, pandas …")
                if let phase = status.phase, phase < 3 {
                    ProgressView(value: Double(phase) + 0.5, total: 3)
                }
            }
            .padding(DS.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous).fill(DS.Surface.chip))
            switch status {
            case .ready(let version): result(L("Bereit (Python \(version))"), ok: true)
            case .failed(let message):
                result(message, ok: false)
                Button(L("Erneut versuchen")) { viewModel.setupPythonEnvironment() }.buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
            case .unknown:
                Button(L("Jetzt einrichten")) { viewModel.setupPythonEnvironment() }.buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
            case .installing: EmptyView()
            }
        }
    }

    private func pythonPhase(_ index: Int, _ title: String, _ detail: String) -> some View {
        let phase = viewModel.pythonEnvironmentStatus.phase
        return HStack(spacing: DS.Space.m) {
            Group {
                if let phase, index < phase {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.Accent.emerald)
                } else if phase == index {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "circle").foregroundStyle(.tertiary)
                }
            }
            .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).uiFont(.callout, weight: .medium)
                Text(detail).uiFont(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: 7 Stimmen

    private var voicesStep: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            intro(L("Stimmen"), L("Alles läuft auf diesem Mac. Geladen wird nur, was du antippst; der Download läuft im Hintergrund weiter."))
            if setup.features.contains(.readAloud) {
                labeled(L("Vorlesen auf")) {
                    PillPicker(options: SpeechLanguage.allCases, selection: $voiceLanguage, label: \.title, compact: true)
                }
                let recommended = SpeechModelID.recommended(for: voiceLanguage)
                HStack(alignment: .top, spacing: DS.Space.m) {
                    ForEach(recommended) { SpeechModelCard(model: $0, store: speech, onlyLanguage: voiceLanguage) }
                }
                Text(L("Ohne Download liest Verso mit den Stimmen von macOS vor.")).uiFont(.caption).foregroundStyle(.secondary)
                if recommended.contains(.phonon40m) { HuggingFaceTokenSection(store: speech) }
            }
            if setup.features.contains(.transcription) {
                Text(L("Diktat und Transkription")).uiFont(.headline, design: .rounded).padding(.top, DS.Space.xs)
                SpeechModelCard(model: .parakeetUltra, store: speech)
            }
        }
    }

    // MARK: 8 Berechtigungen

    private var permissions: [AppPermission] {
        AppPermissions.all
            + (setup.features.contains(.transcription) ? [AppPermissions.microphone] : [])
            + (viewModel.reminderEnabled ? [AppPermissions.notifications] : [])
    }

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            intro(L("Berechtigungen"), L("macOS fragt für jede einzeln. Ohne sie funktioniert nur das jeweilige Feature nicht."))
            TimelineView(.periodic(from: .now, by: 1.0)) { _ in
                VStack(spacing: DS.Space.s) {
                    ForEach(permissions) { PermissionRow(permission: $0) }
                }
            }
        }
    }

    // MARK: 9 Fertig

    private var doneStep: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            intro(L("Fertig"), L("So ist Verso jetzt eingestellt."))
            VStack(alignment: .leading, spacing: DS.Space.m) {
                ForEach(Array(summary.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
                        Image(systemName: row.icon).foregroundStyle(DS.Ink.accent).frame(width: 22)
                        Text(row.title).uiFont(.callout, weight: .medium).frame(width: 120, alignment: .leading)
                        Text(row.value).uiFont(.callout).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                    }
                }
            }
            .padding(DS.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous).fill(DS.Surface.chip))
            Text(L("Die Einrichtung findest du jederzeit wieder unter Einstellungen → Erweitert & Daten."))
                .uiFont(.caption).foregroundStyle(.secondary)
        }
    }

    /// Liest die gespeicherten Einstellungen (nicht die Eingaben): Übersprungenes zeigt den echten Stand.
    private var summary: [(icon: String, title: String, value: String)] {
        let on = Feature.allCases.filter { FeatureSwitches.isOn($0, viewModel) }.map(\.title)
        var rows: [(icon: String, title: String, value: String)] = [
            ("cpu", L("Modell"), viewModel.activeProfile.map { "\($0.model) · \($0.baseURL)" } ?? L("Später unter Einstellungen → Server & KI")),
            ("square.grid.2x2", L("Funktionen"), on.isEmpty ? L("aus") : on.joined(separator: ", ")),
        ]
        if viewModel.searchEnabled { rows.append(("magnifyingglass", L("Websuche"), viewModel.searxngURL)) }
        if FeatureSwitches.isOn(.python, viewModel) {
            let status = viewModel.pythonEnvironmentStatus
            rows.append(("chevron.left.forwardslash.chevron.right", L("Python"), status.phase.map { $0 < 3 } == true ? L("wird im Hintergrund eingerichtet") : status.label))
        }
        rows.append(("camera.viewfinder", L("Screenshot"),
                     viewModel.shortcut(.screenshot).map { L("\($0) – Bereich aufnehmen und erklären lassen") } ?? L("kein Kurzbefehl")))
        return rows
    }
}
