import SwiftUI

/// Schriftgröße der ganzen Oberfläche (Einstellungen → Darstellung). `uiFont` statt `font(.system(…))`
/// verwenden: Nur so wächst ein Text mit.
extension EnvironmentValues {
    @Entry var uiScale: Double = 1
}

nonisolated enum UITextStyle {
    case largeTitle, title, title2, title3, headline, subheadline, body, callout, footnote, caption, caption2

    /// Größen der Textstile von macOS; `Font.caption` & Co. wachsen dort nicht mit.
    var size: CGFloat {
        switch self {
        case .largeTitle: 26
        case .title: 22
        case .title2: 17
        case .title3: 15
        case .headline, .body: 13
        case .callout: 12
        case .subheadline: 11
        case .footnote, .caption, .caption2: 10
        }
    }
    var weight: Font.Weight { self == .headline ? .bold : .regular }
}

private struct UIFont: ViewModifier {
    @Environment(\.uiScale) private var scale
    let size: CGFloat
    let weight: Font.Weight
    let design: Font.Design

    func body(content: Content) -> some View {
        content.font(.system(size: size * scale, weight: weight, design: design))
    }
}

extension View {
    func uiFont(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(UIFont(size: size, weight: weight, design: design))
    }

    func uiFont(_ style: UITextStyle, weight: Font.Weight? = nil, design: Font.Design = .default) -> some View {
        modifier(UIFont(size: style.size, weight: weight ?? style.weight, design: design))
    }
}

/// Kleine Knöpfe und Auswahlfelder (`.small`), die bei großer Schrift eine Stufe mitwachsen.
private struct SmallControl: ViewModifier {
    @Environment(\.uiScale) private var scale
    func body(content: Content) -> some View { content.controlSize(scale >= 1.2 ? .regular : .small) }
}

extension View {
    func smallControl() -> some View { modifier(SmallControl()) }
}
