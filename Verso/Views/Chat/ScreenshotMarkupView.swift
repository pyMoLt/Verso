import SwiftUI
import AppKit

// MARK: - Zeichnen (Screenshot und Standbild im Overlay)

enum MarkupTool: String, CaseIterable {
    case crop, pen, rectangle, arrow, ellipse, eraser

    var icon: String {
        switch self {
        case .crop: return "crop"
        case .pen: return "pencil"
        case .rectangle: return "rectangle"
        case .arrow: return "arrow.up.right"
        case .ellipse: return "circle"
        case .eraser: return "eraser"
        }
    }
    var label: String {
        switch self {
        case .crop: return L("Ausschnitt wählen (nur dieser Bereich wird gesendet)")
        case .pen: return L("Stift")
        case .rectangle: return L("Rechteck")
        case .arrow: return L("Pfeil")
        case .ellipse: return L("Kreis")
        case .eraser: return L("Radierer: Über eine Zeichnung ziehen, um sie zu löschen")
        }
    }
}

struct MarkupStroke {
    var tool: MarkupTool
    var points: [CGPoint]   // Stift: alle Punkte. Formen: [Start, aktueller Endpunkt].
    var color: Color
    var lineWidth: CGFloat

    static let palette: [Color] = [.red, .yellow, .green, .blue, .white]

    /// Beim Ziehen: Der Stift sammelt Punkte, Formen bekommen einen neuen Endpunkt.
    mutating func extend(to point: CGPoint) {
        if tool == .pen { points.append(point) } else if points.count > 1 { points[1] = point } else { points.append(point) }
    }

    /// Liegt `point` auf der Linie? Bei Kreis und Rechteck zählt der Rand, nicht die Fläche.
    func isHit(by point: CGPoint, reach: CGFloat = 12) -> Bool {
        var outline = points
        if tool == .rectangle || tool == .ellipse, points.count > 1 {
            let rect = CGRect(origin: points[0], size: .zero).union(CGRect(origin: points[1], size: .zero))
            outline = tool == .rectangle
                ? [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.minY)]
                : (0...36).map { step in
                    let angle = CGFloat(step) / 36 * 2 * .pi
                    return CGPoint(x: rect.midX + cos(angle) * rect.width / 2, y: rect.midY + sin(angle) * rect.height / 2)
                }
        }
        guard outline.count > 1 else { return outline.first.map { hypot($0.x - point.x, $0.y - point.y) < reach } ?? false }
        return zip(outline, outline.dropFirst()).contains { a, b in
            let dx = b.x - a.x, dy = b.y - a.y, length = dx * dx + dy * dy
            let t = length == 0 ? 0 : min(1, max(0, ((point.x - a.x) * dx + (point.y - a.y) * dy) / length))
            return hypot(a.x + t * dx - point.x, a.y + t * dy - point.y) < reach
        }
    }

    func draw(into context: inout GraphicsContext) {
        guard !points.isEmpty else { return }
        let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        var path = Path()
        switch tool {
        case .crop, .eraser: return
        case .pen:
            path.move(to: points[0])
            for point in points.dropFirst() { path.addLine(to: point) }
        case .rectangle, .ellipse:
            guard points.count >= 2 else { return }
            let rect = CGRect(origin: points[0], size: .zero).union(CGRect(origin: points[1], size: .zero))
            if tool == .rectangle { path.addRect(rect) } else { path.addEllipse(in: rect) }
        case .arrow:
            guard points.count >= 2 else { return }
            let start = points[0], end = points[1]
            path.move(to: start)
            path.addLine(to: end)
            let angle = atan2(end.y - start.y, end.x - start.x), length: CGFloat = 14, spread: CGFloat = .pi / 7
            for side in [angle - spread, angle + spread] {
                path.move(to: end)
                path.addLine(to: CGPoint(x: end.x - length * cos(side), y: end.y - length * sin(side)))
            }
        }
        context.stroke(path, with: .color(color), style: style)
    }

    /// Bild und Markierungen zusammen, in der vollen Auflösung des Bildes. `area`: wo das Bild beim Zeichnen lag.
    @MainActor
    static func flatten(_ strokes: [MarkupStroke], onto image: NSImage, shownIn area: CGRect) -> NSImage {
        guard !strokes.isEmpty else { return image }
        let scale = image.size.width / max(area.width, 1)
        let scaled = strokes.map { stroke in
            var copy = stroke
            copy.points = stroke.points.map { CGPoint(x: ($0.x - area.minX) * scale, y: ($0.y - area.minY) * scale) }
            copy.lineWidth = stroke.lineWidth * scale
            return copy
        }
        let renderer = ImageRenderer(content: ZStack {
            Image(nsImage: image)
            Canvas { context, _ in for stroke in scaled { stroke.draw(into: &context) } }
        }.frame(width: image.size.width, height: image.size.height))
        // Retina-Bilder haben mehr Pixel als Punkte.
        if let rep = image.representations.first, image.size.width > 0 {
            renderer.scale = max(1, (CGFloat(rep.pixelsWide) / image.size.width).rounded())
        }
        return renderer.nsImage ?? image
    }
}

// MARK: - ScreenshotMarkupView
// Einfaches Markup-Tool für den Screenshot, der noch unversendet in der InputArea-Vorschau liegt.
// Bewusst NICHT automatisch beim Erfassen geöffnet – der schnelle "Screenshot → Chat" Weg ohne
// Extra-Fenster bleibt unverändert; dieses Tool öffnet sich nur, wenn man aktiv auf die bereits
// abgelegte Vorschau klickt.

struct ScreenshotMarkupView: View {
    let originalImage: NSImage
    /// Fertiges Bild und ob nur ein Ausschnitt gewählt wurde.
    let onDone: (NSImage, Bool) -> Void
    let onCancel: () -> Void

    private typealias Stroke = MarkupStroke

    @State private var strokes: [Stroke] = []
    @State private var currentStroke: Stroke?
    @State private var selectedTool: MarkupTool = .crop
    /// Gewählter Ausschnitt in Canvas-Koordinaten (nil = ganzes Bild).
    @State private var cropRect: CGRect?
    @State private var cropStart: CGPoint?
    @State private var selectedColor: Color = .red

    private let palette = MarkupStroke.palette
    private let lineWidth: CGFloat = 4
    /// Wird per GeometryReader an die tatsächliche Fenstergröße angepasst (Start: 760×500).
    @State private var canvasSize = CGSize(width: 760, height: 500)

    /// Fit-Rect des Originalbildes innerhalb des Canvas (Letterboxing bei abweichendem
    /// Seitenverhältnis berücksichtigt) – Zeichenkoordinaten werden darauf begrenzt.
    private var fitRect: CGRect {
        let imgSize = originalImage.size
        guard imgSize.width > 0, imgSize.height > 0 else { return CGRect(origin: .zero, size: canvasSize) }
        let scale = min(canvasSize.width / imgSize.width, canvasSize.height / imgSize.height)
        let displaySize = CGSize(width: imgSize.width * scale, height: imgSize.height * scale)
        let origin = CGPoint(x: (canvasSize.width - displaySize.width) / 2, y: (canvasSize.height - displaySize.height) / 2)
        return CGRect(origin: origin, size: displaySize)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            toolbar
            Divider()
            GeometryReader { geo in
                ZStack {
                    Color.black.opacity(0.03)
                    Image(nsImage: originalImage)
                        .resizable()
                        .frame(width: fitRect.width, height: fitRect.height)
                        .position(x: fitRect.midX, y: fitRect.midY)
                    Canvas { context, _ in
                        for stroke in strokes { draw(stroke, into: &context) }
                        if let currentStroke { draw(currentStroke, into: &context) }
                        if let cropRect {
                            // Außerhalb des Ausschnitts abdunkeln, Rand gestrichelt.
                            var outside = Path(fitRect)
                            outside.addRect(cropRect)
                            context.fill(outside, with: .color(.black.opacity(0.45)), style: FillStyle(eoFill: true))
                            context.stroke(Path(cropRect), with: .color(.white),
                                           style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        }
                    }
                    .allowsHitTesting(false)
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                .gesture(drawGesture)
                .onAppear { updateCanvas(geo.size) }
                .onChange(of: geo.size) { _, new in updateCanvas(new) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 440, idealWidth: 700, minHeight: 360, idealHeight: 560)
    }

    /// Passt die Leinwand an die verfügbare Größe an. Bereits gezeichnete Striche und der
    /// Ausschnitt werden nur zurückgesetzt, wenn sich die Größe tatsächlich ändert.
    private func updateCanvas(_ size: CGSize) {
        guard size.width > 100, size.height > 100,
              abs(size.width - canvasSize.width) > 1 || abs(size.height - canvasSize.height) > 1 else { return }
        let sx = size.width / canvasSize.width, sy = size.height / canvasSize.height
        func map(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * sx, y: p.y * sy) }
        strokes = strokes.map { var st = $0; st.points = st.points.map(map); return st }
        if let r = cropRect { cropRect = CGRect(x: r.minX * sx, y: r.minY * sy, width: r.width * sx, height: r.height * sy) }
        canvasSize = size
    }

    private var header: some View {
        HStack {
            Text(L("Screenshot markieren"))
                .uiFont(.headline)
            Spacer()
            Button(L("Abbrechen"), action: onCancel)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .padding(12)
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            ForEach(MarkupTool.allCases, id: \.self) { tool in
                Button {
                    selectedTool = tool
                } label: {
                    Image(systemName: tool.icon)
                        .uiFont(size: 12, weight: .medium)
                        .foregroundColor(selectedTool == tool ? .white : .primary)
                        .padding(6)
                        .background(selectedTool == tool ? Color.accentColor : Color.secondary.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help(tool.label)
            }

            Divider().frame(height: 18)

            HStack(spacing: 6) {
                ForEach(palette, id: \.self) { color in
                    Circle()
                        .fill(color)
                        .frame(width: 16, height: 16)
                        .overlay(
                            Circle().stroke(Color.primary.opacity(selectedColor == color ? 0.8 : 0.15),
                                            lineWidth: selectedColor == color ? 2 : 1)
                        )
                        .onTapGesture { selectedColor = color }
                }
            }

            Divider().frame(height: 18)

            Button(action: { strokes.removeLast() }) {
                Image(systemName: "arrow.uturn.backward")
                    .uiFont(size: 12, weight: .medium)
                    .padding(5)
            }
            .buttonStyle(.plain)
            .disabled(strokes.isEmpty)
            .help(L("Letzte Markierung rückgängig machen"))

            Button(action: { strokes.removeAll(); cropRect = nil }) {
                Image(systemName: "trash")
                    .uiFont(size: 12, weight: .medium)
                    .padding(5)
            }
            .buttonStyle(.plain)
            .disabled(strokes.isEmpty && cropRect == nil)
            .help(L("Alle Markierungen entfernen"))

            Spacer(minLength: 8)

            Button(cropRect == nil ? L("Fertig") : L("Ausschnitt übernehmen")) {
                onDone(finalImage(), cropRect != nil)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Zeichnen

    private var drawGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let p = clamp(value.location)
                if selectedTool == .crop {
                    let start = cropStart ?? clamp(value.startLocation)
                    cropStart = start
                    cropRect = CGRect(origin: start, size: .zero).union(CGRect(origin: p, size: .zero))
                    return
                }
                if selectedTool == .eraser { return strokes.removeAll { $0.isHit(by: p) } }
                if currentStroke == nil {
                    currentStroke = Stroke(tool: selectedTool, points: [p], color: selectedColor, lineWidth: lineWidth)
                } else {
                    currentStroke?.extend(to: p)
                }
            }
            .onEnded { _ in
                if selectedTool == .crop {
                    cropStart = nil
                    if let rect = cropRect, rect.width < 12 || rect.height < 12 { cropRect = nil }
                    return
                }
                if let currentStroke, !currentStroke.points.isEmpty {
                    strokes.append(currentStroke)
                }
                currentStroke = nil
            }
    }

    private func clamp(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, fitRect.minX), fitRect.maxX),
                y: min(max(p.y, fitRect.minY), fitRect.maxY))
    }

    private func draw(_ stroke: Stroke, into context: inout GraphicsContext) { stroke.draw(into: &context) }

    /// Bild mit Markierungen, ggf. auf den gewählten Ausschnitt zugeschnitten (in Pixeln).
    private func finalImage() -> NSImage {
        let full = flattenedImage()
        guard let cropRect, fitRect.width > 0,
              let cg = full.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return full }
        let pxPerPoint = CGFloat(cg.width) / fitRect.width
        let pixelRect = CGRect(x: (cropRect.minX - fitRect.minX) * pxPerPoint,
                               y: (cropRect.minY - fitRect.minY) * pxPerPoint,
                               width: cropRect.width * pxPerPoint,
                               height: cropRect.height * pxPerPoint).integral
        guard let cropped = cg.cropping(to: pixelRect) else { return full }
        let pointSize = NSSize(width: cropRect.width * full.size.width / fitRect.width,
                               height: cropRect.height * full.size.height / fitRect.height)
        return NSImage(cgImage: cropped, size: pointSize)
    }

    private func flattenedImage() -> NSImage { MarkupStroke.flatten(strokes, onto: originalImage, shownIn: fitRect) }
}
