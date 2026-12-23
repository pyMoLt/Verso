import SwiftUI
import UniformTypeIdentifiers

// MARK: - Themen in der Seitenleiste
//
// Übersicht: angepinnte und zuletzt genutzte Themen oben, darunter „Alle Themen“ zum Aufklappen.
// Ein Klick öffnet das Thema in der Seitenleiste wie einen Ordner: Zurück, Übersicht, Karten,
// Lernplan, Unterthemen, Chats.

/// Themen in der Übersicht: angepinnt, zuletzt genutzt, „Alle Themen“ zum Aufklappen.
struct SidebarTopicsSection: View {
    @ObservedObject var viewModel: ChatViewModel
    /// Chat auf ein Thema gezogen: Thema zuordnen (`nil` = ohne Thema).
    let onDropChat: (_ topicId: UUID?, _ providers: [NSItemProvider]) -> Bool
    let onCreateTopic: () -> Void

    @State private var filter = ""
    @FocusState private var isFilterFocused: Bool

    /// Ab so vielen Themen (mit Unterthemen) bekommt die volle Liste ein Filterfeld.
    static let filterThreshold = 15

    private var showsNoTopic: Bool {
        !viewModel.sessions(inTopic: nil).isEmpty || viewModel.dueCount(topic: nil) > 0
    }

    var body: some View {
        let activity = viewModel.topicActivity()
        let pinned = viewModel.pinnedTopics
        let recent = viewModel.recentTopics(activity: activity)
        let onTop = Set((pinned + recent).map(\.id))
        let roots = viewModel.activeRootTopics
        // Stehen schon alle Themen oben, wäre die volle Liste nur eine Wiederholung.
        let needsFullList = roots.contains { !onTop.contains($0.id) }
        let expanded = needsFullList && viewModel.sidebarShowsAllTopics

        Section {
            ForEach(pinned.map { TopicListEntry(topic: $0, list: "pin") }) { row($0.topic, pinned: true) }
            ForEach(recent.map { TopicListEntry(topic: $0, list: "recent") }) { row($0.topic) }
            if needsFullList {
                allTopicsToggle(count: roots.count, expanded: expanded)
            }
            if expanded {
                fullList(viewModel.allTopicsSorted(activity: activity))
            }
            if !roots.isEmpty, showsNoTopic, expanded || !needsFullList, filter.isEmpty || !expanded {
                noTopicRow
            }
            if roots.isEmpty {
                Text(L("Noch keine Themen."))
                    .uiFont(.caption).foregroundStyle(.secondary)
                    .selectionDisabled()
            }
        } header: {
            header(canExpand: needsFullList)
        }
        .onChange(of: viewModel.sidebarShowsAllTopics) { _, shown in if !shown { filter = "" } }
    }

    private func header(canExpand: Bool) -> some View {
        HStack(spacing: DS.Space.s) {
            SidebarSectionTitle(title: L("Themen"), prominent: true)
            Spacer()
            Menu {
                Button(L("Neues Thema …"), action: onCreateTopic)
                Divider()
                Picker(L("Sortierung von „Alle Themen“"), selection: $viewModel.topicSortOrder) {
                    Text(L("Name")).tag(TopicSortOrder.name)
                    Text(L("Zuletzt genutzt")).tag(TopicSortOrder.recent)
                }
                .pickerStyle(.inline)
                if canExpand {
                    Divider()
                    Toggle(L("Alle Themen anzeigen"), isOn: $viewModel.sidebarShowsAllTopics)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .uiFont(size: 11, weight: .bold)
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 16)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("Themen verwalten"))
            .accessibilityLabel(L("Themen verwalten"))
            .padding(.trailing, 6)
        }
    }

    private func allTopicsToggle(count: Int, expanded: Bool) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { viewModel.sidebarShowsAllTopics.toggle() }
        } label: {
            HStack(spacing: DS.Space.s) {
                Image(systemName: "chevron.right")
                    .uiFont(size: 9, weight: .bold)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 16)
                Text(L("Alle Themen (\(count))"))
                    .uiFont(size: 12, weight: .medium, design: .rounded)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .compactSidebarRow()
        .accessibilityValue(expanded ? L("aufgeklappt") : L("zugeklappt"))
    }

    private func takeFocusIfRequested() {
        guard viewModel.focusesTopicFilter else { return }
        DispatchQueue.main.async {
            isFilterFocused = true
            viewModel.focusesTopicFilter = false
        }
    }

    /// Alle Oberthemen mit eingerückten Unterthemen, ab 15 Themen mit Filterfeld.
    @ViewBuilder
    private func fullList(_ roots: [Topic]) -> some View {
        if viewModel.topics.count(where: { !$0.isArchived }) >= Self.filterThreshold {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary)
                TextField("", text: $filter, prompt: Text(L("Themen filtern …")).foregroundStyle(.secondary))
                    .textFieldStyle(.plain)
                    .labelsHidden()
                    .accessibilityLabel(L("Themen filtern …"))
                    .focused($isFilterFocused)
                    .onAppear(perform: takeFocusIfRequested)
                    .onChange(of: viewModel.focusesTopicFilter) { _, _ in takeFocusIfRequested() }
                if !filter.isEmpty {
                    Button { filter = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("Filter leeren"))
                }
            }
            .uiFont(.caption)
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous).fill(DS.Surface.chip))
            .padding(.vertical, 3)
            .compactSidebarRow()
        }
        if Topic.normalizedName(filter).isEmpty {
            ForEach(roots.map { TopicListEntry(topic: $0, list: "all") }) { entry in
                row(entry.topic)
                ForEach(viewModel.subtopics(of: entry.topic.id).filter { !$0.isArchived }.map { TopicListEntry(topic: $0, list: "all") }) {
                    row($0.topic, indented: true)
                }
            }
        } else {
            let hits = viewModel.topics(matching: filter, includeArchived: false)
            ForEach(hits.map { TopicListEntry(topic: $0, list: "filter") }) { row($0.topic, showsParent: true) }
            if hits.isEmpty {
                Text(L("Keine Treffer")).uiFont(.caption).foregroundStyle(.secondary).selectionDisabled()
            }
        }
    }

    private func row(_ topic: Topic, pinned: Bool = false, indented: Bool = false, showsParent: Bool = false) -> some View {
        SidebarTopicEntryRow(viewModel: viewModel, topic: topic, isPinned: pinned,
                             showsParent: pinned || showsParent, onDropChat: onDropChat) {
            withAnimation(.snappy(duration: 0.2)) { viewModel.sidebarScope = .topic(topic.id) }
        }
        .padding(.leading, indented ? 14 : 0)
    }

    private var noTopicRow: some View {
        SidebarTopicRow(title: L("Ohne Thema"), count: viewModel.dueCount(topic: nil), countColor: .secondary) {
            withAnimation(.snappy(duration: 0.2)) { viewModel.sidebarScope = .noTopic }
        } leading: {
            TopicDot(color: NoTopicStyle.color, hollow: true, size: 7)
        }
        .onDrop(of: [.text], isTargeted: nil) { onDropChat(nil, $0) }
        .compactSidebarRow()
    }
}

/// Dasselbe Thema kann oben und in der vollen Liste stehen: eigene Kennung je Liste. Als Text
/// passt sie zudem nicht zur Chat-Auswahl der Liste (UUID).
struct TopicListEntry: Identifiable {
    let topic: Topic
    let list: String
    var id: String { list + "-" + topic.id.uuidString }
}

/// Ein Thema in Übersicht oder Suche: Farbpunkt, Name, fällige Karten, Rechtsklick, Ablageziel.
struct SidebarTopicEntryRow: View {
    @ObservedObject var viewModel: ChatViewModel
    let topic: Topic
    var isPinned = false
    /// Oberthema klein dahinter, wo ein Unterthema ohne Einrückung steht.
    var showsParent = false
    let onDropChat: (_ topicId: UUID?, _ providers: [NSItemProvider]) -> Bool
    let action: () -> Void
    @State private var isDropTarget = false

    var body: some View {
        SidebarTopicRow(title: topic.name,
                        detail: showsParent ? viewModel.topic(id: topic.parentId)?.name : nil,
                        count: viewModel.dueCount(topic: topic.id), countColor: topic.color.color,
                        trailingSymbol: topic.isArchived ? "archivebox" : (isPinned ? "pin.fill" : nil),
                        trailingLabel: topic.isArchived ? L("archiviert") : (isPinned ? L("angepinnt") : nil),
                        isHighlighted: isDropTarget, action: action) {
            TopicDot(color: topic.color.color, hollow: topic.isArchived, size: 7, symbol: topic.symbol, fixedWidth: true)
        }
        .contextMenu { TopicContextMenu(viewModel: viewModel, topic: topic) }
        .onDrop(of: [.text], isTargeted: $isDropTarget) { onDropChat(topic.id, $0) }
        .compactSidebarRow()
    }
}

extension View {
    /// Themenzeilen stehen dichter als Chats, damit die Chats darunter sichtbar bleiben, und sind
    /// nicht auswählbar: Die Auswahl der Liste gehört den Chats.
    func compactSidebarRow() -> some View {
        listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .selectionDisabled()
    }
}

/// Überschrift in der Seitenleiste; `prominent` für die Hauptbereiche Themen und Chats.
struct SidebarSectionTitle: View {
    let title: String
    var prominent = false

    var body: some View {
        Text(title)
            .uiFont(size: prominent ? 11.5 : 10.5, weight: .semibold, design: .rounded)
            .foregroundStyle(AnyShapeStyle(.secondary.opacity(prominent ? 1 : 0.8)))
    }
}

/// Umschalter „Themen | Chats“ im Suchfeld.
struct SidebarSearchModeSwitch: View {
    @Binding var mode: SidebarSearchMode
    /// Volle Breite (eigene Zeile unter dem Suchfeld).
    var fills = false

    var body: some View {
        HStack(spacing: 0) {
            ForEach(SidebarSearchMode.allCases, id: \.self) { item in
                let selected = mode == item
                Button { withAnimation(.snappy(duration: 0.15)) { mode = item } } label: {
                    Text(item.title)
                        .uiFont(size: 10.5, weight: selected ? .semibold : .medium, design: .rounded)
                        .foregroundStyle(selected ? DS.Ink.accent : Color.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .frame(maxWidth: fills ? .infinity : nil)
                        .background(Capsule().fill(selected ? DS.Surface.selection : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .fixedSize(horizontal: !fills, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Suchen in"))
    }
}

/// „‹ Alle“ bzw. „‹ Oberthema“ über einem geöffneten Thema.
struct SidebarBackRow: View {
    let title: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: "chevron.left").uiFont(size: 9.5, weight: .bold)
                Text(title).lineLimit(1)
            }
            .uiFont(size: 11.5, weight: .medium, design: .rounded)
            .foregroundStyle(isHovered ? DS.Ink.accent : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(L("Zurück zu \(title)"))
    }
}

/// Zeile im geöffneten Thema: Symbol oder Farbpunkt, Name, Zähler, optional Pfeil.
struct SidebarTopicRow<Leading: View>: View {
    let title: String
    /// Kleiner Zusatz hinter dem Namen (Oberthema).
    var detail: String? = nil
    var count: Int = 0
    var countColor: Color = DS.Ink.accent
    var showsChevron = false
    /// Kleines Zeichen rechts (angepinnt, archiviert) mit Namen für die Bedienungshilfe.
    var trailingSymbol: String? = nil
    var trailingLabel: String? = nil
    var isHighlighted = false
    let action: () -> Void
    @ViewBuilder let leading: () -> Leading
    @State private var isHovered = false

    private var titleText: some View {
        Text(title)
            .uiFont(size: 12.5, weight: .medium, design: .rounded)
            .foregroundStyle(.primary)
            .lineLimit(1)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.s) {
                leading().frame(width: 16)
                // Zusatz nur, wenn er ganz neben den Namen passt.
                ViewThatFits(in: .horizontal) {
                    if let detail {
                        HStack(spacing: DS.Space.s) {
                            titleText
                            Text(detail)
                                .uiFont(size: 11, design: .rounded)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    titleText
                }
                Spacer(minLength: 0)
                if let trailingSymbol {
                    Image(systemName: trailingSymbol)
                        .uiFont(size: 9)
                        .foregroundStyle(.tertiary)
                }
                if count > 0 {
                    Text("\(min(count, 999))")
                        .uiFont(size: 10.5, weight: .semibold, design: .rounded)
                        .foregroundStyle(countColor)
                }
                if showsChevron {
                    Image(systemName: "chevron.right")
                        .uiFont(size: 9, weight: .bold)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHighlighted ? DS.Surface.chipHover : (isHovered ? DS.Surface.chip : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel([count > 0 ? L("\(title), \(count) fällig") : title, detail, trailingLabel]
            .compactMap { $0 }.joined(separator: ", "))
    }
}
