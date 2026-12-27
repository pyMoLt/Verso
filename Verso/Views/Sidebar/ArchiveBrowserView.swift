import SwiftUI
import AppKit

// MARK: - Archiv & Papierkorb im Hauptfenster
//
// Archivierte und gelöschte Chats stehen nicht dauerhaft in der Sidebar, sondern hinter zwei
// kleinen Buttons. Sie öffnen im Hauptfenster (Route `.archive` / `.trash`), sind nur lesbar und
// lassen sich wiederherstellen. Archiv-Ordner (eigene und Monatsordner) leben ebenfalls hier.

enum ArchiveBrowserMode: String {
    case archive, trash

    var title: String { self == .archive ? L("Archiv") : L("Papierkorb") }
}

struct ArchiveBrowserView: View {
    @ObservedObject var viewModel: ChatViewModel
    let mode: ArchiveBrowserMode
    @State private var search: String
    @State private var section: ArchiveSection
    @State private var selection: UUID?
    @State private var topicSelection: UUID?
    @State private var confirmDeleteTopicID: UUID?
    @State private var confirmDeleteID: UUID?
    @State private var confirmEmptyTrash = false
    @State private var cardSelection: UUID?
    @State private var confirmDeleteCardID: UUID?

    /// Zurück zum vorherigen Ziel im Fenster.
    var onClose: () -> Void = {}

    init(viewModel: ChatViewModel, mode: ArchiveBrowserMode, initialSearch: String = "",
         section: ArchiveSection = .chats, initialTopic: UUID? = nil, initialCard: UUID? = nil, onClose: @escaping () -> Void = {}) {
        self.viewModel = viewModel
        self.mode = mode
        self.onClose = onClose
        _search = State(initialValue: initialSearch)
        _section = State(initialValue: section)
        _topicSelection = State(initialValue: initialTopic)
        _cardSelection = State(initialValue: initialCard)
    }

    private var allSessions: [ChatSession] {
        mode == .archive ? viewModel.archivedSessions : viewModel.trashedSessions
    }

    private var filtered: [ChatSession] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let list = allSessions.sorted { $0.lastActivityDate > $1.lastActivityDate }
        guard !q.isEmpty else { return list }
        return list.filter { session in
            session.title.lowercased().contains(q) || session.messages.contains { $0.content.lowercased().contains(q) }
        }
    }

    /// Archiv: nach Thema gruppiert, „Ohne Thema“ zuletzt. Papierkorb: eine Gruppe.
    private var groups: [(title: String, sessions: [ChatSession])] {
        guard mode == .archive else { return [("", filtered)] }
        let grouped = Dictionary(grouping: filtered) { viewModel.topic(for: $0)?.name ?? "" }
        let keys = grouped.keys.filter { !$0.isEmpty }.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            + (grouped[""] != nil ? [""] : [])
        return keys.map { ($0.isEmpty ? L("Ohne Thema") : $0, grouped[$0] ?? []) }
    }

    private var selectedSession: ChatSession? {
        allSessions.first { $0.id == selection }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 280)
                .floatingSidebarCard()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea(.container, edges: .top)
        .alert(L("Chat endgültig löschen?"), isPresented: Binding(get: { confirmDeleteID != nil }, set: { if !$0 { confirmDeleteID = nil } })) {
            Button(L("Abbrechen"), role: .cancel) {}
            Button(L("Endgültig löschen"), role: .destructive) {
                if let id = confirmDeleteID { viewModel.deleteTrashedSessionPermanently(id: id) }
                if selection == confirmDeleteID { selection = nil }
            }
        } message: {
            Text(L("Das kann nicht rückgängig gemacht werden."))
        }
        .alert(L("Papierkorb leeren?"), isPresented: $confirmEmptyTrash) {
            Button(L("Abbrechen"), role: .cancel) {}
            Button(L("Leeren"), role: .destructive) {
                switch section {
                case .chats: viewModel.emptyTrash(); selection = nil
                case .topics: viewModel.emptyTopicTrash(); topicSelection = nil
                case .cards: viewModel.deleteTrashedCardsPermanently(Set(viewModel.trashedCards.map(\.id))); cardSelection = nil
                }
            }
        } message: {
            switch section {
            case .chats: Text(L("Alle \(viewModel.trashedSessions.count) Chats werden unwiderruflich gelöscht."))
            case .topics: Text(L("Alle \(viewModel.trashedTopics.count) Themen werden unwiderruflich gelöscht. Chats und Karten bleiben, wo sie sind."))
            case .cards: Text(L("Alle \(viewModel.trashedCards.count) Karten werden unwiderruflich gelöscht."))
            }
        }
        .alert(L("Karte endgültig löschen?"), isPresented: Binding(get: { confirmDeleteCardID != nil }, set: { if !$0 { confirmDeleteCardID = nil } })) {
            Button(L("Abbrechen"), role: .cancel) {}
            Button(L("Endgültig löschen"), role: .destructive) {
                if let id = confirmDeleteCardID { viewModel.deleteTrashedCardsPermanently([id]) }
                cardSelection = nil
            }
        } message: {
            Text(L("Das kann nicht rückgängig gemacht werden."))
        }
        .alert(L("Thema endgültig löschen?"), isPresented: Binding(get: { confirmDeleteTopicID != nil }, set: { if !$0 { confirmDeleteTopicID = nil } })) {
            Button(L("Abbrechen"), role: .cancel) {}
            Button(L("Endgültig löschen"), role: .destructive) {
                if let id = confirmDeleteTopicID { viewModel.deleteTrashedTopicPermanently(id) }
                topicSelection = nil
            }
        } message: {
            Text(L("Das Thema und sein Lernplan sind dann weg. Chats und Karten bleiben, wo sie sind."))
        }
    }

    // MARK: Liste

    private var sidebar: some View {
        VStack(spacing: 0) {
            BackBar(title: viewModel.backTitle, action: onClose)
                .padding(.horizontal, DS.Space.xs)
            Text(mode.title)
                .uiFont(size: 15, weight: .semibold, design: .rounded)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, DS.Space.m)
                .padding(.top, DS.Space.xs)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").uiFont(.caption).foregroundStyle(.secondary)
                TextField(L("\(mode.title) durchsuchen …"), text: $search)
                    .textFieldStyle(.plain)
                    .uiFont(.caption)
            }
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous).fill(DS.Surface.chip))
            .padding([.horizontal, .top], DS.Space.m)
            if !viewModel.isSimplified {
                PillPicker(options: mode == .trash ? ArchiveSection.allCases : [.chats, .topics], selection: $section, label: \.title, compact: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, DS.Space.m)
                    .padding(.top, DS.Space.s)
            }

            if section == .cards {
                TrashedCardList(viewModel: viewModel, search: search, selection: $cardSelection,
                                onRestore: restoreCard, onDelete: { confirmDeleteCardID = $0 })
            } else if section == .topics {
                topicList
            } else if filtered.isEmpty {
                Spacer()
                VStack(spacing: DS.Space.s) {
                    Image(systemName: mode == .archive ? "archivebox" : "trash")
                        .uiFont(size: 26, weight: .light)
                        .foregroundStyle(.tertiary)
                    Text(search.isEmpty ? (mode == .archive ? L("Keine archivierten Chats") : L("Der Papierkorb ist leer")) : L("Keine Treffer"))
                        .uiFont(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            } else {
                List(selection: $selection) {
                    ForEach(groups, id: \.title) { group in
                        Section {
                            ForEach(group.sessions) { session in
                                row(session).tag(session.id)
                            }
                        } header: {
                            if !group.title.isEmpty {
                                Text("\(group.title) · \(group.sessions.count)")
                                    .uiFont(size: 10.5, weight: .semibold, design: .rounded)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            }

            HStack {
                if mode == .archive {
                    Spacer()
                    Text(autoArchiveText)
                        .uiFont(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                } else {
                    if section == .cards {
                        Text(L("Nach \(TrashedCard.keepDays) Tagen endgültig gelöscht")).uiFont(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("Papierkorb leeren")) { confirmEmptyTrash = true }
                        .buttonStyle(.plain)
                        .uiFont(.caption)
                        .foregroundStyle(isTrashEmpty ? Color.secondary : Color.red)
                        .disabled(isTrashEmpty)
                }
            }
            .padding(DS.Space.m)
        }
    }

    private var isTrashEmpty: Bool {
        switch section {
        case .chats: viewModel.trashedSessions.isEmpty
        case .topics: viewModel.trashedTopics.isEmpty
        case .cards: viewModel.trashedCards.isEmpty
        }
    }

    private var autoArchiveText: String {
        if section == .chats {
            return viewModel.autoArchiveDays > 0 ? L("Automatisch nach \(viewModel.autoArchiveDays) Tagen ohne Aktivität") : ""
        }
        let exam = viewModel.topicArchiveAfterExamDays, idle = viewModel.topicArchiveInactiveDays
        switch (exam > 0, idle > 0) {
        case (true, true): return L("Automatisch \(exam) Tage nach der Prüfung oder nach \(idle) Tagen ohne Aktivität")
        case (true, false): return L("Automatisch \(exam) Tage nach der Prüfung")
        case (false, true): return L("Automatisch nach \(idle) Tagen ohne Aktivität")
        case (false, false): return ""
        }
    }

    // MARK: Themen

    private var topicItems: [ArchivedTopicItem] { viewModel.archivedTopicItems(mode: mode, search: search) }

    @ViewBuilder
    private var topicList: some View {
        let items = topicItems
        if items.isEmpty {
            Spacer()
            VStack(spacing: DS.Space.s) {
                Image(systemName: "folder").uiFont(size: 26, weight: .light).foregroundStyle(.tertiary)
                Text(search.isEmpty ? (mode == .archive ? L("Keine archivierten Themen") : L("Keine gelöschten Themen")) : L("Keine Treffer"))
                    .uiFont(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        } else {
            ArchivedTopicList(items: items, mode: mode, selection: $topicSelection,
                              onRestore: restoreTopic, onRemove: removeTopic)
        }
    }

    private func restoreTopic(_ id: UUID) {
        if mode == .archive { viewModel.restoreTopic(id) } else { viewModel.restoreTrashedTopic(id) }
        topicSelection = nil
        viewModel.sidebarScope = .topic(id)
        viewModel.navigate(to: .topic(id))
    }

    private func restoreCard(_ id: UUID) {
        viewModel.restoreTrashedCards([id])
        cardSelection = nil
    }

    private func removeTopic(_ id: UUID) {
        if mode == .trash {
            confirmDeleteTopicID = id
        } else if let topic = viewModel.topic(id: id) {
            TopicPrompt.deleteAfterConfirmation(topic, viewModel: viewModel)
            if viewModel.topic(id: id) == nil { topicSelection = nil }
        }
    }

    private func row(_ session: ChatSession) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(session.displayTitle)
                .uiFont(size: 12.5, design: .rounded)
                .lineLimit(1)
            Text(session.lastActivityDate.formatted(.dateTime.day().month(.abbreviated).year().hour().minute().locale(Loc.locale)))
                .uiFont(size: 10.5, design: .rounded)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button(L("Wiederherstellen")) { restore(session.id) }
            if mode == .archive {
                Menu(L("Thema")) { TopicAssignMenu(viewModel: viewModel, sessionId: session.id, currentTopicId: session.topicId) }
                Divider()
                Button(L("In den Papierkorb"), role: .destructive) { viewModel.trashArchivedSession(id: session.id) }
            } else {
                Divider()
                Button(L("Endgültig löschen"), role: .destructive) { confirmDeleteID = session.id }
            }
        }
    }

    // MARK: Vorschau (nur lesen)

    @ViewBuilder
    private var detail: some View {
        if section == .cards {
            if let entry = viewModel.trashedCards.first(where: { $0.id == cardSelection }) {
                TrashedCardDetail(viewModel: viewModel, entry: entry, onRestore: { restoreCard(entry.id) },
                                  onDelete: { confirmDeleteCardID = entry.id })
            } else {
                detailHint(L("Karte auswählen, um sie anzusehen"), symbol: "rectangle.on.rectangle.angled")
            }
        } else if section == .topics {
            if let item = topicItems.first(where: { $0.id == topicSelection }) {
                ArchivedTopicDetail(viewModel: viewModel, item: item, mode: mode,
                                    onRestore: { restoreTopic(item.id) }, onRemove: { removeTopic(item.id) })
            } else {
                detailHint(L("Thema auswählen, um es anzusehen"), symbol: "folder")
            }
        } else if let session = selectedSession {
            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: DS.Space.s) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.displayTitle)
                            .uiFont(size: 15, weight: .semibold, design: .rounded)
                            .lineLimit(1)
                        Text(L("\(session.messages.filter { $0.role == "user" || $0.role == "assistant" }.count) Nachrichten · nur lesen"))
                            .uiFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if mode == .archive {
                        Button(role: .destructive) { viewModel.trashArchivedSession(id: session.id); selection = nil } label: {
                            Label(L("Papierkorb"), systemImage: "trash")
                        }
                        .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.primary))
                    } else {
                        Button(role: .destructive) { confirmDeleteID = session.id } label: {
                            Label(L("Endgültig löschen"), systemImage: "trash")
                        }
                        .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.rose))
                    }
                    Button { restore(session.id) } label: {
                        Label(L("Wiederherstellen"), systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, DS.Space.l)
                .padding(.top, DS.Space.xs)
                .padding(.bottom, DS.Space.m)

                Divider().opacity(0.4)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DS.Space.m) {
                        ForEach(session.messages.filter { ($0.role == "user" || $0.role == "assistant") && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { message in
                            ArchivedMessageView(message: message)
                        }
                    }
                    .padding(DS.Space.l)
                    .frame(maxWidth: 720, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
        } else {
            detailHint(L("Chat auswählen, um ihn zu lesen"), symbol: "text.bubble")
        }
    }

    private func detailHint(_ text: String, symbol: String) -> some View {
        VStack(spacing: DS.Space.s) {
            Image(systemName: symbol)
                .uiFont(size: 28, weight: .light)
                .foregroundStyle(.tertiary)
            Text(text)
                .uiFont(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func restore(_ id: UUID) {
        if mode == .archive { viewModel.unarchiveSession(id: id) } else { viewModel.restoreFromTrash(id: id) }
        selection = nil
        // Wiederhergestellter Chat ist aktiv – zurück zum Chat.
        viewModel.showChat()
    }
}

/// Schreibgeschützte Nachricht. Antworten sehen aus wie im Chat (Formeln, Tabellen, Diagramme);
/// die Liste baut nur die sichtbaren auf.
private struct ArchivedMessageView: View {
    let message: ChatMessage
    @Environment(\.uiScale) private var scale

    private var text: String { message.displayText ?? message.content }

    var body: some View {
        if message.role == "user" {
            HStack {
                Spacer(minLength: 60)
                Text(text)
                    .uiFont(size: 13, design: .rounded)
                    .textSelection(.enabled)
                    .padding(.vertical, DS.Space.s + 2)
                    .padding(.horizontal, DS.Space.s + 6)
                    .background(RoundedRectangle(cornerRadius: DS.Radius.large, style: .continuous).fill(DS.Surface.bubbleUser))
            }
        } else {
            MarkdownView(markdown: text.replacing(/\[B\d+\]/, with: ""), fontScale: scale, heightKey: "archiv-\(message.id)-\(scale)")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
