import SwiftUI

// MARK: - Gelöschte Karten im Papierkorb

struct TrashedCardList: View {
    @ObservedObject var viewModel: ChatViewModel
    let search: String
    @Binding var selection: UUID?
    let onRestore: (UUID) -> Void
    let onDelete: (UUID) -> Void

    var body: some View {
        let entries = viewModel.trashedCards.filter { ChatViewModel.matches($0.card, search: search) }
        if entries.isEmpty {
            Spacer()
            VStack(spacing: DS.Space.s) {
                Image(systemName: "rectangle.on.rectangle.angled").uiFont(size: 26, weight: .light).foregroundStyle(.tertiary)
                Text(search.isEmpty ? L("Keine gelöschten Karten") : L("Keine Treffer")).uiFont(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        } else {
            List(selection: $selection) {
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.card.plainFront).uiFont(size: 12.5, design: .rounded).lineLimit(2)
                        Text(L("\(viewModel.topic(id: entry.card.topicId)?.name ?? L("Ohne Thema")) · noch \(entry.daysLeft()) Tage"))
                            .uiFont(size: 10.5, design: .rounded).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .tag(entry.id)
                    .contextMenu {
                        Button(L("Wiederherstellen")) { onRestore(entry.id) }
                        Divider()
                        Button(L("Endgültig löschen"), role: .destructive) { onDelete(entry.id) }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
        }
    }
}

struct TrashedCardDetail: View {
    @ObservedObject var viewModel: ChatViewModel
    let entry: TrashedCard
    let onRestore: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(spacing: DS.Space.l) {
            HStack(spacing: DS.Space.s) {
                Text(L("Gelöschte Karte")).uiFont(size: 15, weight: .semibold, design: .rounded)
                Spacer()
                Button(role: .destructive, action: onDelete) { Label(L("Endgültig löschen"), systemImage: "trash") }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.rose))
                Button(action: onRestore) { Label(L("Wiederherstellen"), systemImage: "arrow.uturn.backward") }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
                    .keyboardShortcut(.defaultAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    side(L("Vorderseite"), entry.card.kind == .cloze ? Cloze.prompt(entry.card.front) : entry.card.front)
                    side(L("Rückseite"), entry.card.kind == .cloze ? Cloze.answers(entry.card.front).joined(separator: ", ") : entry.card.back)
                    if entry.card.imageID != nil {
                        Label(L("Mit Bild; es kommt beim Wiederherstellen zurück."), systemImage: "photo").uiFont(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, DS.Space.l)
        .padding(.top, DS.Space.xs)
    }

    private func side(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).uiFont(.caption).foregroundStyle(.secondary)
            Text(ReadableText.rich(text.isEmpty ? "–" : text, size: 15)).uiFont(size: 15, design: .rounded).textSelection(.enabled)
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
    }
}

extension Flashcard {
    /// Lesbarer Text ohne Markdown/LaTeX und Lückenzeichen, für Listen.
    var plainFront: String { ReadableText.clean(kind == .cloze ? Cloze.prompt(front) : front) }
    var plainBack: String { ReadableText.clean(kind == .cloze ? Cloze.answers(front).joined(separator: ", ") : back) }
}
