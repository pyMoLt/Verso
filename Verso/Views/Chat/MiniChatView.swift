import SwiftUI

/// Mini-Fenster unter dem Menüleisten-Symbol: derselbe Chat wie im Hauptfenster, nur klein.
struct MiniChatView: View {
    struct Actions {
        var capture: () -> Void = {}
        var openMain: () -> Void = {}
        var close: () -> Void = {}
        var newChat: () -> Void = {}
        var clipboard: () -> Void = {}
        var learn: () -> Void = {}
    }

    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject var input: MiniChatInput
    @ObservedObject private var reader = ReadAloudController.shared
    var actions = Actions()

    private var messages: [ChatMessage] { (viewModel.activeSession?.messages ?? []).filter { $0.role != "tool" } }

    var body: some View {
        VStack(spacing: 0) {
            header
            if messages.isEmpty { quickActions } else { CompactConversation(viewModel: viewModel, input: input) }
            if reader.isActive, reader.sessionId == viewModel.activeSessionId { readerRow }
            InputArea(viewModel: viewModel, inputText: $input.text, lastCapturedImage: $input.image,
                      send: { submit(queue: false) }, enqueue: { submit(queue: true) }, capture: actions.capture,
                      cancel: { viewModel.cancelStreaming() }, addSystemMessage: { viewModel.addSystemMessage(text: $0) })
        }
        .background { ColorFieldBackground(accent: viewModel.appearance.accent, background: viewModel.appearance.background).ignoresSafeArea() }
        .ignoresSafeArea(.container, edges: .top)
        .onReceive(NotificationCenter.default.publisher(for: .quoteIntoInput)) { note in
            if let text = note.userInfo?["text"] as? String { input.text = InputArea.quoting(text, into: input.text) }
        }
        .appAppearance(viewModel.appearance, language: viewModel.appLanguage, scale: viewModel.chatFontSize)
    }

    private var header: some View {
        HStack(spacing: DS.Space.s) {
            VersoBrandIcon(size: 20)
            Menu {
                ForEach(MenuBarController.recentChats(viewModel)) { chat in
                    Button { viewModel.activeSessionId = chat.id } label: {
                        if chat.id == viewModel.activeSessionId { Label(chat.displayTitle, systemImage: "checkmark") } else { Text(chat.displayTitle) }
                    }
                }
            } label: {
                Text(viewModel.activeSession?.displayTitle ?? L("Neuer Chat"))
                    .uiFont(size: 13, weight: .semibold, design: .rounded).lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .help(L("Letzte Chats"))
            // Freie Fläche zum Verschieben des Fensters.
            PanelDragHandle().frame(maxWidth: .infinity).frame(height: 28)
                .help(L("Ziehen zum Verschieben, Doppelklick setzt es zurück unter das Symbol"))
            button("square.and.pencil", L("Neuer Chat"), actions.newChat)
            button(input.isPinned ? "pin.fill" : "pin", input.isPinned ? L("Nicht mehr im Vordergrund halten") : L("Im Vordergrund halten")) { input.isPinned.toggle() }
            button("arrow.up.left.and.arrow.down.right", L("Im Hauptfenster öffnen"), actions.openMain)
            button("xmark", L("Schließen"), actions.close)
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.top, DS.Space.s)
        .padding(.bottom, 4)
    }

    private func button(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).uiFont(size: 12, weight: .semibold).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(symbol == "pin.fill" ? DS.Ink.accent : .secondary)
        .help(help)
        .accessibilityLabel(help)
    }

    // MARK: Leer: Schnellaktionen

    private var quickActions: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                Text(L("Was möchtest du verstehen?")).uiFont(size: 17, weight: .semibold, design: .rounded)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: DS.Space.s), GridItem(.flexible())], spacing: DS.Space.s) {
                    tile("camera.viewfinder", L("Bildausschnitt"), L("Auswählen und fragen"), actions.capture)
                    tile("doc.on.clipboard", L("Zwischenablage"), L("Text oder Bild erklären"), actions.clipboard)
                    tile("rectangle.on.rectangle.angled", L("Lernen"),
                         viewModel.dueFlashcardsCount > 0 ? L("\(viewModel.dueFlashcardsCount) Karten fällig") : L("Nichts fällig"), actions.learn)
                    tile("macwindow", L("Hauptfenster"), L("Themen, Karten, Pläne"), actions.openMain)
                }
                let recent = MenuBarController.recentChats(viewModel).prefix(4)
                if !recent.isEmpty {
                    Text(L("Weiter, wo du warst")).uiFont(size: 12, weight: .semibold, design: .rounded).foregroundStyle(.secondary).padding(.top, 4)
                    VStack(spacing: 0) {
                        ForEach(Array(recent)) { chat in
                            Button { viewModel.activeSessionId = chat.id } label: {
                                HStack(spacing: DS.Space.s) {
                                    let topic = viewModel.topic(for: chat)
                                    TopicDot(color: topic?.color.color ?? NoTopicStyle.color, hollow: topic == nil)
                                    Text(chat.displayTitle).lineLimit(1)
                                    Spacer(minLength: 0)
                                    Text(chat.lastActivityDate.formatted(.relative(presentation: .named).locale(Loc.locale)))
                                        .uiFont(.caption).foregroundStyle(.secondary).fixedSize()
                                }
                                .uiFont(size: 13, design: .rounded)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(DS.Space.l)
        }
    }

    private func tile(_ symbol: String, _ title: String, _ detail: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: symbol).uiFont(size: 16, weight: .medium).foregroundStyle(DS.Ink.accent).frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).uiFont(size: 13, weight: .semibold, design: .rounded).lineLimit(1)
                    Text(detail).uiFont(size: 11).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DS.Surface.chip))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var readerRow: some View {
        HStack(spacing: DS.Space.m) {
            Image(systemName: "speaker.wave.2.fill").foregroundStyle(DS.Ink.accent)
            Text(L("Liest vor")).uiFont(size: 12, weight: .medium, design: .rounded)
            Spacer()
            button(reader.state == .playing ? "pause.fill" : "play.fill", reader.state == .playing ? L("Pause") : L("Weiter")) { reader.togglePause() }
            button("stop.fill", L("Vorlesen beenden")) { reader.stop() }
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, 4)
        .background(Capsule().fill(DS.Surface.pill))
        .padding(.horizontal, DS.Space.l)
    }

    private func submit(queue: Bool) {
        guard !input.text.isEmpty || input.image != nil else { return }
        let text = input.text.isEmpty ? L("Was ist auf diesem Screenshot zu sehen? Erkläre es mir.") : input.text
        let image = input.image
        input.text = ""
        input.image = nil
        Task {
            let base64 = await Task.detached(priority: .userInitiated) { image.flatMap { ScreenshotManager.shared.imageToBase64($0) } }.value
            if queue { viewModel.enqueueMessage(text: text, imageBase64: base64) } else { viewModel.sendMessage(text: text, imageBase64: base64) }
        }
    }
}

/// Verlauf des geöffneten Chats in klein (Mini-Fenster und Overlay).
struct CompactConversation: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject var input: MiniChatInput
    @ObservedObject private var reader = ReadAloudController.shared
    @State private var scrolledUp = false

    private var messages: [ChatMessage] { (viewModel.activeSession?.messages ?? []).filter { $0.role != "tool" } }

    private var isReading: Bool { reader.isActive && reader.sessionId == viewModel.activeSessionId }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    let items = ChatRowItem.items(from: messages)
                    ForEach(items) { item in
                        switch item {
                        case .turn(let turn):
                            AssistantTurnRow(messages: turn, isRunning: viewModel.isStreaming && item.id == items.last?.id, fontScale: scale) { message, isLast in
                                row(message, isLast: isLast && item.id == items.last?.id, embedded: true)
                            }
                            .id(item.id)
                        case .single(let message):
                            row(message, isLast: item.id == items.last?.id, embedded: false)
                        }
                    }
                    Color.clear.frame(height: 1).id("mini-end")
                }
                .padding(.vertical, DS.Space.s)
                .padding(.horizontal, 6)
                .background(ScrollBottomDetector(onScrolled: { scrolledUp = true }, onScrollEnded: { if $0 { scrolledUp = false } }))
            }
            .id(viewModel.activeSessionId)   // eigene Scrollfläche je Chat, siehe ChatView
            // Die Antworten melden ihre Höhe erst nach dem Zeichnen: am Ende verankert bleiben statt einmal springen.
            // Beim Vorlesen läuft der Verlauf zum Satz mit; der feste Anker zöge ihn bei jeder Untertitelzeile zurück.
            .defaultScrollAnchor(isReading ? nil : .bottom)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
                if !scrolledUp, !isReading { proxy.scrollTo("mini-end", anchor: .bottom) }
            }
            .onAppear { settle(proxy) }
            .onChange(of: viewModel.activeSessionId) { _, _ in scrolledUp = false; settle(proxy) }
            .onChange(of: viewModel.activeSession?.messages.last?.content) { _, _ in if !scrolledUp, !isReading { proxy.scrollTo("mini-end", anchor: .bottom) } }
            .onChange(of: messages.count) { _, _ in scrolledUp = false; proxy.scrollTo("mini-end", anchor: .bottom) }
        }
    }

    private func settle(_ proxy: ScrollViewProxy) {
        for delay in [0, 0.15, 0.4, 0.9] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { if !scrolledUp { proxy.scrollTo("mini-end", anchor: .bottom) } }
        }
    }

    private var scale: Double { viewModel.chatFontSize * 0.94 }

    private func row(_ message: ChatMessage, isLast: Bool, embedded: Bool) -> some View {
        MessageRow(viewModel: viewModel, message: message, isLast: isLast, prevMessage: nil, isStreaming: viewModel.isStreaming, embedded: embedded,
                   fontScale: scale, userScrolledUp: $scrolledUp,
                   onEditFromUserMessage: { if let text = viewModel.branchFromUserMessageForEditing(id: $0.id) { input.text = text } },
                   onRetryFailed: { viewModel.retryFailedExchange(assistantMessageId: $0.id) },
                   onRollbackFailed: { if let text = viewModel.rollbackFailedExchange(assistantMessageId: $0.id) { input.text = text } })
    }
}
