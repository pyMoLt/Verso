import SwiftUI

// MARK: - Themenseite
//
// Übersicht eines Themas im Hauptbereich: Kopf mit Farbe und Prüfungs-Countdown, Kacheln
// (Lernplan, Karten, Schwachstellen), Chats (aktiv/archiviert) und Material aus den Chats.

struct TopicPageView: View {
    @ObservedObject var viewModel: ChatViewModel
    let topicId: UUID
    @State private var chatFilter: ChatFilter = .active

    enum ChatFilter: String, CaseIterable, Identifiable {
        case active, archived, all
        var id: String { rawValue }
        var title: String {
            switch self {
            case .active: L("Aktiv")
            case .archived: L("Archiviert")
            case .all: L("Alle")
            }
        }
    }

    private var topic: Topic? { viewModel.topic(id: topicId) }

    var body: some View {
        if let topic {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.l) {
                    header(topic)
                    if topic.isArchived { ArchivedTopicNote(onRestore: { viewModel.restoreTopic(topic.id) }) }
                    subtopicRow(topic)
                    tiles(topic)
                    chatsSection(topic)
                    materialSection(topic)
                }
                .frame(maxWidth: DS.Layout.contentMaxWidth, alignment: .leading)
                .padding(.horizontal, DS.Space.xl)
                .padding(.top, DS.Space.s)
                .padding(.bottom, DS.Space.xxl)
                .frame(maxWidth: .infinity)
            }
            .scrollContentBackground(.hidden)
            .background(DiscreetScrollers())
        } else {
            VStack(spacing: DS.Space.s) {
                Text(L("Dieses Thema gibt es nicht mehr.")).foregroundStyle(.secondary)
                Button(L("Zurück zum Chat")) { viewModel.showChat() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Kopf

    private func header(_ topic: Topic) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let parent = viewModel.topic(id: topic.parentId) {
                Button { viewModel.navigate(to: .topic(parent.id)) } label: {
                    HStack(spacing: 4) {
                        TopicDot(color: parent.color.color, size: 6)
                        Text(parent.name)
                        Image(systemName: "chevron.right").uiFont(size: 8, weight: .bold)
                    }
                    .uiFont(size: 11.5, weight: .medium, design: .rounded)
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            HStack(alignment: .center, spacing: DS.Space.m) {
                TopicDot(color: topic.color.color, size: 14, symbol: topic.symbol)
                FlowRow(spacing: DS.Space.m, lineSpacing: 2) {
                    Text(topic.name)
                        .uiFont(size: 22, weight: .semibold, design: .rounded)
                        .lineLimit(1)
                    if let days = topic.daysUntilExam() {
                        examBadge(days: days, color: topic.color.color)
                    }
                }
                Spacer(minLength: DS.Space.s)
                Button { viewModel.createNewChat(inTopic: topic.id) } label: {
                    Label(L("Chat hier"), systemImage: "plus")
                }
                .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
                .fixedSize()
                .help(L("Neuer Chat in diesem Thema"))
                Menu {
                    TopicContextMenu(viewModel: viewModel, topic: topic)
                } label: {
                    Image(systemName: "ellipsis")
                        .uiFont(size: 13, weight: .semibold)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(L("Weitere Aktionen für das Thema"))
            }
        }
        .frame(minHeight: DS.Layout.titlebarRow)
        .background(WindowDragHandle())
    }

    private func examBadge(days: Int, color: Color) -> some View {
        let text: String
        switch days {
        case ..<0: text = L("Prüfung vorbei")
        case 0: text = L("Prüfung heute")
        case 1: text = L("Prüfung morgen")
        default: text = L("Prüfung in \(days) Tagen")
        }
        return Text(text)
            .uiFont(size: 11, weight: .semibold, design: .rounded)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.15)))
            .foregroundStyle(color)
    }

    @ViewBuilder
    private func subtopicRow(_ topic: Topic) -> some View {
        let subs = viewModel.subtopics(of: topic.id)
        if !subs.isEmpty {
            WrapLayout {
                ForEach(subs) { sub in
                    TopicPill(title: sub.name, color: sub.color.color, symbol: sub.symbol,
                              detail: "\(viewModel.sessions(inTopic: sub.id).count)") {
                        viewModel.navigate(to: .topic(sub.id))
                    }
                }
            }
        }
    }

    // MARK: Kacheln

    @ViewBuilder
    private func tiles(_ topic: Topic) -> some View {
        let cards = cardCount(topic)
        let due = viewModel.dueCount(topic: topic.id)
        let weak = weakSpots(topic)
        let plan = topic.plan
        let lastExam = viewModel.lastFinishedExam(topicId: topic.id)
        let runningExam = viewModel.runningExam(topicId: topic.id)
        let terms = viewModel.glossaries[topic.id]?.count ?? viewModel.glossary(for: topic.id).count
        // Angehefteter Plan: eigene, breite Kachel über den anderen.
        if let plan, plan.isPinned {
            StudyPlanTile(viewModel: viewModel, topic: topic, plan: plan)
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: DS.Space.m)], spacing: DS.Space.m) {
            if plan == nil {
                TopicTile(title: L("Lernplan"), systemImage: "checklist", tint: topic.color.color,
                          value: nil, detail: L("Schritte für dieses Thema, angepasst an deine Prüfung."),
                          actionTitle: L("Lernplan erstellen")) {
                    viewModel.overlay = .studyPlan(topicId: topic.id, edit: false)
                }
            } else if let plan, !plan.isPinned {
                TopicTile(title: L("Lernplan"), systemImage: "checklist", tint: topic.color.color,
                          value: "\(plan.doneCount)/\(plan.steps.count)",
                          detail: plan.nextStep.map { L("Als Nächstes: \($0.title)") } ?? L("Alle Schritte erledigt"),
                          actionTitle: L("Anheften")) {
                    viewModel.updatePlan(for: topic.id) { $0.isPinned = true }
                }
            }
            TopicTile(title: L("Karten"), systemImage: "rectangle.on.rectangle.angled", tint: topic.color.color,
                      value: "\(due)", detail: due == 0 ? L("Nichts fällig · \(cards) Karten") : L("fällig · \(cards) Karten insgesamt"),
                      actionTitle: due > 0 ? L("Jetzt wiederholen") : L("Karten ansehen")) {
                viewModel.learnScope = .topic(topic.id)
                viewModel.cardBrowserSessionFilter = nil
                if due > 0 { viewModel.startReview(.topic(topic.id)) } else { viewModel.navigate(to: .learn(.cards)) }
            }
            TopicTile(title: L("Schwachstellen"), systemImage: "exclamationmark.bubble", tint: topic.color.color,
                      value: "\(weak)", detail: L("offen aus Quiz, Karten und Klausuren"),
                      actionTitle: weak > 0 ? L("Ansehen") : nil) {
                viewModel.learnScope = .topic(topic.id)
                viewModel.navigate(to: .learn(.mistakes))
            }
            TopicTile(title: L("Probeklausur"), systemImage: "doc.text.magnifyingglass", tint: topic.color.color,
                      value: lastExam.flatMap { $0.hasFailedGrades ? nil : Loc.percent($0.percent) },
                      detail: lastExam.map { exam in
                          exam.hasFailedGrades ? L("Letzte Klausur noch nicht ganz bewertet")
                                               : L("zuletzt am \(exam.createdAt.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: Loc.locale)))")
                      } ?? L("Fragen mit Bewertung und Musterlösung, wie in der Prüfung."),
                      actionTitle: runningExam != nil ? L("Fortsetzen") : L("Neue Klausur")) {
                if let runningExam { viewModel.navigate(to: .exam(runningExam.id)) } else { viewModel.overlay = .examSetup(topicId: topic.id) }
            }
            TopicTile(title: L("Glossar"), systemImage: "character.book.closed", tint: topic.color.color,
                      value: terms > 0 ? "\(terms)" : nil,
                      detail: terms > 0 ? L("Begriffe aus den Chats") : L("Fachbegriffe entstehen aus den Chats des Themas."),
                      actionTitle: L("Ansehen")) {
                viewModel.overlay = .glossary(topicId: topic.id)
            }
            TopicTile(title: L("Erklär's mir zurück"), systemImage: "graduationcap", tint: topic.color.color,
                      value: nil, detail: L("Erkläre einen Begriff in eigenen Worten und hol dir Rückmeldung."),
                      actionTitle: L("Begriff wählen")) {
                let suggestion = viewModel.glossary(for: topic.id).randomElement()?.term ?? ""
                if let term = TopicPrompt.askName(title: L("Erklär's mir zurück"),
                                                  message: L("Welchen Begriff möchtest du erklären?"),
                                                  initial: suggestion) {
                    viewModel.startExplainBack(term: term, topicId: topic.id)
                }
            }
        }
    }

    private func cardCount(_ topic: Topic) -> Int { viewModel.cardCount(in: .topic(topic.id)) }

    private func weakSpots(_ topic: Topic) -> Int {
        let family = viewModel.topicFamily(topic.id)
        let ids = Set((viewModel.sessions + viewModel.archivedSessions).filter { $0.topicId.map(family.contains) ?? false }.map(\.id))
        let names = Set(viewModel.topics.filter { family.contains($0.id) }.map { Topic.normalizedName($0.name) })
        return viewModel.mistakes.filter { entry in
            !entry.isResolved && ((entry.topicId.map(family.contains) ?? false)
                || (entry.sessionId.map(ids.contains) ?? false)
                || (entry.subject.map { names.contains(Topic.normalizedName($0)) } ?? false))
        }.count
    }

    // MARK: Chats

    private func chatsSection(_ topic: Topic) -> some View {
        let active = viewModel.sessions(inTopic: topic.id)
        let archived = viewModel.sessions(inTopic: topic.id, archived: true)
        let rows: [(ChatSession, Bool)] = {
            switch chatFilter {
            case .active: return active.map { ($0, false) }
            case .archived: return archived.map { ($0, true) }
            case .all: return active.map { ($0, false) } + archived.map { ($0, true) }
            }
        }()
        return VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack {
                Text(L("Chats")).uiFont(size: 15, weight: .semibold, design: .rounded)
                Text("\(rows.count)").foregroundStyle(.secondary).uiFont(.callout)
                Spacer()
                PillPicker(options: ChatFilter.allCases, selection: $chatFilter, label: \.title, compact: true)
            }
            VStack(spacing: 0) {
                if rows.isEmpty {
                    VStack(spacing: DS.Space.s) {
                        Text(chatFilter == .archived ? L("Keine archivierten Chats in diesem Thema.") : L("Noch keine Chats in diesem Thema."))
                            .uiFont(.callout).foregroundStyle(.secondary)
                        if chatFilter != .archived {
                            Button(L("Chat hier starten")) { viewModel.createNewChat(inTopic: topic.id) }
                                .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(DS.Space.l)
                } else {
                    ForEach(Array(rows.enumerated()), id: \.element.0.id) { index, row in
                        if index > 0 { Divider().opacity(0.4) }
                        TopicChatRow(viewModel: viewModel, session: row.0, isArchived: row.1, currentTopic: topic)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
        }
    }

    // MARK: Material

    @ViewBuilder
    private func materialSection(_ topic: Topic) -> some View {
        let items = materials(topic)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text(L("Material")).uiFont(size: 15, weight: .semibold, design: .rounded)
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.name) { index, item in
                        if index > 0 { Divider().opacity(0.4) }
                        HStack(spacing: 0) {
                        Button {
                            viewModel.activeSessionId = item.firstSession
                            viewModel.showChat()
                        } label: {
                            HStack(spacing: DS.Space.s) {
                                Image(systemName: "doc.text").foregroundStyle(topic.color.color)
                                Text(item.name).lineLimit(1)
                                Spacer()
                                Text(item.chats == 1 ? L("aus 1 Chat") : L("aus \(item.chats) Chats"))
                                    .uiFont(.caption).foregroundStyle(.secondary)
                            }
                            .uiFont(size: 12.5, design: .rounded)
                            .padding(.horizontal, DS.Space.m)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L("Chat mit diesem Dokument öffnen"))
                        Menu {
                            Button(L("In neuem Chat verwenden")) {
                                viewModel.createNewChat(inTopic: topic.id)
                                viewModel.reuseDocument(item.document)
                            }
                            if let chat = viewModel.activeSession, chat.id != item.firstSession {
                                Button(L("In „\(chat.displayTitle)“ verwenden")) {
                                    viewModel.reuseDocument(item.document)
                                    viewModel.showChat()
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(L("Verwenden")).uiFont(size: 12, weight: .medium, design: .rounded)
                                Image(systemName: "chevron.down").uiFont(size: 8.5, weight: .bold)
                            }
                            .foregroundStyle(DS.Ink.accent)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .padding(.trailing, DS.Space.m)
                        }
                    }
                }
                .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
            }
        }
    }

    /// Anhänge aus den aktiven Chats des Themas – nur gesammelt, keine Suche.
    private func materials(_ topic: Topic) -> [(name: String, chats: Int, firstSession: UUID, document: DocumentAttachment)] {
        var result: [String: (chats: Set<UUID>, first: UUID, document: DocumentAttachment)] = [:]
        var order: [String] = []
        for session in viewModel.sessions(inTopic: topic.id) {
            for message in session.messages {
                guard let attachment = message.documentAttachment else { continue }
                let name = attachment.url.lastPathComponent
                if result[name] == nil { order.append(name); result[name] = ([], session.id, attachment) }
                result[name]?.chats.insert(session.id)
            }
        }
        return order.prefix(20).compactMap { name in result[name].map { (name, $0.chats.count, $0.first, $0.document) } }
    }
}

/// Kachel der Themenseite.
private struct TopicTile: View {
    let title: String
    let systemImage: String
    let tint: Color
    let value: String?
    let detail: String
    let actionTitle: String?
    let action: () -> Void
    @Environment(\.uiScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: systemImage).foregroundStyle(tint)
                Text(title).uiFont(size: 13, weight: .semibold, design: .rounded)
            }
            .frame(height: 18 * max(1, scale))
            if let value {
                Text(value).uiFont(size: 26, weight: .semibold, design: .rounded)
            }
            Text(detail)
                .uiFont(size: 11.5, design: .rounded)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let actionTitle {
                Button(actionTitle, action: action)
                    .buttonStyle(SoftActionButtonStyle(tint: tint))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
        .padding(DS.Space.m)
        .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
    }
}

/// Chat-Zeile der Themenseite; archivierte Chats lassen sich wiederherstellen.
private struct TopicChatRow: View {
    @ObservedObject var viewModel: ChatViewModel
    let session: ChatSession
    let isArchived: Bool
    let currentTopic: Topic
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: isArchived ? "archivebox" : "bubble.left")
                .uiFont(size: 11)
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(session.displayTitle).lineLimit(1)
            if let sub = viewModel.topic(for: session), sub.id != currentTopic.id {
                Text(sub.name).uiFont(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: DS.Space.s)
            let cards = viewModel.cards.filter { $0.sourceSessionId == session.id }.count
            if cards > 0 {
                Text(cards == 1 ? L("1 Karte") : L("\(cards) Karten")).uiFont(.caption).foregroundStyle(.secondary)
            }
            Text(session.lastActivityDate.formatted(.relative(presentation: .named).locale(Loc.locale)))
                .uiFont(.caption).foregroundStyle(.tertiary)
            if isArchived {
                Button(L("Wiederherstellen")) {
                    viewModel.unarchiveSession(id: session.id)
                    viewModel.showChat()
                }
                .buttonStyle(.plain)
                .uiFont(.caption, weight: .semibold)
                .foregroundStyle(DS.Ink.accent)
            }
        }
        .uiFont(size: 12.5, design: .rounded)
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, 8)
        .background(isHovered ? DS.Surface.chipHover : Color.clear)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture {
            if isArchived {
                viewModel.navigate(to: .archive(search: session.title))
            } else {
                viewModel.activeSessionId = session.id
                viewModel.showChat()
            }
        }
        .contextMenu {
            Menu(L("Thema")) { TopicAssignMenu(viewModel: viewModel, sessionId: session.id, currentTopicId: session.topicId) }
            if !isArchived {
                Button(L("Archivieren")) { viewModel.archiveSession(id: session.id) }
            }
        }
    }
}
