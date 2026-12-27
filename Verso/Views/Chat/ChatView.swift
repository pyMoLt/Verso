import SwiftUI
import AppKit

// MARK: - ChatView (Hauptansicht)

struct ChatView: View {
    @StateObject var viewModel: ChatViewModel
    @ObservedObject private var connectionWatch = ConnectionWatch.shared
    @ObservedObject private var readAloud = ReadAloudController.shared
    @State private var inputText = ""
    @State private var lastCapturedImage: NSImage? = nil
    @State private var isSidebarVisible = true
    @State private var sidebarHiddenByWidth = false
    @State private var isFindVisible = false
    @State private var findQuery = ""
    @State private var findIndex = 0

    init(viewModel: ChatViewModel = ChatViewModel()) {
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    var body: some View {
        // Ziele im Fenster. Der Chat bleibt beim Wechsel aufgebaut (Scrollposition, Eingabe, laufende
        // Antwort), Einstellungen/Archiv/Papierkorb liegen darüber.
        ZStack {
            mainLayout
                .opacity(viewModel.route.showsMainLayout ? 1 : 0)
                .allowsHitTesting(viewModel.route.showsMainLayout)
                .accessibilityHidden(!viewModel.route.showsMainLayout)
            routeContent
        }
        .overlay { overlayContent }
        .animation(.snappy(duration: 0.22), value: viewModel.route)
        .animation(.snappy(duration: 0.2), value: viewModel.overlay)
        .onChange(of: viewModel.route) { _, route in
            // Fokus aus dem (verdeckten) Eingabefeld nehmen, sonst landen Tastendrücke im Chat.
            if !route.isChat { NSApp.keyWindow?.makeFirstResponder(nil) }
        }
        .background {
            ColorFieldBackground(accent: viewModel.appearance.accent, background: viewModel.appearance.background,
                                 topicTint: topicTint)
        }
        .appAppearance(viewModel.appearance, language: viewModel.appLanguage, scale: viewModel.chatFontSize)
        .environment(\.isSimplified, viewModel.isSimplified)
        .frame(minWidth: 400, minHeight: 400)
        // Text in die Eingabe legen (z. B. „Lernplan erstellen“ auf der Themenseite).
        .onReceive(NotificationCenter.default.publisher(for: .prefillInput)) { note in
            if let text = note.userInfo?["text"] as? String { inputText = text }
        }
        .onReceive(NotificationCenter.default.publisher(for: .quoteIntoInput)) { note in
            if let text = note.userInfo?["text"] as? String { inputText = InputArea.quoting(text, into: inputText) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .externalScreenshotCaptured)) { note in
            if let image = note.object as? NSImage {
                self.lastCapturedImage = image
            }
        }
        // „Reparieren lassen“ an einem Tool-Schritt: Fehler an das Modell schicken.
        .onReceive(NotificationCenter.default.publisher(for: .answerNowRequested)) { _ in viewModel.answerNow() }
        .onReceive(NotificationCenter.default.publisher(for: .repairRequested)) { note in
            guard let text = note.userInfo?["text"] as? String, !viewModel.isStreaming else { return }
            userScrolledUp = false
            viewModel.sendMessage(text: text, displayText: L("Reparieren lassen"))
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsRequested)) { note in
            viewModel.openSettings(tab: note.userInfo?["tab"] as? String)
        }
        // Systemweites „Auswahl erklären“: Die gelesene Auswahl landet als vorbereitete Frage im
        // Eingabefeld – der Nutzer kann sie noch anpassen und dann senden.
        .onReceive(NotificationCenter.default.publisher(for: .externalExplainSelection)) { note in
            if let text = note.userInfo?["text"] as? String {
                inputText = L("Erkläre mir kurz und klar:") + "\n\n„\(text)“"
            }
        }
        // „Karten“/„Quiz“ aus einem Dokument-Badge.
        .onReceive(NotificationCenter.default.publisher(for: .studyDocumentRequested)) { note in
            if let text = note.userInfo?["text"] as? String,
               let mode = note.userInfo?["mode"] as? String {
                if mode == "flashcards" {
                    // Karten direkt aus dem Dokument in den Stapel des Themas.
                    viewModel.generateCardsFromDocument(text)
                } else if mode == "summary" || mode == "keypoints" {
                    // Transkript: Zusammenfassung oder Kernpunkte im Chat.
                    let task = mode == "summary"
                        ? "Fasse dieses Transkript strukturiert zusammen: Thema, Hauptaussagen, wichtige Begriffe."
                        : "Nenne die Kernpunkte dieses Transkripts als kurze Liste – das, was für eine Prüfung zählt."
                    viewModel.sendMessage(text: task + "\n\nTranskript:\n" + String(text.prefix(12_000)),
                                          displayText: mode == "summary" ? L("Zusammenfassung (Transkript)") : L("Kernpunkte (Transkript)"))
                } else {
                    // Abfragen läuft im Chat (Quizkarten).
                    viewModel.sendMessage(
                        text: "Frag mich zu diesem Dokument ab: Stelle nacheinander 5 Fragen, jede als `quiz_card`, warte jeweils auf meine Antwort und gib kurzes Feedback.\n\nDokumentauszug:\n" + String(text.prefix(8_000)),
                        displayText: "/quiz 5 (Dokument)")
                }
            }
        }
    }

    // MARK: Hauptansicht und Ziele

    private var mainLayout: some View {
        // Eigenes Layout statt NavigationSplitView: Die Seitenleiste schwebt als Karte über dem Farbfeld,
        // ohne die graue System-Fläche der Split-Ansicht.
        HStack(spacing: 0) {
            if isSidebarVisible {
                // Breite in eigener Ansicht (SidebarColumn): Beim Ziehen wird nur sie neu aufgebaut,
                // nicht die ganze Chat-Ansicht.
                SidebarColumn(viewModel: viewModel)
                    .ignoresSafeArea(.container, edges: .top)
                    .transition(.move(edge: .leading).combined(with: .opacity))

                SidebarResizeHandle(isVisible: $isSidebarVisible)
                    .ignoresSafeArea(.container, edges: .top)
            }
            // ── Detail (Durchgehendes Flowing Canvas) ──────────────
            ZStack {
            chatColumn
                .opacity(viewModel.route.isChat ? 1 : 0)
                .allowsHitTesting(viewModel.route.isChat)
                .accessibilityHidden(!viewModel.route.isChat)
            if let topicId = viewModel.route.topicId {
                TopicPageView(viewModel: viewModel, topicId: topicId)
                    .padding(.leading, isSidebarVisible ? 0 : DS.Layout.trafficLightsWidth - DS.Space.xl)
                    .id(topicId)
                    .transition(.opacity)
            }
            if let section = viewModel.route.learnSection {
                LearnView(viewModel: viewModel, section: section)
                    .padding(.leading, isSidebarVisible ? 0 : DS.Layout.trafficLightsWidth - DS.Space.xl)
                    .transition(.opacity)
            }
            if let examId = viewModel.route.examId {
                ExamView(viewModel: viewModel, examId: examId)
                    .padding(.leading, isSidebarVisible ? 0 : DS.Layout.trafficLightsWidth - DS.Space.xl)
                    .id(examId)
                    .transition(.opacity)
            }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Kopfzeile liegt in der Zeile der Ampel.
            .ignoresSafeArea(.container, edges: .top)
            .overlay(alignment: .leading) {
                if !isSidebarVisible {
                    SidebarEdgePullZone(isVisible: $isSidebarVisible)
                }
            }
        }
        .animation(.snappy(duration: 0.25), value: isSidebarVisible)
        .onReceive(NotificationCenter.default.publisher(for: .showSidebar)) { _ in isSidebarVisible = true }
        // Schmales Fenster: Leiste weg, beim Verbreitern wieder da – außer du hast sie selbst zugeklappt.
        .onGeometryChange(for: Bool.self) { $0.size.width < 760 } action: { narrow in
            if narrow, isSidebarVisible { isSidebarVisible = false; sidebarHiddenByWidth = true }
            else if !narrow, sidebarHiddenByWidth { isSidebarVisible = true; sidebarHiddenByWidth = false }
        }
    }

    /// Themenfarbe für das Farbfeld: im Chat und auf der Themenseite.
    private var topicTint: Color? {
        guard viewModel.colorFieldFollowsTopic, !viewModel.isSimplified else { return nil }
        if let id = viewModel.route.topicId { return viewModel.topic(id: id)?.color.color }
        guard viewModel.route.isChat, let session = viewModel.activeSession else { return nil }
        return viewModel.topic(for: session)?.color.color
    }

    /// Chat-Spalte: Kopfzeile, Verlauf und Eingabe.
    private var chatColumn: some View {
            VStack(spacing: 0) {
                headerBar
                // Auf der leeren Startseite steht der nächste Schritt schon in der Zeile „Heute“.
                if viewModel.activeSession?.messages.isEmpty == false, !viewModel.isSimplified {
                    StudyPlanChatBar(viewModel: viewModel)
                        .animation(.snappy(duration: 0.2), value: viewModel.activeSession?.topicId)
                }
                messageList
                    .overlay(alignment: .bottom) {
                        if let notice = viewModel.flashcardNotice {
                            FlashcardNoticeView(notice: notice,
                                                onShow: {
                                                    viewModel.flashcardNotice = nil
                                                    viewModel.cardBrowserSessionFilter = notice.sessionId
                                                    viewModel.learnScope = .all
                                                    viewModel.navigate(to: .learn(.cards))
                                                },
                                                onUndo: { viewModel.undoFlashcardNotice(notice) },
                                                onDismiss: { if viewModel.flashcardNotice?.id == notice.id { viewModel.flashcardNotice = nil } })
                                .padding(.bottom, DS.Space.s)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                                .id(notice.id)
                        }
                    }
                    .animation(.snappy(duration: 0.25), value: viewModel.flashcardNotice)
                    .overlay(alignment: .top) {
                        if let issue = connectionWatch.issues.first {
                            ConnectionIssueBanner(issue: issue,
                                                  moreCount: connectionWatch.issues.count - 1,
                                                  onOpenSettings: {
                                                      viewModel.openSettings(tab: issue.settingsTab)
                                                  },
                                                  onDismiss: { connectionWatch.dismiss(issue) })
                                .padding(.top, DS.Space.s)
                                .padding(.horizontal, DS.Space.l)
                                .transition(.move(edge: .top).combined(with: .opacity))
                                .id(issue.id)
                        }
                    }
                    .animation(.snappy(duration: 0.25), value: connectionWatch.issues)
                    .overlay(alignment: .top) {
                        if let model = viewModel.toolTroubleModel, connectionWatch.issues.isEmpty {
                            ToolTroubleBanner(model: model,
                                              onSwitch: { viewModel.setAnswerMode(.guided, forModel: model) },
                                              onDismiss: { viewModel.toolTroubleModel = nil })
                                .padding(.top, DS.Space.s)
                                .padding(.horizontal, DS.Space.l)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .animation(.snappy(duration: 0.25), value: viewModel.toolTroubleModel)
                    .task { connectionWatch.start(viewModel: viewModel) }
                readerArea
                InputArea(
                    viewModel: viewModel,
                    inputText: $inputText,
                    lastCapturedImage: $lastCapturedImage,
                    send: send,
                    enqueue: enqueue,
                    capture: captureAndSend,
                    cancel: { viewModel.cancelStreaming() },
                    addSystemMessage: { text in
                        viewModel.addSystemMessage(text: text)
                    }
                )
            }
            .overlay(alignment: .top) {
                if viewModel.isSimplified {
                    EmptyView()
                } else if let count = viewModel.topicMigrationNotice {
                    TopicMigrationBanner(count: count) { viewModel.topicMigrationNotice = nil }
                        .padding(.top, DS.Layout.titlebarRow + 36)
                        .padding(.horizontal, DS.Space.l)
                        .transition(.move(edge: .top).combined(with: .opacity))
                } else if !viewModel.autoArchivedTopicNames.isEmpty {
                    AutoArchivedTopicsBanner(names: viewModel.autoArchivedTopicNames,
                                             onShow: { viewModel.autoArchivedTopicNames = []; viewModel.navigate(to: .archiveTopics) },
                                             onDismiss: { viewModel.autoArchivedTopicNames = [] })
                        .padding(.top, DS.Layout.titlebarRow + 36)
                        .padding(.horizontal, DS.Space.l)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
    }

    /// Vorlese-Leiste und Hinweise über der Eingabe.
    @ViewBuilder
    private var readerArea: some View {
        if viewModel.readAloudEnabled {
            VStack(spacing: DS.Space.xs) {
                if let error = readAloud.errorMessage {
                    HStack(spacing: DS.Space.s) {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(DS.Accent.amber)
                        Text(error).uiFont(.caption).lineLimit(2)
                        Spacer(minLength: 0)
                        if error.contains(L("Einstellungen")) {
                            Button(L("Einstellungen")) { viewModel.openSettings(tab: "ReadAloud") }
                                .buttonStyle(.plain).uiFont(.caption, weight: .semibold).foregroundStyle(DS.Ink.accent)
                        }
                        Button { readAloud.errorMessage = nil } label: { Image(systemName: "xmark").uiFont(.caption) }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, DS.Space.m).padding(.vertical, 6)
                    .background(Capsule().fill(DS.Surface.pill))
                    .frame(maxWidth: DS.Layout.contentMaxWidth)
                    .padding(.horizontal, DS.Space.l)
                }
                if readAloud.isActive, readAloud.sessionId == viewModel.activeSessionId {
                    ReaderBar(controller: readAloud, changeVoice: { viewModel.changeReadAloudVoice($0) }, openSettings: { viewModel.openSettings(tab: SettingsTab.readAloud.rawValue) })
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.bottom, DS.Space.xs)
            .animation(.snappy(duration: 0.2), value: readAloud.isActive)
            .onChange(of: viewModel.activeSessionId) { _, id in readAloud.sessionChanged(to: id) }
        }
    }

    @ViewBuilder
    private var routeContent: some View {
        switch viewModel.route {
        case .chat:
            EmptyView()
        case .settings(let tab):
            SettingsView(viewModel: viewModel, initialTab: tab) { viewModel.goBack() }
                .transition(.opacity)
        case .archive(let search):
            ArchiveBrowserView(viewModel: viewModel, mode: .archive, initialSearch: search) { viewModel.goBack() }
                .id("archive-\(search)")
                .transition(.opacity)
        case .archiveTopics:
            ArchiveBrowserView(viewModel: viewModel, mode: .archive, section: .topics) { viewModel.goBack() }
                .id("archive-topics")
                .transition(.opacity)
        case .trash:
            ArchiveBrowserView(viewModel: viewModel, mode: .trash) { viewModel.goBack() }
                .id("trash")
                .transition(.opacity)
        case .topic, .learn, .exam:
            // Themenseite, „Lernen“ und Probeklausur liegen im Hauptlayout neben der Seitenleiste (mainLayout).
            EmptyView()
        }
    }

    @ViewBuilder
    private var overlayContent: some View {
        if let overlay = viewModel.overlay {
            OverlayDialog(onClose: { viewModel.overlay = nil }) {
                Group { switch overlay {
                case .cardEditor(let cardId, let topicId):
                    FlashcardEditor(viewModel: viewModel,
                                    card: cardId.flatMap { id in viewModel.cards.first { $0.id == id } }
                                        ?? Flashcard(front: "", back: "", topicId: topicId),
                                    isNew: cardId == nil)
                case .chatScreenshots:
                    ChatScreenshotPanel(viewModel: viewModel)
                case .chatFiles:
                    ChatFilesDialog(viewModel: viewModel)
                case .screenshotGallery:
                    ScreenshotGalleryView(viewModel: viewModel)
                case .studyPlan(let topicId, let edit, let chatId):
                    StudyPlanDialog(viewModel: viewModel, topicId: topicId, startInEditor: edit, chatId: chatId)
                case .examSetup(let topicId):
                    ExamSetupDialog(viewModel: viewModel, topicId: topicId)
                case .glossary(let topicId):
                    GlossaryView(viewModel: viewModel, topicId: topicId)
                } }
                // Wechselt der Dialog direkt, beginnt der neue frisch statt mit den Feldern des alten.
                .id(overlay.id)
            }
            .transition(.opacity)
        }
    }

    // MARK: Header (Zweistufig: Volle Breite für den Titel oben, darunter Lernmodus & Live-Telemetrie)

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 5) {
            // 1. Obere Zeile: Chat-Titel über die gesamte Fensterbreite. Sie teilt sich die Zeile mit der
            // Ampel und beginnt ohne Seitenleiste rechts neben den Fensterknöpfen.
            HStack(spacing: 7) {
                // Pfad „Thema › Chat“ und Themen-Chip.
                if !viewModel.isSimplified, let session = viewModel.activeSession, let topic = viewModel.topic(for: session) {
                    Button { viewModel.navigate(to: .topic(topic.id)) } label: {
                        HStack(spacing: 5) {
                            TopicDot(color: topic.color.color, symbol: topic.symbol)
                            Text(topic.name)
                                .lineLimit(1)
                        }
                        .uiFont(size: 12.5, weight: .medium, design: .rounded)
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L("Themenseite öffnen"))
                    .fixedSize()
                    Image(systemName: "chevron.right")
                        .uiFont(size: 8, weight: .bold)
                        .foregroundStyle(.tertiary)
                } else {
                    VersoBrandIcon(size: 20)
                }
                Text(viewModel.activeSession?.displayTitle ?? L("Verso"))
                    .uiFont(size: 12.5, weight: .semibold, design: .rounded)
                    .foregroundStyle(DS.Ink.primary.opacity(0.9))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let session = viewModel.activeSession, session.isTemporary {
                    TemporaryChatChip(canKeep: !session.messages.isEmpty) { viewModel.keepTemporaryChat(id: session.id) }
                }
                if let session = viewModel.activeSession, !viewModel.isSimplified {
                    // Der Titel gibt Platz ab, bevor die Frage nach dem Thema gekürzt wird.
                    TopicChip(viewModel: viewModel, session: session)
                        .layoutPriority(1)
                }
            }
            .frame(height: DS.Layout.titlebarRow)
            .padding(.leading, isSidebarVisible ? 0 : DS.Layout.trafficLightsWidth - DS.Space.l)

            // 2. Untere Zeile: Links Lernmodus-Pill, rechts Live-Telemetrie-Kapsel & Aktionen
            ViewThatFits(in: .horizontal) {
                // Telemetrie kompakt (ein Wert), Details im Popover; ganz schmal ohne.
                HStack(spacing: DS.Space.s) {
                    learningModeMenu(shortLabel: false)
                    Spacer(minLength: DS.Space.xs)
                    headerControls(compact: false, metrics: .compact)
                }
                HStack(spacing: DS.Space.xs) {
                    learningModeMenu(shortLabel: true)
                    Spacer(minLength: DS.Space.xs)
                    headerControls(compact: true, metrics: .compact)
                }
                HStack(spacing: DS.Space.xs) {
                    learningModeMenu(shortLabel: true)
                    Spacer(minLength: DS.Space.xs)
                    headerControls(compact: true, metrics: .hidden)
                }
            }
        }
        .padding(.horizontal, DS.Space.l)
        .padding(.bottom, 6)
        .background(WindowDragHandle())
    }

    private var learningModeColor: Color {
        switch viewModel.learningStyle {
        case .beginner: return DS.Accent.emerald
        case .detailed: return DS.Accent.brand
        case .exam:     return DS.Accent.amber
        case .socratic: return DS.Accent.rose
        case .tutor:    return DS.Accent.blue
        case .compact:  return DS.Accent.cyan
        case .visual:   return DS.Accent.cyan
        }
    }

    private func learningModeMenu(shortLabel: Bool = false) -> some View {
        let fullText = L(dynamic: viewModel.learningStyle.rawValue)
        let shortText = fullText.components(separatedBy: " ").first ?? fullText
        return Menu {
            ForEach(LearningStyle.allCases, id: \.self) { style in
                Button {
                    viewModel.learningStyle = style
                    viewModel.saveSettings()
                } label: {
                    if style == viewModel.learningStyle {
                        Label(L(dynamic: style.rawValue), systemImage: "checkmark")
                    } else {
                        Label(L(dynamic: style.rawValue), systemImage: style.symbol)
                    }
                }
            }
        } label: {
            GlassChip {
                HStack(spacing: 5) {
                    Image(systemName: viewModel.learningStyle.symbol)
                        .uiFont(size: 10.5, weight: .semibold)
                        .foregroundStyle(learningModeColor)
                    Text(shortLabel ? shortText : fullText)
                        .uiFont(size: 11, weight: .medium, design: .rounded)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .uiFont(size: 8.5, weight: .bold)
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
            }
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(L("Lernmodus wechseln (wirkt auf die nächste Anfrage)"))
        .accessibilityLabel(L("Lernmodus: \(L(dynamic: viewModel.learningStyle.rawValue))"))
    }

    enum MetricsMode { case full, compact, hidden }

    private func headerControls(compact: Bool, metrics: MetricsMode = .full) -> some View {
        HStack(spacing: DS.Space.s) {
            headerChips(compact: compact, metrics: metrics)
            headerActionCluster
        }
        .fixedSize()
    }

    @ViewBuilder
    private func headerChips(compact: Bool, metrics: MetricsMode) -> some View {
        if viewModel.shouldSuggestCompaction {
            Button {
                viewModel.compactChat()
            } label: {
                GlassChip {
                    Label(L("Zusammenfassen"), systemImage: "sparkles")
                        .labelStyle(AdaptiveLabelStyle(compact: compact))
                        .uiFont(size: 11, weight: .medium, design: .rounded)
                        .foregroundStyle(DS.Accent.amber)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                }
            }
            .buttonStyle(.plain)
            .help(L("Der Chat füllt das Kontextfenster – hier zusammenfassen und als neuen Chat weiterführen"))
        }

        if metrics != .hidden {
            MetricsBar(viewModel: viewModel, telemetry: viewModel.telemetry, compact: metrics == .compact)
        }

        if let session = viewModel.activeSession,
           session.messages.contains(where: { $0.imageID != nil }) {
            Button(action: { viewModel.overlay = .chatScreenshots }) {
                GlassChip {
                    Label(L("Bilder"), systemImage: "photo.stack")
                        .labelStyle(AdaptiveLabelStyle(compact: compact))
                        .uiFont(size: 11, weight: .medium, design: .rounded)
                        .foregroundStyle(DS.Accent.cyan)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                }
            }
            .buttonStyle(.plain)
            .help(L("Zeigt alle Screenshots dieses Chats"))
        }

        headerQuizChip(compact: compact)
    }

    /// Karteikarten-Chip mit Fällig-Badge.
    @ViewBuilder
    private func headerQuizChip(compact: Bool) -> some View {
        if viewModel.activeSession != nil, !viewModel.isStreaming, !viewModel.isSimplified {
            // Fällig im Thema dieses Chats; die Summe über alle Themen steht in der Seitenleiste.
            let due = viewModel.dueCount(topic: viewModel.activeSession?.topicId)
            Button(action: {
                viewModel.cardBrowserSessionFilter = viewModel.activeSessionId
                viewModel.learnScope = .all
                viewModel.navigate(to: .learn(.cards))
            }) {
                GlassChip {
                    HStack(spacing: 4) {
                        Image(systemName: "rectangle.on.rectangle.angled")
                            .uiFont(size: 11, weight: .semibold)
                            .foregroundStyle(DS.Ink.accent)
                        if !compact {
                            Text(L("Karten"))
                                .uiFont(size: 11, weight: .medium, design: .rounded)
                                .foregroundStyle(.primary)
                        }
                        if due > 0 {
                            Text("\(min(due, 99))")
                                .uiFont(size: 9, weight: .bold)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(DS.Ink.accent))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                }
            }
            .buttonStyle(.plain)
            .help(due > 0
                  ? L("Karteikarten – \(due) fällig")
                  : L("Karteikarten ansehen, anlegen und wiederholen"))
            .accessibilityLabel(due > 0 ? L("Karteikarten, \(due) fällig") : L("Karteikarten"))
        }
    }

    /// Gebündelte Action-Kapsel rechts im Header (statt einzelner schwarz umrandeter Kreise).
    private var headerActionCluster: some View {
        GlassChip {
            HStack(spacing: 2) {
                if viewModel.activeSession != nil, !(viewModel.activeSession?.messages.isEmpty ?? true) {
                    GlassShareButton(
                        provideItem: { [weak viewModel = viewModel] in
                            guard let viewModel, let session = viewModel.activeSession else { return "" }
                            return viewModel.chatMarkdown(for: session)
                        },
                        help: L("Chat als Markdown teilen (Mail, Notizen, AirDrop …)")
                    )
                }

                chatMenu

                GlassIconButton(systemImage: "sidebar.left", help: L("Sidebar ein-/ausblenden")) {
                    NotificationCenter.default.post(name: .toggleSidebar, object: nil)
                }

                GlassIconButton(systemImage: "slider.horizontal.3", help: L("Einstellungen öffnen")) {
                    viewModel.openSettings()
                }
            }
            .padding(.horizontal, 3)
            .padding(.vertical, 2)
        }
    }

    /// Menü ⋯ im Chat-Kopf: Lernplan aus diesem Chat, Suchen, Exportieren.
    private var chatMenu: some View {
        Menu {
            if !viewModel.isSimplified {
                Button(L("Lernplan aus diesem Chat …"), systemImage: "checklist") { viewModel.openPlanDialogForChat() }
            }
            if ToolRegistry.shared.fileToolsEnabled {
                Button(L("Dateien dieses Chats …"), systemImage: "folder") { viewModel.overlay = .chatFiles }
            }
            if !(viewModel.activeSession?.messages.isEmpty ?? true) {
                Divider()
                Button(L("Im Chat suchen"), systemImage: "magnifyingglass") {
                    NotificationCenter.default.post(name: .findInChat, object: nil)
                }
                Button(L("Als PDF sichern …"), systemImage: "doc.richtext") { viewModel.exportActiveChatAsPDF() }
                Button(L("Als Markdown sichern …"), systemImage: "arrow.down.doc") { viewModel.exportActiveChat() }
                Divider()
                Button(L("Zusammenfassen und neu starten"), systemImage: "arrow.triangle.merge") { viewModel.compactChat() }
                    .disabled(viewModel.isStreaming)
                Button(L("Umbenennen …"), systemImage: "pencil") {
                    guard let chat = viewModel.activeSession,
                          let title = FolderPrompt.ask(title: L("Chat umbenennen"), message: L("Neuer Titel:"), initial: chat.displayTitle) else { return }
                    viewModel.renameSession(id: chat.id, newTitle: title)
                }
                Button(L("Archivieren"), systemImage: "archivebox") {
                    if let id = viewModel.activeSession?.id { viewModel.archiveSession(id: id) }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .uiFont(size: 13, weight: .medium)
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("Mehr zu diesem Chat"))
        .accessibilityLabel(L("Mehr zu diesem Chat"))
    }

    // MARK: Nachrichtenliste

    @State private var userScrolledUp = false

    /// Leerer Chat: die Startseite in eigener Fläche. In der Nachrichtenliste blieb sie leer, wenn der
    /// Chat aus den Einstellungen heraus neu entstand (die Liste stand schon „am Ende“).
    @ViewBuilder
    private var messageList: some View {
        if (viewModel.activeSession?.messages ?? []).contains(where: { $0.role != "tool" }) {
            conversation
        } else {
            ScrollView { emptyChatState.padding(.vertical, 16).padding(.horizontal, 22) }
                .onReceive(NotificationCenter.default.publisher(for: .toggleSidebar)) { _ in
                    withAnimation(.snappy(duration: 0.25)) { isSidebarVisible.toggle() }
                }
        }
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Lazy: Bei langen Chats entstehen nur die sichtbaren Zeilen; jede Antwort braucht eine eigene
                // Web-Ansicht.
                Group {
                    if needsRealHeights {
                        VStack(alignment: .leading, spacing: 16) { messageRows }
                    } else {
                        LazyVStack(alignment: .leading, spacing: 16) { messageRows }
                    }
                }

                .padding(.vertical, 16)
                .frame(maxWidth: 1100)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 22)
                .background(ScrollBottomDetector(
                    onScrolled: {
                        userScrolledUp = true
                    },
                    onScrollEnded: { atBottom in
                        if atBottom { userScrolledUp = false }
                    }
                ))
            }
            // Eigene Scrollfläche je Chat: Sonst behält die Liste gelegentlich die geschätzte Höhe des
            // vorigen Chats und zeigt eine Stelle, an der nichts steht (kurzer Chat wirkt leer).
            .id(viewModel.activeSessionId)
            // Sanftes Ein-/Ausblenden oben und unten am Übergang zu Header und Composer
            .mask(
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [.clear, .black],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 12)
                    Color.black
                    LinearGradient(
                        colors: [.black, .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 14)
                }
            )
            // „Zum Ende“: erscheint, sobald man im Verlauf nach oben gescrollt hat.
            .overlay(alignment: .bottomTrailing) {
                if userScrolledUp, !(viewModel.activeSession?.messages.isEmpty ?? true) {
                    Button {
                        userScrolledUp = false
                        scrollToBottom(proxy: proxy, animated: true)
                    } label: {
                        Image(systemName: "arrow.down")
                            .uiFont(size: 13, weight: .semibold)
                            .foregroundStyle(DS.Ink.accent)
                            .frame(width: 32, height: 32)
                            .glassSurface(Circle(), elevated: true)
                    }
                    .buttonStyle(.plain)
                    .help(L("Zum Ende des Chats"))
                    .accessibilityLabel(L("Zum Ende des Chats"))
                    .padding(.trailing, 26)
                    .padding(.bottom, 14)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.2), value: userScrolledUp)
            // Suche im Chat (⌘F)
            .overlay(alignment: .top) {
                if isFindVisible {
                    let items = ChatRowItem.items(from: (viewModel.activeSession?.messages ?? []).filter { $0.role != "tool" })
                    ChatFindBar(query: $findQuery,
                                matches: ChatFindBar.matches(for: findQuery, in: items),
                                current: $findIndex,
                                onJump: { id in
                                    userScrolledUp = true
                                    withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .top) }
                                },
                                onClose: { isFindVisible = false; findQuery = "" })
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .findInChat)) { _ in
                withAnimation(.snappy(duration: 0.2)) { isFindVisible = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleSidebar)) { _ in
                withAnimation(.snappy(duration: 0.25)) { isSidebarVisible.toggle() }
            }
            .onChange(of: viewModel.activeSession?.messages.last?.content) { _, _ in
                if !userScrolledUp { debouncedScrollToBottom(proxy: proxy) }
            }
            .onChange(of: viewModel.activeSession?.messages.last?.thinking) { _, _ in
                if !userScrolledUp { debouncedScrollToBottom(proxy: proxy) }
            }
            .onChange(of: viewModel.activeSession?.messages.count) { _, _ in
                // Eigene neue Nachricht (auch über Slash-Befehle, Quizkarten, Startkarten): immer ans Ende springen.
                if viewModel.activeSession?.messages.last?.role == "user" {
                    userScrolledUp = false
                    scrollToBottom(proxy: proxy, animated: true)
                } else if !userScrolledUp {
                    debouncedScrollToBottom(proxy: proxy)
                }
            }
            .onChange(of: viewModel.activeSessionId) { _, _ in
                // Chatwechsel: Scrollposition des vorherigen Chats nicht übernehmen.
                userScrolledUp = false
                DispatchQueue.main.async {
                    if viewModel.activeSession?.messages.isEmpty ?? true {
                        proxy.scrollTo("top", anchor: .top)
                    } else {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
            }
            // Texte der App (Quiz-Auswertung) stehen auf einmal da; ihre Höhe kennt der Chat erst nach dem
            // Zeichnen. Deshalb kurz danach noch einmal nach unten.
            .task(id: viewModel.activeSession?.messages.last?.id) {
                guard !viewModel.isStreaming, viewModel.activeSession?.messages.last?.role == "assistant" else { return }
                for pause in [350, 700] {
                    try? await Task.sleep(for: .milliseconds(pause))
                    guard !Task.isCancelled, !userScrolledUp, !viewModel.isStreaming else { return }
                    scrollToBottom(proxy: proxy, animated: true)
                }
            }
            .onChange(of: viewModel.isStreaming) { _, streaming in
                if !streaming && !userScrolledUp {
                    scrollToBottom(proxy: proxy, animated: true)
                }
            }
        }
    }

    @ViewBuilder
    private var messageRows: some View {
        Color.clear.frame(height: 0).id("top")
        if let session = viewModel.activeSession {
            let messagesToShow = session.messages.filter { $0.role != "tool" }

            if messagesToShow.isEmpty {
                emptyChatState
            } else {
                if let document = session.document { DocumentSourceChip(document: document) }
                let items = ChatRowItem.items(from: messagesToShow)
                ForEach(items) { item in
                    switch item {
                    case .turn(let turn):
                        AssistantTurnRow(
                            messages: turn,
                            isRunning: viewModel.isStreaming && item.id == items.last?.id,
                            fontScale: viewModel.chatFontSize,
                            row: { message, isLastInTurn in
                                messageRow(message, isLast: isLastInTurn && item.id == items.last?.id,
                                           prevMessage: nil, embedded: true)
                            }
                        )
                        .id(item.id)
                    case .single(let message):
                        messageRow(message, isLast: item.id == items.last?.id,
                                   prevMessage: nil, embedded: false)
                    }
                }
            }
        } else {
            emptyChatState
        }
        Color.clear.frame(height: 1).id("bottom")
    }

    /// Eine Nachricht mit zehntausenden Wörtern ist viel höher, als die Lazy-Liste schätzt. Sie springt dann hinter
    /// den Text, wo nichts steht, und der Chat wirkt leer.
    private var hasHugeMessage: Bool {
        viewModel.activeSession?.messages.contains { $0.content.utf8.count > 40_000 } ?? false
    }

    /// Alle Zeilen mit ihrer echten Höhe, nur für solche Chats und nur bis 40 Nachrichten (eine Web-Ansicht je Antwort).
    private var needsRealHeights: Bool {
        hasHugeMessage && (viewModel.activeSession?.messages.count ?? 0) <= 40
    }

    private var emptyChatState: some View {
        StartPageView(viewModel: viewModel,
                      onPrefill: { inputText = $0 },
                      onScreenshot: captureAndSend,
                      onShowAllTopics: {
                          isSidebarVisible = true
                          viewModel.showAllTopicsInSidebar()
                      })
    }

    // Rate-limiting für automatisches Scrollen (max alle 100ms)
    @State private var lastScrollTime: Date = .distantPast

    private func debouncedScrollToBottom(proxy: ScrollViewProxy) {
        guard viewModel.isStreaming else { return }
        let now = Date()
        if now.timeIntervalSince(lastScrollTime) > 0.15 {
            lastScrollTime = now
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    private func scrollToBottom(proxy: ScrollViewProxy, animated: Bool) {
        if animated, !hasHugeMessage {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        } else {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    /// Eine Nachrichtenzeile mit allen Aktionen (Bearbeiten, Retry, Rollback).
    private func messageRow(_ message: ChatMessage, isLast: Bool, prevMessage: ChatMessage?, embedded: Bool) -> some View {
        MessageRow(
            viewModel: viewModel,
            message: message,
            isLast: isLast,
            prevMessage: prevMessage,
            isStreaming: viewModel.isStreaming,
            embedded: embedded,
            fontScale: viewModel.chatFontSize,
            userScrolledUp: $userScrolledUp,
            onEditFromUserMessage: { msg in
                userScrolledUp = false
                if let text = viewModel.branchFromUserMessageForEditing(id: msg.id) {
                    inputText = text
                }
            },
            onRetryFailed: { msg in
                userScrolledUp = false
                viewModel.retryFailedExchange(assistantMessageId: msg.id)
            },
            onRollbackFailed: { msg in
                userScrolledUp = false
                if let text = viewModel.rollbackFailedExchange(assistantMessageId: msg.id) {
                    inputText = text
                }
            }
        )
    }

    // MARK: Aktionen

    // Hinweis: Slash-Befehle (/compact, /clear, /model, ...) werden bereits von
    // InputArea.handleSend() über die SlashCommandRegistry abgefangen, BEVOR send() hier
    // überhaupt aufgerufen wird. send() sieht daher nie einen "/"-Text — es gab hier zuvor
    // eine zweite, redundante und mit der Registry inkonsistente /compact-/clear-/help-
    // Behandlung (toter Code, nie erreicht), die entfernt wurde.
    func send() {
        guard !inputText.isEmpty || lastCapturedImage != nil else { return }
        let text = inputText.isEmpty ? L("Was ist auf diesem Screenshot zu sehen? Erkläre es mir.") : inputText

        let imageToEncode = lastCapturedImage
        inputText = ""
        lastCapturedImage = nil
        userScrolledUp = false
        performSend(text: text, image: imageToEncode)
    }

    /// Vertikale Einrückung von Fortsetzungs-Nachrichten (Assistant nach Assistant).
    /// Als Helper statt Ternary-Kaskade im View-Body: entlastet den Type-Checker.
    static func continuationPadding(isContinuation: Bool, prevWasToolOnly: Bool) -> CGFloat {
        if !isContinuation { return 0 }
        return prevWasToolOnly ? -32 : -20
    }

    private func performSend(text: String, image: NSImage?) {
        Task {
            let base64 = await Task.detached(priority: .userInitiated) {
                image.flatMap { ScreenshotManager.shared.imageToBase64($0) }
            }.value
            await MainActor.run {
                viewModel.sendMessage(text: text, imageBase64: base64)
            }
        }
    }

    /// Stellt die aktuelle Eingabe (Text und/oder Screenshot) in die Warteschlange, statt sie
    /// sofort zu senden – für Folgefragen, während das Modell noch an der vorherigen Antwort
    /// generiert. Wird automatisch nachgereicht, sobald `viewModel.isStreaming` auf false wechselt.
    func enqueue() {
        guard !inputText.isEmpty || lastCapturedImage != nil else { return }
        let text = inputText.isEmpty ? L("Was ist auf diesem Screenshot zu sehen? Erkläre es mir.") : inputText

        let imageToEncode = lastCapturedImage
        inputText = ""
        lastCapturedImage = nil

        Task {
            let base64 = await Task.detached(priority: .userInitiated) {
                imageToEncode.flatMap { ScreenshotManager.shared.imageToBase64($0) }
            }.value
            await MainActor.run {
                viewModel.enqueueMessage(text: text, imageBase64: base64)
            }
        }
    }

    func captureAndSend() {
        ScreenshotManager.shared.captureScreenshot { image in
            if let image = image {
                DispatchQueue.main.async { self.lastCapturedImage = image }
            }
        }
    }
}

// MARK: - MessageRow
//
// Eine Zeile der Nachrichtenliste als eigenes Struct: entlastet den Type-Checker und trennt die
// Listen- von der Scroll-Logik.

struct MessageRow: View {
    let viewModel: ChatViewModel
    let message: ChatMessage
    let isLast: Bool
    let prevMessage: ChatMessage?
    let isStreaming: Bool
    /// Teil eines Antwort-Blocks: Bubble zeigt nur Ergebnisse (siehe AssistantTurnRow).
    var embedded: Bool = false
    let fontScale: Double
    @Binding var userScrolledUp: Bool
    // Fehler-Aktionen, die den Chat-Zustand und das Eingabefeld der ChatView brauchen.
    let onEditFromUserMessage: (ChatMessage) -> Void
    let onRetryFailed: (ChatMessage) -> Void
    let onRollbackFailed: (ChatMessage) -> Void

    private var isContinuation: Bool {
        prevMessage?.role == message.role && message.role == "assistant"
    }

    /// Vertikale Einrückung von Fortsetzungs-Nachrichten (Assistant nach Assistant).
    private var extraPadding: CGFloat {
        if !isContinuation { return 0 }
        let prevWasToolOnly = prevMessage?.role == "assistant"
            && (prevMessage?.content.isEmpty ?? false)
            && !(prevMessage?.toolCalls?.isEmpty ?? true)
        return prevWasToolOnly ? -32 : -20
    }

    var body: some View {
        Group {
            if message.role == "document" {
                DocumentBadgeView(message: message)
                    .padding(.horizontal, 10)
                    .padding(.top, extraPadding)
                    .id(message.id)
            } else {
                MessageBubble(
                    message: message,
                    chatViewModel: viewModel,
                    isStreaming: isStreaming && isLast,
                    isContinuation: isContinuation,
                    embedded: embedded,
                    fontScale: fontScale,
                    canRegenerate: message.role == "assistant" && isLast && !isStreaming,
                    readAloudEnabled: viewModel.readAloudEnabled,
                    onRegenerate: {
                        userScrolledUp = false
                        viewModel.regenerateLastAnswer()
                    },
                    onExplainDifferently: message.role == "assistant" ? {
                        userScrolledUp = false
                        viewModel.sendMessage(
                            text: "Erkläre das gerade Erklärte nochmal auf eine andere Art – " +
                                  "nutze eine andere Analogie, ein anderes Beispiel oder einen anderen Blickwinkel."
                        )
                    } : nil,
                    onCheckConfidence: message.role == "assistant" ? {
                        userScrolledUp = false
                        viewModel.sendMessage(text: """
                            Reflektiere kritisch über deine letzte Antwort und schätze deine Konfidenz ein.

                            Gehe dabei so vor:
                            1. Identifiziere die einzelnen Kernaussagen deiner Antwort.
                            2. Ordne jede Aussage einer dieser Kategorien zu:
                               - ✅ **Sicher** – gut etabliertes, stabiles Wissen
                               - ⚠️ **Mittel** – plausibel, aber möglicherweise veraltet, vereinfacht oder kontextabhängig
                               - ❌ **Unsicher** – Spekulation, außerhalb meines verlässlichen Wissens, oder schwer überprüfbar
                            3. Erkläre kurz, *warum* du die Einordnung so vorgenommen hast.
                            4. Nenne konkret, was der Nutzer unbedingt nochmal selbst verifizieren sollte.

                            Sei dabei ehrlich – ein „Ich weiß das nicht mit Sicherheit“ ist wertvoller als eine falsche Gewissheit.
                            """)
                    } : nil,
                    // Ohne Web-Recherche kein „Verifizieren“.
                    onVerify: message.role == "assistant" && viewModel.searchEnabled ? {
                        userScrolledUp = false
                        viewModel.verifyLastResponse()
                    } : nil,
                    // Während einer laufenden Antwort deaktiviert, damit keine unvollständige Antwort als Zweig
                    // kopiert wird.
                    onBranch: message.role == "assistant" && !isStreaming ? {
                        viewModel.branchFromMessage(id: message.id)
                    } : nil,
                    // Fehler-UX: Rollback/Bearbeiten für Nutzer-Nachrichten, Retry/Rollback für
                    // fehlgeschlagene Antworten.
                    onEditFromHere: message.role == "user" ? {
                        onEditFromUserMessage(message)
                    } : nil,
                    onRetryFailed: message.role == "assistant" ? {
                        onRetryFailed(message)
                    } : nil,
                    onRollbackFailed: message.role == "assistant" ? {
                        onRollbackFailed(message)
                    } : nil
                )
                // .equatable() ist nötig: SwiftUI nutzt den ==-Vergleich von MessageBubble nur mit diesem Modifier.
                // Ohne ihn würde jede Bubble bei jedem Token-Batch neu berechnet.
                .equatable()
                .id(message.id)
                .padding(.top, extraPadding)
            }
        }
    }
}

/// Label mit Text, im kompakten Header nur das Symbol.
struct AdaptiveLabelStyle: LabelStyle {
    let compact: Bool
    func makeBody(configuration: Configuration) -> some View {
        if compact {
            configuration.icon
        } else {
            HStack(spacing: 4) { configuration.icon; configuration.title }
        }
    }
}

// MARK: - Antwort-Blöcke

/// Zeile der Nachrichtenliste: einzelne Nachricht (Nutzer, System, Dokument) oder eine komplette
/// Antwort des Modells aus mehreren aufeinanderfolgenden Assistenten-Nachrichten.
enum ChatRowItem: Identifiable {
    case single(ChatMessage)
    case turn([ChatMessage])

    var id: UUID {
        switch self {
        case .single(let message): return message.id
        case .turn(let messages): return messages[0].id
        }
    }

    static func items(from messages: [ChatMessage]) -> [ChatRowItem] {
        var items: [ChatRowItem] = []
        var turn: [ChatMessage] = []
        for message in messages {
            if message.role == "assistant" {
                turn.append(message)
            } else {
                if !turn.isEmpty { items.append(.turn(turn)); turn = [] }
                items.append(.single(message))
            }
        }
        if !turn.isEmpty { items.append(.turn(turn)) }
        return items
    }
}

/// Eine Antwort: Avatar, darüber die Arbeitsschritte, darunter die Ergebnisse (Plot, Simulation,
/// Quizkarte, Antworttext).
struct AssistantTurnRow<Row: View>: View {
    let messages: [ChatMessage]
    let isRunning: Bool
    var fontScale: Double = 1
    let row: (ChatMessage, Bool) -> Row

    /// Arbeitsschritte sichtbar? Sonst steht die Antwortblase oben und der Avatar richtet sich
    /// nach ihrer ersten Zeile.
    private var showsSteps: Bool {
        !WorkStep.steps(from: messages).isEmpty || (isRunning && !messages.contains(where: WorkStep.hasAnswerText))
    }

    var body: some View {
        let showsSteps = self.showsSteps
        HStack(alignment: .top, spacing: DS.Space.m) {
            VersoBrandIcon(size: AnswerBubble.avatarSize)
                .padding(.top, showsSteps ? 2 : AnswerBubble.avatarTopPadding(fontScale: fontScale))
            VStack(alignment: .leading, spacing: DS.Space.s) {
                if showsSteps {
                    WorkStepsView(messages: messages, isRunning: isRunning)
                        .equatable()
                }
                let placed = ChatViewModel.placedOutputs(in: messages)
                ForEach(messages.filter { !placed.contains($0.id) }) { message in
                    row(message, message.id == messages.last?.id)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Temporärer Chat

/// Hinweis im Chat-Kopf, dass der Chat nicht gespeichert wird, mit dem Knopf, ihn doch zu behalten.
struct TemporaryChatChip: View {
    let canKeep: Bool
    let onKeep: () -> Void

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Label(L("Temporär"), systemImage: SimplifiedChatMode.temporary.symbol)
                .foregroundStyle(.secondary)
                .help(L("Dieser Chat wird nicht gespeichert. Er verschwindet, sobald du das Fenster schließt oder einen neuen beginnst."))
            if canKeep {
                Button(L("Speichern"), action: onKeep)
                    .buttonStyle(.plain)
                    .foregroundStyle(DS.Ink.accent)
                    .help(L("Diesen Chat dauerhaft behalten"))
            }
        }
        .uiFont(size: 11, weight: .medium, design: .rounded)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(DS.Surface.chip))
        .fixedSize()
    }
}

// MARK: - Hinweis nach „Als Karte merken“

private struct FlashcardNoticeView: View {
    let notice: FlashcardNotice
    let onShow: () -> Void
    let onUndo: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(notice.isError ? Color.orange : DS.Accent.emerald)
            Text(notice.text)
                .uiFont(size: 12, weight: .medium, design: .rounded)
            if !notice.isError {
                Divider().frame(height: 12)
                Button(L("Ansehen"), action: onShow).buttonStyle(.plain).foregroundStyle(DS.Ink.accent)
                Button(L("Rückgängig"), action: onUndo).buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        .uiFont(size: 12, weight: .medium, design: .rounded)
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, 7)
        .background(Capsule().fill(DS.Surface.pill).shadow(color: .black.opacity(0.12), radius: 10, y: 3))
        .overlay(Capsule().stroke(DS.Ink.hairline, lineWidth: 0.75))
        .task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            onDismiss()
        }
    }
}

// MARK: - Hinweis: Modell kommt mit Werkzeugen nicht zurecht

private struct ToolTroubleBanner: View {
    let model: String
    let onSwitch: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.s) {
            Image(systemName: "signpost.right").foregroundStyle(DS.Ink.accent).padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("„\(model)“ tut sich mit Werkzeugen schwer")).uiFont(size: 12, weight: .semibold, design: .rounded)
                Text(L("Geführt gibt Verso die Schritte vor. Das klappt mit kleineren Modellen meist besser."))
                    .uiFont(size: 11).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: DS.Space.s)
            Button(L("Auf Geführt umstellen"), action: onSwitch).buttonStyle(SoftActionButtonStyle())
            Button(action: onDismiss) { Image(systemName: "xmark").uiFont(size: 10, weight: .bold).foregroundStyle(.secondary) }
                .buttonStyle(.plain).accessibilityLabel(L("Hinweis ausblenden"))
        }
        .padding(DS.Space.m)
        .frame(maxWidth: 560)
        .glassSurface(cornerRadius: DS.Radius.card, elevated: true)
    }
}

// MARK: - Hinweis des Verbindungswächters

private struct ConnectionIssueBanner: View {
    let issue: ConnectionIssue
    let moreCount: Int
    let onOpenSettings: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.s) {
            Image(systemName: "wifi.exclamationmark")
                .foregroundStyle(Color.orange)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(issue.title)
                    .uiFont(size: 12, weight: .semibold, design: .rounded)
                Text(issue.detail)
                    .uiFont(size: 11)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if moreCount > 0 {
                    Text(L("und \(moreCount) weitere Verbindung(en)"))
                        .uiFont(size: 11)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: DS.Space.s)
            Button(L("Einstellungen"), action: onOpenSettings)
                .buttonStyle(.plain)
                .uiFont(size: 12, weight: .medium, design: .rounded)
                .foregroundStyle(DS.Ink.accent)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .uiFont(size: 10, weight: .bold)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(L("Ausblenden – erscheint erst wieder, wenn die Verbindung einmal funktioniert hat und erneut ausfällt"))
            .accessibilityLabel(L("Hinweis ausblenden"))
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, 9)
        .frame(maxWidth: 560)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DS.Surface.pill)
            .shadow(color: .black.opacity(0.12), radius: 10, y: 3))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(DS.Ink.hairline, lineWidth: 0.75))
    }
}

// MARK: - Sidebar Resize & Drag Support

private struct FlowCursorModifier: ViewModifier {
    let cursor: NSCursor
    @State private var isPushed = false

    func body(content: Content) -> some View {
        content
            .onHover { isHovered in
                if isHovered && !isPushed {
                    cursor.push()
                    isPushed = true
                } else if !isHovered && isPushed {
                    NSCursor.pop()
                    isPushed = false
                }
            }
            .onDisappear {
                if isPushed {
                    NSCursor.pop()
                    isPushed = false
                }
            }
    }
}

private extension View {
    func flowCursor(_ cursor: NSCursor) -> some View {
        modifier(FlowCursorModifier(cursor: cursor))
    }
}

/// Seitenleiste mit gespeicherter Breite.
private struct SidebarColumn: View {
    @ObservedObject var viewModel: ChatViewModel
    @AppStorage("sidebarWidth") private var width: Double = 240
    @Environment(\.uiScale) private var scale

    var body: some View {
        // Große Schrift braucht mehr Platz: Die Mindestbreite wächst mit.
        SidebarView(viewModel: viewModel)
            .frame(width: CGFloat(max(195 * max(1, scale), min(width, 460))))
    }
}

private struct SidebarResizeHandle: View {
    @AppStorage("sidebarWidth") private var width: Double = 240
    @Binding var isVisible: Bool
    @Environment(\.uiScale) private var scale
    private var minWidth: Double { 195 * max(1, scale) }
    var maxWidth: Double = 460
    var collapseThreshold: Double = 140
    var defaultWidth: Double = 240

    @State private var isHovered = false
    @State private var isDragging = false
    @State private var dragStartWidth: Double? = nil

    var body: some View {
        ZStack {
            Color.clear
                .frame(width: 8)

            Rectangle()
                .fill(isHovered || isDragging ? DS.Ink.accent.opacity(0.40) : DS.Ink.hairline)
                .frame(width: isHovered || isDragging ? 2 : 1)
                // Beginnt und endet auf Höhe der Seitenleisten-Karte, nicht neben der Ampel.
                .padding(.top, DS.Layout.titlebarInset)
                .padding(.bottom, DS.Layout.cardMargin)
                .animation(.easeInOut(duration: 0.15), value: isHovered || isDragging)
        }
        .frame(width: 8)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .flowCursor(.resizeLeftRight)
        .onHover { isHovered = $0 }
        .gesture(
            DragGesture(coordinateSpace: .global)
                .onChanged { value in
                    if dragStartWidth == nil {
                        dragStartWidth = max(width, minWidth)
                        isDragging = true
                    }
                    guard let start = dragStartWidth else { return }
                    let proposed = start + Double(value.translation.width)
                    if proposed < collapseThreshold {
                        withAnimation(.snappy(duration: 0.25)) {
                            isVisible = false
                        }
                    } else {
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            width = max(minWidth, min(maxWidth, proposed))
                        }
                    }
                }
                .onEnded { _ in
                    dragStartWidth = nil
                    isDragging = false
                }
        )
        .onTapGesture(count: 2) {
            withAnimation(.snappy(duration: 0.2)) {
                width = defaultWidth
            }
        }
        .help(L("Seitenleiste anpassen (Ziehen zum Vergrößern/Verkleinern, Doppelklick zum Zurücksetzen)"))
    }
}

private struct SidebarEdgePullZone: View {
    @AppStorage("sidebarWidth") private var width: Double = 240
    @Binding var isVisible: Bool
    @Environment(\.uiScale) private var scale
    private var minWidth: Double { 195 * max(1, scale) }
    var maxWidth: Double = 460
    var defaultWidth: Double = 240

    @State private var isHovered = false
    @State private var isDragging = false
    /// Der Griff steht auf Höhe der Maus, nicht starr in der Mitte.
    @State private var mouseY: CGFloat?
    @State private var zoneHeight: CGFloat = 0
    private static let gripHeight: CGFloat = 48
    private static let topInset: CGFloat = 42

    private var gripOffset: CGFloat {
        guard let mouseY, zoneHeight > Self.gripHeight else { return 0 }
        let half = Self.gripHeight / 2
        return min(max(mouseY - Self.topInset, half), zoneHeight - half) - zoneHeight / 2
    }

    var body: some View {
        ZStack(alignment: .leading) {
            Color.clear
                .frame(width: 12)

            if isHovered || isDragging {
                Capsule()
                    .fill(DS.Ink.accent.opacity(0.45))
                    .frame(width: 4, height: Self.gripHeight)
                    .padding(.leading, 2)
                    .offset(y: gripOffset)
                    .transition(.opacity)
            }
        }
        .frame(width: 12)
        .frame(maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { zoneHeight = $0 }
        .padding(.top, Self.topInset) // Lässt die Fensterknöpfe (Traffic Lights) unberührt
        .contentShape(Rectangle())
        .flowCursor(.resizeRight)
        .onHover { isHovered = $0 }
        .onContinuousHover(coordinateSpace: .local) { phase in
            if case .active(let point) = phase { mouseY = point.y }
        }
        .gesture(
            DragGesture(coordinateSpace: .global)
                .onChanged { value in
                    if !isDragging {
                        isDragging = true
                        withAnimation(.snappy(duration: 0.2)) {
                            isVisible = true
                        }
                    }
                    let proposed = minWidth + Double(value.translation.width)
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        width = max(minWidth, min(maxWidth, proposed))
                    }
                }
                .onEnded { _ in
                    isDragging = false
                }
        )
        .onTapGesture {
            withAnimation(.snappy(duration: 0.25)) {
                isVisible = true
            }
        }
        .help(L("Seitenleiste herausziehen (Ziehen oder Klicken)"))
    }
}
