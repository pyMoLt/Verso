import SwiftUI

/// Karten in gleich breiten Spalten; wie viele nebeneinander passen, richtet sich nach der Breite. Karten einer
/// Zeile sind gleich hoch. Lange Listen bauen ihre Zeilen erst beim Scrollen auf.
///
/// Kein `LazyVGrid`: In einer Scrollansicht misst es Karten mit `maxHeight: .infinity` falsch, und Zeilen überlappen.
struct CardGrid<Item: Identifiable, Card: View>: View {
    let items: [Item]
    let minWidth: CGFloat
    var maxColumns = 3
    var spacing: CGFloat = DS.Space.m
    @ViewBuilder let card: (Item) -> Card
    @State private var width: CGFloat = 0

    static func columns(width: CGFloat, minWidth: CGFloat, spacing: CGFloat, limit: Int) -> Int {
        guard width > 0 else { return 1 }
        return min(limit, max(1, Int((width + spacing) / (minWidth + spacing))))
    }

    private var rows: [(id: Item.ID, items: [Item])] {
        let columns = Self.columns(width: width, minWidth: minWidth, spacing: spacing, limit: maxColumns)
        return stride(from: 0, to: items.count, by: columns).map { start in
            (items[start].id, Array(items[start..<min(items.count, start + columns)]))
        }
    }

    var body: some View {
        let columns = Self.columns(width: width, minWidth: minWidth, spacing: spacing, limit: maxColumns)
        Group {
            if items.count > 24 {
                LazyVStack(alignment: .leading, spacing: spacing) { content(columns) }
            } else {
                VStack(alignment: .leading, spacing: spacing) { content(columns) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private func content(_ columns: Int) -> some View {
        ForEach(rows, id: \.id) { row in
            HStack(alignment: .top, spacing: spacing) {
                ForEach(row.items) { card($0).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
                // Leere Plätze, damit die letzte Zeile dieselben Spalten hat.
                ForEach(0..<max(0, columns - row.items.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Kleines Merkmal einer Modellkarte: Symbol, Sterne oder Blitze, dazu ein kurzer Text.
struct ModelBadge: View {
    let text: String
    var symbol: String?
    var tint: Color?
    var stars: Int?
    /// Tempo als ein bis drei Blitze.
    var bolts: Int?
    var help: String?

    var body: some View {
        HStack(spacing: 4) {
            if let stars { rating(stars, "star.fill", "star") }
            if let bolts { rating(bolts, "bolt.fill", nil) }
            if let symbol { Image(systemName: symbol).uiFont(size: 9.5) }
            if !text.isEmpty { Text(text).uiFont(size: 11, weight: .medium, design: .rounded).lineLimit(1) }
        }
        .foregroundStyle(tint.map { AnyShapeStyle(DS.Ink.text($0)) } ?? AnyShapeStyle(.secondary))
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Capsule().fill((tint ?? Color.secondary).opacity(0.12)))
        .fixedSize()
        .help(help ?? text)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((stars ?? bolts).map { L("\(help ?? text): \($0) von 3") } ?? help ?? text)
    }

    private func rating(_ value: Int, _ full: String, _ empty: String?) -> some View {
        HStack(spacing: 1) {
            ForEach(1...3, id: \.self) { step in
                Image(systemName: step <= value ? full : empty ?? full).uiFont(size: 8.5).opacity(step <= value || empty != nil ? 1 : 0.22)
            }
        }
    }
}

/// Ein ladbares Modell: was es kann, was es kostet und ob es in Benutzung ist.
struct ModelCard<Badges: View>: View {
    struct Actions {
        var use: () -> Void, load: () -> Void, cancel: () -> Void, remove: () -> Void
    }

    let title: String
    var isRecommended = false
    var origin: String?
    let summary: String
    let license: String
    let downloadBytes: Int64
    let state: LocalModelState
    let isUsed: Bool
    let actions: Actions
    @ViewBuilder let badges: () -> Badges

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            // Das Merkmal rückt unter den Titel, statt ihn abzuschneiden.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { heading; Spacer(minLength: 0); recommendation }
                VStack(alignment: .leading, spacing: 5) { heading; recommendation }
            }
            if let origin { Text(origin).uiFont(.caption2).foregroundStyle(.secondary) }
            Text(summary).uiFont(.caption).fixedSize(horizontal: false, vertical: true)
            FlowRow(spacing: 5) { badges() }
            Spacer(minLength: 0)
            Divider().opacity(0.4)
            controls
            LicenseLine(text: license)
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
        .overlay {
            if isUsed, state == .ready {
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(DS.Ink.accent.opacity(0.6), lineWidth: 1.5)
            }
        }
    }

    private var heading: some View { Text(title).uiFont(size: 14, weight: .semibold, design: .rounded).fixedSize(horizontal: false, vertical: true) }

    @ViewBuilder private var recommendation: some View {
        if isRecommended { ModelBadge(text: L("Empfohlen"), symbol: "hand.thumbsup", tint: DS.Accent.emerald) }
    }

    @ViewBuilder
    private var controls: some View {
        HStack(spacing: DS.Space.s) {
            switch state {
            case .notInstalled:
                loadButton(L("Laden · \(FileSize.text(downloadBytes))"))
            case .downloading(let progress):
                ProgressView(value: progress).frame(maxWidth: 110)
                Text(progress < 1 ? Loc.percent(Int(progress * 100)) : L("Richtet ein …")).uiFont(.caption2).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                Button(L("Abbrechen"), action: actions.cancel).buttonStyle(SoftActionButtonStyle())
            case .ready:
                if isUsed {
                    Label(L("In Benutzung"), systemImage: "checkmark.circle.fill").uiFont(.caption, weight: .semibold).foregroundStyle(DS.Accent.emerald)
                } else {
                    Button(L("Verwenden"), action: actions.use).buttonStyle(SoftActionButtonStyle(prominent: true))
                }
                Spacer(minLength: 0)
                Button(L("Löschen"), role: .destructive, action: actions.remove).buttonStyle(SoftActionButtonStyle(tint: DS.Accent.rose))
            case .failed(let message):
                Text(message).uiFont(.caption2).foregroundStyle(DS.Accent.rose).lineLimit(3).help(message)
                Spacer(minLength: 0)
                loadButton(L("Erneut"))
            }
        }
        .frame(minHeight: 28)
    }

    private func loadButton(_ title: String) -> some View {
        Button(action: actions.load) { Label(title, systemImage: "arrow.down.circle").lineLimit(1) }.buttonStyle(SoftActionButtonStyle(prominent: true))
    }
}

extension LocalRerankerID.Speed {
    var text: String {
        switch self {
        case .veryFast: L("Sehr schnell")
        case .fast: L("Schnell")
        case .medium: L("Mittel")
        case .slow: L("Langsam")
        }
    }

    var symbol: String {
        switch self {
        case .veryFast: "bolt.fill"
        case .fast: "hare"
        case .medium: "gauge.with.dots.needle.50percent"
        case .slow: "tortoise"
        }
    }
}
