import SwiftUI

/// Verso im Kleinen, mit den echten Flächen, Farben und Knöpfen: zeigt sofort, was Akzentfarbe, Glas,
/// Farbfeld, Themenfarbe, Hell/Dunkel und Schriftgröße bewirken. Für Einstellungen und Einrichtung.
struct AppLookPreview: View {
    let appearance: AppearanceSettings
    let fontScale: Double
    var followsTopic = true

    @Environment(\.isSimplified) private var isSimplified
    private let topic = TopicColor.ocean

    var body: some View {
        VStack(spacing: DS.Space.s) {
            titleBar
            HStack(alignment: .top, spacing: DS.Space.m) {
                sidebar
                chat
            }
        }
        .padding(DS.Space.m)
        .frame(height: 232)
        .background(ColorFieldBackground(accent: appearance.accent, background: appearance.background,
                                         topicTint: followsTopic && !isSimplified ? topic.color : nil))
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).stroke(DS.Ink.hairline, lineWidth: 1))
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Vorschau der App mit den aktuellen Einstellungen"))
    }

    private var titleBar: some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { _ in Circle().fill(Color.primary.opacity(0.16)).frame(width: 8, height: 8) }
            HStack(spacing: 4) {
                if !isSimplified {
                    TopicDot(color: topic.color, size: 6)
                    Text(L("Physiologie")).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.system(size: 6, weight: .bold)).foregroundStyle(.tertiary)
                }
                Text(L("Leber")).fontWeight(.semibold)
            }
            .padding(.leading, 84)
            Spacer()
            if !isSimplified {
                HStack(spacing: 4) {
                    TopicDot(color: topic.color, size: 6)
                    Text(L("Physiologie")).fontWeight(.semibold)
                }
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(Capsule().fill(topic.color.opacity(0.14)))
            }
        }
        .font(.system(size: 10, design: .rounded))
        .lineLimit(1)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                Text(L("Neuer Chat")).font(.system(size: 10, weight: .semibold, design: .rounded))
                Spacer(minLength: 0)
            }
            .foregroundStyle(DS.Ink.accent)
            .padding(.horizontal, 7).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(DS.Surface.selection))
            if isSimplified {
                ForEach([L("Leber"), L("Glykolyse"), L("Osmose")], id: \.self) { Text($0).padding(.horizontal, 7) }
            } else {
                HStack(spacing: 5) {
                    Image(systemName: "rectangle.on.rectangle.angled").font(.system(size: 9)).foregroundStyle(DS.Ink.accent)
                    Text(L("Lernen"))
                    Spacer(minLength: 0)
                    Text("12").fontWeight(.semibold).foregroundStyle(DS.Ink.accent)
                }
                .padding(.horizontal, 7)
                ForEach([(TopicColor.ocean, L("Physiologie")), (.violet, L("Biochemie")), (.rose, L("Anatomie"))], id: \.1) { color, name in
                    HStack(spacing: 6) {
                        TopicDot(color: color.color, size: 6)
                        Text(name)
                    }
                    .padding(.horizontal, 7)
                }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 10, design: .rounded))
        .lineLimit(1)
        .padding(7)
        .frame(width: 128)
        .frame(maxHeight: .infinity)
        .glassSurface(cornerRadius: DS.Radius.medium, elevated: true)
    }

    private var chat: some View {
        VStack(alignment: .trailing, spacing: 7) {
            Text(L("Was macht die Leber?"))
                .font(.system(size: 12 * fontScale, design: .rounded))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous).fill(DS.Surface.bubbleUser))
            Text(L("Sie baut Nährstoffe um, speichert Glykogen und entgiftet das Blut."))
                .font(.system(size: 12 * fontScale))
                .lineLimit(2)
                .modifier(AnswerBubble())
            HStack(spacing: 6) {
                Text(isSimplified ? L("Weiter fragen") : L("Lernen starten")).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(DS.Accent.brandGradient))
                Text(L("Ansehen")).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(DS.Ink.accent)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(DS.Ink.accent.opacity(0.12)))
                Spacer(minLength: 0)
                Capsule().fill(DS.Ink.accent).frame(width: 28, height: 16)
                    .overlay(alignment: .trailing) { Circle().fill(.white).padding(2) }
            }
            Spacer(minLength: 0)
            HStack(spacing: 7) {
                Image(systemName: "camera.viewfinder")
                Image(systemName: "paperclip")
                Text(L("Frage stellen …")).font(.system(size: 11 * fontScale, design: .rounded))
                Spacer(minLength: 0)
                Image(systemName: "arrow.up").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 20, height: 20).background(Circle().fill(DS.Accent.brandGradient))
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.leading, 10).padding(.trailing, 4).padding(.vertical, 4)
            .glassSurface(cornerRadius: DS.Radius.pill, elevated: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Unter der Vorschau: Wo Verso zu finden ist (Dock, Menüleiste) und ob das Fenster vorn bleibt.
struct AppPlacementPreview: View {
    @ObservedObject var viewModel: ChatViewModel

    var body: some View {
        HStack(spacing: DS.Space.s) {
            chip(on: !viewModel.isMenuBarApp, L("Dock")) { VersoBrandIcon(size: 15) }
            chip(on: viewModel.showMenuBarIcon, L("Menüleiste")) { Image(nsImage: MenuBarIcon.image(.idle)).renderingMode(.template) }
            chip(on: viewModel.alwaysOnTop, L("Im Vordergrund")) { Image(systemName: "pin.fill").font(.system(size: 10)) }
            Spacer(minLength: 0)
        }
        .accessibilityHidden(true)   // die Schalter darunter sagen dasselbe
    }

    private func chip(on: Bool, _ title: String, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: 6) {
            icon().frame(height: 16)
            Text(title).font(.system(size: 11, weight: .medium, design: .rounded))
            Text(on ? L("an") : L("aus")).font(.system(size: 11, design: .rounded)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .glassSurface(cornerRadius: DS.Radius.pill)
        .opacity(on ? 1 : 0.5)
    }
}
