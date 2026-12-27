import SwiftUI
import AppKit

// MARK: - Bausteine für Themen

/// Farbpunkt eines Themas; hohl für „Ohne Thema“.
struct TopicDot: View {
    let color: Color
    var hollow = false
    var size: CGFloat = 8
    /// Eigenes Symbol des Themas statt des Punkts.
    var symbol: String? = nil
    var fixedWidth = false

    var body: some View {
        Group {
            if let symbol {
                Image(systemName: symbol)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.medium)
                    .foregroundStyle(color)
                    .frame(width: size * 1.6, height: size * 1.6)
            } else if hollow {
                Circle().strokeBorder(color, lineWidth: 1.5)
            } else {
                Circle().fill(color)
            }
        }
        // In Listen (`fixedWidth`) gleicher Platz wie der Punkt, damit die Namen fluchten.
        .frame(width: symbol == nil || fixedWidth ? size : size * 1.6, height: size)
        .accessibilityHidden(true)
    }
}

/// Untermenü „Thema“: bestehendes wählen, neues anlegen, ohne Thema.
struct TopicAssignMenu: View {
    @ObservedObject var viewModel: ChatViewModel
    let sessionId: UUID
    let currentTopicId: UUID?

    var body: some View {
        ForEach(viewModel.rootTopics.filter { !$0.isArchived || $0.id == currentTopicId }) { topic in
            item(topic, indent: false)
            ForEach(viewModel.subtopics(of: topic.id).filter { !$0.isArchived || $0.id == currentTopicId }) { sub in item(sub, indent: true) }
        }
        if !viewModel.topics.isEmpty { Divider() }
        Button(L("Neues Thema …")) {
            if let name = TopicPrompt.askName(title: L("Neues Thema")), let topic = viewModel.createTopic(name: name) {
                viewModel.assignTopic(topic.id, toSession: sessionId)
            }
        }
        Button(L("Ohne Thema")) { viewModel.assignTopic(nil, toSession: sessionId) }
            .disabled(currentTopicId == nil)
    }

    private func item(_ topic: Topic, indent: Bool) -> some View {
        Button {
            viewModel.assignTopic(topic.id, toSession: sessionId)
        } label: {
            if topic.id == currentTopicId {
                Label((indent ? "   " : "") + topic.name, systemImage: "checkmark")
            } else {
                Text((indent ? "   " : "") + topic.name)
            }
        }
    }
}

/// Kontextmenü eines Themas (Seitenleiste, Themenseite).
struct TopicContextMenu: View {
    @ObservedObject var viewModel: ChatViewModel
    let topic: Topic

    var body: some View {
        Button(L("Themenseite öffnen")) { viewModel.navigate(to: .topic(topic.id)) }
        Button(L("Neuer Chat in diesem Thema")) { viewModel.createNewChat(inTopic: topic.id) }
        if topic.isArchived {
            Button(L("Wiederherstellen")) { viewModel.restoreTopic(topic.id) }
        } else {
            Button(topic.pinnedAt == nil ? L("Anpinnen") : L("Nicht mehr anpinnen")) { viewModel.toggleTopicPin(topic.id) }
        }
        Divider()
        Button(L("Umbenennen …")) {
            if let name = TopicPrompt.askName(title: L("Thema umbenennen"), initial: topic.name) {
                viewModel.renameTopic(topic.id, to: name)
            }
        }
        Menu(L("Farbe")) {
            ForEach(TopicColor.allCases) { color in
                Button {
                    viewModel.updateTopic(topic.id) { $0.color = color }
                } label: {
                    if color == topic.color { Label(color.displayName, systemImage: "checkmark") } else { Text(color.displayName) }
                }
            }
        }
        Menu(L("Symbol")) {
            Button { viewModel.updateTopic(topic.id) { $0.symbol = nil } } label: {
                if topic.symbol == nil { Label(L("Farbpunkt"), systemImage: "checkmark") } else { Text(L("Farbpunkt")) }
            }
            Divider()
            ForEach(TopicSymbol.allCases) { symbol in
                Button { viewModel.updateTopic(topic.id) { $0.symbol = symbol.rawValue } } label: {
                    Label(topic.symbol == symbol.rawValue ? "✓ " + symbol.title : symbol.title, systemImage: symbol.rawValue)
                }
            }
        }
        if topic.parentId == nil {
            Button(L("Unterthema anlegen …")) {
                if let name = TopicPrompt.askName(title: L("Unterthema von „\(topic.name)“")) {
                    viewModel.createTopic(name: name, parentId: topic.id)
                }
            }
        }
        Button(L("Prüfungsdatum …")) {
            switch TopicPrompt.askExamDate(for: topic) {
            case .set(let date): viewModel.updateTopic(topic.id) { $0.examDate = date }
            case .clear: viewModel.updateTopic(topic.id) { $0.examDate = nil }
            case .cancel: break
            }
        }
        Button(L("Tageslimits …")) {
            if let limits = TopicPrompt.askDailyLimits(for: topic) {
                viewModel.updateTopic(topic.id) { $0.newCardsPerDay = limits.new; $0.reviewsPerDay = limits.reviews }
                viewModel.refreshFlashcardIndex()
            }
        }
        Menu(L("Anki-Export")) {
            Button(L("Anki-Paket (.apkg) mit Bildern …")) { _ = viewModel.exportAnkiPackage(.topic(topic.id)) }
            Button(L("Textdatei (ohne Bildkarten) …")) { _ = viewModel.exportAnki(.topic(topic.id)) }
        }
        .disabled(viewModel.cards(in: .topic(topic.id)).isEmpty)
        Menu(L("Lernzettel exportieren")) {
            Button(L("Als PDF …")) { viewModel.exportStudySheet(topicId: topic.id, asPDF: true) }
            Button(L("Als Markdown …")) { viewModel.exportStudySheet(topicId: topic.id, asPDF: false) }
        }
        Button(L("Glossar …")) { viewModel.overlay = .glossary(topicId: topic.id) }
        if viewModel.topics.count > 1 {
            Menu(L("Zusammenlegen mit")) {
                ForEach(viewModel.topics.filter { $0.id != topic.id && !$0.isArchived }.sorted { $0.name < $1.name }) { other in
                    Button(other.name) { viewModel.mergeTopic(topic.id, into: other.id) }
                }
            }
        }
        Divider()
        if !topic.isArchived {
            Button(L("Archivieren")) { viewModel.archiveTopic(topic.id) }
        }
        Button(L("Thema löschen …"), role: .destructive) { TopicPrompt.deleteAfterConfirmation(topic, viewModel: viewModel) }
    }
}

/// Chip im Chat-Kopf: Thema des Chats, Herkunft und Menü zum Ändern.
struct TopicChip: View {
    @ObservedObject var viewModel: ChatViewModel
    let session: ChatSession

    var body: some View {
        if let suggestion = session.suggestedTopicName, session.topicId == nil {
            suggestionChip(suggestion)
        } else {
            Menu {
                if let topic = viewModel.topic(for: session) {
                    Button(L("Themenseite öffnen")) { viewModel.navigate(to: .topic(topic.id)) }
                    Divider()
                }
                TopicAssignMenu(viewModel: viewModel, sessionId: session.id, currentTopicId: session.topicId)
            } label: {
                label
            }
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("Thema dieses Chats ändern"))
        }
    }

    private var label: some View {
        let topic = viewModel.topic(for: session)
        let color = topic?.color.color ?? NoTopicStyle.color
        return HStack(spacing: 5) {
            TopicDot(color: color, hollow: topic == nil, symbol: topic?.symbol)
            Text(topic?.name ?? L("Ohne Thema"))
                .uiFont(size: 11, weight: .semibold, design: .rounded)
                .lineLimit(1)
            if topic != nil, session.topicSource == .auto {
                Text(L("· automatisch"))
                    .uiFont(size: 11, design: .rounded)
                    .foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.down")
                .uiFont(size: 8, weight: .bold)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(color.opacity(topic == nil ? 0.08 : 0.14)))
        .accessibilityLabel(L("Thema: \(topic?.name ?? L("Ohne Thema"))"))
    }

    private func suggestionChip(_ name: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles").uiFont(size: 10, weight: .semibold).foregroundStyle(DS.Ink.accent)
            // Archiviertes Thema passt: wiederherstellen statt neu anlegen.
            let isArchived = viewModel.topics.contains { $0.isArchived && Topic.normalizedName($0.name) == Topic.normalizedName(name) }
            Text(isArchived ? L("„\(name)“ (archiviert) wiederherstellen?") : L("Neues Thema „\(name)“ anlegen?"))
                .uiFont(size: 11, weight: .medium, design: .rounded)
                .lineLimit(1)
            Button(isArchived ? L("Wiederherstellen") : L("Anlegen")) { viewModel.acceptSuggestedTopic(for: session.id) }
                .buttonStyle(.plain)
                .uiFont(size: 11, weight: .semibold, design: .rounded)
                .foregroundStyle(DS.Ink.accent)
            Menu {
                TopicAssignMenu(viewModel: viewModel, sessionId: session.id, currentTopicId: nil)
                Divider()
                Button(L("Vorschlag verwerfen")) { viewModel.dismissSuggestedTopic(for: session.id) }
            } label: {
                Text(L("Anderes …")).uiFont(size: 11, weight: .medium, design: .rounded).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(DS.Surface.selection))
    }
}

// MARK: - Abfragen (NSAlert, wie FolderPrompt)

enum TopicPrompt {
    static func askName(title: String, message: String? = nil, initial: String = "") -> String? {
        FolderPrompt.ask(title: title, message: message ?? L("Name des Themas:"), initial: initial)
    }

    enum DeleteChoice { case keepChats, trashChats, cancel }

    /// Fragt nach und legt das Thema in den Papierkorb.
    static func deleteAfterConfirmation(_ topic: Topic, viewModel: ChatViewModel) {
        switch confirmDelete(topic, chatCount: viewModel.sessions(inTopic: topic.id, includeSubtopics: false).count
                             + viewModel.sessions(inTopic: topic.id, includeSubtopics: false, archived: true).count) {
        case .keepChats: viewModel.deleteTopic(topic.id, trashChats: false)
        case .trashChats: viewModel.deleteTopic(topic.id, trashChats: true)
        case .cancel: break
        }
    }

    static func confirmDelete(_ topic: Topic, chatCount: Int) -> DeleteChoice {
        let alert = NSAlert()
        alert.messageText = L("Thema „\(topic.name)“ löschen?")
        alert.informativeText = chatCount == 0
            ? L("Das Thema enthält keine Chats und kommt in den Papierkorb.")
            : L("Das Thema kommt in den Papierkorb. Was soll mit den \(chatCount) Chats und ihren Karten passieren?")
        alert.addButton(withTitle: chatCount > 0 ? L("Nach „Ohne Thema“ verschieben") : L("In den Papierkorb"))
        if chatCount > 0 { alert.addButton(withTitle: L("In den Papierkorb")) }
        alert.addButton(withTitle: L("Abbrechen"))
        let response = ModalActivity.run { alert.runModal() }
        switch response {
        case .alertFirstButtonReturn: return .keepChats
        case .alertSecondButtonReturn where chatCount > 0: return .trashChats
        default: return .cancel
        }
    }

    /// Tageslimits eines Themas; leeres Feld bei Wiederholungen = unbegrenzt. nil = abgebrochen.
    static func askDailyLimits(for topic: Topic) -> (new: Int, reviews: Int?)? {
        let alert = NSAlert()
        alert.messageText = L("Tageslimits für „\(topic.name)“")
        alert.informativeText = L("So viele Karten legt Verso dir an einem Tag höchstens vor. Der Rest wartet bis morgen.")
        alert.addButton(withTitle: L("Übernehmen"))
        alert.addButton(withTitle: L("Abbrechen"))
        let new = NSTextField(string: "\(topic.newCardsPerDay)")
        let reviews = NSTextField(string: topic.reviewsPerDay.map(String.init) ?? "")
        reviews.placeholderString = L("unbegrenzt")
        for field in [new, reviews] { field.alignment = .right; field.widthAnchor.constraint(equalToConstant: 90).isActive = true }
        let grid = NSGridView(views: [[NSTextField(labelWithString: L("Neue Karten")), new],
                                      [NSTextField(labelWithString: L("Wiederholungen")), reviews]])
        grid.rowSpacing = 8
        grid.columnSpacing = 12
        grid.rowAlignment = .firstBaseline
        grid.frame = NSRect(origin: .zero, size: grid.fittingSize)
        alert.accessoryView = grid
        alert.window.initialFirstResponder = new
        guard ModalActivity.run({ alert.runModal() }) == .alertFirstButtonReturn else { return nil }
        return parseLimits(new: new.stringValue, reviews: reviews.stringValue, fallback: topic)
    }

    static func parseLimits(new: String, reviews: String, fallback: Topic) -> (new: Int, reviews: Int?) {
        let reviewText = reviews.trimmingCharacters(in: .whitespaces)
        let newLimit = Int(new.trimmingCharacters(in: .whitespaces)).map { min(max($0, 0), 999) } ?? fallback.newCardsPerDay
        let reviewLimit = reviewText.isEmpty ? nil : Int(reviewText).map { min(max($0, 0), 9_999) } ?? fallback.reviewsPerDay
        return (newLimit, reviewLimit)
    }

    enum ExamDateChoice { case set(Date), clear, cancel }

    static func askExamDate(for topic: Topic) -> ExamDateChoice {
        let alert = NSAlert()
        alert.messageText = L("Prüfungsdatum für „\(topic.name)“")
        alert.informativeText = L("Die Themenseite zeigt dann einen Countdown.")
        alert.addButton(withTitle: L("Übernehmen"))
        alert.addButton(withTitle: L("Abbrechen"))
        if topic.examDate != nil { alert.addButton(withTitle: L("Entfernen")) }
        let picker = NSDatePicker(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        picker.datePickerElements = [.yearMonthDay]
        picker.datePickerStyle = .textFieldAndStepper
        picker.dateValue = topic.examDate ?? Calendar.current.date(byAdding: .day, value: 30, to: Date()) ?? Date()
        alert.accessoryView = picker
        switch ModalActivity.run({ alert.runModal() }) {
        case .alertFirstButtonReturn: return .set(picker.dateValue)
        case .alertThirdButtonReturn: return .clear
        default: return .cancel
        }
    }
}

// MARK: - Umbrechende Zeile (Chips)

/// Legt Kinder nebeneinander und bricht um, wenn die Breite nicht reicht.
struct WrapLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += lineHeight + lineSpacing; lineHeight = 0 }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: maxX, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += lineHeight + lineSpacing; lineHeight = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

/// Runder Chip mit Farbpunkt (Startfläche, Unterthemen).
struct TopicPill: View {
    let title: String
    let color: Color
    var hollow = false
    var symbol: String? = nil
    var detail: String? = nil
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                TopicDot(color: color, hollow: hollow, symbol: symbol)
                Text(title).uiFont(size: 12, weight: .medium, design: .rounded).lineLimit(1)
                if let detail {
                    Text(detail).uiFont(size: 11, design: .rounded).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(color.opacity(isHovered ? 0.2 : 0.11)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Hinweis nach dem Umzug

/// Einmaliger Hinweis, dass aus Fach-Etiketten und Archiv-Ordnern Themen entstanden sind.
struct TopicMigrationBanner: View {
    let count: Int
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            Image(systemName: "folder.badge.gearshape")
                .uiFont(size: 16, weight: .medium)
                .foregroundStyle(DS.Ink.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(count == 1 ? L("Ein Thema ist entstanden") : L("\(count) Themen sind entstanden"))
                    .uiFont(size: 13, weight: .semibold, design: .rounded)
                Text(L("Aus deinen Fach-Etiketten und Archiv-Ordnern. Ähnliche Themen legst du per Rechtsklick → „Zusammenlegen mit“ zusammen."))
                    .uiFont(size: 12, design: .rounded)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(L("Verstanden"), action: onDismiss)
                .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
        }
        .padding(DS.Space.m)
        .glassSurface(cornerRadius: DS.Radius.card, elevated: true)
        .frame(maxWidth: 620)
    }
}
