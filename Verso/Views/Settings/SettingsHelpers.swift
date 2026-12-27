import SwiftUI

// MARK: - Gemeinsame Layout- & Control-Helfer für alle Settings-Tabs (Design 2.0)

@ViewBuilder
func settingsSection<Content: View, Trailing: View>(
    icon: String,
    title: String,
    tint: Color = DS.Accent.brand,
    @ViewBuilder trailing: () -> Trailing,
    @ViewBuilder content: () -> Content
) -> some View {
    VStack(alignment: .leading, spacing: DS.Space.s) {
        // Schlichte graue Abschnittsüberschrift, Symbol nur für Bedienhilfen.
        HStack(spacing: DS.Space.s) {
            Text(title)
                .uiFont(size: 13.5, weight: .semibold, design: .rounded)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            trailing()
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.top, DS.Space.s)
        .modifier(SearchHighlight(title: title))

        // Inhalt immer gebündelt: Lose Elemente bekämen sonst jedes einen eigenen Kartenhintergrund
        // (Trennlinien erschienen als leere Kärtchen).
        AppCard {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

@ViewBuilder
func settingsSection<Content: View>(
    icon: String,
    title: String,
    tint: Color = DS.Accent.brand,
    @ViewBuilder content: () -> Content
) -> some View {
    settingsSection(icon: icon, title: title, tint: tint, trailing: { EmptyView() }, content: content)
}

@ViewBuilder
func labeledField<Content: View>(_ label: String, isModified: Bool = false, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 5) {
        Text(label)
            .uiFont(size: 11.5, weight: isModified ? .semibold : .medium, design: .rounded)
            .foregroundStyle(isModified ? DS.Ink.accent : .secondary)
        content()
    }
    .modifier(SearchHighlight(title: label))
}

// MARK: - Suche in den Einstellungen

private struct SettingsHighlightKey: EnvironmentKey { static let defaultValue: String? = nil }
private struct SettingsHighlightSectionKey: EnvironmentKey { static let defaultValue: String? = nil }

extension EnvironmentValues {
    /// Titel (in der aktuellen Sprache) der Einstellung, zu der die Suche gerade springt.
    var settingsHighlight: String? {
        get { self[SettingsHighlightKey.self] }
        set { self[SettingsHighlightKey.self] = newValue }
    }
    /// Aufklappbarer Abschnitt (aktuelle Sprache), der für das Sprungziel geöffnet werden muss.
    var settingsHighlightSection: String? {
        get { self[SettingsHighlightSectionKey.self] }
        set { self[SettingsHighlightSectionKey.self] = newValue }
    }
}

/// Markiert eine Einstellung als Sprungziel der Suche (ID zum Scrollen + kurze Hervorhebung).
struct SearchHighlight: ViewModifier {
    let title: String
    @Environment(\.settingsHighlight) private var highlight

    func body(content: Content) -> some View {
        content
            .id("setting-" + title)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(DS.Accent.brand.opacity(highlight == title ? 0.16 : 0))
                    .padding(-6)
                    .animation(.easeInOut(duration: 0.3), value: highlight)
            )
    }
}

/// Text links, Bedienelement rechts. Wird es dafür zu eng (schmales Fenster, große Schrift), rückt das
/// Bedienelement unter den Text, statt dass beide zusammengedrückt werden.
struct SettingsRowLayout: Layout {
    var minLabelWidth: CGFloat
    private let spacing: CGFloat = 20
    private let rowSpacing: CGFloat = 8

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (label: CGSize, control: CGSize, stacked: Bool) {
        // Nach der natürlichen Breite: Ein Bedienelement, das sich schieben lässt, meldete sonst jede Breite als genug.
        let ideal = subviews[1].sizeThatFits(.unspecified)
        if ideal.width + spacing + minLabelWidth <= width {
            let label = subviews[0].sizeThatFits(ProposedViewSize(width: width - ideal.width - spacing, height: nil))
            return (label, subviews[1].sizeThatFits(ProposedViewSize(width: ideal.width, height: nil)), false)
        }
        let full = ProposedViewSize(width: width, height: nil)
        return (subviews[0].sizeThatFits(full), subviews[1].sizeThatFits(full), true)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
        var width = proposal.width ?? ideal[0].width + spacing + ideal[1].width
        if !width.isFinite { width = ideal[0].width + spacing + ideal[1].width }
        let parts = arrange(width, subviews)
        return CGSize(width: width, height: parts.stacked ? parts.label.height + rowSpacing + parts.control.height
                                                          : max(parts.label.height, parts.control.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let parts = arrange(bounds.width, subviews)
        if parts.stacked {
            subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(parts.label))
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + parts.label.height + rowSpacing), proposal: ProposedViewSize(parts.control))
        } else {
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(parts.label))
            subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(parts.control))
        }
    }
}

/// Einheitliche Einstellungs-Zeile: Links Label (+ optionale Unterzeile & Icon), rechts das Control
/// exakt auf einer Achse ausgerichtet (verhindert Versatz zwischen verschiedenen Control-Typen).
struct SettingsRow<Control: View>: View {
    let title: String
    var subtitle: String? = nil
    var icon: String? = nil
    var tint: Color = DS.Accent.brand
    /// Ausführlichere Erklärung für den Info-Modus (sonst Titel + Untertitel).
    var help: String? = nil
    @ViewBuilder let control: () -> Control
    @Environment(\.uiScale) private var scale

    private var helpText: String {
        if let help { return help }
        if let subtitle, !subtitle.isEmpty { return "\(title): \(subtitle)" }
        return title
    }

    var body: some View {
        SettingsRowLayout(minLabelWidth: 170 * max(1, scale)) {
            // Info-Modus: Erklärung beim Überfahren von Titel/Untertitel (das Bedienelement
            // kann eine eigene, genauere Erklärung haben – ohne Überlappung).
            label
                .settingHelp(helpText)

            HStack(spacing: DS.Space.s) { control() }
        }
        .padding(.vertical, 5)
        .modifier(SearchHighlight(title: title))
    }

    private var label: some View {
        HStack(alignment: .center, spacing: DS.Space.m) {
            // Zeilen ohne Symbol-Kachel – Text links, Bedienelement rechts.
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .uiFont(size: 13.5, weight: .medium, design: .rounded)
                    .foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .uiFont(size: 11.5)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Subtile Trennlinie innerhalb einer Settings-Karte (ersetzt harte System-Divider).
struct SettingsHairline: View {
    var body: some View {
        Rectangle()
            .fill(DS.Ink.hairline)
            .frame(height: 0.75)
            .padding(.vertical, 4)
    }
}

/// Rahmenloses, ruhiges TextField-/SecureField-Styling ohne schwarze AppKit-Kontrast-Ränder.
struct SettingsFieldStyle: ViewModifier {
    var monospaced: Bool = false

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .uiFont(size: 12.5, design: monospaced ? .monospaced : .rounded)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minHeight: 30)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                    .fill(DS.Surface.control)
            )
    }
}

/// Sanfter Pill-/Action-Button für Settings (ersetzt `.buttonStyle(.bordered)` ohne schwarze System-Umrandung).
struct SoftActionButtonStyle: ButtonStyle {
    var tint: Color = DS.Ink.accent
    var prominent: Bool = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .uiFont(size: 12, weight: .medium, design: .rounded)
            .foregroundStyle(prominent ? Color.white : DS.Ink.text(tint))
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                    .fill(
                        prominent
                            ? AnyShapeStyle(DS.Accent.brandGradient)
                            : AnyShapeStyle(tint.opacity(configuration.isPressed ? 0.20 : 0.12))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                    .stroke(prominent ? Color.clear : tint.opacity(0.22), lineWidth: 0.75)
            )
            // Gesperrt sieht man es: blass und ohne Farbe.
            .saturation(isEnabled ? 1 : 0.25)
            .opacity(isEnabled ? 1 : 0.6)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
    }
}

/// Rahmenloses Ausklapp-Menü (ersetzt `Picker(...).pickerStyle(.menu)` ohne schwarze AppKit-Kontrastränder).
struct SoftDropdownMenu<MenuContent: View>: View {
    let label: String
    var icon: String? = nil
    var iconTint: Color = DS.Accent.indigo
    var width: CGFloat? = nil
    @ViewBuilder let menuContent: () -> MenuContent
    @Environment(\.uiScale) private var scale

    var body: some View {
        Menu {
            menuContent()
        } label: {
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon)
                        .uiFont(size: 11.5, weight: .semibold)
                        .foregroundStyle(iconTint)
                        .frame(width: 15)
                }
                Text(label)
                    .uiFont(size: 12.5, weight: .medium, design: .rounded)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                Image(systemName: "chevron.up.chevron.down")
                    .uiFont(size: 9.5, weight: .bold)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(width: width.map { $0 * max(1, scale) }, alignment: .leading)
            .frame(minHeight: 30)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                    .fill(DS.Surface.control)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Auswahl aus einer Liste im selben Stil wie die übrigen Menüs; wächst mit der Schriftgröße.
struct SettingsPicker<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    var symbol: ((Value) -> String)?
    var width: CGFloat = 190

    var body: some View {
        SoftDropdownMenu(label: label(selection), icon: symbol?(selection), width: width) {
            ForEach(options, id: \.self) { option in
                Button { selection = option } label: {
                    if option == selection {
                        Label(label(option), systemImage: "checkmark")
                    } else if let symbol {
                        Label(label(option), systemImage: symbol(option))
                    } else {
                        Text(label(option))
                    }
                }
            }
        }
        .accessibilityValue(label(selection))
    }
}

/// „Erweitert“-Bereich der Einstellungsseiten: zugeklappt, bis man ihn öffnet. Die Suche klappt ihn auf, wenn der
/// Treffer darin liegt. Verso merkt sich den Zustand je Bereich.
struct SettingsDisclosureSection<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    var icon: String = "slider.horizontal.2.square"
    var tint: Color = DS.Accent.indigo
    var help: String? = nil
    @AppStorage private var isExpanded: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.settingsHighlightSection) private var highlightSection

    init(title: String, subtitle: String? = nil, icon: String = "slider.horizontal.2.square", tint: Color = DS.Accent.indigo,
         help: String? = nil, isInitiallyExpanded: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.tint = tint
        self.help = help
        self.content = content
        _isExpanded = AppStorage(wrappedValue: isInitiallyExpanded, "settingsSection." + title)
    }

    private var headerHelp: String {
        if let help { return help }
        if let subtitle, !subtitle.isEmpty { return "\(title): \(subtitle)" }
        return title
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: DS.Space.s) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .uiFont(size: 13.5, weight: .medium, design: .rounded)
                            .foregroundStyle(.primary)
                        if let subtitle {
                            Text(subtitle)
                                .uiFont(size: 11.5)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Spacer(minLength: DS.Space.s)

                    HStack(spacing: 4) {
                        Text(isExpanded ? L("Ausblenden") : L("Einblenden"))
                            .uiFont(size: 11, weight: .medium, design: .rounded)
                            .foregroundStyle(.secondary)
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .uiFont(size: 10, weight: .semibold)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(DS.Surface.control))
                    .fixedSize()
                }
                .padding(.horizontal, DS.Space.l + 2)
                .padding(.vertical, DS.Space.m)
                .contentShape(Rectangle())
                .glassSurface(cornerRadius: DS.Radius.pill)
                .settingHelp(headerHelp)
            }
            .buttonStyle(.plain)

            if isExpanded {
                AppCard {
                    content()
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .modifier(SearchHighlight(title: title))
        .onAppear { if highlightSection == title { isExpanded = true } }
        .onChange(of: highlightSection) { _, section in
            if section == title { withAnimation(.easeInOut(duration: 0.18)) { isExpanded = true } }
        }
    }
}

@ViewBuilder
func stepperBadge<V: Strideable>(_ text: String, value: Binding<V>, range: ClosedRange<V>, step: V.Stride = 1) -> some View {
    HStack(spacing: DS.Space.s) {
        Text(text)
            .uiFont(.caption, weight: .semibold, design: .monospaced)
            .foregroundStyle(DS.Ink.text(DS.Accent.indigo))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(DS.Surface.control))
        Stepper("", value: value, in: range, step: step)
            .labelsHidden()
    }
}

/// Regler für einen Feinwert aus `Tuning`; die Grenzen stehen dort.
struct TuningStepper: View {
    @ObservedObject var viewModel: ChatViewModel
    let value: WritableKeyPath<Tuning, Int>
    let range: ClosedRange<Int>
    var step = 1
    var unit = ""

    init(_ viewModel: ChatViewModel, _ value: WritableKeyPath<Tuning, Int>, _ name: String, step: Int = 1, unit: String = "") {
        self.viewModel = viewModel
        self.value = value
        self.range = Tuning.ranges[name] ?? 0...100
        self.step = step
        self.unit = unit
    }

    var body: some View {
        stepperBadge(Loc.number(viewModel.tuning[keyPath: value]) + (unit.isEmpty ? "" : " " + unit),
                     value: Binding(get: { viewModel.tuning[keyPath: value] },
                                    set: { viewModel.tuning[keyPath: value] = min(max($0, range.lowerBound), range.upperBound) }),
                     range: range, step: step)
    }
}

/// Überschrift innerhalb eines aufklappbaren Bereichs.
struct SettingsHeading: View {
    let text: String
    var body: some View {
        Text(text).uiFont(size: 13.5, weight: .semibold, design: .rounded).foregroundStyle(DS.Ink.primary)
            .accessibilityAddTraits(.isHeader)
            .modifier(SearchHighlight(title: text))
    }
}

/// Hinweis auf Seiten, deren Funktion in der schlichten Oberfläche ruht.
struct SimplifiedModeBanner: View {
    @ObservedObject var viewModel: ChatViewModel
    let text: String

    var body: some View {
        if viewModel.isSimplified {
            SettingsPointer(text: text, button: L("Darstellung")) { viewModel.openSettings(tab: SettingsTab.appearance.rawValue) }
        }
    }
}

/// Verweis auf die Seite, auf der man etwas vielleicht zuerst gesucht hätte.
struct SettingsPointer: View {
    let text: String, button: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: DS.Space.m) {
            Image(systemName: "signpost.right").uiFont(size: 13, weight: .medium).foregroundStyle(DS.Ink.accent)
            Text(text).uiFont(size: 12.5).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            Button(button, action: action).buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent)).fixedSize()
        }
        .padding(DS.Space.m)
        .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
    }
}
