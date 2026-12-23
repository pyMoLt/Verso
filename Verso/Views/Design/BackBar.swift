import SwiftUI

/// „← Zurück …“ oben in Einstellungen, Archiv und Papierkorb. Esc und ⌘[ lösen dieselbe
/// Aktion aus (siehe AppDelegate.setupGlobalKeyboardShortcutFallback).
struct BackBar: View {
    let title: String
    var compact = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left")
                    .uiFont(size: 12, weight: .semibold)
                if !compact {
                    Text(title)
                        .uiFont(size: 13, weight: .medium, design: .rounded)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("\(title) (Esc)"))
        .accessibilityLabel(title)
        .accessibilityIdentifier("back-bar")
    }
}
