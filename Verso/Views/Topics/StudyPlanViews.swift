import SwiftUI
import AppKit

// MARK: - Lernplan: Dialog, Kachel, Leiste im Chat

/// Fälligkeit eines Schritts in Worten („heute“, „morgen“, „Mi“, „überfällig“).
enum PlanDueText {
    static func text(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let date else { return nil }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case ..<0: return L("überfällig")
        case 0: return L("heute")
        case 1: return L("morgen")
        case 2...6: return date.formatted(.dateTime.weekday(.abbreviated).locale(Loc.locale))
        default: return date.formatted(.dateTime.day().month(.abbreviated).locale(Loc.locale))
        }
    }

    static func isOverdue(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let date else { return false }
        return calendar.startOfDay(for: date) < calendar.startOfDay(for: now)
    }
}

/// Rückfragen rund um den Plan (NSAlert wie die Themen-Dialoge).
enum StudyPlanPrompt {
    enum ReplaceChoice { case replace, append, cancel }

    static func confirmReplace(topicName: String) -> ReplaceChoice {
        let alert = NSAlert()
        alert.messageText = L("„\(topicName)“ hat schon einen Lernplan")
        alert.informativeText = L("Soll die Liste den Plan ersetzen oder unten angehängt werden?")
        alert.addButton(withTitle: L("Ersetzen"))
        alert.addButton(withTitle: L("Anhängen"))
        alert.addButton(withTitle: L("Abbrechen"))
        switch ModalActivity.run({ alert.runModal() }) {
        case .alertFirstButtonReturn: return .replace
        case .alertSecondButtonReturn: return .append
        default: return .cancel
        }
    }

    static func confirmDelete(topicName: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = L("Lernplan von „\(topicName)“ löschen?")
        alert.informativeText = L("Die verknüpften Chats bleiben erhalten.")
        alert.addButton(withTitle: L("Löschen"))
        alert.addButton(withTitle: L("Abbrechen"))
        alert.buttons.first?.hasDestructiveAction = true
        return ModalActivity.run({ alert.runModal() }) == .alertFirstButtonReturn
    }
}

// MARK: Dialog „Lernplan erstellen“

struct StudyPlanDialog: View {
    @ObservedObject var viewModel: ChatViewModel
    let topicId: UUID
    let startInEditor: Bool
    /// Aus diesem Chat: als Quelle vorausgewählt.
    var chatId: UUID?
    @Environment(\.closeOverlay) private var closeOverlay

    private enum Stage: Equatable {
        case setup, loadingPretest, pretest, generating, preview, failed(String)
    }

    @State private var stage: Stage = .setup
    @State private var examScope = ""
    @State private var useDocuments = true
    @State private var useChats = true
    @State private var useThisChat = true
    @State private var useWeb = false
    @State private var usePretest = false
    @State private var hasExamDate = false
    @State private var examDate = Calendar.current.date(byAdding: .day, value: 21, to: Date()) ?? Date()
    @State private var minutesPerDay = 45
    @State private var questions: [String] = []
    @State private var answers: [String] = []
    @State private var steps: [PlanStep] = []
    @State private var task: Task<Void, Never>?
    @State private var didLoad = false

    private var topic: Topic? { viewModel.topic(id: topicId) }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: "checklist").foregroundStyle(topic?.color.color ?? DS.Ink.accent)
                Text(title).uiFont(.headline)
                Spacer()
            }
            content
        }
        .padding(DS.Space.l)
        .frame(maxWidth: 580)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: load)
        .onDisappear { task?.cancel() }
    }

    private var title: String {
        let name = topic?.name ?? ""
        switch stage {
        case .preview where startInEditor: return L("Lernplan bearbeiten · \(name)")
        default: return L("Lernplan für \(name)")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch stage {
        case .setup: setupView
        case .loadingPretest: progressView(L("Vortest wird vorbereitet …"))
        case .pretest: pretestView
        case .generating: progressView(L("Plan wird erstellt …"))
        case .preview: previewView
        case .failed(let message): failedView(message)
        }
    }

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        if let examDate = topic?.examDate {
            hasExamDate = true
            self.examDate = examDate
        }
        if let plan = topic?.plan {
            minutesPerDay = plan.minutesPerDay ?? minutesPerDay
            if startInEditor {
                steps = plan.steps
                stage = .preview
            }
        }
        // Aus einem Chat: Der Chat selbst reicht, weitere Quellen wählt man dazu.
        useThisChat = chat != nil
        useDocuments = documentCount > 0 && chat == nil
        useChats = chatCount > 0 && chat == nil
    }

    // MARK: Einrichten

    private var chat: ChatSession? {
        chatId.flatMap { id in viewModel.sessions.first { $0.id == id } }
    }

    private var documentCount: Int {
        let family = viewModel.topicFamily(topicId)
        return Set((viewModel.sessions + viewModel.archivedSessions)
            .filter { $0.topicId.map(family.contains) ?? false }
            .flatMap { $0.messages.compactMap { $0.documentAttachment?.url.lastPathComponent } }).count
    }

    private var chatCount: Int {
        viewModel.sessions(inTopic: topicId).count + viewModel.sessions(inTopic: topicId, archived: true).count
    }

    private var setupView: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text(L("Woraus soll der Plan entstehen?")).uiFont(.subheadline).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Prüfungsstoff (optional)")).uiFont(.callout, weight: .medium)
                TextEditor(text: $examScope)
                    .uiFont(.callout)
                    .frame(height: 70)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: DS.Radius.small).fill(DS.Surface.control))
                    .overlay(alignment: .topLeading) {
                        if examScope.isEmpty {
                            Text(L("Themenliste oder Text der Lehrenden einfügen …"))
                                .uiFont(.callout).foregroundStyle(.tertiary)
                                .padding(.horizontal, 11).padding(.vertical, 6)
                                .allowsHitTesting(false)
                        }
                    }
            }
            if let chat {
                Toggle(isOn: $useThisChat) { sourceLabel(L("Dieser Chat"), detail: chat.displayTitle) }
            }
            Toggle(isOn: $useDocuments) {
                sourceLabel(L("Dokumente des Themas"), detail: documentCount == 1 ? L("1 Dokument") : L("\(documentCount) Dokumente"))
            }
            .disabled(documentCount == 0)
            Toggle(isOn: $useChats) {
                sourceLabel(L("Bisherige Chats"), detail: chatCount == 1 ? L("1 Chat") : L("\(chatCount) Chats"))
            }
            .disabled(chatCount == 0)
            // Ohne Web-Recherche verschwindet die Quelle.
            if viewModel.searchEnabled {
                Toggle(isOn: $useWeb) {
                    sourceLabel(L("Websuche nach Kernthemen"), detail: nil)
                }
            }
            Toggle(isOn: $usePretest) {
                sourceLabel(L("Kurzer Vortest"), detail: L("6 Fragen, der Plan setzt bei Lücken an"))
            }
            Divider().opacity(0.5)
            HStack(spacing: DS.Space.l) {
                Toggle(L("Prüfung am"), isOn: $hasExamDate)
                DatePicker("", selection: $examDate, in: Date()..., displayedComponents: .date)
                    .labelsHidden()
                    .disabled(!hasExamDate)
                Spacer()
                Stepper(value: $minutesPerDay, in: 15...240, step: 15) {
                    Text(L("\(minutesPerDay) min pro Tag")).monospacedDigit()
                }
            }
            HStack {
                Spacer()
                Button(L("Abbrechen")) { closeOverlay?() }.buttonStyle(SoftActionButtonStyle(tint: DS.Ink.primary)).keyboardShortcut(.cancelAction)
                Button(usePretest ? L("Weiter zum Vortest") : L("Plan erstellen")) {
                    usePretest ? startPretest() : generate()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
            }
        }
        .toggleStyle(.checkbox)
    }

    private func sourceLabel(_ title: String, detail: String?) -> some View {
        HStack(spacing: 6) {
            Text(title)
            if let detail { Text(detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail) }
        }
        .uiFont(.callout)
    }

    // MARK: Vortest

    private var pretestView: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text(L("Beantworte kurz, was du weißt. Leer lassen heißt „weiß ich nicht“."))
                .uiFont(.subheadline).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    ForEach(questions.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(index + 1). \(questions[index])").uiFont(.callout, weight: .medium)
                                .fixedSize(horizontal: false, vertical: true)
                            TextField(L("Deine Antwort"), text: binding(for: index), axis: .vertical)
                                .modifier(SettingsFieldStyle())
                                .lineLimit(1...4)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 400)
            HStack {
                Button(L("Zurück")) { stage = .setup }.buttonStyle(SoftActionButtonStyle(tint: DS.Ink.primary))
                Spacer()
                Button(L("Abbrechen")) { closeOverlay?() }.buttonStyle(SoftActionButtonStyle(tint: DS.Ink.primary)).keyboardShortcut(.cancelAction)
                Button(L("Plan erstellen")) { generate() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
            }
        }
    }

    private func binding(for index: Int) -> Binding<String> {
        Binding(get: { index < answers.count ? answers[index] : "" },
                set: { value in if index < answers.count { answers[index] = value } })
    }

    private func startPretest() {
        stage = .loadingPretest
        let scope = examScope
        task = Task {
            let result = await viewModel.generatePretest(topicId: topicId, examScope: scope)
            guard !Task.isCancelled else { return }
            if let result {
                questions = result
                answers = Array(repeating: "", count: result.count)
                stage = .pretest
            } else {
                stage = .failed(viewModel.lastInvisiblePromptError ?? L("Der Vortest konnte nicht erstellt werden."))
            }
        }
    }

    // MARK: Erzeugen

    private func generate() {
        stage = .generating
        var request = StudyPlanRequest(topicId: topicId)
        request.examScope = examScope
        request.useDocuments = useDocuments
        request.useChats = useChats
        request.chatId = useThisChat ? chat?.id : nil
        request.useWeb = useWeb && viewModel.searchEnabled
        request.pretest = usePretest ? Array(zip(questions, answers)).map { (question: $0.0, answer: $0.1) } : []
        request.examDate = hasExamDate ? examDate : nil
        request.minutesPerDay = minutesPerDay
        task = Task {
            let result = await viewModel.generatePlanSteps(request)
            guard !Task.isCancelled else { return }
            if let result, !result.isEmpty {
                steps = result
                stage = .preview
            } else if result != nil {
                stage = .failed(L("Die Antwort des Modells enthielt keinen Plan. Versuch es noch einmal oder mit einem anderen Modell."))
            } else {
                stage = .failed(viewModel.lastInvisiblePromptError ?? L("Der Plan konnte nicht erstellt werden."))
            }
        }
    }

    private func progressView(_ text: String) -> some View {
        VStack(spacing: DS.Space.m) {
            ProgressView().controlSize(.regular)
            Text(text).foregroundStyle(.secondary)
            Button(L("Abbrechen")) {
                task?.cancel()
                stage = .setup
            }
            .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.primary))
        }
        .frame(maxWidth: .infinity, minHeight: 180)
    }

    private func failedView(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L("Zurück")) { stage = .setup }.buttonStyle(SoftActionButtonStyle(tint: DS.Ink.primary))
                Spacer()
                Button(L("Abbrechen")) { closeOverlay?() }.buttonStyle(SoftActionButtonStyle(tint: DS.Ink.primary)).keyboardShortcut(.cancelAction)
                Button(L("Erneut versuchen")) { usePretest && questions.isEmpty ? startPretest() : generate() }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
            }
        }
    }

    // MARK: Vorschau und Bearbeiten

    private var previewView: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text(L("Alles lässt sich ändern: Titel, Beschreibung, Tag und Art. Reihenfolge mit den Pfeilen."))
                .uiFont(.subheadline).foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: DS.Space.s) {
                    ForEach($steps) { $step in
                        PlanStepEditorRow(step: $step,
                                          isFirst: step.id == steps.first?.id,
                                          isLast: step.id == steps.last?.id,
                                          onMove: { offset in move(step.id, by: offset) },
                                          onDelete: { steps.removeAll { $0.id == step.id } })
                    }
                    Button {
                        steps.append(PlanStep(title: "", dueDate: steps.last?.dueDate))
                    } label: {
                        Label(L("Schritt hinzufügen"), systemImage: "plus")
                    }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 440)
            HStack {
                if !startInEditor {
                    Button(L("Zurück")) { stage = .setup }.buttonStyle(SoftActionButtonStyle(tint: DS.Ink.primary))
                }
                Spacer()
                Button(L("Abbrechen")) { closeOverlay?() }.buttonStyle(SoftActionButtonStyle(tint: DS.Ink.primary)).keyboardShortcut(.cancelAction)
                Button(startInEditor ? L("Sichern") : L("Plan anheften")) { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
                    .disabled(validSteps.isEmpty)
            }
        }
    }

    private var validSteps: [PlanStep] {
        steps.compactMap { step in
            var step = step
            step.title = step.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return step.title.isEmpty ? nil : step
        }
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let index = steps.firstIndex(where: { $0.id == id }) else { return }
        let target = min(max(0, index + offset), steps.count - 1)
        guard target != index else { return }
        withAnimation(.snappy(duration: 0.2)) {
            let step = steps.remove(at: index)
            steps.insert(step, at: target)
        }
    }

    private func save() {
        guard let topic else { return }
        if startInEditor, topic.plan != nil {
            viewModel.updatePlan(for: topicId) { $0.steps = validSteps }
        } else {
            var request = StudyPlanRequest(topicId: topicId)
            request.examScope = examScope
            request.useDocuments = useDocuments
            request.useChats = useChats
            request.chatId = useThisChat ? chat?.id : nil
            request.useWeb = useWeb
            request.pretest = usePretest ? Array(zip(questions, answers)).map { (question: $0.0, answer: $0.1) } : []
            let plan = StudyPlan(title: L("Lernplan \(topic.name)"), steps: validSteps,
                                 examDate: hasExamDate ? examDate : nil, minutesPerDay: minutesPerDay,
                                 sources: request.sources)
            viewModel.setPlan(plan, for: topicId)
            if hasExamDate { viewModel.updateTopic(topicId) { $0.examDate = examDate } }
        }
        closeOverlay?()
    }
}

/// Bearbeitbare Zeile eines Schritts in der Vorschau.
private struct PlanStepEditorRow: View {
    @Binding var step: PlanStep
    let isFirst: Bool
    let isLast: Bool
    let onMove: (Int) -> Void
    let onDelete: () -> Void
    @Environment(\.uiScale) private var scale

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.s) {
            Menu {
                ForEach(PlanStepKind.allCases) { kind in
                    Button { step.kind = kind } label: { Label(kind.title, systemImage: kind.symbol) }
                }
            } label: {
                Image(systemName: step.kind.symbol)
                    .frame(width: 22, height: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            // Die Symbole sind verschieden breit; die Titel beginnen trotzdem untereinander.
            .frame(width: 24 * max(1, scale))
            .help(step.kind.title)
            .accessibilityLabel(L("Art: \(step.kind.title)"))

            VStack(alignment: .leading, spacing: 4) {
                TextField(L("Titel"), text: $step.title)
                    .textFieldStyle(.plain)
                    .uiFont(.callout, weight: .medium)
                TextField(L("Beschreibung"), text: $step.detail, axis: .vertical)
                    .textFieldStyle(.plain)
                    .uiFont(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1...3)
            }
            Spacer(minLength: DS.Space.s)
            if step.dueDate != nil {
                DatePicker("", selection: Binding(get: { step.dueDate ?? Date() }, set: { step.dueDate = $0 }),
                           displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.field)
                    .frame(width: 100)
                Button { step.dueDate = nil } label: { Image(systemName: "calendar.badge.minus") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help(L("Ohne Datum"))
                    .accessibilityLabel(L("Ohne Datum"))
            } else {
                Button { step.dueDate = Calendar.current.startOfDay(for: Date()) } label: { Image(systemName: "calendar.badge.plus") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help(L("Datum setzen"))
                    .accessibilityLabel(L("Datum setzen"))
            }
            VStack(spacing: 2) {
                Button { onMove(-1) } label: { Image(systemName: "chevron.up") }.disabled(isFirst)
                    .accessibilityLabel(L("Nach oben"))
                Button { onMove(1) } label: { Image(systemName: "chevron.down") }.disabled(isLast)
                    .accessibilityLabel(L("Nach unten"))
            }
            .buttonStyle(.plain)
            .uiFont(size: 9, weight: .bold)
            .foregroundStyle(.secondary)
            Button(action: onDelete) { Image(systemName: "trash") }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(L("Schritt löschen"))
                .accessibilityLabel(L("Schritt löschen"))
        }
        .padding(DS.Space.s)
        .background(RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous).fill(DS.Surface.chip))
    }
}

// MARK: Kachel auf der Themenseite

struct StudyPlanTile: View {
    @ObservedObject var viewModel: ChatViewModel
    let topic: Topic
    let plan: StudyPlan
    @State private var showsDone = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: 6) {
                Image(systemName: "checklist").foregroundStyle(topic.color.color)
                Text(L("Lernplan")).uiFont(size: 13, weight: .semibold, design: .rounded)
                Text("\(plan.doneCount)/\(plan.steps.count)")
                    .uiFont(size: 12, weight: .semibold, design: .rounded)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                menu
            }
            ProgressView(value: Double(plan.doneCount), total: Double(max(1, plan.steps.count)))
                .tint(topic.color.color)
                .smallControl()

            let done = plan.steps.filter(\.isDone)
            if !done.isEmpty {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { showsDone.toggle() }
                } label: {
                    Label(showsDone ? L("Erledigte ausblenden") : (done.count == 1 ? L("1 erledigt") : L("\(done.count) erledigt")),
                          systemImage: showsDone ? "chevron.down" : "chevron.right")
                        .uiFont(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            VStack(spacing: 0) {
                ForEach(plan.steps.filter { showsDone || !$0.isDone }) { step in
                    PlanStepRow(viewModel: viewModel, topic: topic, step: step,
                                isNext: step.id == plan.nextStep?.id)
                }
            }
            if plan.isComplete {
                Label(L("Alle Schritte erledigt"), systemImage: "checkmark.seal")
                    .uiFont(.callout, weight: .medium)
                    .foregroundStyle(DS.Ink.text(topic.color.color))
            } else if let next = plan.nextStep {
                Button { viewModel.startPlanStep(topicId: topic.id, stepId: next.id) } label: {
                    Label(L("Schritt starten"), systemImage: "play.fill")
                }
                .buttonStyle(SoftActionButtonStyle(tint: topic.color.color, prominent: true))
                .help(next.title)
            }
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
    }

    private var menu: some View {
        Menu {
            Button(L("Bearbeiten …")) { viewModel.overlay = .studyPlan(topicId: topic.id, edit: true) }
            Button(L("Neu erstellen …")) { viewModel.overlay = .studyPlan(topicId: topic.id, edit: false) }
            Divider()
            Toggle(L("Nächsten Schritt über dem Chat zeigen"), isOn: Binding(
                get: { plan.showsInChat },
                set: { value in viewModel.updatePlan(for: topic.id) { $0.showsInChat = value } }))
            Button(L("Von der Themenseite lösen")) { viewModel.updatePlan(for: topic.id) { $0.isPinned = false } }
            Divider()
            Button(L("Lernplan löschen …"), role: .destructive) {
                if StudyPlanPrompt.confirmDelete(topicName: topic.name) { viewModel.setPlan(nil, for: topic.id) }
            }
        } label: {
            Image(systemName: "ellipsis")
                .uiFont(size: 12, weight: .semibold)
                .frame(width: 24, height: 20)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L("Aktionen für den Lernplan"))
    }
}

/// Eine Zeile im Plan: Abhaken, Art, Titel, Termin, Start.
struct PlanStepRow: View {
    @ObservedObject var viewModel: ChatViewModel
    let topic: Topic
    let step: PlanStep
    var isNext = false
    var showsTopic = false
    @State private var isHovered = false
    @Environment(\.uiScale) private var scale

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    viewModel.setPlanStepDone(topicId: topic.id, stepId: step.id, done: !step.isDone)
                }
            } label: {
                Image(systemName: step.isDone ? "checkmark.square.fill" : "square")
                    .uiFont(size: 14)
                    .foregroundStyle(step.isDone ? topic.color.color : Color.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(step.isDone ? L("Schritt wieder öffnen") : L("Schritt abhaken"))

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    if showsTopic {
                        TopicDot(color: topic.color.color, size: 6)
                        Text(topic.name + ":").foregroundStyle(.secondary)
                    }
                    Image(systemName: step.kind.symbol).uiFont(size: 10).foregroundStyle(.secondary).frame(width: 14 * max(1, scale))
                    Text(step.title)
                        .strikethrough(step.isDone)
                        .foregroundStyle(step.isDone ? .secondary : .primary)
                        .lineLimit(1)
                }
                .uiFont(size: 12.5, weight: isNext ? .semibold : .regular, design: .rounded)
                if !step.detail.isEmpty, !step.isDone {
                    Text(step.detail).uiFont(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: DS.Space.s)
            if let due = PlanDueText.text(step.dueDate), !step.isDone {
                Text(due)
                    .uiFont(.caption, weight: .medium)
                    .foregroundStyle(PlanDueText.isOverdue(step.dueDate) ? DS.Accent.rose : Color.secondary)
            }
            if !step.isDone, isHovered || isNext {
                Button(step.linkedSessionId != nil ? L("Öffnen") : L("Starten")) {
                    viewModel.startPlanStep(topicId: topic.id, stepId: step.id)
                }
                .buttonStyle(.plain)
                .uiFont(.caption, weight: .semibold)
                .foregroundStyle(DS.Ink.text(topic.color.color))
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(isHovered ? DS.Surface.chipHover : Color.clear))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}

// MARK: Leiste über dem Chat

struct StudyPlanChatBar: View {
    @ObservedObject var viewModel: ChatViewModel

    var body: some View {
        if let session = viewModel.activeSession, session.kind != .explainBack,
           let owner = viewModel.planOwner(for: session.topicId), let plan = owner.plan,
           plan.showsInChat, !plan.steps.isEmpty {
            let linkedStep = plan.steps.first { $0.linkedSessionId == session.id && !$0.isDone }
            let step = linkedStep ?? plan.nextStep
            HStack(spacing: DS.Space.s) {
                Image(systemName: "checklist").foregroundStyle(owner.color.color)
                Text(L("Lernplan \(plan.doneCount)/\(plan.steps.count)"))
                    .uiFont(size: 11.5, weight: .semibold, design: .rounded)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if let step {
                    Text(linkedStep != nil ? L("Dieser Chat: \(step.title)") : L("Als Nächstes: \(step.title)"))
                        .uiFont(size: 12, design: .rounded)
                        .lineLimit(1)
                    if let due = PlanDueText.text(step.dueDate) {
                        Text(due).uiFont(.caption).foregroundStyle(PlanDueText.isOverdue(step.dueDate) ? DS.Accent.rose : Color.secondary)
                    }
                    Spacer(minLength: DS.Space.s)
                    if linkedStep == nil {
                        Button(L("Starten")) { viewModel.startPlanStep(topicId: owner.id, stepId: step.id) }
                            .buttonStyle(.plain)
                            .uiFont(.caption, weight: .semibold)
                            .foregroundStyle(DS.Ink.text(owner.color.color))
                    }
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            viewModel.setPlanStepDone(topicId: owner.id, stepId: step.id, done: true)
                        }
                    } label: {
                        Label(L("Erledigt"), systemImage: "checkmark")
                    }
                    .buttonStyle(.plain)
                    .uiFont(.caption, weight: .semibold)
                    .foregroundStyle(DS.Ink.text(owner.color.color))
                } else {
                    Text(L("Alle Schritte erledigt")).uiFont(size: 12, design: .rounded)
                    Spacer(minLength: DS.Space.s)
                }
                Button {
                    viewModel.updatePlan(for: owner.id) { $0.showsInChat = false }
                } label: {
                    Image(systemName: "xmark").uiFont(size: 9, weight: .bold)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tertiary)
                .help(L("Leiste ausblenden (auf der Themenseite wieder einschaltbar)"))
                .accessibilityLabel(L("Lernplan-Leiste ausblenden"))
            }
            .padding(.horizontal, DS.Space.m)
            .padding(.vertical, 6)
            .background(Capsule().fill(owner.color.color.opacity(0.1)))
            .overlay(Capsule().strokeBorder(owner.color.color.opacity(0.25), lineWidth: 0.75))
            .frame(maxWidth: DS.Layout.contentMaxWidth)
            .padding(.horizontal, DS.Space.l)
            .padding(.bottom, DS.Space.xs)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
