import SwiftUI

// MARK: - Kartenbrowser

struct CardBrowserView: View {
    @ObservedObject var viewModel: ChatViewModel
    @State private var search = ""
    @State private var filter: Filter = .all
    @State private var generateCount = 10
    @State private var isGenerating = false
    @State private var status: String?

    enum Filter: String, CaseIterable, Identifiable {
        case all, due, new, suspended, lapsed
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: L("Alle")
            case .due: L("Fällig")
            case .new: L("Neu")
            case .suspended: L("Pausiert")
            case .lapsed: L("Vergessen")
            }
        }
    }

    private var sourceSession: ChatSession? {
        viewModel.cardBrowserSessionFilter.flatMap { id in
            (viewModel.sessions + viewModel.archivedSessions).first { $0.id == id }
        }
    }

    private var visible: [Flashcard] {
        let now = Date()
        return viewModel.cards(in: viewModel.learnScope)
            .filter { card in
                if let source = viewModel.cardBrowserSessionFilter, card.sourceSessionId != source { return false }
                switch filter {
                case .all: break
                case .due: if card.suspended || card.dueDate > now { return false }
                case .new: if !card.isNew { return false }
                case .suspended: if !card.suspended { return false }
                case .lapsed: if card.lapses == 0 { return false }
                }
                return ChatViewModel.matches(card, search: search)
            }
            .sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            toolbar
            PillPicker(options: Filter.allCases, selection: $filter, label: \.title, compact: true)
                .fixedSize()
            if let session = sourceSession { sourceBar(session) }
            if let status {
                Text(status).uiFont(.caption).foregroundStyle(.secondary)
            }
            let cards = visible
            if cards.isEmpty {
                VStack(spacing: DS.Space.s) {
                    Image(systemName: "rectangle.stack").uiFont(size: 28, weight: .light).foregroundStyle(.tertiary)
                    Text(L("Keine Karten")).uiFont(.callout).foregroundStyle(.secondary)
                    Text(L("Karten entstehen über „Als Karte merken“ unter einer Antwort, aus einem Chat oder von Hand."))
                        .uiFont(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text(cards.count == 1 ? L("1 Karte") : L("\(cards.count) Karten")).uiFont(.caption).foregroundStyle(.secondary)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                            if index > 0 { Divider().opacity(0.4) }
                            CardRow(viewModel: viewModel, card: card, showTopic: viewModel.learnScope == .all)
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
                }
                .scrollContentBackground(.hidden)
            }
        }
        .frame(maxWidth: DS.Layout.contentMaxWidth, alignment: .leading)
        .padding(.horizontal, DS.Space.xl)
        .padding(.vertical, DS.Space.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear(perform: takeSearch)
        .onChange(of: viewModel.cardBrowserSearch) { _, _ in takeSearch() }
    }

    private func takeSearch() {
        guard let text = viewModel.cardBrowserSearch else { return }
        search = text
        filter = .all
        viewModel.cardBrowserSearch = nil
    }

    private var toolbar: some View {
        HStack(spacing: DS.Space.s) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").uiFont(.caption).foregroundStyle(.secondary)
                TextField(L("Karten durchsuchen …"), text: $search).textFieldStyle(.plain).uiFont(.callout)
            }
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous).fill(DS.Surface.chip))
            .frame(minWidth: 90, maxWidth: 260)
            Spacer(minLength: 0)
            Button {
                let topic: UUID? = { if case .topic(let id) = viewModel.learnScope { return id }; return sourceSession?.topicId }()
                viewModel.overlay = .cardEditor(cardId: nil, topicId: topic)
            } label: { Label(L("Neue Karte"), systemImage: "plus") }
                .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
            Menu {
                Button(L("Anki-Paket (.apkg) mit Bildern …")) { status = viewModel.exportAnkiPackage(viewModel.learnScope) }
                Button(L("Textdatei (ohne Bildkarten) …")) { status = viewModel.exportAnki(viewModel.learnScope) }
            } label: { Label(L("Anki-Export"), systemImage: "square.and.arrow.up") }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
                .fixedSize()
                .help(L("Karten dieses Bereichs für Anki speichern (in Anki: Datei → Importieren)"))
        }
    }

    private func sourceBar(_ session: ChatSession) -> some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: "text.bubble").foregroundStyle(.secondary)
            Text(L("Nur aus „\(session.displayTitle)“")).uiFont(.callout).lineLimit(1)
            Button { viewModel.cardBrowserSessionFilter = nil } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(L("Filter aufheben"))
            Spacer()
            Picker("", selection: $generateCount) {
                ForEach([5, 10, 15, 20], id: \.self) { Text(L("\($0) Karten")).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            Button {
                isGenerating = true
                status = L("Erzeuge Karten …")
                Task {
                    status = await viewModel.generateCards(fromSession: session.id, count: generateCount)
                    isGenerating = false
                }
            } label: { Label(L("Aus diesem Chat erzeugen"), systemImage: "sparkles") }
                .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
                .disabled(isGenerating)
        }
        .padding(DS.Space.s)
        .background(RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous).fill(DS.Surface.selection))
    }
}

/// Zeile im Kartenbrowser; Klick öffnet den Editor.
private struct CardRow: View {
    @ObservedObject var viewModel: ChatViewModel
    let card: Flashcard
    let showTopic: Bool
    @State private var isHovered = false

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.s) {
            Image(systemName: icon).uiFont(size: 11).foregroundStyle(.secondary).frame(width: 16).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(ReadableText.clean(card.kind == .cloze ? Cloze.prompt(card.front) : card.front))
                    .uiFont(size: 12.5, weight: .medium, design: .rounded).lineLimit(2)
                Text(ReadableText.clean(card.kind == .cloze ? Cloze.answers(card.front).joined(separator: ", ") : card.back))
                    .uiFont(size: 11.5, design: .rounded).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 6) {
                    if showTopic {
                        let topic = viewModel.topic(id: card.topicId)
                        TopicDot(color: topic?.color.color ?? NoTopicStyle.color, hollow: topic == nil, size: 6)
                        Text(topic?.name ?? L("Ohne Thema"))
                    }
                    Text(stateText)
                    if let title = card.sourceTitle { Text("· " + title).lineLimit(1) }
                }
                .uiFont(.caption2).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, 8)
        .background(isHovered ? DS.Surface.chipHover : Color.clear)
        .opacity(card.suspended ? 0.55 : 1)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { viewModel.overlay = .cardEditor(cardId: card.id, topicId: card.topicId) }
        .contextMenu {
            Button(L("Bearbeiten")) { viewModel.overlay = .cardEditor(cardId: card.id, topicId: card.topicId) }
            Button(card.suspended ? L("Wieder aufnehmen") : L("Pausieren")) { viewModel.setSuspended([card.id], !card.suspended) }
            Menu(L("Thema")) {
                Button(L("Ohne Thema")) { viewModel.moveCards([card.id], toTopic: nil) }
                ForEach(viewModel.topics.filter { !$0.isArchived }.sorted { $0.name < $1.name }) { topic in
                    Button(topic.name) { viewModel.moveCards([card.id], toTopic: topic.id) }
                }
            }
            if viewModel.sourceExists(card) {
                Button(L("Quelle öffnen")) { viewModel.openSource(of: card) }
            }
            Divider()
            Button(L("Löschen"), role: .destructive) { viewModel.deleteCards([card.id]) }
        }
    }

    private var icon: String {
        if card.imageID != nil { return "photo" }
        return card.kind == .cloze ? "text.insert" : "rectangle.on.rectangle.angled"
    }

    private var stateText: String {
        if card.suspended { return L("pausiert") }
        if card.isNew { return L("neu") }
        if card.dueDate <= Date() { return L("fällig") }
        return L("fällig ") + card.dueDate.formatted(.relative(presentation: .named).locale(Loc.locale))
    }
}
