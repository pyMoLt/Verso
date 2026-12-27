import SwiftUI
import UniformTypeIdentifiers

// MARK: - SidebarView

struct SidebarView: View {
    @ObservedObject var viewModel: ChatViewModel
    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool
    /// Debounce-Puffer: Die Volltextsuche läuft über den Inhalt aller Sessions – gesucht wird erst
    /// 250 ms nach der letzten Eingabe.
    @State private var debouncedSearchText = ""
    @State private var searchDebounceTask: Task<Void, Never>? = nil
    @State private var isArchiveDropTargeted = false

    /// `initialSearch` füllt das Suchfeld vor (Bildschirmbilder in Tests).
    init(viewModel: ChatViewModel, initialSearch: String = "") {
        self.viewModel = viewModel
        _searchText = State(initialValue: initialSearch)
        _debouncedSearchText = State(initialValue: initialSearch)
    }

    /// Volltextsuche über Titel UND Nachrichteninhalt (case-insensitive).
    private func matchesSearch(_ session: ChatSession) -> Bool {
        guard !debouncedSearchText.isEmpty else { return true }
        let q = debouncedSearchText.lowercased()
        if session.title.lowercased().contains(q) { return true }
        return session.messages.contains { $0.content.lowercased().contains(q) }
    }

    private var isSearching: Bool { !debouncedSearchText.isEmpty }

    /// Themen filtert die Liste sofort (nur Namen), Chats erst nach der Tipppause.
    private var isSearchingTopics: Bool {
        !viewModel.isSimplified && viewModel.sidebarSearchMode == .topics && !Topic.normalizedName(searchText).isEmpty
    }

    private func clearSearch() {
        searchDebounceTask?.cancel()
        searchText = ""
        debouncedSearchText = ""
    }

    private var archiveSearchHits: Int {
        debouncedSearchText.isEmpty ? 0 : viewModel.archivedSessions.filter(matchesSearch).count
    }

    /// Auswahl in der Liste: nur im Chat sichtbar; ein Klick führt immer in den Chat.
    private var chatSelection: Binding<UUID?> {
        Binding(
            get: { viewModel.route.isChat ? viewModel.activeSessionId : nil },
            set: { id in
                guard let id, viewModel.sessions.contains(where: { $0.id == id }) else { return }
                viewModel.activeSessionId = id
                viewModel.showChat()
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            searchField
            List(selection: chatSelection) {
                if isSearchingTopics {
                    topicSearchResults
                } else if isSearching {
                    chatSearchResults
                } else if viewModel.isSimplified {
                    simpleChatList
                } else {
                    scopeContent
                }
            }
            .listStyle(.sidebar)
            .environment(\.sidebarRowSize, .small)
            .scrollContentBackground(.hidden)
            .background(DiscreetScrollers())
            .onDrop(of: [.text], isTargeted: nil) { providers in
                handleDrop(providers) { viewModel.unarchiveSession(id: $0) }
            }

            footer
        }
        // Karte unter der Ampel, bis unten, rundum gleicher Rand (FloatingSidebarCard).
        .floatingSidebarCard()
        // Aktiver Chat soll sichtbar bleiben: liegt er außerhalb, öffnet die Leiste sein Thema.
        .onChange(of: viewModel.activeSessionId) { _, _ in keepActiveChatVisible() }
        .onChange(of: viewModel.activeSession?.topicId) { _, _ in keepActiveChatVisible() }
        // Themenseite geöffnet → Seitenleiste öffnet dieses Thema.
        .onChange(of: viewModel.route.topicId) { _, id in
            if let id { withAnimation(.snappy(duration: 0.2)) { viewModel.sidebarScope = .topic(id) } }
        }
    }

    // MARK: Kopf

    private var header: some View {
        VStack(spacing: 2) {
            Button { viewModel.createNewChatHere() } label: {
                HStack(spacing: DS.Space.s) {
                    Image(systemName: "plus")
                        .uiFont(size: 12, weight: .bold)
                    Text(L("Neuer Chat"))
                        .uiFont(size: 13, weight: .semibold, design: .rounded)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text("⌘N")
                        .uiFont(size: 11, weight: .medium, design: .rounded)
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(DS.Ink.accent)
                .padding(.horizontal, DS.Space.m)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous).fill(DS.Surface.selection))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Neuer Chat (⌘N)"))
            .accessibilityIdentifier("sidebar-new-chat")
            .padding(.bottom, DS.Space.xs)

            if !viewModel.isSimplified {
                SidebarNavRow(title: L("Lernen"), systemImage: "rectangle.on.rectangle.angled",
                              count: viewModel.dueFlashcardsCount) {
                    viewModel.learnScope = .all
                    viewModel.navigate(to: .learn(.today))
                }
                SidebarNavRow(title: L("Screenshots"), systemImage: "photo.on.rectangle.angled", count: 0) {
                    viewModel.overlay = .screenshotGallery
                }
            }
        }
        .padding(.horizontal, DS.Space.s)
        .padding(.top, DS.Space.xs)
        .padding(.bottom, DS.Space.s)
    }

    /// Schmale Seitenleiste: Der Umschalter rückt unter das Feld, sonst bliebe kaum Platz zum Tippen.
    private var searchField: some View {
        Group {
            if viewModel.isSimplified {
                searchInput.padding(.vertical, 3).padding(.trailing, 4)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        searchInput.frame(minWidth: 88)
                        SidebarSearchModeSwitch(mode: $viewModel.sidebarSearchMode)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        searchInput.padding(.vertical, 3)
                        SidebarSearchModeSwitch(mode: $viewModel.sidebarSearchMode, fills: true)
                            .padding(.leading, -(DS.Space.s - 4))
                    }
                }
            }
        }
        .padding(.leading, DS.Space.s)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous).fill(DS.Surface.chip))
        .padding(.horizontal, DS.Space.m)
        .padding(.bottom, DS.Space.xs)
    }

    private var searchInput: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .uiFont(.caption)
            TextField(L("Suchen"), text: $searchText)
                .textFieldStyle(.plain)
                .uiFont(.caption)
                .focused($isSearchFocused)
                .onAppear(perform: focusSearchIfRequested)
                .onChange(of: viewModel.focusesSidebarSearch) { _, _ in focusSearchIfRequested() }
                .onChange(of: searchText) { _, newValue in
                    searchDebounceTask?.cancel()
                    if newValue.isEmpty {
                        debouncedSearchText = ""
                        return
                    }
                    searchDebounceTask = Task {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        guard !Task.isCancelled else { return }
                        debouncedSearchText = newValue
                    }
                }
            if !searchText.isEmpty {
                Button(action: clearSearch) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .uiFont(.caption)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Suche leeren"))
            }
        }
    }

    // MARK: Inhalt der Seitenleiste (Themen und Chats, geöffnetes Thema wie ein Ordner)

    /// Stand der Seitenleiste; ein gelöschtes Thema fällt auf „Alle“ zurück.
    private var scope: SidebarScope {
        if case .topic(let id) = viewModel.sidebarScope, viewModel.topic(id: id) == nil { return .all }
        return viewModel.sidebarScope
    }

    /// Schlichte Oberfläche: eine flache Liste, die neuesten zuerst. Ein temporärer Chat steht oben, solange es ihn gibt.
    @ViewBuilder
    private var simpleChatList: some View {
        let chats = viewModel.sessions.filter { !$0.messages.isEmpty }.sorted {
            ($0.isTemporary ? 0 : 1, $0.isPinned == true ? 0 : 1, $1.lastActivityDate) < ($1.isTemporary ? 0 : 1, $1.isPinned == true ? 0 : 1, $0.lastActivityDate)
        }
        ForEach(chats) { sessionRow($0) }
        if chats.isEmpty { emptyHint }
    }

    @ViewBuilder
    private var scopeContent: some View {
        switch scope {
        case .all:
            SidebarTopicsSection(viewModel: viewModel, onDropChat: dropOnTopic, onCreateTopic: createTopicFromSidebar)
            chatGroupSections(chatGroups(viewModel.sessions))
            if viewModel.sessions.isEmpty { emptyHint }
        case .noTopic:
            noTopicContent
        case .topic(let id):
            if let topic = viewModel.topic(id: id) { topicContent(topic) }
        }
    }

    /// Geöffnetes Thema: Zurück, Kopf mit Übersicht, Karten, Lernplan, Unterthemen, eigene Chats.
    @ViewBuilder
    private func topicContent(_ topic: Topic) -> some View {
        let parent = topic.parentId.flatMap { viewModel.topic(id: $0) }
        Section {
            SidebarBackRow(title: parent?.name ?? L("Alle")) {
                withAnimation(.snappy(duration: 0.2)) {
                    viewModel.sidebarScope = parent.map { .topic($0.id) } ?? .all
                }
            }
            .padding(.top, 2)
            topicHeader(topic)
            if topic.isArchived { ArchivedTopicNote(onRestore: { viewModel.restoreTopic(topic.id) }, compact: true) }
            SidebarTopicRow(title: L("Karten"), count: viewModel.dueCount(topic: topic.id),
                            isHighlighted: viewModel.route.learnSection != nil && viewModel.learnScope == .topic(topic.id)) {
                viewModel.learnScope = .topic(topic.id)
                viewModel.navigate(to: .learn(.today))
            } leading: {
                Image(systemName: "rectangle.on.rectangle.angled")
                    .uiFont(size: 11.5, weight: .medium)
                    .foregroundStyle(DS.Ink.accent)
            }
            SidebarTopicRow(title: L("Lernplan")) {
                viewModel.navigate(to: .topic(topic.id))
            } leading: {
                Image(systemName: "checklist")
                    .uiFont(size: 11.5, weight: .medium)
                    .foregroundStyle(DS.Ink.accent)
            }
        }

        let subs = viewModel.subtopics(of: topic.id)
        if !subs.isEmpty {
            Section {
                ForEach(subs) { sub in
                    SidebarTopicRow(title: sub.name, count: viewModel.dueCount(topic: sub.id), countColor: sub.color.color,
                                    showsChevron: true) {
                        withAnimation(.snappy(duration: 0.2)) { viewModel.sidebarScope = .topic(sub.id) }
                    } leading: {
                        TopicDot(color: sub.color.color, size: 7, symbol: sub.symbol, fixedWidth: true)
                    }
                    .contextMenu { TopicContextMenu(viewModel: viewModel, topic: sub) }
                    .onDrop(of: [.text], isTargeted: nil) { providers in
                        handleDrop(providers) { viewModel.assignTopic(sub.id, toSession: $0) }
                    }
                }
            } header: {
                sectionTitle(L("Unterthemen"))
            }
        }

        let chats = viewModel.sessions(inTopic: topic.id, includeSubtopics: false)
        Section {
            ForEach(chats) { session in sessionRow(session) }
            if chats.isEmpty { emptyHint }
        } header: {
            chatsHeader { viewModel.createNewChat(inTopic: topic.id) }
        }
    }

    /// „Ohne Thema“ geöffnet: Karten ohne Thema und Chats ohne Thema.
    @ViewBuilder
    private var noTopicContent: some View {
        Section {
            SidebarBackRow(title: L("Alle")) {
                withAnimation(.snappy(duration: 0.2)) { viewModel.sidebarScope = .all }
            }
            .padding(.top, 2)
            HStack(spacing: DS.Space.s) {
                TopicDot(color: NoTopicStyle.color, hollow: true)
                Text(L("Ohne Thema")).uiFont(size: 13, weight: .semibold, design: .rounded).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 3)
            .padding(.horizontal, 4)
            SidebarTopicRow(title: L("Karten"), count: viewModel.dueCount(topic: nil),
                            isHighlighted: viewModel.route.learnSection != nil && viewModel.learnScope == .noTopic) {
                viewModel.learnScope = .noTopic
                viewModel.navigate(to: .learn(.today))
            } leading: {
                Image(systemName: "rectangle.on.rectangle.angled")
                    .uiFont(size: 11.5, weight: .medium)
                    .foregroundStyle(DS.Ink.accent)
            }
        }
        let chats = viewModel.sessions(inTopic: nil)
        Section {
            ForEach(chats) { session in sessionRow(session) }
            if chats.isEmpty { emptyHint }
        } header: {
            chatsHeader { viewModel.createNewChat(inTopic: nil) }
        }
    }

    /// Kopf eines geöffneten Themas: Farbpunkt, Name, Weg zur Themenseite.
    private func topicHeader(_ topic: Topic) -> some View {
        let isShown = viewModel.route == .topic(topic.id)
        return HStack(spacing: DS.Space.s) {
            TopicDot(color: topic.color.color, size: 9, symbol: topic.symbol)
            Text(topic.name)
                .uiFont(size: 13, weight: .semibold, design: .rounded)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button { viewModel.navigate(to: .topic(topic.id)) } label: {
                // Schmale Leiste: Der Themenname geht vor, dann genügt der Pfeil.
                ViewThatFits(in: .horizontal) {
                    topicHeaderLink(title: L("Übersicht"))
                    topicHeaderLink(title: nil)
                }
                .foregroundStyle(isShown ? topic.color.color : DS.Ink.accent)
            }
            .buttonStyle(.plain)
            .help(L("Themenseite öffnen"))
            .accessibilityLabel(L("Übersicht"))
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(topic.color.color.opacity(isShown ? 0.18 : 0.1)))
        .contentShape(Rectangle())
        .contextMenu { TopicContextMenu(viewModel: viewModel, topic: topic) }
        .onDrop(of: [.text], isTargeted: nil) { providers in
            handleDrop(providers) { viewModel.assignTopic(topic.id, toSession: $0) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func topicHeaderLink(title: String?) -> some View {
        HStack(spacing: 2) {
            if let title { Text(title).lineLimit(1).fixedSize() }
            Image(systemName: "chevron.right").uiFont(size: 8, weight: .bold)
        }
        .uiFont(size: 11.5, weight: .medium, design: .rounded)
        .padding(.leading, 6)
        .contentShape(Rectangle())
    }

    private func chatsHeader(onNew: @escaping () -> Void) -> some View {
        HStack {
            sectionTitle(L("Chats"))
            Spacer()
            Button(action: onNew) {
                Image(systemName: "plus").uiFont(size: 10, weight: .bold).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(L("Neuer Chat hier"))
            .accessibilityLabel(L("Neuer Chat hier"))
            // Auf einer Linie mit den Zählern der Zeilen darüber.
            .padding(.trailing, DS.Space.m + 2)
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        SidebarSectionTitle(title: title)
    }

    private var emptyHint: some View {
        Text(L("Noch keine Chats hier."))
            .uiFont(.caption).foregroundStyle(.secondary)
    }

    private func createTopicFromSidebar() {
        if let name = TopicPrompt.askName(title: L("Neues Thema")),
           let topic = viewModel.createTopic(name: name) {
            viewModel.sidebarScope = .topic(topic.id)
            viewModel.navigate(to: .topic(topic.id))
        }
    }

    @ViewBuilder
    private func chatGroupSections(_ groups: [(title: String, sessions: [ChatSession])]) -> some View {
        ForEach(groups, id: \.title) { group in
            Section {
                ForEach(group.sessions) { session in sessionRow(session) }
            } header: {
                VStack(alignment: .leading, spacing: 6) {
                    if group.title == groups.first?.title { SidebarSectionTitle(title: L("Chats"), prominent: true) }
                    sectionTitle(group.title)
                }
                .padding(.bottom, 2)
            }
        }
    }

    /// Chats in Zeitgruppen (Angepinnt · Heute · Gestern · Diese Woche · Älter).
    private func chatGroups(_ list: [ChatSession]) -> [(title: String, sessions: [ChatSession])] {
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: Date())
        let startOfYesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday
        let startOfWeek = calendar.date(byAdding: .day, value: -7, to: startOfToday) ?? startOfToday
        var pinned: [ChatSession] = [], today: [ChatSession] = [], yesterday: [ChatSession] = []
        var week: [ChatSession] = [], older: [ChatSession] = []
        for session in list.sorted(by: { $0.lastActivityDate > $1.lastActivityDate }) {
            let date = session.lastActivityDate
            if session.isPinned ?? false { pinned.append(session) }
            else if date >= startOfToday { today.append(session) }
            else if date >= startOfYesterday { yesterday.append(session) }
            else if date >= startOfWeek { week.append(session) }
            else { older.append(session) }
        }
        return [(L("Angepinnt"), pinned), (L("Heute"), today), (L("Gestern"), yesterday), (L("Diese Woche"), week), (L("Älter"), older)]
            .filter { !$0.sessions.isEmpty }
    }

    private func sessionRow(_ session: ChatSession) -> some View {
        let topic = viewModel.topic(for: session)
        return SessionRow(
            session: session,
            canDelete: viewModel.sessions.count > 1 || viewModel.isSimplified,
            isSimplified: viewModel.isSimplified,
            // Farbpunkt nur dort, wo Chats verschiedener Themen gemischt stehen.
            topicColor: !viewModel.isSimplified && (scope == .all || isSearching) ? (topic?.color.color ?? NoTopicStyle.color) : nil,
            topicHollow: topic == nil,
            onRename: { newTitle in viewModel.renameSession(id: session.id, newTitle: newTitle) },
            onArchive: { viewModel.archiveSession(id: session.id) },
            onDelete: { viewModel.trashSession(id: session.id) },
            onKeep: { viewModel.keepTemporaryChat(id: session.id) },
            onTogglePin: { viewModel.togglePin(id: session.id) },
            topicMenu: { TopicAssignMenu(viewModel: viewModel, sessionId: session.id, currentTopicId: session.topicId) }
        )
        .tag(session.id)
        .itemProvider { NSItemProvider(object: session.id.uuidString as NSString) }
    }

    /// Ist der aktive Chat im geöffneten Thema nicht zu sehen, öffnet die Seitenleiste sein Thema
    /// (wie „im Ordner zeigen“). In „Alle“ ist jeder Chat sichtbar.
    private func keepActiveChatVisible() {
        guard let session = viewModel.activeSession else { return }
        let ownTopic = viewModel.topic(for: session)
        let visible: Bool
        switch scope {
        case .all: visible = true
        case .noTopic: visible = ownTopic == nil
        case .topic(let id): visible = ownTopic?.id == id
        }
        guard !visible else { return }
        withAnimation(.snappy(duration: 0.2)) {
            viewModel.sidebarScope = ownTopic.map { .topic($0.id) } ?? .noTopic
        }
    }

    // MARK: Suche

    private func dropOnTopic(_ topicId: UUID?, _ providers: [NSItemProvider]) -> Bool {
        handleDrop(providers) { viewModel.assignTopic(topicId, toSession: $0) }
    }

    @ViewBuilder
    private var topicSearchResults: some View {
        let hits = viewModel.topics(matching: searchText)
        Section {
            ForEach(hits.map { TopicListEntry(topic: $0, list: "search") }) { entry in
                let topic = entry.topic
                SidebarTopicEntryRow(viewModel: viewModel, topic: topic, showsParent: true, onDropChat: dropOnTopic) {
                    viewModel.sidebarScope = .topic(topic.id)
                    clearSearch()
                }
            }
            if hits.isEmpty { noHits }
            // Wer im falschen Modus sucht, kommt mit einem Klick zu den Treffern.
            let chatHits = isSearching ? viewModel.sessions.filter(matchesSearch).count + archiveSearchHits : 0
            if chatHits > 0 {
                otherModeRow(L("\(chatHits) Treffer in Chats"), systemImage: "bubble.left", mode: .chats)
            }
            cardHitsRow
        } header: {
            SidebarSectionTitle(title: L("Themen"), prominent: true)
        }
    }

    @ViewBuilder
    private var chatSearchResults: some View {
        let chatHits = viewModel.sessions.filter(matchesSearch).sorted { $0.lastActivityDate > $1.lastActivityDate }
        let topicHits = viewModel.topics(matching: debouncedSearchText).count
        Section {
            ForEach(chatHits) { session in sessionRow(session) }
            if chatHits.isEmpty { noHits }
            if archiveSearchHits > 0 {
                Button {
                    viewModel.navigate(to: .archive(search: debouncedSearchText))
                } label: {
                    Label(L("\(archiveSearchHits) Treffer im Archiv"), systemImage: "archivebox")
                        .uiFont(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            if topicHits > 0, !viewModel.isSimplified {
                otherModeRow(L("\(topicHits) Treffer in Themen"), systemImage: "folder", mode: .topics)
            }
            cardHitsRow
        } header: {
            SidebarSectionTitle(title: L("Chats"), prominent: true)
        }
    }

    private func focusSearchIfRequested() {
        guard viewModel.focusesSidebarSearch else { return }
        DispatchQueue.main.async {
            isSearchFocused = true
            viewModel.focusesSidebarSearch = false
        }
    }

    /// Treffer in den Lernkarten; Klick öffnet den Kartenbrowser mit dieser Suche.
    @ViewBuilder
    private var cardHitsRow: some View {
        let hits = isSearching && !viewModel.isSimplified ? viewModel.cardSearchHits(debouncedSearchText) : 0
        if hits > 0 {
            Button { viewModel.showCards(matching: debouncedSearchText) } label: {
                Label(hits == 1 ? L("1 Treffer in Karten") : L("\(hits) Treffer in Karten"), systemImage: "rectangle.on.rectangle.angled")
                    .uiFont(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .selectionDisabled()
        }
    }

    private var noHits: some View {
        Text(L("Keine Treffer")).uiFont(.caption).foregroundStyle(.secondary).selectionDisabled()
    }

    private func otherModeRow(_ title: String, systemImage: String, mode: SidebarSearchMode) -> some View {
        Button { viewModel.sidebarSearchMode = mode } label: {
            Label(title, systemImage: systemImage)
                .uiFont(.caption)
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .selectionDisabled()
    }

    // MARK: Fuß: Archiv & Papierkorb

    private var footer: some View {
        HStack(spacing: DS.Space.xs) {
            if !viewModel.isSimplified || !viewModel.archivedSessions.isEmpty {
                SidebarFooterButton(title: L("Archiv"), systemImage: "archivebox",
                                    count: viewModel.archivedSessions.count, highlighted: isArchiveDropTargeted) {
                    viewModel.navigate(to: .archive(search: ""))
                }
                // Chats per Drag & Drop direkt archivieren.
                .onDrop(of: [.text], isTargeted: $isArchiveDropTargeted) { providers in
                    handleDrop(providers) { viewModel.archiveSession(id: $0) }
                }
            }
            if !viewModel.isSimplified || !viewModel.trashedSessions.isEmpty {
                SidebarFooterButton(title: L("Papierkorb"), systemImage: "trash",
                                    count: viewModel.trashedSessions.count, highlighted: false) {
                    viewModel.navigate(to: .trash)
                }
            }
            Spacer(minLength: 0)
            SidebarIconButton(systemImage: "gearshape", help: L("Einstellungen (⌘,)")) {
                viewModel.openSettings()
            }
            .accessibilityLabel(L("Einstellungen"))
        }
        .padding(.horizontal, DS.Space.s)
        .padding(.vertical, DS.Space.s)
    }

    private func handleDrop(_ providers: [NSItemProvider], perform: @escaping (UUID) -> Void) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: "public.text", options: nil) { item, _ in
            guard let data = item as? Data,
                  let idString = String(data: data, encoding: .utf8),
                  let id = UUID(uuidString: idString) else { return }
            DispatchQueue.main.async { perform(id) }
        }
        return true
    }
}

/// Kleiner runder Symbol-Button (Sidebar-Kopf).
private struct SidebarIconButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .uiFont(size: 13, weight: .medium)
                .foregroundStyle(isHovered ? DS.Ink.accent : .secondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(isHovered ? DS.Surface.chipHover : Color.clear))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { isHovered = $0 }
    }
}

/// Zeile oben in der Seitenleiste (Lernen, Screenshots) mit optionalem Zähler.
private struct SidebarNavRow: View {
    let title: String
    let systemImage: String
    let count: Int
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: systemImage)
                    .uiFont(size: 12, weight: .medium)
                    .foregroundStyle(DS.Ink.accent)
                    .frame(width: 18)
                Text(title)
                    .uiFont(size: 12.5, weight: .medium, design: .rounded)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                if count > 0 {
                    Text("\(min(count, 999))")
                        .uiFont(size: 10.5, weight: .semibold, design: .rounded)
                        .foregroundStyle(DS.Ink.accent)
                }
            }
            .padding(.horizontal, DS.Space.s + 2)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous)
                .fill(isHovered ? DS.Surface.chipHover : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(count > 0 ? L("\(title), \(count) fällig") : title)
    }
}

/// Dezenter Fuß-Button mit Zähler (Archiv, Papierkorb).
private struct SidebarFooterButton: View {
    let title: String
    let systemImage: String
    let count: Int
    let highlighted: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                // Nur Symbol und Zahl: Der Name passt auf Deutsch nicht in die schmale Leiste und steht im Tooltip
                // und in der Bedienungshilfe.
                Image(systemName: systemImage)
                    .uiFont(size: 12, weight: .medium)
                if count > 0 {
                    Text("\(count)")
                        .uiFont(size: 10, weight: .semibold, design: .rounded)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .lineLimit(1)
            .foregroundStyle(isHovered || highlighted ? DS.Ink.accent : .secondary)
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, 5)
            .background(Capsule().fill(isHovered || highlighted ? DS.Surface.chipHover : Color.clear))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(count > 0 ? (count == 1 ? L("\(title) öffnen (1 Chat)") : L("\(title) öffnen (\(count) Chats)")) : L("\(title) öffnen"))
        .accessibilityLabel(count > 0 ? (count == 1 ? L("\(title), 1 Chat") : L("\(title), \(count) Chats")) : title)
        .onHover { isHovered = $0 }
    }
}

// MARK: - SessionRow (aktive Chats: Umbenennen per Doppelklick, Archivieren, Löschen)

private struct SessionRow<TopicMenu: View>: View {
    let session: ChatSession
    let canDelete: Bool
    /// Schlichte Oberfläche: Beim Überfahren steht Löschen statt Archivieren, das Thema entfällt.
    var isSimplified = false
    /// Farbpunkt des Themas (nur in „Alle“, damit man die Chats zuordnen kann).
    var topicColor: Color? = nil
    var topicHollow = false
    let onRename: (String) -> Void
    let onArchive: () -> Void
    let onDelete: () -> Void
    var onKeep: () -> Void = {}
    let onTogglePin: () -> Void
    /// Untermenü „Thema“.
    @ViewBuilder let topicMenu: () -> TopicMenu

    @State private var isEditing = false
    @State private var draftTitle = ""
    @FocusState private var isFieldFocused: Bool

    private var isPinned: Bool { session.isPinned ?? false }

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: DS.Space.s) {
            if let topicColor {
                TopicDot(color: topicColor, hollow: topicHollow, size: 6)
            }
            if session.isTemporary {
                Image(systemName: SimplifiedChatMode.temporary.symbol)
                    .foregroundStyle(.secondary)
                    .uiFont(size: 10)
                    .help(L("Temporärer Chat: wird nicht gespeichert"))
            }
            if isPinned {
                Image(systemName: "pin.fill")
                    .foregroundStyle(DS.Ink.accent)
                    .uiFont(size: 9)
            }
            if isEditing {
                TextField(L("Titel"), text: $draftTitle, onCommit: commitRename)
                    .textFieldStyle(.plain)
                    .focused($isFieldFocused)
                    .onExitCommand { isEditing = false }
            } else {
                Text(session.displayTitle)
                    .uiFont(size: 12.5, design: .rounded)
                    .lineLimit(1)
                    .onTapGesture(count: 2) { beginEditing() }
            }
            Spacer(minLength: 0)
            // Nur beim Überfahren: Archivieren (schlicht: Löschen). Alles Weitere per Rechtsklick.
            if isHovered && !isEditing {
                Button(action: isSimplified ? onDelete : onArchive) {
                    Image(systemName: isSimplified ? "trash" : "archivebox")
                        .uiFont(size: 10.5)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(isSimplified ? deleteTitle : L("Archivieren"))
                .accessibilityLabel(isSimplified ? L("Chat löschen") : L("Chat archivieren"))
                .transition(.opacity)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onHover { hovering in withAnimation(.easeOut(duration: 0.12)) { isHovered = hovering } }
        .swipeActions(edge: .leading) {
            Button(action: onArchive) { Label(L("Archiv"), systemImage: "archivebox") }
                .tint(DS.Ink.accent)
        }
        .swipeActions(edge: .trailing) {
            if canDelete {
                Button(action: onDelete) { Label(L("In Papierkorb"), systemImage: "trash") }
                    .tint(.red)
            }
        }
        .contextMenu {
            Button(L("Umbenennen")) { beginEditing() }
            if session.isTemporary { Button(L("Chat speichern")) { onKeep() } }
            Button(isPinned ? L("Nicht mehr anpinnen") : L("Anpinnen")) { onTogglePin() }
            if !isSimplified { Menu(L("Thema")) { topicMenu() } }
            Divider()
            Button(L("Archivieren")) { onArchive() }
            if canDelete {
                Divider()
                Button(deleteTitle, role: .destructive) { onDelete() }
            }
        }
    }

    /// Ein temporärer Chat war nie gespeichert, er landet auch nicht im Papierkorb.
    private var deleteTitle: String { session.isTemporary ? L("Verwerfen") : L("In den Papierkorb") }

    private func beginEditing() {
        draftTitle = session.title
        isEditing = true
        DispatchQueue.main.async { isFieldFocused = true }
    }

    private func commitRename() {
        onRename(draftTitle)
        isEditing = false
    }
}

// MARK: - Ordnername abfragen

enum FolderPrompt {
    static func ask(title: String, message: String = L("Name des Archiv-Ordners:"), initial: String = "", allowEmpty: Bool = false) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: L("OK"))
        alert.addButton(withTitle: L("Abbrechen"))
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        input.stringValue = initial
        alert.accessoryView = input
        alert.window.initialFirstResponder = input
        guard ModalActivity.run({ alert.runModal() }) == .alertFirstButtonReturn else { return nil }
        let name = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty && !allowEmpty ? nil : name
    }
}
