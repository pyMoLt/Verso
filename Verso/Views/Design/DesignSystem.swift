import SwiftUI
import AppKit

// MARK: - Design-System 2.0 ("Flowing Surfaces & Tasteful Accents")
//
// Zentrales Fundament für das gesamte UI: Spacing-Skala, harmonische Akzentfarben,
// rahmenlose Soft-Surfaces (vermeiden harte schwarze 1px-Systemränder bei aktivierter
// Kontrasterhöhung) sowie das neue vektorbasierte Verso-App-Icon.

enum DS {
    // MARK: Spacing-Skala

    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 28
    }

    // MARK: Radien

    enum Radius {
        static let small: CGFloat = 7
        static let medium: CGFloat = 11
        static let large: CGFloat = 15
        static let extraLarge: CGFloat = 20
        /// Einstellungs-Pillen und schwebende Karten.
        static let pill: CGFloat = 18
        /// Seitenleisten-Karte und Kacheln.
        static let card: CGFloat = 14
        /// Overlay-Dialoge und Lernkarten.
        static let sheet: CGFloat = 20
    }

    // MARK: Fensteraufbau

    /// Gemeinsame Maße für Seitenleisten-Karte und Kopfzeile: Die Fensterknöpfe (Ampel) liegen
    /// immer außerhalb der Karte; die Kopfzeile teilt sich die Zeile mit der Ampel.
    enum Layout {
        /// Höhe der Zeile mit der Ampel. Kopfzeilen-Inhalte werden darin vertikal zentriert.
        static let titlebarRow: CGFloat = 32
        /// Oberkante der Seitenleisten-Karte – direkt unter der Ampel.
        static let titlebarInset: CGFloat = 36
        /// Rand der Karte links und unten.
        static let cardMargin: CGFloat = 8
        /// Platz für die Ampel, wenn keine Seitenleiste daneben liegt.
        static let trafficLightsWidth: CGFloat = 80
        /// Lesebreite für Chat, Themenseite und Einstellungen.
        static let contentMaxWidth: CGFloat = 760
    }

    // MARK: Kuratierte Akzent-Palette

    enum Accent {
        /// Akzent der Oberfläche – folgt der Einstellung „Akzentfarbe“.
        static var brand: Color { Theme.accentSolid }
        static var indigo: Color { brand }
        /// Verlauf aus Akzent und Begleitfarbe (Symbol-Kacheln, Hervorhebungen).
        static var brandGradient: LinearGradient { Theme.gradient(Theme.current.accent) }

        /// Smaragd / Mint: Live-Token-Speed (Decode), Online-Status, Erfolg.
        static let emerald = Color(red: 0.06, green: 0.72, blue: 0.50)
        /// Bernstein / Amber: Prompt Processing (Prefill), Ladevorgang, Hinweise.
        static let amber = Color(red: 0.95, green: 0.60, blue: 0.05)
        /// Ozeanblau / Cyan: Recherche, Quellen, Diagramme, Wissen.
        static let cyan = Color(red: 0.05, green: 0.58, blue: 0.88)
        /// Kobaltblau: Dokumente, Lernplan, Struktur.
        static let blue = Color(red: 0.23, green: 0.50, blue: 0.96)
        /// Koralle / Rose: Quiz, Stopp-Aktion, Warnungen.
        static let rose = Color(red: 0.94, green: 0.27, blue: 0.44)
    }

    // MARK: Semantische Text- & Linienfarben

    enum Ink {
        /// Primäre Textfarbe (folgt Light/Dark automatisch).
        static let primary = Color.primary
        /// Sekundäre Textfarbe für Labels, Hints, Captions.
        static let secondary = Color.secondary
        /// Subtile Konturlinie (bewusst weich statt hartem System-Separator).
        static let hairline = Color.primary.opacity(0.075)
        /// Akzent für Text, Symbole und Auswahl: im Dark Mode heller, damit er auf dunklen
        /// Flächen lesbar bleibt.
        static var accent: Color { Theme.accent }
        /// Farbige Schrift (Themenfarben): im Dark Mode aufgehellt, sonst unverändert.
        static func text(_ color: Color) -> Color {
            Color(nsColor: NSColor(name: nil) { appearance in
                var result = NSColor(color)
                guard appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua else { return result }
                appearance.performAsCurrentDrawingAppearance {
                    if let rgb = NSColor(color).usingColorSpace(.sRGB) { result = rgb.blended(withFraction: 0.3, of: .white) ?? rgb }
                }
                return result
            })
        }
        /// Lern-/Quiz-Assoziation der App.
        static let quiz = Accent.rose
        /// Dokument-/Import-Assoziation.
        static let document = Accent.blue
    }

    // MARK: Organische Flächen ("Flowing Surfaces")

    enum Surface {
        /// Durchgehende Hauptfläche für Header, Chat-Verlauf und unteren Rand (verhindert Streifenbildung).
        static let canvas = Color(nsColor: .windowBackgroundColor)
        /// Sanft abgetönte Seitenleiste ohne harte Trennlinie.
        static let sidebar = Color.primary.opacity(0.032)
        /// Ruhige Karte für Einstellungen, Welcome-Cards und Gruppierungen.
        static let card = Color(nsColor: .controlBackgroundColor).opacity(0.92)
        /// Schwebende Kapsel-/Pill-Fläche (Header-Gruppen, Composer, Telemetrie).
        static let pill = Color(nsColor: .controlBackgroundColor).opacity(0.94)
        /// Rahmenlose Eingabefeld-Fläche in den Einstellungen.
        static let control = Color.primary.opacity(0.048)
        /// Hintergrundfläche für Nachrichten-Chips, Popover-Zeilen etc.
        static let chip = Color.primary.opacity(0.05)
        /// Hover-Variante derselben Fläche.
        static let chipHover = Color.primary.opacity(0.09)
        /// Getönte Nutzer-Bubble (Chat-Nachricht vom Nutzer) mit sanftem Marken-Tint.
        static var bubbleUser: Color { Accent.brand.opacity(0.12) }
        /// Ruhige, helle Blase für Antworten des Modells.
        static let bubbleAssistant = Color(nsColor: .controlBackgroundColor).opacity(0.72)
        /// Hintergrund der Metrik-/Status-Chips.
        static let status = Color.primary.opacity(0.065)
        /// Subtil abgesetzte Navigation in den Einstellungen.
        static let navigation = Color.primary.opacity(0.032)
        /// Selektionsfarbe für aktive Navigationszeilen.
        static var selection: Color { Accent.brand.opacity(0.16) }
    }
}

// MARK: - Antwortblase

/// Blase um den Antworttext des Modells. Der Avatar daneben steht so, dass seine Mitte auf der
/// ersten Textzeile liegt (`avatarTopPadding`).
struct AnswerBubble: ViewModifier {
    static let horizontalPadding: CGFloat = 14
    static let verticalPadding: CGFloat = 10
    static let avatarSize: CGFloat = 30

    /// Blase oben + Innenabstand der Markdown-Ansicht (2 + 2) + halbe Zeilenhöhe (14 pt · 1,65).
    static func avatarTopPadding(fontScale: Double) -> CGFloat {
        let firstLineCenter = verticalPadding + 4 + 14 * fontScale * 1.65 / 2
        return max(0, (firstLineCenter - avatarSize / 2).rounded())
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.large, style: .continuous)
        return content
            .padding(.horizontal, Self.horizontalPadding)
            .padding(.vertical, Self.verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(DS.Surface.bubbleAssistant))
            .overlay(shape.stroke(Color.primary.opacity(0.07), lineWidth: 0.75))
    }
}

// MARK: - VersoBrandIcon (Vektor-App-Icon für Header, Sidebar, Welcome & Avatar)

/// Zeichnet das Verso-App-Icon gestochen scharf in jeder Größe: ein beschriebenes Papier-Kärtchen
/// und davor das umgedrehte Glas-Kärtchen (die Rückseite, *verso*) mit goldener Akzentkante auf dem
/// Violett-Indigo-Verlauf. Gleiche Geometrie wie `Verso.icon` (design/icon/).
struct VersoBrandIcon: View {
    var size: CGFloat = 32
    var isCircle: Bool = false

    var body: some View {
        Canvas { context, canvasSize in
            let side = min(canvasSize.width, canvasSize.height)
            // Hintergrund (wie die Füllung in Verso.icon).
            context.fill(
                Path(CGRect(origin: .zero, size: canvasSize)),
                with: .linearGradient(
                    Gradient(colors: [Color(red: 0.58, green: 0.39, blue: 0.96), Color(red: 0.25, green: 0.17, blue: 0.66)]),
                    startPoint: CGPoint(x: side * 0.2, y: 0), endPoint: CGPoint(x: side * 0.8, y: side)
                )
            )
            context.fill(
                Path(CGRect(origin: .zero, size: canvasSize)),
                with: .radialGradient(Gradient(colors: [Color.white.opacity(0.18), Color.white.opacity(0)]),
                                      center: CGPoint(x: side * 0.3, y: side * 0.12), startRadius: 0, endRadius: side * 0.7)
            )
            // Zeichenfläche im 1024er-Raster der Ebenen, Ebenen wie in Icon Composer um 6 % vergrößert.
            var canvas = context
            canvas.scaleBy(x: side / 1024, y: side / 1024)
            canvas.translateBy(x: 512, y: 512)
            canvas.scaleBy(x: 1.06, y: 1.06)
            canvas.translateBy(x: -512, y: -512)
            let card = CGSize(width: 570, height: 370)

            // Papier-Kärtchen (Vorderseite mit Schrift), um −9° gedreht.
            var paper = canvas
            paper.translateBy(x: 460, y: 420)
            paper.rotate(by: .degrees(-9))
            let paperRect = CGRect(x: -card.width / 2, y: -card.height / 2, width: card.width, height: card.height)
            var shadow = paper
            shadow.addFilter(.shadow(color: .black.opacity(0.22), radius: 18, x: 0, y: 10))
            shadow.fill(Path(roundedRect: paperRect, cornerRadius: 44, style: .continuous), with: .color(.white))
            let ink = Color(red: 0.36, green: 0.25, blue: 0.82)
            paper.fill(Path(roundedRect: CGRect(x: -225, y: -102, width: 250, height: 30), cornerRadius: 15), with: .color(ink.opacity(0.55)))
            paper.fill(Path(roundedRect: CGRect(x: -225, y: -42, width: 380, height: 22), cornerRadius: 11), with: .color(ink.opacity(0.22)))
            paper.fill(Path(roundedRect: CGRect(x: -225, y: 4, width: 320, height: 22), cornerRadius: 11), with: .color(ink.opacity(0.22)))

            // Glas-Kärtchen (Rückseite), um +6° gedreht, mit goldener Kante als Dicke.
            var glass = canvas
            glass.translateBy(x: 565, y: 605)
            glass.rotate(by: .degrees(6))
            let glassRect = CGRect(x: -card.width / 2, y: -card.height / 2, width: card.width, height: card.height)
            let glassPath = Path(roundedRect: glassRect, cornerRadius: 44, style: .continuous)
            let edge = Path(roundedRect: glassRect.offsetBy(dx: 0, dy: 30), cornerRadius: 44, style: .continuous)
                .subtracting(glassPath)
            var edgeShadow = glass
            edgeShadow.addFilter(.shadow(color: .black.opacity(0.25), radius: 16, x: 0, y: 12))
            edgeShadow.fill(edge, with: .linearGradient(
                Gradient(colors: [Color(red: 1.0, green: 0.88, blue: 0.54), Color(red: 1.0, green: 0.68, blue: 0.23)]),
                startPoint: CGPoint(x: glassRect.minX, y: 0), endPoint: CGPoint(x: glassRect.maxX, y: 0)))
            glass.fill(glassPath, with: .color(Color(red: 0.42, green: 0.30, blue: 0.86).opacity(0.55)))
            glass.fill(glassPath, with: .linearGradient(
                Gradient(colors: [Color.white.opacity(0.62), Color.white.opacity(0.26)]),
                startPoint: CGPoint(x: 0, y: glassRect.minY), endPoint: CGPoint(x: 0, y: glassRect.maxY)))
            glass.stroke(glassPath, with: .color(.white.opacity(0.75)), lineWidth: 5)
        }
        .frame(width: size, height: size)
        .clipShape(
            isCircle
                ? AnyShape(Circle())
                : AnyShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        )
        .overlay(
            Group {
                if isCircle {
                    Circle().stroke(Color.white.opacity(0.22), lineWidth: 0.75)
                } else {
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .stroke(Color.white.opacity(0.22), lineWidth: 0.75)
                }
            }
        )
        .shadow(color: DS.Accent.brand.opacity(0.22), radius: max(2, size * 0.14), x: 0, y: max(1, size * 0.06))
    }
}

// MARK: - Surface-Bausteine

/// Einheitliche Karte für ruhige, informationsreiche Bereiche – ohne harte schwarze Konturlinien.
struct AppCard<Content: View>: View {
    private let content: Content
    var padding: CGFloat = DS.Space.l

    init(padding: CGFloat = DS.Space.l, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        // Karte im Pillen-Stil – Glas, Milchglas oder deckend je nach Darstellung.
        content
            .padding(.horizontal, padding + 2)
            .padding(.vertical, padding - 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSurface(cornerRadius: DS.Radius.pill)
    }
}

// MARK: - Soft-Glass-Chips & Buttons (ohne schwarze High-Contrast-Ränder)

/// Organischer Steuerungs-Chip für Header-Elemente, Status-Kapseln und Popover-Trigger.
/// Vermeidet `.glassEffect`, damit macOS bei aktivierter Kontrasterhöhung keinen schwarzen 1px-Rahmen erzwingt.
struct GlassChip<Content: View>: View {
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var isHovered = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .background(Capsule().fill(isHovered ? DS.Surface.chipHover : .clear))
            .glassSurface(Capsule())
            .opacity(controlActiveState == .inactive ? 0.75 : 1.0)
            .onHover { isHovered = $0 }
    }
}

/// Icon-Button mit sanfter Kapsel-/Kreisfläche und Hover-Feedback (ohne harten schwarzen Systemrand).
struct GlassIconButton: View {
    let systemImage: String
    let help: String
    var tint: Color? = nil
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .uiFont(size: 13, weight: .medium)
                .foregroundStyle(tint ?? (isHovered ? DS.Ink.accent : .primary))
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(isHovered ? DS.Accent.brand.opacity(0.10) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .onHover { isHovered = $0 }
    }
}

/// Teilen-Button im Safari-Stil, passend zur organischen Header-Gruppe.
struct GlassShareButton: View {
    let provideItem: () -> String
    let help: String
    @State private var isHovered = false

    var body: some View {
        Button {
            Self.showSharePicker(for: provideItem())
        } label: {
            Image(systemName: "square.and.arrow.up")
                .uiFont(size: 13, weight: .medium)
                .foregroundStyle(isHovered ? DS.Ink.accent : .primary)
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(isHovered ? DS.Accent.brand.opacity(0.10) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .onHover { isHovered = $0 }
    }

    /// Öffnet den System-Share-Picker (wie Safari): Mail, Notizen, AirDrop usw.
    static func showSharePicker(for text: String) {
        guard !text.isEmpty,
              let panel = NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible }),
              let contentView = panel.contentView else { return }
        let picker = NSSharingServicePicker(items: [text])
        let rect = NSRect(x: contentView.bounds.width - 240, y: 48, width: 12, height: 12)
        picker.show(relativeTo: rect, of: contentView, preferredEdge: .minY)
    }
}
