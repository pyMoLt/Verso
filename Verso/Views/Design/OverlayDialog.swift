import SwiftUI

// MARK: - Overlay-Dialog
//
// Der Dialog liegt als Ebene im Hauptfenster über einer abgedunkelten Fläche. Schließen per Klick
// daneben, Esc (AppDelegate) oder `closeOverlay`.

private struct CloseOverlayKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    /// Schließt den umgebenden Overlay-Dialog (nil außerhalb eines Overlays).
    var closeOverlay: (() -> Void)? {
        get { self[CloseOverlayKey.self] }
        set { self[CloseOverlayKey.self] = newValue }
    }
}

struct OverlayDialog<Content: View>: View {
    let onClose: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            Color.black.opacity(0.28)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onClose)
                .accessibilityLabel(L("Dialog schließen"))
                .accessibilityAddTraits(.isButton)

            content()
                .environment(\.closeOverlay, onClose)
                .background(
                    RoundedRectangle(cornerRadius: DS.Radius.sheet, style: .continuous)
                        .fill(.regularMaterial)
                )
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.sheet, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.sheet, style: .continuous)
                        .strokeBorder(DS.Ink.hairline, lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(0.22), radius: 24, y: 10)
                .padding(DS.Space.xl)
                .padding(.top, DS.Layout.titlebarRow - DS.Space.s)
                .accessibilityAddTraits(.isModal)
        }
    }
}
