import SwiftUI

/// Was sich mit markiertem Text in einer Antwort machen lässt.
enum SelectionAction: String, CaseIterable, Identifiable {
    case explain, ask, read, card, quote, copy
    var id: String { rawValue }

    var title: String {
        switch self {
        case .explain: L("Erklären")
        case .ask: L("Nachfragen")
        case .read: L("Vorlesen")
        case .card: L("Als Karte")
        case .quote: L("Zitieren")
        case .copy: L("Kopieren")
        }
    }

    var help: String {
        switch self {
        case .explain: L("Markierte Stelle sofort erklären lassen")
        case .ask: L("Eigene Frage zur markierten Stelle stellen")
        case .read: L("Ab hier vorlesen")
        case .card: L("Karteikarte aus der markierten Stelle machen")
        case .quote: L("Als Zitat in die Eingabe übernehmen")
        case .copy: L("Text kopieren")
        }
    }

    var symbol: String {
        switch self {
        case .explain: "text.magnifyingglass"
        case .ask: "bubble.left.and.text.bubble.right"
        case .read: "speaker.wave.2"
        case .card: "rectangle.stack.badge.plus"
        case .quote: "text.quote"
        case .copy: "doc.on.doc"
        }
    }
}

/// Markierung im Text einer Nachricht (Lage in Punkten innerhalb der Nachricht).
struct TextSelectionInfo: Equatable {
    var text: String
    var rect: CGRect
}

/// Leiste über der Markierung: große, beschriftete Knöpfe statt zweier kleiner Kreise.
struct SelectionBar: View {
    let actions: [SelectionAction]
    let perform: (SelectionAction) -> Void
    @Environment(\.uiScale) private var scale

    static let height: CGFloat = 50
    static func width(_ count: Int, scale: Double = 1) -> CGFloat { CGFloat(count) * buttonWidth(scale) + 8 }
    static func top(for selection: CGRect, visible: CGRect) -> CGFloat {
        let above = selection.minY - height - 8
        if above >= visible.minY { return above }
        return max(visible.minY + 8, min(selection.maxY + 8, visible.maxY - height - 8))
    }
    private static func buttonWidth(_ scale: Double) -> CGFloat { 66 * max(1, scale) }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(actions) { action in
                SelectionBarButton(action: action, width: Self.buttonWidth(scale)) { perform(action) }
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(DS.Ink.hairline, lineWidth: 0.75))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Aktionen für den markierten Text"))
    }
}

private struct SelectionBarButton: View {
    let action: SelectionAction
    let width: CGFloat
    let run: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: run) {
            VStack(spacing: 3) {
                Image(systemName: action.symbol).uiFont(size: 14, weight: .medium).foregroundStyle(DS.Ink.accent).frame(height: 18)
                Text(action.title).uiFont(size: 10, weight: .medium, design: .rounded).lineLimit(1)
            }
            .frame(width: width, height: 42)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isHovered ? DS.Surface.selection : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(action.help)
        .accessibilityLabel(action.title)
    }
}
