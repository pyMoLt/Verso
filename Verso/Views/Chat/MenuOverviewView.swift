import SwiftUI

/// Übersicht unter dem Menüleisten-Symbol: die drei Wege zur Frage groß, darunter der aktuelle Chat,
/// Lernen und alles, was auch im Rechtsklick-Menü steht. Nichts liegt tiefer als zwei Klicks.
struct MenuOverviewView: View {
    struct Actions {
        var capture: () -> Void = {}
        var overlay: () -> Void = {}
        var openMini: () -> Void = {}
        var openChat: (UUID) -> Void = { _ in }
        var newChat: () -> Void = {}
        var ask: (String) -> Void = { _ in }
        var clipboard: () -> Void = {}
        var explainSelection: () -> Void = {}
        var learn: () -> Void = {}
        var openMain: () -> Void = {}
        var settings: () -> Void = {}
        var readAnswer: () -> Void = {}
        var resized: (CGFloat) -> Void = { _ in }
        var drop: ([URL]) -> Bool = { _ in false }
        var quit: () -> Void = {}
    }

    static let width: CGFloat = 340

    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject private var reader = ReadAloudController.shared
    var actions = Actions()
    @State private var question = ""
    @State private var isDropTarget = false
    @FocusState private var isAsking: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            if viewModel.reviewSession != nil {
                CompactReview(viewModel: viewModel, openMain: actions.openMain)
            } else {
                overview
            }
        }
        .padding(DS.Space.m)
        .padding(.top, 4)
        .overlay(alignment: .top) { MoveGrip() }
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.background.opacity(0.92))
                    .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(DS.Ink.accent, style: StrokeStyle(lineWidth: 2, dash: [7, 5])).padding(8) }
                    .overlay { Label(L("Zum Fragen hier ablegen"), systemImage: "tray.and.arrow.down").uiFont(size: 15, weight: .semibold, design: .rounded).foregroundStyle(DS.Ink.accent) }
            }
        }
        .dropDestination(for: URL.self) { files, _ in actions.drop(files.filter(\.isFileURL)) } isTargeted: { isDropTarget = $0 }
        .frame(width: Self.width * max(1, viewModel.chatFontSize))
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { actions.resized($0) }
        .background { ColorFieldBackground(accent: viewModel.appearance.accent, background: viewModel.appearance.background).ignoresSafeArea() }
        .appAppearance(viewModel.appearance, language: viewModel.appLanguage, scale: viewModel.chatFontSize)
        .onAppear { isAsking = true }
    }

    @ViewBuilder
    private var overview: some View {
            askField
            HStack(spacing: DS.Space.s) {
                ForEach(Array(viewModel.tuning.overviewTiles.enumerated()), id: \.element) { index, item in
                    MenuTile(symbol: symbol(item), title: item.shortTitle, key: item.hotkey.flatMap(viewModel.shortcut), prominent: index == 0) { run(item) }
                        .disabled(!isEnabled(item))
                        .contextMenu { tileMenu(at: index) }
                        .help(item.title)
                }
            }
            currentChat
            VStack(spacing: 0) {
                ForEach(rows) { item in
                    MenuRow(symbol: symbol(item), title: item.title, detail: detail(item)) { run(item) }.disabled(!isEnabled(item))
                }
            }
            recentChats
            Divider().opacity(0.6)
            footer
    }

    private var askField: some View {
        HStack(spacing: DS.Space.s) {
            TextField(continued ?? L("Frage stellen …"), text: $question)
                .textFieldStyle(.plain)
                .uiFont(size: 14, design: .rounded)
                .focused($isAsking)
                .onSubmit(ask)
            Button(action: ask) {
                Image(systemName: "arrow.up").uiFont(size: 11, weight: .bold).foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(trimmed.isEmpty ? AnyShapeStyle(Color.secondary.opacity(0.3)) : AnyShapeStyle(DS.Accent.brandGradient)))
            }
            .buttonStyle(.plain)
            .disabled(trimmed.isEmpty)
            .accessibilityLabel(L("Senden"))
        }
        .padding(.leading, DS.Space.m).padding(.trailing, 6).padding(.vertical, 6)
        .glassSurface(cornerRadius: DS.Radius.pill, elevated: true)
    }

    /// Geht die Frage im laufenden Chat weiter, steht das im Feld.
    private var continued: String? {
        guard let chat = viewModel.activeSession, !chat.messages.isEmpty, MenuBarController.isFresh(chat) else { return nil }
        return L("Weiter in „\(chat.displayTitle)“ …")
    }

    private var trimmed: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func ask() {
        let text = trimmed
        guard !text.isEmpty else { return }
        question = ""
        actions.ask(text)
    }

    // MARK: Kacheln und Zeilen

    /// Was keine Kachel ist, steht darunter: Beim Umbelegen geht nichts verloren. Vorlesen sitzt sonst am aktuellen Chat.
    private var rows: [OverviewItem] {
        OverviewItem.allCases.filter { !viewModel.tuning.overviewTiles.contains($0) && $0 != .readAnswer && ($0 != .overlay || viewModel.overlayEnabled) }
    }

    private var isReading: Bool { reader.isActive && reader.messageId == viewModel.lastReadableAnswerId }

    private func symbol(_ item: OverviewItem) -> String {
        item == .readAnswer && isReading && reader.state != .paused ? "pause.fill" : item.symbol
    }

    private func isEnabled(_ item: OverviewItem) -> Bool {
        switch item {
        case .readAnswer: viewModel.lastReadableAnswerId != nil
        case .overlay: viewModel.overlayEnabled
        default: true
        }
    }

    private func detail(_ item: OverviewItem) -> String? {
        if item == .learn { return viewModel.dueFlashcardsCount > 0 ? L("\(viewModel.dueFlashcardsCount) fällig") : nil }
        return item.hotkey.flatMap(viewModel.shortcut)
    }

    private func run(_ item: OverviewItem) {
        switch item {
        case .screenshot: actions.capture()
        case .overlay: actions.overlay()
        case .mini: actions.openMini()
        case .newChat: actions.newChat()
        case .clipboard: actions.clipboard()
        case .selection: actions.explainSelection()
        // Fällige Karten gleich hier; ist nichts fällig, öffnet sich der Lernbereich.
        case .learn: if viewModel.dueFlashcardsCount > 0 { viewModel.startReview(.all) } else { actions.learn() }
        case .readAnswer: actions.readAnswer()
        }
    }

    /// Rechtsklick auf eine Kachel: andere Aktion hierher legen (eine schon belegte tauscht den Platz).
    @ViewBuilder
    private func tileMenu(at index: Int) -> some View {
        Text(L("Kachel belegen"))
        ForEach(OverviewItem.allCases) { item in
            Button { viewModel.setOverviewTile(item, at: index) } label: {
                Label(item.title, systemImage: viewModel.tuning.overviewTiles[index] == item ? "checkmark" : item.symbol)
            }
        }
    }

    // MARK: Aktueller Chat

    @ViewBuilder
    private var currentChat: some View {
        if let chat = viewModel.activeSession, !chat.messages.isEmpty {
            Button(action: actions.openMini) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        let topic = viewModel.topic(for: chat)
                        TopicDot(color: topic?.color.color ?? NoTopicStyle.color, hollow: topic == nil, symbol: topic?.symbol)
                        Text(chat.displayTitle).uiFont(size: 13, weight: .semibold, design: .rounded).lineLimit(1)
                        Spacer(minLength: 0)
                        if viewModel.isStreaming { ProgressView().controlSize(.mini) }
                        // Platz für den Lautsprecher, der darüber liegt.
                        if showsSpeaker { Color.clear.frame(width: 22, height: 1) }
                        Image(systemName: "chevron.right").uiFont(size: 9, weight: .bold).foregroundStyle(.tertiary)
                    }
                    Text(Self.snippet(chat, isStreaming: viewModel.isStreaming)).uiFont(size: 12).foregroundStyle(.secondary)
                        .lineLimit(3).multilineTextAlignment(.leading)
                }
                .padding(DS.Space.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Aktuellen Chat im Mini-Fenster öffnen"))
            .overlay(alignment: .topTrailing) { if showsSpeaker { speaker } }
        }
    }

    private var showsSpeaker: Bool { viewModel.lastReadableAnswerId != nil && !viewModel.tuning.overviewTiles.contains(.readAnswer) }

    private var speaker: some View {
        Button(action: actions.readAnswer) {
            Group {
                if isReading, reader.state == .preparing { ProgressView().controlSize(.mini) } else { Image(systemName: symbol(.readAnswer)) }
            }
            .uiFont(size: 12, weight: .semibold)
            .foregroundStyle(DS.Ink.accent)
            .frame(width: 26, height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 5).padding(.trailing, 25)
        .onHover { if $0 { viewModel.prewarmVoice() } }
        .help(isReading ? L("Vorlesen anhalten") : L("Letzte Antwort vorlesen"))
        .accessibilityLabel(isReading ? L("Vorlesen anhalten") : L("Letzte Antwort vorlesen"))
    }

    /// Anfang der letzten Antwort als Fließtext, sonst die letzte Frage. Endet an einem Satz oder Wort, nie mittendrin.
    static func snippet(_ chat: ChatSession, isStreaming: Bool = false) -> String {
        let text = { (message: ChatMessage) in (message.displayText ?? message.content).trimmingCharacters(in: .whitespacesAndNewlines) }
        if let answer = chat.messages.last(where: { $0.role == "assistant" && !text($0).isEmpty }) {
            let raw = String(answer.content.prefix(1_600)).components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            // Überschriften, Tabellen und Formelblöcke ergeben als Fließtext keinen Sinn.
            let prose = raw.filter { line in
                !line.isEmpty && !["#", "|", "[B", "```", "$$", "\\[", "---"].contains { line.hasPrefix($0) }
            }
            let lines = (prose.isEmpty ? raw : prose).map { ReadableText.clean($0).trimmingCharacters(in: CharacterSet(charactersIn: "#>-*| ")) }
            return shortened(lines.filter { !$0.isEmpty }.joined(separator: " "))
        }
        return isStreaming ? L("Antwort läuft …") : shortened(chat.messages.last { $0.role == "user" }.map(text) ?? "")
    }

    /// Etwa drei Zeilen: am letzten Satzende, das hineinpasst, sonst am letzten Wort.
    static func shortened(_ text: String, limit: Int = 125) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard flat.count > limit else { return flat }
        let head = String(flat.prefix(limit))
        if let end = head.ranges(of: /[.!?](?=\s)/).last?.upperBound, head.distance(from: head.startIndex, to: end) > limit / 2 { return String(head[..<end]) }
        let words = head.split(separator: " ").dropLast().joined(separator: " ")
        return words.trimmingCharacters(in: CharacterSet(charactersIn: ",;:–-(„\" ")) + " …"
    }

    @ViewBuilder
    private var recentChats: some View {
        let chats = MenuBarController.recentChats(viewModel).filter { $0.id != viewModel.activeSessionId }.prefix(viewModel.tuning.overviewRecentChats)
        if !chats.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(L("Letzte Chats")).uiFont(size: 11, weight: .semibold, design: .rounded).foregroundStyle(.secondary)
                    .padding(.horizontal, DS.Space.s).padding(.bottom, 2)
                ForEach(Array(chats)) { chat in MenuRow(symbol: "bubble.left", title: chat.displayTitle, detail: nil) { actions.openChat(chat.id) } }
            }
        }
    }

    /// Mit großer Schrift bleiben nur die Symbole; die Namen brächen sonst mitten im Wort um.
    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            footerRow(titles: true)
            footerRow(titles: false)
        }
    }

    private func footerRow(titles: Bool) -> some View {
        HStack(spacing: 0) {
            footerButton("macwindow", L("Hauptfenster"), titles, actions.openMain)
            footerButton("gearshape", L("Einstellungen"), titles, actions.settings)
            Spacer(minLength: 0)
            footerButton("power", L("Beenden"), titles, actions.quit)
        }
    }

    private func footerButton(_ symbol: String, _ title: String, _ showsTitle: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                if showsTitle { Text(title).lineLimit(1).fixedSize() }
            }
            .uiFont(size: 11.5, weight: .medium, design: .rounded)
            .padding(.horizontal, 7).padding(.vertical, 6).contentShape(Rectangle())
        }
        .help(title)
        .accessibilityLabel(title)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }
}

/// Greifleiste an der Oberkante: Daran lässt sich das Fenster ziehen.
struct MoveGrip: View {
    @State private var isHovered = false

    var body: some View {
        PanelDragHandle()
            .frame(height: 12)
            .overlay { Capsule().fill(Color.primary.opacity(isHovered ? 0.35 : 0.14)).frame(width: 36, height: 4).allowsHitTesting(false) }
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .help(L("Ziehen zum Verschieben, Doppelklick setzt es zurück unter das Symbol"))
    }
}

private struct MenuTile: View {
    let symbol: String, title: String, key: String?
    var prominent = false
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol).uiFont(size: 20, weight: .medium).frame(height: 24)
                    .foregroundStyle(prominent ? Color.white : DS.Ink.accent)
                Text(title).uiFont(size: 11.5, weight: .semibold, design: .rounded).lineLimit(1).minimumScaleFactor(0.8)
                Text(key ?? " ").uiFont(size: 10, design: .rounded).opacity(0.65).lineLimit(1)
            }
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.vertical, 10).padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .background {
                let shape = RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                if prominent { shape.fill(DS.Accent.brandGradient) } else { shape.fill(isHovered ? DS.Surface.selection : DS.Surface.chip) }
            }
            .brightness(prominent && isHovered ? 0.05 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
    }
}

private struct MenuRow: View {
    let symbol: String, title: String, detail: String?
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.s + 2) {
                Image(systemName: symbol).uiFont(size: 13, weight: .medium).foregroundStyle(DS.Ink.accent).frame(width: 20)
                Text(title).uiFont(size: 13, design: .rounded).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                if let detail { Text(detail).uiFont(size: 11, design: .rounded).foregroundStyle(.secondary).fixedSize() }
            }
            .padding(.horizontal, DS.Space.s).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isHovered ? DS.Surface.selection : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
