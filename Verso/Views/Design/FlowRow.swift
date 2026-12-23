import SwiftUI

/// Reihe, die in schmalen Fenstern umbricht: Jedes Element behält seine Breite, statt in sich zu zerreißen.
struct FlowRow: Layout {
    var spacing: CGFloat = DS.Space.s
    var lineSpacing: CGFloat = 6

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, line: [Int] = [], lineHeight: CGFloat = 0, widest: CGFloat = 0
        // Elemente einer Zeile stehen auf gemeinsamer Mitte.
        func endLine() {
            for index in line { frames[index].origin.y = y + (lineHeight - frames[index].height) / 2 }
            widest = max(widest, x - spacing)
            y += lineHeight + lineSpacing
            x = 0; lineHeight = 0; line = []
        }
        for (index, view) in subviews.enumerated() {
            var size = view.sizeThatFits(.unspecified)
            if size.width > width { size = view.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            if x > 0, x + size.width > width + 0.5 { endLine() }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            line.append(index)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        if !line.isEmpty { endLine() }
        return (CGSize(width: max(0, widest), height: max(0, y - lineSpacing)), frames)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, arrange(bounds.width, subviews).frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}
