import SwiftUI

/// Vorschläge für die Eingabe: auf der Startseite und an der Büroklammer.
enum ChatTemplate: CaseIterable {
    case plan, quiz, simple, diagram, summary

    /// Ohne Lernplan und Abfragen in der schlichten Oberfläche.
    static func available(isSimplified: Bool) -> [ChatTemplate] { isSimplified ? [.simple, .diagram, .summary] : allCases }

    var title: String {
        switch self {
        case .plan: L("Lernplan")
        case .quiz: L("Abfragen")
        case .simple: L("Einfach erklären")
        case .diagram: L("Diagramm")
        case .summary: L("Zusammenfassen")
        }
    }

    var symbol: String {
        switch self {
        case .plan: "checklist"
        case .quiz: "checkmark.seal"
        case .simple: "text.book.closed"
        case .diagram: "chart.xyaxis.line"
        case .summary: "list.bullet.rectangle"
        }
    }

    /// Anfang der Eingabe; das Thema ergänzt der Nutzer.
    var prompt: String {
        switch self {
        case .plan: L("Erstelle mir einen kurzen Lernplan für:") + " "
        case .quiz: "/quiz "
        case .simple: L("Erkläre mir dieses Thema einfach und mit einem Beispiel:") + " "
        case .diagram: "/diagram "
        case .summary: "/summary "
        }
    }
}

/// Startseite eines leeren Chats: eine Frage und höchstens drei ruhige Blöcke –
/// weiter, wo du warst · heute · Thema und Vorlagen.
struct StartPageView: View {
    @ObservedObject var viewModel: ChatViewModel
    let onPrefill: (String) -> Void
    let onScreenshot: () -> Void
    let onShowAllTopics: () -> Void

    private static let labelWidth: CGFloat = 104

    var body: some View {
        if viewModel.isSimplified { simplified } else { full }
    }

    /// Schlicht: Frage, Aufnahme, letzte Chats und drei allgemeine Vorlagen.
    private var simplified: some View {
        let chats = viewModel.startPageContent().recentChats
        return VStack(spacing: DS.Space.xl) {
            question
            Button(action: onScreenshot) {
                Label(L("Screenshot aufnehmen"), systemImage: "camera.viewfinder")
                    .uiFont(size: 15, weight: .semibold, design: .rounded)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 11)
                    .background(Capsule().fill(DS.Accent.brandGradient))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            if !chats.isEmpty { recentBlock(chats) }
            WrapLayout(spacing: DS.Space.s) {
                ForEach(ChatTemplate.available(isSimplified: true), id: \.self) { template in
                    chip(template.title, icon: template.symbol) { onPrefill(template.prompt) }
                }
            }
        }
        .padding(.vertical, DS.Space.xxl)
        .padding(.horizontal, DS.Space.l)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, minHeight: 350)
    }

    private var full: some View {
        let content = viewModel.startPageContent()
        return VStack(spacing: DS.Space.xl) {
            question
            VStack(alignment: .leading, spacing: DS.Space.xl) {
                if !content.recentChats.isEmpty { recentBlock(content.recentChats) }
                if content.showsToday { todayRow(content) }
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    topicRow(content)
                    templateRow
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, DS.Space.xxl)
        .padding(.horizontal, DS.Space.l)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity, minHeight: 350)
    }

    private var question: some View {
        VStack(spacing: DS.Space.xs + 2) {
            Text(L("Was möchtest du verstehen?"))
                .uiFont(size: 22, weight: .semibold, design: .rounded)
                .accessibilityAddTraits(.isHeader)
            Text(viewModel.isSimplified ? L("Frage stellen, Screenshot oder Datei.") : L("Frage stellen, Screenshot oder Datei – das Thema ordnet Verso zu."))
                .uiFont(size: 13, design: .rounded)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    // MARK: Weiter, wo du warst

    private func recentBlock(_ chats: [ChatSession]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            blockTitle(L("Weiter, wo du warst")).padding(.bottom, 2)
            ForEach(chats) { chat in
                RecentChatRow(title: chat.displayTitle, topic: viewModel.isSimplified ? nil : viewModel.topic(for: chat), showsTopic: !viewModel.isSimplified, time: relative(chat.lastActivityDate)) {
                    viewModel.activeSessionId = chat.id
                }
            }
        }
    }

    private func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named)
            .locale(Locale(identifier: viewModel.appLanguage == .german ? "de_DE" : "en_US")))
    }

    // MARK: Heute

    private func todayRow(_ content: StartPageContent) -> some View {
        HStack(spacing: DS.Space.s) {
            blockTitle(L("Heute"))
            HStack(spacing: 5) {
                if content.dueCards > 0 {
                    Text(content.dueCards == 1 ? L("1 Karte fällig") : L("\(content.dueCards) Karten fällig"))
                        .fixedSize()
                }
                if content.dueCards > 0, content.planStep != nil { Text("·").foregroundStyle(.secondary) }
                if let plan = content.planStep {
                    Button { viewModel.navigate(to: .topic(plan.topic.id)) } label: {
                        Text(L("Lernplan: \(plan.step.title)")).lineLimit(1).truncationMode(.tail).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L("Themenseite öffnen"))
                }
            }
            .uiFont(size: 12.5, design: .rounded)
            Spacer(minLength: DS.Space.s)
            Button(content.dueCards > 0 ? L("Lernen starten") : L("Schritt starten")) {
                if content.dueCards > 0 {
                    viewModel.learnScope = .all
                    viewModel.startReview(.all)
                } else if let plan = content.planStep {
                    viewModel.startPlanStep(topicId: plan.topic.id, stepId: plan.step.id)
                }
            }
            .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
            .fixedSize()
        }
        .padding(.leading, DS.Space.m)
        .padding(.trailing, DS.Space.s)
        .padding(.vertical, DS.Space.s)
        .background(RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous).fill(DS.Surface.chip))
    }

    // MARK: Thema und Vorlagen

    @ViewBuilder
    private func topicRow(_ content: StartPageContent) -> some View {
        if let topic = viewModel.activeSession.flatMap({ viewModel.topic(for: $0) }) {
            labeledRow(L("Neuer Chat in")) {
                TopicPill(title: topic.name, color: topic.color.color, symbol: topic.symbol) { viewModel.navigate(to: .topic(topic.id)) }
            }
        } else if !content.topics.isEmpty {
            labeledRow(L("Thema wählen")) {
                ForEach(content.topics) { topic in
                    TopicPill(title: topic.name, color: topic.color.color, symbol: topic.symbol) { viewModel.chooseStartTopic(topic.id) }
                }
                if content.hasMoreTopics {
                    Button(L("Alle Themen …"), action: onShowAllTopics)
                        .buttonStyle(.plain)
                        .uiFont(size: 12, weight: .medium, design: .rounded)
                        .foregroundStyle(DS.Ink.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                }
            }
        }
    }

    private var templateRow: some View {
        labeledRow(L("Vorlagen")) {
            chip(L("Screenshot"), icon: "camera.viewfinder", action: onScreenshot)
            ForEach([ChatTemplate.plan, .quiz], id: \.self) { template in
                chip(template.title, icon: template.symbol) { onPrefill(template.prompt) }
            }
            Menu {
                ForEach([ChatTemplate.simple, .diagram, .summary], id: \.self) { template in
                    Button(template.title, systemImage: template.symbol) { onPrefill(template.prompt) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(L("Mehr"))
                    Image(systemName: "chevron.down").uiFont(size: 8, weight: .bold)
                }
                .uiFont(size: 12, weight: .medium, design: .rounded)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    private func labeledRow(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            blockTitle(title).frame(width: Self.labelWidth, alignment: .leading)
            WrapLayout(spacing: DS.Space.s) { content() }
        }
    }

    private func blockTitle(_ text: String) -> some View {
        Text(text)
            .uiFont(size: 12, weight: .semibold, design: .rounded)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private func chip(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).uiFont(size: 11, weight: .semibold).foregroundStyle(DS.Ink.accent)
                Text(title).uiFont(size: 12, weight: .medium, design: .rounded)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(DS.Surface.chip))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct RecentChatRow: View {
    let title: String
    let topic: Topic?
    var showsTopic = true
    let time: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.s) {
                if showsTopic { TopicDot(color: topic?.color.color ?? NoTopicStyle.color, hollow: topic == nil, symbol: topic?.symbol) }
                Text(title).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: DS.Space.m)
                Text(topic.map { "\($0.name) · \(time)" } ?? time)
                    .uiFont(size: 12, design: .rounded)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            .uiFont(size: 13, design: .rounded)
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                .fill(isHovered ? DS.Surface.chip : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -DS.Space.s)
        .onHover { isHovered = $0 }
    }
}
