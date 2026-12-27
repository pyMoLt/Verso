import SwiftUI

// MARK: - Bereich „Lernen“
//
// Im Hauptbereich neben der Seitenleiste: Heute (was ansteht), Karten (Browser), Fehler,
// Statistik. Eine laufende Lernrunde überdeckt die Bereiche, bis sie beendet ist.

struct LearnView: View {
    @ObservedObject var viewModel: ChatViewModel
    let section: LearnSection

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if viewModel.reviewSession != nil {
                ReviewSessionView(viewModel: viewModel)
            } else {
                switch section {
                case .today: LearnTodayView(viewModel: viewModel)
                case .cards: CardBrowserView(viewModel: viewModel)
                case .mistakes:
                    MistakeLogView(viewModel: viewModel, scope: viewModel.learnScope) { viewModel.showChat() }
                        .frame(maxWidth: DS.Layout.contentMaxWidth)
                        .padding(.horizontal, DS.Space.xl)
                        .frame(maxWidth: .infinity)
                case .stats: LearnStatsView(viewModel: viewModel)
                }
            }
        }
    }

    private var header: some View {
        // Schmales Fenster: Bereiche in eine zweite Zeile statt über den Rand.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Space.m) {
                title
                sections
                Spacer(minLength: DS.Space.s)
                LearnScopeMenu(viewModel: viewModel)
            }
            VStack(alignment: .leading, spacing: DS.Space.s) {
                HStack { title; Spacer(minLength: DS.Space.s); LearnScopeMenu(viewModel: viewModel) }
                sections
            }
            .padding(.vertical, DS.Space.s)
        }
        .padding(.horizontal, DS.Space.xl)
        .frame(minHeight: DS.Layout.titlebarRow + 10)
        .background(WindowDragHandle())
    }
}

private extension LearnView {
    var title: some View {
        HStack(spacing: DS.Space.m) {
            Image(systemName: "rectangle.on.rectangle.angled").foregroundStyle(DS.Ink.accent)
            Text(L("Lernen")).uiFont(size: 18, weight: .semibold, design: .rounded).lineLimit(1).fixedSize()
        }
    }

    @ViewBuilder var sections: some View {
        if viewModel.reviewSession == nil {
            PillPicker(options: LearnSection.allCases,
                       selection: Binding(get: { section }, set: { viewModel.navigate(to: .learn($0)) }),
                       label: \.title, compact: true)
                .fixedSize()
        }
    }
}

/// Auswahl: alle Themen, ein Thema oder „Ohne Thema“.
struct LearnScopeMenu: View {
    @ObservedObject var viewModel: ChatViewModel

    var body: some View {
        Menu {
            Button(L("Alle Themen")) { viewModel.learnScope = .all }
            Divider()
            ForEach(viewModel.activeRootTopics) { topic in
                Button(topic.name) { viewModel.learnScope = .topic(topic.id) }
                ForEach(viewModel.subtopics(of: topic.id)) { sub in
                    Button("   " + sub.name) { viewModel.learnScope = .topic(sub.id) }
                }
            }
            Button(L("Ohne Thema")) { viewModel.learnScope = .noTopic }
        } label: {
            HStack(spacing: 5) {
                TopicDot(color: scopeColor, hollow: viewModel.learnScope == .noTopic)
                Text(scopeTitle).uiFont(size: 12, weight: .medium, design: .rounded).lineLimit(1)
                Image(systemName: "chevron.down").uiFont(size: 8, weight: .bold).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(DS.Surface.chip))
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L("Bereich: \(scopeTitle)"))
    }

    private var scopeTitle: String {
        switch viewModel.learnScope {
        case .all: L("Alle Themen")
        case .noTopic: L("Ohne Thema")
        case .topic(let id): viewModel.topic(id: id)?.name ?? L("Alle Themen")
        }
    }

    private var scopeColor: Color {
        if case .topic(let id) = viewModel.learnScope, let topic = viewModel.topic(id: id) { return topic.color.color }
        return viewModel.learnScope == .noTopic ? NoTopicStyle.color : DS.Ink.accent
    }
}

// MARK: - Heute

struct LearnTodayView: View {
    @ObservedObject var viewModel: ChatViewModel

    var body: some View {
        let scope = viewModel.learnScope
        let queue = viewModel.studyQueue(scope)
        let minutes = Int((Double(queue.count) * LearnStats.secondsPerCard(viewModel.reviewLog) / 60).rounded(.up))
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                summary(queue: queue, minutes: minutes, scope: scope)
                planToday(scope)
                if scope == .all { topicRows }
                weakSpots(scope)
            }
            .frame(maxWidth: DS.Layout.contentMaxWidth, alignment: .leading)
            .padding(.horizontal, DS.Space.xl)
            .padding(.vertical, DS.Space.m)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
    }

    private func summary(queue: [Flashcard], minutes: Int, scope: LearnScope) -> some View {
        let newCount = queue.filter(\.isNew).count
        return VStack(alignment: .leading, spacing: DS.Space.s) {
            if queue.isEmpty {
                let heldBack = viewModel.heldBackByLimit(scope)
                Label(heldBack > 0 ? L("Tageslimit erreicht") : L("Heute ist nichts fällig"), systemImage: "checkmark.seal")
                    .uiFont(size: 16, weight: .semibold, design: .rounded)
                Text(heldBack > 0 ? L("\(heldBack) weitere Karten warten bis morgen. „Frei üben“ geht jederzeit.") : nextDueText)
                    .uiFont(.callout).foregroundStyle(.secondary)
            } else {
                Text(L("Heute: \(queue.count) Karten · ca. \(max(1, minutes)) min"))
                    .uiFont(size: 18, weight: .semibold, design: .rounded)
                Text(newCount > 0 ? L("\(queue.count - newCount) Wiederholungen, \(newCount) neu – gemischt über die Themen.")
                                  : L("\(queue.count) Wiederholungen – gemischt über die Themen."))
                    .uiFont(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: DS.Space.s) {
                Button { viewModel.startReview(scope) } label: { Label(L("Lernen starten"), systemImage: "play.fill") }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
                    .disabled(queue.isEmpty)
                    .keyboardShortcut(.defaultAction)
                Button { viewModel.startReview(scope, practice: true) } label: { Label(L("Frei üben"), systemImage: "shuffle") }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
                    .disabled(viewModel.cards(in: scope).isEmpty)
                    .help(L("Zufällige Karten wiederholen, ohne die Planung zu ändern"))
            }
            .padding(.top, DS.Space.xs)
        }
        .padding(DS.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
    }

    /// Lernplan-Schritte, die heute dran oder überfällig sind.
    @ViewBuilder
    private func planToday(_ scope: LearnScope) -> some View {
        let due = viewModel.planStepsDueToday(scope: scope)
        if !due.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(L("Lernplan heute")).uiFont(size: 13, weight: .semibold, design: .rounded)
                    .padding(.bottom, DS.Space.s)
                ForEach(due, id: \.step.id) { item in
                    PlanStepRow(viewModel: viewModel, topic: item.topic, step: item.step, isNext: true, showsTopic: true)
                }
            }
        }
    }

    private var nextDueText: String {
        guard let next = viewModel.flashcardDueDates.filter({ $0 > Date() }).min() else {
            return L("Karten entstehen über „Als Karte merken“ unter einer Antwort oder unter „Karten“.")
        }
        return L("Nächste Karte fällig ") + next.formatted(.relative(presentation: .named).locale(Loc.locale)) + "."
    }

    @ViewBuilder
    private var topicRows: some View {
        // Nur Themen mit Karten, fällige zuerst: Bei 16 Themen standen sonst 12 leere Zeilen im Weg.
        let topics = viewModel.activeRootTopics.filter { viewModel.cardCount(in: .topic($0.id)) > 0 }
            .map { ($0, viewModel.studyQueue(.topic($0.id)).count) }.sorted { $0.1 > $1.1 }.map(\.0)
        let rows: [(topic: Topic?, scope: LearnScope)] = topics.map { ($0, .topic($0.id)) }
            + (viewModel.cards(in: .noTopic).isEmpty ? [] : [(nil, .noTopic)])
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(L("Nach Thema")).uiFont(size: 13, weight: .semibold, design: .rounded)
                    .padding(.bottom, DS.Space.s)
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { Divider().opacity(0.4) }
                    topicRow(row.topic, scope: row.scope)
                }
            }
        }
    }

    private func topicRow(_ topic: Topic?, scope: LearnScope) -> some View {
        let queue = viewModel.studyQueue(scope)
        let newCount = queue.filter(\.isNew).count
        let total = viewModel.cardCount(in: scope), heldBack = viewModel.heldBackByLimit(scope)
        return HStack(spacing: DS.Space.s) {
            TopicDot(color: topic?.color.color ?? NoTopicStyle.color, hollow: topic == nil, symbol: topic?.symbol, fixedWidth: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(topic?.name ?? L("Ohne Thema")).uiFont(size: 13, weight: .medium, design: .rounded)
                FlowRow(spacing: 6, lineSpacing: 1) {
                    Text(queue.isEmpty ? L("nichts fällig · \(total) Karten") : L("\(queue.count - newCount) fällig · \(newCount) neu"))
                    if heldBack > 0 {
                        Text(L("Limit erreicht, \(heldBack) warten"))
                            .help(L("Tageslimits änderst du im Menü des Themas"))
                    }
                    if let topic, let days = topic.daysUntilExam(), days >= 0 {
                        Text(days == 0 ? L("Prüfung heute") : L("Prüfung in \(days) Tagen"))
                            .foregroundStyle(DS.Ink.text(topic.color.color))
                    }
                    if let topic, let needed = viewModel.examSuggestion(for: topic) {
                        Button(L("\(needed) neue pro Tag für die Prüfung")) {
                            viewModel.updateTopic(topic.id) { $0.newCardsPerDay = needed }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(DS.Ink.accent)
                        .help(L("Tageslimit für neue Karten so setzen, dass alles vor der Prüfung mindestens zweimal drankommt"))
                    }
                }
                .uiFont(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !queue.isEmpty {
                Button(L("Nur dieses Thema")) { viewModel.startReview(scope) }
                    .buttonStyle(SoftActionButtonStyle(tint: topic?.color.color ?? DS.Ink.accent))
            }
        }
        .padding(.vertical, DS.Space.s)
    }

    @ViewBuilder
    private func weakSpots(_ scope: LearnScope) -> some View {
        let open = viewModel.openMistakes.filter { entry in
            switch scope {
            case .all: return true
            case .noTopic: return entry.topicId == nil
            case .topic(let id): return entry.topicId.map(viewModel.topicFamily(id).contains) ?? false
            }
        }
        if !open.isEmpty {
            HStack(spacing: DS.Space.s) {
                Image(systemName: "exclamationmark.bubble").foregroundStyle(DS.Accent.rose)
                Text(open.count == 1 ? L("1 offener Fehler") : L("\(open.count) offene Fehler")).uiFont(size: 13, weight: .medium, design: .rounded)
                Spacer()
                Button(L("Ansehen")) { viewModel.navigate(to: .learn(.mistakes)) }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
                Button(L("Üben")) { viewModel.startMistakeTraining() }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.rose))
            }
            .padding(DS.Space.m)
            .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
        }
    }
}

// MARK: - Statistik

struct LearnStatsView: View {
    @ObservedObject var viewModel: ChatViewModel

    var body: some View {
        let scope = viewModel.learnScope
        let cardIds = Set(viewModel.cards(in: scope).map(\.id))
        let log = viewModel.reviewLog.filter { scope == .all || cardIds.contains($0.cardId) }
        let scopedCards = viewModel.cards(in: scope)
        let perDay = LearnStats.reviewsPerDay(log, days: 14)
        let forecast = LearnStats.forecast(viewModel.withoutPausedTopics(scopedCards), days: 7)
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                let streak = LearnStats.streak(log)
                let metrics = [
                    (L("Serie"), streak == 1 ? L("1 Tag") : L("\(streak) Tage")),
                    (L("Heute wiederholt"), "\(perDay.last ?? 0)"),
                    (L("Sicherheit (30 Tage)"), LearnStats.retention(log).map { Loc.percent(Int(($0 * 100).rounded())) } ?? "–"),
                    (L("Karten"), L("\(scopedCards.count) · \(scopedCards.filter(\.isNew).count) neu")),
                ]
                // Vier in einer Zeile oder zwei mal zwei, nie drei und eine.
                ViewThatFits(in: .horizontal) {
                    metricGrid(metrics, columns: 4)
                    metricGrid(metrics, columns: 2)
                }
                chart(L("Wiederholungen der letzten 14 Tage"), values: perDay, labels: dayLabels(past: 14))
                chart(L("Fällig in den nächsten 7 Tagen"), values: forecast, labels: dayLabels(future: 7))
                examResults(scope)
            }
            .frame(maxWidth: DS.Layout.contentMaxWidth, alignment: .leading)
            .padding(.horizontal, DS.Space.xl)
            .padding(.vertical, DS.Space.m)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
    }

    /// Ergebnisse der Probeklausuren.
    @ViewBuilder
    private func examResults(_ scope: LearnScope) -> some View {
        let exams = viewModel.exams.filter { exam in
            guard exam.status == .done else { return false }
            switch scope {
            case .all: return true
            case .noTopic: return exam.topicId == nil
            case .topic(let id): return exam.topicId.map(viewModel.topicFamily(id).contains) ?? false
            }
        }
        if !exams.isEmpty {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text(L("Probeklausuren")).uiFont(size: 13, weight: .semibold, design: .rounded)
                VStack(spacing: 0) {
                    ForEach(Array(exams.prefix(10).enumerated()), id: \.element.id) { index, exam in
                        if index > 0 { Divider().opacity(0.4) }
                        Button { viewModel.navigate(to: .exam(exam.id)) } label: {
                            HStack(spacing: DS.Space.s) {
                                let topic = viewModel.topic(id: exam.topicId)
                                TopicDot(color: topic?.color.color ?? NoTopicStyle.color, hollow: topic == nil)
                                Text(topic?.name ?? exam.title).lineLimit(1)
                                Spacer()
                                Text(exam.createdAt.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: Loc.locale)))
                                    .uiFont(.caption).foregroundStyle(.secondary)
                                Text(exam.hasFailedGrades ? L("vorläufig") : Loc.percent(exam.percent))
                                    .uiFont(size: 12.5, weight: .semibold, design: .rounded)
                                    .foregroundStyle(exam.hasFailedGrades ? Color.secondary : Color.primary)
                                    .monospacedDigit()
                                    .frame(minWidth: 48, alignment: .trailing)
                            }
                            .uiFont(size: 12.5, design: .rounded)
                            .padding(.horizontal, DS.Space.m)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
            }
        }
    }

    private func metricGrid(_ metrics: [(String, String)], columns: Int) -> some View {
        Grid(horizontalSpacing: DS.Space.m, verticalSpacing: DS.Space.m) {
            ForEach(Array(stride(from: 0, to: metrics.count, by: columns)), id: \.self) { start in
                GridRow {
                    ForEach(start..<min(start + columns, metrics.count), id: \.self) { metric(metrics[$0].0, metrics[$0].1).frame(minWidth: 140) }
                }
            }
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).uiFont(.caption).foregroundStyle(.secondary)
            Text(value).uiFont(size: 22, weight: .semibold, design: .rounded)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Space.m)
        .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
    }

    private func chart(_ title: String, values: [Int], labels: [String]) -> some View {
        let peak = max(1, values.max() ?? 1)
        return VStack(alignment: .leading, spacing: DS.Space.s) {
            Text(title).uiFont(size: 13, weight: .semibold, design: .rounded)
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                    VStack(spacing: 3) {
                        Text(value > 0 ? "\(value)" : "").uiFont(size: 9.5, design: .rounded).foregroundStyle(.secondary)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(DS.Ink.accent.opacity(value > 0 ? 0.75 : 0.15))
                            .frame(height: max(3, CGFloat(value) / CGFloat(peak) * 90))
                        Text(labels.indices.contains(index) ? labels[index] : "")
                            .uiFont(size: 9.5, design: .rounded).foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(labels.indices.contains(index) ? labels[index] : ""): \(value)")
                }
            }
            .frame(height: 130, alignment: .bottom)
        }
        .padding(DS.Space.m)
        .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
    }

    private func dayLabels(past days: Int = 0, future: Int = 0) -> [String] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let offsets = days > 0 ? Array((0..<days).reversed()).map { -$0 } : Array(0..<future)
        let formatter = DateFormatter()
        formatter.locale = Loc.locale
        formatter.dateFormat = "EEEEE"
        return offsets.map { offset in
            calendar.date(byAdding: .day, value: offset, to: today).map { formatter.string(from: $0) } ?? ""
        }
    }
}
