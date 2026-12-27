import SwiftUI

// MARK: - Glossar eines Themas

struct GlossaryView: View {
    @ObservedObject var viewModel: ChatViewModel
    let topicId: UUID
    @Environment(\.closeOverlay) private var closeOverlay
    @State private var search = ""
    @State private var status: String?
    @State private var addedCards: Set<UUID> = []

    private var topic: Topic? { viewModel.topic(id: topicId) }

    private var entries: [GlossaryEntry] {
        let all = viewModel.glossaries[topicId] ?? viewModel.glossary(for: topicId)
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return all }
        return all.filter { $0.term.localizedCaseInsensitiveContains(query) || $0.definition.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: "character.book.closed").foregroundStyle(topic?.color.color ?? DS.Ink.accent)
                Text(L("Glossar · \(topic?.name ?? "")")).uiFont(.headline)
                Spacer()
                if viewModel.glossaryUpdating.contains(topicId) {
                    ProgressView().controlSize(.small)
                } else {
                    Button { refresh() } label: { Label(L("Aktualisieren"), systemImage: "arrow.clockwise") }
                        .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
                        .help(L("Begriffe aus den letzten Antworten des Themas sammeln"))
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).uiFont(.caption)
                TextField(L("Begriffe durchsuchen …"), text: $search).textFieldStyle(.plain)
            }
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: DS.Radius.medium).fill(DS.Surface.control))
            if let status {
                Text(status).uiFont(.caption).foregroundStyle(.secondary)
            }
            if entries.isEmpty {
                Text(search.isEmpty
                     ? L("Noch keine Begriffe. Sie entstehen nach einigen Antworten in den Chats des Themas – oder über „Aktualisieren“.")
                     : L("Keine Treffer"))
                    .uiFont(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            if index > 0 { Divider().opacity(0.4) }
                            row(entry)
                        }
                    }
                }
                .frame(maxHeight: 440)
            }
            HStack {
                Text(entries.count == 1 ? L("1 Begriff") : L("\(entries.count) Begriffe"))
                    .uiFont(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Fertig")) { closeOverlay?() }
                    .buttonStyle(SoftActionButtonStyle(prominent: true))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(DS.Space.l)
        .frame(maxWidth: 560)
    }

    private func row(_ entry: GlossaryEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.term).uiFont(size: 13.5, weight: .semibold, design: .rounded)
                    .foregroundStyle(.primary)
                if viewModel.readAloudEnabled {
                    Button { Task { viewModel.applyReadAloudSettings(); try? await ReadAloudController.shared.speakAndWait(entry.term) } } label: { Image(systemName: "speaker.wave.2") }
                        .help(L("Aussprache anhören"))
                        .accessibilityLabel(L("Aussprache von \(entry.term) anhören"))
                }
                Spacer()
                Button(addedCards.contains(entry.id) ? L("Karte angelegt") : L("Als Karte")) {
                    viewModel.glossaryEntryAsCard(entry, topicId: topicId)
                    addedCards.insert(entry.id)
                }
                .disabled(addedCards.contains(entry.id))
                Button(L("Erklär's mir zurück")) {
                    closeOverlay?()
                    viewModel.startExplainBack(term: entry.term, topicId: topicId)
                }
                Menu {
                    if let source = entry.sourceSessionId, viewModel.sessions.contains(where: { $0.id == source }) {
                        Button(L("Quelle öffnen")) {
                            closeOverlay?()
                            viewModel.activeSessionId = source
                            viewModel.showChat()
                        }
                    }
                    Button(L("Entfernen"), role: .destructive) { viewModel.deleteGlossaryEntry(entry.id, topicId: topicId) }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 20)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .buttonStyle(.plain)
            .uiFont(.caption, weight: .semibold)
            .foregroundStyle(DS.Ink.accent)
            Text(ReadableText.rich(entry.definition, size: 12)).uiFont(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.vertical, DS.Space.s)
        .padding(.horizontal, 4)
    }

    private func refresh() {
        status = nil
        Task {
            let added = await viewModel.updateGlossary(topicId: topicId)
            switch added {
            case nil: status = viewModel.lastInvisiblePromptError ?? L("Endpunkt nicht erreichbar")
            case 0: status = L("Keine neuen Begriffe gefunden.")
            case 1: status = L("1 neuer Begriff.")
            case .some(let count): status = L("\(count) neue Begriffe.")
            }
        }
    }
}
