import SwiftUI

/// Hauptauswahl einer Einstellungsseite: gleich breite Felder in einer Zeile, darunter ein Satz zur aktuellen Wahl.
///
/// Reicht die Breite nicht (schmales Fenster, große Schrift), rücken die Felder ohne Symbol zusammen; passt auch das
/// nicht, lässt sich die Zeile seitlich schieben. So bricht sie nie ungleich um und schneidet keine Namen ab.
struct FlowModeStrip<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    var symbol: ((Value) -> String?)?
    var explanation: ((Value) -> String)?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            ViewThatFits(in: .horizontal) {
                PillRow(options: options, selection: $selection, label: label, symbol: symbol, fillsWidth: true)
                PillRow(options: options, selection: $selection, label: label, compact: true, fillsWidth: true)
                ScrollingPills(selection: selection) {
                    PillRow(options: options, selection: $selection, label: label, symbol: symbol)
                }
            }
            if let explanation {
                Text(explanation(selection))
                    .uiFont(size: 12).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // Ein Name von außen gilt der Auswahl; die Felder behalten für VoiceOver ihre eigenen.
        .accessibilityElement(children: .contain)
    }
}

/// Passt die Zeile nicht hinein, lässt sie sich schieben; die gewählte Option ist dabei gleich zu sehen. Wo es
/// weitergeht, läuft die Kante weich aus.
struct ScrollingPills<Value: Hashable, Content: View>: View {
    let selection: Value
    @ViewBuilder let content: () -> Content
    @State private var more = Edges(before: false, after: false)

    private struct Edges: Equatable { var before: Bool, after: Bool }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) { content() }
                .onScrollGeometryChange(for: Edges.self) { geometry in
                    Edges(before: geometry.contentOffset.x > 2, after: geometry.contentOffset.x + geometry.containerSize.width < geometry.contentSize.width - 2)
                } action: { _, edges in more = edges }
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.black.opacity(more.before ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing).frame(width: 28)
                        Color.black
                        LinearGradient(colors: [.black, .black.opacity(more.after ? 0 : 1)], startPoint: .leading, endPoint: .trailing).frame(width: 28)
                    }
                }
                .onAppear { proxy.scrollTo(selection, anchor: .center) }
                .onChange(of: selection) { _, value in withAnimation(.snappy(duration: 0.22)) { proxy.scrollTo(value, anchor: .center) } }
        }
    }
}

/// Die Felder einer Auswahl in einer gemeinsamen Kapsel.
struct PillRow<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    var symbol: ((Value) -> String?)?
    var compact = false
    var fillsWidth = false
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selection
                Button {
                    withAnimation(.snappy(duration: 0.22)) { selection = option }
                } label: {
                    HStack(spacing: 5) {
                        if let name = symbol?(option) { Image(systemName: name).uiFont(size: 11, weight: .medium) }
                        Text(label(option))
                    }
                    .lineLimit(1)
                    .fixedSize()
                    .uiFont(size: compact ? 11.5 : 12.5, weight: isSelected ? .semibold : .medium, design: .rounded)
                    .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.85))
                    .padding(.horizontal, compact ? 9 : 13)
                    .padding(.vertical, compact ? 4 : 6)
                    .frame(maxWidth: fillsWidth ? .infinity : nil)
                    .background {
                        if isSelected {
                            Capsule().fill(Theme.accentSolid).matchedGeometryEffect(id: "pill", in: namespace)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .id(option)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.primary.opacity(0.05)))
        .overlay(Capsule().strokeBorder(DS.Ink.hairline, lineWidth: 0.75))
        .accessibilityElement(children: .contain)
    }
}

/// Felder nebeneinander, bei wenig Platz untereinander statt auf wenige Zeichen zusammengedrückt.
struct AdaptiveColumns<Content: View>: View {
    /// Ab dieser Breite stehen sie nebeneinander (wächst mit der Schrift).
    var breakpoint: CGFloat = 440
    /// Feste Breite des letzten Feldes; `nil` = alle gleich breit.
    var trailingWidth: CGFloat?
    /// Ausrichtung nebeneinander: oben für Felder mit Beschriftung, mittig für einen Knopf neben Text.
    var alignment: VerticalAlignment = .top
    @ViewBuilder let content: () -> Content
    @Environment(\.uiScale) private var scale

    var body: some View {
        ColumnsLayout(breakpoint: breakpoint * max(1, scale), trailingWidth: trailingWidth.map { $0 * max(1, scale) }, isCentered: alignment == .center) { content() }
    }
}

private struct ColumnsLayout: Layout {
    let breakpoint: CGFloat
    let trailingWidth: CGFloat?
    let isCentered: Bool
    private let spacing = DS.Space.m

    private func frames(_ width: CGFloat, _ subviews: Subviews) -> (frames: [CGRect], height: CGFloat) {
        guard !subviews.isEmpty else { return ([], 0) }
        var frames: [CGRect] = []
        if width < breakpoint {
            var y: CGFloat = 0
            for view in subviews {
                let height = view.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
                frames.append(CGRect(x: 0, y: y, width: width, height: height))
                y += height + spacing
            }
            return (frames, y - spacing)
        }
        let gaps = spacing * CGFloat(subviews.count - 1), last = subviews.count - 1
        let shared = trailingWidth.map { (width - gaps - $0) / CGFloat(max(1, last)) } ?? (width - gaps) / CGFloat(subviews.count)
        var x: CGFloat = 0, height: CGFloat = 0
        for (index, view) in subviews.enumerated() {
            let column = index == last ? trailingWidth ?? shared : shared
            let size = view.sizeThatFits(ProposedViewSize(width: column, height: nil))
            // Ein Knopf füllt seine Spalte nicht: Er schließt rechts ab wie die Zeilen darüber und darunter.
            let used = index == last && trailingWidth != nil ? min(size.width, column) : column
            frames.append(CGRect(x: x + column - used, y: 0, width: used, height: size.height))
            x += column + spacing
            height = max(height, size.height)
        }
        if isCentered { frames = frames.map { $0.offsetBy(dx: 0, dy: (height - $0.height) / 2) } }
        return (frames, height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? breakpoint
        return CGSize(width: width, height: frames(width, subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(bounds.width, subviews).frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}
