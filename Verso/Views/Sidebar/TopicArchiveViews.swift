import SwiftUI

// MARK: - Themen in Archiv und Papierkorb

/// Was Archiv und Papierkorb gerade zeigen.
enum ArchiveSection: Hashable, CaseIterable {
    case chats, topics, cards

    var title: String {
        switch self {
        case .chats: L("Chats")
        case .topics: L("Themen")
        case .cards: L("Karten")
        }
    }
}

/// Ein Eintrag der Themenliste, gleich für Archiv und Papierkorb.
struct ArchivedTopicItem: Identifiable {
    let topic: Topic
    let date: Date?
    let chatCount: Int
    let cardCount: Int
    var id: UUID { topic.id }

    var countText: String {
        (chatCount == 1 ? L("1 Chat") : L("\(chatCount) Chats")) + " · " + (cardCount == 1 ? L("1 Karte") : L("\(cardCount) Karten"))
    }
}

extension ChatViewModel {
    func archivedTopicItems(mode: ArchiveBrowserMode, search: String) -> [ArchivedTopicItem] {
        let query = Topic.normalizedName(search)
        let items: [ArchivedTopicItem]
        switch mode {
        case .archive:
            items = archivedRootTopics.map { topic in
                ArchivedTopicItem(topic: topic, date: topic.archivedAt,
                                  chatCount: sessions(inTopic: topic.id).count + sessions(inTopic: topic.id, archived: true).count,
                                  cardCount: cardCount(in: .topic(topic.id)))
            }
        case .trash:
            items = trashedTopics.map {
                ArchivedTopicItem(topic: $0.topic, date: $0.deletedAt, chatCount: $0.sessionIds.count, cardCount: $0.cardIds.count)
            }
        }
        guard !query.isEmpty else { return items }
        return items.filter { item in
            Topic.normalizedName(item.topic.name).contains(query)
                || subtopics(of: item.topic.id).contains { Topic.normalizedName($0.name).contains(query) }
        }
    }
}

/// Liste links.
struct ArchivedTopicList: View {
    let items: [ArchivedTopicItem]
    let mode: ArchiveBrowserMode
    @Binding var selection: UUID?
    let onRestore: (UUID) -> Void
    let onRemove: (UUID) -> Void

    var body: some View {
        List(selection: $selection) {
            ForEach(items) { item in
                HStack(spacing: DS.Space.s) {
                    TopicDot(color: item.topic.color.color, hollow: true, size: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.topic.name)
                            .uiFont(size: 12.5, weight: .medium, design: .rounded)
                            .lineLimit(1)
                        Text(item.countText)
                            .uiFont(size: 10.5, design: .rounded)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .combine)
                .contextMenu {
                    Button(L("Wiederherstellen")) { onRestore(item.id) }
                    Divider()
                    Button(mode == .archive ? L("In den Papierkorb") : L("Endgültig löschen"), role: .destructive) { onRemove(item.id) }
                }
                .tag(item.id)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
    }
}

/// Übersicht rechts: was im Thema steckt und was beim Wiederherstellen passiert.
struct ArchivedTopicDetail: View {
    @ObservedObject var viewModel: ChatViewModel
    let item: ArchivedTopicItem
    let mode: ArchiveBrowserMode
    let onRestore: () -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DS.Space.m) {
                TopicDot(color: item.topic.color.color, hollow: true, size: 14)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.topic.name)
                        .uiFont(size: 15, weight: .semibold, design: .rounded)
                        .lineLimit(1)
                    Text(subtitle).uiFont(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(role: .destructive, action: onRemove) {
                    Label(mode == .archive ? L("Papierkorb") : L("Endgültig löschen"), systemImage: "trash")
                }
                .buttonStyle(SoftActionButtonStyle(tint: mode == .archive ? DS.Ink.primary : DS.Accent.rose))
                Button(action: onRestore) { Label(L("Wiederherstellen"), systemImage: "arrow.uturn.backward") }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, DS.Space.l)
            .padding(.top, DS.Space.xs)
            .padding(.bottom, DS.Space.m)

            Divider().opacity(0.4)

            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.l) {
                    Text(explanation)
                        .uiFont(size: 13, design: .rounded)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    let subs = subtopicNames
                    if !subs.isEmpty { section(L("Unterthemen"), lines: subs, symbol: "folder") }
                    let chats = chatTitles
                    if !chats.isEmpty { section(L("Chats"), lines: chats, symbol: "bubble.left") }
                }
                .padding(DS.Space.l)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var subtitle: String {
        let counts = item.countText
        guard let date = item.date else { return counts }
        let text = date.formatted(.dateTime.day().month(.abbreviated).year()
            .locale(Loc.locale))
        return counts + " · " + (mode == .archive ? L("archiviert am \(text)") : L("gelöscht am \(text)"))
    }

    private var explanation: String {
        mode == .archive
            ? L("Die Karten dieses Themas pausieren. Beim Wiederherstellen kommen sie mit den zusammen archivierten Chats zurück.")
            : L("Beim Wiederherstellen kommen die Chats und Karten zurück, die seither kein anderes Thema bekommen haben.")
    }

    private var subtopicNames: [String] {
        mode == .archive ? viewModel.subtopics(of: item.topic.id).map(\.name) : []
    }

    private var chatTitles: [String] {
        switch mode {
        case .archive:
            return (viewModel.sessions(inTopic: item.topic.id) + viewModel.sessions(inTopic: item.topic.id, archived: true)).map(\.displayTitle)
        case .trash:
            let ids = Set(viewModel.trashedTopics.first { $0.id == item.id }?.sessionIds ?? [])
            return (viewModel.sessions + viewModel.archivedSessions + viewModel.trashedSessions)
                .filter { ids.contains($0.id) }.map(\.displayTitle)
        }
    }

    private func section(_ title: String, lines: [String], symbol: String) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text(title).uiFont(size: 13, weight: .semibold, design: .rounded)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Label { Text(line).lineLimit(1) } icon: { Image(systemName: symbol).foregroundStyle(.secondary) }
                    .uiFont(size: 12.5, design: .rounded)
            }
        }
    }
}

/// Hinweis nach dem Start: diese Themen hat Verso automatisch archiviert.
struct AutoArchivedTopicsBanner: View {
    let names: [String]
    let onShow: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            Image(systemName: "archivebox")
                .uiFont(size: 16, weight: .medium)
                .foregroundStyle(DS.Ink.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(names.count == 1 ? L("„\(names[0])“ ist jetzt im Archiv") : L("\(names.count) Themen sind jetzt im Archiv"))
                    .uiFont(size: 13, weight: .semibold, design: .rounded)
                Text(L("Die Prüfung ist vorbei oder das Thema wurde länger nicht benutzt. Die Karten pausieren, bis du es wiederherstellst."))
                    .uiFont(size: 12, design: .rounded)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(L("Ansehen"), action: onShow).buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
            Button(L("Verstanden"), action: onDismiss).buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
        }
        .padding(DS.Space.m)
        .glassSurface(cornerRadius: DS.Radius.card, elevated: true)
        .frame(maxWidth: 620)
    }
}

/// „Archiviert – Wiederherstellen“ auf Themenseite und in der Seitenleiste.
struct ArchivedTopicNote: View {
    let onRestore: () -> Void
    var compact = false

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: "archivebox").foregroundStyle(.secondary)
            Text(compact ? L("Archiviert") : L("Dieses Thema ist archiviert, seine Karten pausieren."))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button(L("Wiederherstellen"), action: onRestore).buttonStyle(.plain).foregroundStyle(DS.Ink.accent)
        }
        .uiFont(size: compact ? 11.5 : 12.5, weight: .medium, design: .rounded)
        .padding(.horizontal, compact ? 6 : DS.Space.m)
        .padding(.vertical, compact ? 3 : DS.Space.s)
        .background(RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous).fill(DS.Surface.chip))
    }
}
