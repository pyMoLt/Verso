import SwiftUI
import AppKit
import Combine

// MARK: - Probeklausur: Einrichten, Ablauf, Ergebnis

struct ExamSetupDialog: View {
    @ObservedObject var viewModel: ChatViewModel
    let topicId: UUID
    @Environment(\.closeOverlay) private var closeOverlay

    @State private var count = 10
    @State private var kinds: Set<ExamQuestionKind> = [.explain, .short, .caseStudy]
    @State private var hasTimeLimit = false
    @State private var minutes = 30
    @State private var useCards = true
    @State private var useChats = true
    @State private var useDocuments = true
    @State private var isGenerating = false
    @State private var errorText: String?
    @State private var task: Task<Void, Never>?

    private var topic: Topic? { viewModel.topic(id: topicId) }
    private var cardCount: Int { viewModel.cardCount(in: .topic(topicId)) }
    private var chatCount: Int { viewModel.sessions(inTopic: topicId).count }
    private var hasDocuments: Bool { !viewModel.topicDocumentExcerpt(topicId: topicId, limit: 10).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: "doc.text.magnifyingglass").foregroundStyle(topic?.color.color ?? DS.Ink.accent)
                Text(L("Probeklausur · \(topic?.name ?? "")")).uiFont(.headline)
            }
            if isGenerating {
                VStack(spacing: DS.Space.m) {
                    ProgressView()
                    Text(L("Fragen werden erstellt …")).foregroundStyle(.secondary)
                    Button(L("Abbrechen")) { task?.cancel(); isGenerating = false }.buttonStyle(SoftActionButtonStyle(tint: DS.Ink.primary))
                }
                .frame(maxWidth: .infinity, minHeight: 180)
            } else {
                settings
            }
        }
        .padding(DS.Space.l)
        .frame(maxWidth: 500)
        .onDisappear { task?.cancel() }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack {
                Text(L("Fragen")).uiFont(.callout, weight: .medium)
                Spacer()
                PillPicker(options: [5, 10, 15], selection: $count, label: { "\($0)" }, compact: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Fragearten")).uiFont(.callout, weight: .medium)
                ForEach(ExamQuestionKind.allCases) { kind in
                    Toggle(kind.title + (kind == .choice ? " " + L("(optional)") : ""), isOn: Binding(
                        get: { kinds.contains(kind) },
                        set: { on in if on { kinds.insert(kind) } else if kinds.count > 1 { kinds.remove(kind) } }))
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Quellen")).uiFont(.callout, weight: .medium)
                Toggle(L("Karten (\(cardCount))"), isOn: $useCards).disabled(cardCount == 0)
                Toggle(L("Chats (\(chatCount))"), isOn: $useChats).disabled(chatCount == 0)
                Toggle(L("Dokumente"), isOn: $useDocuments).disabled(!hasDocuments)
            }
            HStack {
                Toggle(L("Zeitlimit"), isOn: $hasTimeLimit)
                Stepper(value: $minutes, in: 5...180, step: 5) {
                    Text(L("\(minutes) min")).monospacedDigit()
                }
                .disabled(!hasTimeLimit)
                Spacer()
            }
            if let errorText {
                Label(errorText, systemImage: "exclamationmark.triangle")
                    .uiFont(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(L("Abbrechen")) { closeOverlay?() }.buttonStyle(SoftActionButtonStyle(tint: DS.Ink.primary)).keyboardShortcut(.cancelAction)
                Button(L("Klausur erstellen")) { generate() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
            }
        }
        .toggleStyle(.checkbox)
        .onAppear {
            useCards = cardCount > 0
            useChats = chatCount > 0
            useDocuments = hasDocuments
            minutes = count * 3
        }
        .onChange(of: count) { _, value in if !hasTimeLimit { minutes = value * 3 } }
    }

    private func generate() {
        errorText = nil
        isGenerating = true
        var options = ExamOptions(topicId: topicId)
        options.count = count
        options.kinds = kinds
        options.timeLimitMinutes = hasTimeLimit ? minutes : nil
        options.useCards = useCards && cardCount > 0
        options.useChats = useChats && chatCount > 0
        options.useDocuments = useDocuments && hasDocuments
        task = Task {
            let exam = await viewModel.createExam(options)
            guard !Task.isCancelled else { return }
            isGenerating = false
            if let exam {
                closeOverlay?()
                viewModel.navigate(to: .exam(exam.id))
            } else {
                errorText = viewModel.lastInvisiblePromptError ?? L("Die Klausur konnte nicht erstellt werden.")
            }
        }
    }
}

// MARK: Ablauf und Ergebnis

struct ExamView: View {
    @ObservedObject var viewModel: ChatViewModel
    let examId: UUID
    @State private var index = 0
    @State private var draft = ""
    @State private var now = Date()
    @State private var gradingTask: Task<Void, Never>?
    @State private var cardsAdded: Int?
    @State private var dictationError: String?
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var exam: ExamSession? { viewModel.exam(id: examId) }

    var body: some View {
        Group {
            if let exam {
                VStack(spacing: 0) {
                    header(exam)
                    ScrollView {
                        Group {
                            switch exam.status {
                            case .running: questionPage(exam)
                            case .grading: gradingPage(exam)
                            case .done: resultPage(exam)
                            }
                        }
                        .frame(maxWidth: DS.Layout.contentMaxWidth, alignment: .leading)
                        .padding(.horizontal, DS.Space.xl)
                        .padding(.vertical, DS.Space.m)
                        .frame(maxWidth: .infinity)
                    }
                    .scrollContentBackground(.hidden)
                }
            } else {
                VStack(spacing: DS.Space.s) {
                    Text(L("Diese Probeklausur gibt es nicht mehr.")).foregroundStyle(.secondary)
                    Button(L("Zurück")) { viewModel.goBack() }.buttonStyle(SoftActionButtonStyle(tint: DS.Ink.primary))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            if let exam {
                index = exam.questions.firstIndex { exam.answer(for: $0).isEmpty } ?? 0
                loadDraft()
                // Nach einem Neustart mitten in der Bewertung weitermachen.
                if exam.status == .grading { grade() }
            }
        }
        .onReceive(timer) { value in
            now = value
            if let exam, exam.status == .running, let remaining = remainingSeconds(exam), remaining <= 0 { submit() }
        }
        .onDisappear { storeDraft() }
    }

    // MARK: Kopf

    private func header(_ exam: ExamSession) -> some View {
        let topic = viewModel.topic(id: exam.topicId)
        return HStack(spacing: DS.Space.m) {
            Image(systemName: "doc.text.magnifyingglass").foregroundStyle(topic?.color.color ?? DS.Ink.accent)
            Text(exam.title).uiFont(size: 17, weight: .semibold, design: .rounded).lineLimit(1)
            if exam.status == .running {
                Text(L("Frage \(index + 1) von \(exam.questions.count)"))
                    .uiFont(.callout).foregroundStyle(.secondary).monospacedDigit()
                if let remaining = remainingSeconds(exam) {
                    Label(Self.clock(remaining), systemImage: "timer")
                        .uiFont(.callout).monospacedDigit()
                        .foregroundStyle(remaining < 60 ? DS.Accent.rose : Color.secondary)
                }
            }
            Spacer()
            Button(L("Schließen")) {
                storeDraft()
                viewModel.goBack()
            }
            .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
        }
        .padding(.horizontal, DS.Space.xl)
        .frame(height: DS.Layout.titlebarRow + DS.Space.s)
        .padding(.top, DS.Space.xs)
        .background(WindowDragHandle())
    }

    private func remainingSeconds(_ exam: ExamSession) -> Int? {
        guard let limit = exam.timeLimitMinutes, let start = exam.startedAt else { return nil }
        return max(0, Int(start.addingTimeInterval(Double(limit * 60)).timeIntervalSince(now)))
    }

    static func clock(_ seconds: Int) -> String { String(format: "%d:%02d", seconds / 60, seconds % 60) }

    // MARK: Fragen

    @ViewBuilder
    private func questionPage(_ exam: ExamSession) -> some View {
        if exam.questions.indices.contains(index) {
            let question = exam.questions[index]
            VStack(alignment: .leading, spacing: DS.Space.m) {
                ProgressView(value: Double(index + 1), total: Double(exam.questions.count))
                    .tint(viewModel.topic(id: exam.topicId)?.color.color ?? DS.Ink.accent)
                Text(question.kind.title.uppercased())
                    .uiFont(size: 10.5, weight: .bold, design: .rounded)
                    .foregroundStyle(.secondary)
                Text(ReadableText.rich(question.prompt, size: 17, weight: .medium))
                    .uiFont(size: 17, weight: .medium, design: .rounded)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if question.kind == .choice, let choices = question.choices {
                    VStack(alignment: .leading, spacing: DS.Space.s) {
                        ForEach(choices.indices, id: \.self) { choice in
                            Button {
                                draft = "\(choice)"
                                storeDraft()
                            } label: {
                                HStack(alignment: .top, spacing: DS.Space.s) {
                                    Image(systemName: draft == "\(choice)" ? "largecircle.fill.circle" : "circle")
                                        .foregroundStyle(DS.Ink.accent)
                                    Text(ReadableText.rich(choices[choice], size: 13)).multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                }
                                .padding(DS.Space.s)
                                .background(RoundedRectangle(cornerRadius: DS.Radius.medium).fill(DS.Surface.chip))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else {
                    TextEditor(text: $draft)
                        .uiFont(.body)
                        .frame(minHeight: 180)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: DS.Radius.medium).fill(DS.Surface.control))
                        .overlay(alignment: .topLeading) {
                            if draft.isEmpty {
                                Text(L("Deine Antwort …")).foregroundStyle(.tertiary)
                                    .padding(.horizontal, 13).padding(.vertical, 8).allowsHitTesting(false)
                            }
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if viewModel.transcriptionEnabled {
                                DictationButton(model: viewModel.transcriptionModel, onError: { dictationError = $0 }) { text in
                                    dictationError = nil
                                    draft = DictationButton.append(text, to: draft)
                                }
                                .padding(6)
                            }
                        }
                    if let dictationError { Text(dictationError).uiFont(.caption).foregroundStyle(DS.Accent.rose) }
                }
                HStack {
                    Button(L("Zurück")) { go(to: index - 1) }.buttonStyle(SoftActionButtonStyle(tint: DS.Ink.primary)).disabled(index == 0)
                    Spacer()
                    if index < exam.questions.count - 1 {
                        Button(L("Weiter")) { go(to: index + 1) }
                            .keyboardShortcut(.defaultAction)
                            .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
                    } else {
                        Button(L("Abgeben")) { submit() }
                            .keyboardShortcut(.defaultAction)
                            .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
                    }
                }
            }
        }
    }

    private func go(to newIndex: Int) {
        guard let exam, exam.questions.indices.contains(newIndex) else { return }
        storeDraft()
        index = newIndex
        loadDraft()
    }

    private func loadDraft() {
        guard let exam, exam.questions.indices.contains(index) else { return }
        draft = exam.answer(for: exam.questions[index])
    }

    private func storeDraft() {
        guard let exam, exam.status == .running, exam.questions.indices.contains(index) else { return }
        viewModel.setExamAnswer(examId, questionId: exam.questions[index].id, answer: draft)
        viewModel.saveExam(examId)
    }

    private func submit() {
        storeDraft()
        if let exam {
            let open = exam.questions.filter { exam.answer(for: $0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
            if open > 0, remainingSeconds(exam).map({ $0 > 0 }) ?? true, !ExamPrompt.confirmSubmit(openCount: open) { return }
        }
        grade()
    }

    private func grade() {
        gradingTask?.cancel()
        gradingTask = Task { await viewModel.submitExam(examId) }
    }

    // MARK: Bewertung und Ergebnis

    private func gradingPage(_ exam: ExamSession) -> some View {
        let graded = exam.questions.filter { exam.grade(for: $0) != nil }.count
        return VStack(spacing: DS.Space.m) {
            ProgressView(value: Double(graded), total: Double(max(1, exam.questions.count)))
            Text(L("Bewerte Antwort \(min(graded + 1, exam.questions.count)) von \(exam.questions.count) …"))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, minHeight: 200)
    }

    private func resultPage(_ exam: ExamSession) -> some View {
        let tint = viewModel.topic(id: exam.topicId)?.color.color ?? DS.Ink.accent
        let failed = exam.questions.filter { exam.grade(for: $0)?.failed == true }.count
        return VStack(alignment: .leading, spacing: DS.Space.l) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.l) {
                Text(Loc.percent(exam.percent)).uiFont(size: 40, weight: .semibold, design: .rounded)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("\(exam.totalScore) von \(exam.maxScore) Punkten")).uiFont(.callout, weight: .medium).monospacedDigit()
                    if exam.hasFailedGrades {
                        Text(L("Vorläufig – nur bewertete Antworten zählen"))
                            .uiFont(.callout).foregroundStyle(.secondary)
                    } else {
                        Text(L("Note zur Orientierung: \(ExamScoring.grade(percent: exam.percent))"))
                            .uiFont(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            if failed > 0 {
                HStack {
                    Label(failed == 1 ? L("1 Antwort konnte nicht bewertet werden.") : L("\(failed) Antworten konnten nicht bewertet werden."),
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                    Button(L("Erneut bewerten")) {
                        viewModel.updateExam(examId) { $0.status = .grading }
                        grade()
                    }
                    .buttonStyle(SoftActionButtonStyle(tint: tint))
                }
            }
            FlowRow {
                let weak = exam.weakQuestions.count
                if weak > 0 {
                    Button {
                        cardsAdded = viewModel.cardsFromWeakAnswers(examId)
                    } label: {
                        Label(weak == 1 ? L("Karte aus der schwachen Antwort") : L("Karten aus \(weak) schwachen Antworten"),
                              systemImage: "rectangle.on.rectangle.angled")
                    }
                    .buttonStyle(SoftActionButtonStyle(tint: tint, prominent: true))
                    .disabled(cardsAdded != nil)
                }
                if let topicId = exam.topicId {
                    Button(L("Neue Klausur")) { viewModel.overlay = .examSetup(topicId: topicId) }
                        .buttonStyle(SoftActionButtonStyle(tint: tint))
                    Button(L("Zur Themenseite")) { viewModel.navigate(to: .topic(topicId)) }
                        .buttonStyle(SoftActionButtonStyle(tint: tint))
                }
            }
            if let cardsAdded {
                Text(cardsAdded == 0 ? L("Diese Karten gibt es schon.") : (cardsAdded == 1 ? L("1 Karte im Stapel des Themas.") : L("\(cardsAdded) Karten im Stapel des Themas.")))
                    .uiFont(.callout).foregroundStyle(.secondary)
            }
            if !exam.weakQuestions.isEmpty {
                Text(L("Schwache Antworten stehen jetzt auch unter Schwachstellen."))
                    .uiFont(.caption).foregroundStyle(.secondary)
            }
            VStack(spacing: DS.Space.m) {
                ForEach(Array(exam.questions.enumerated()), id: \.element.id) { number, question in
                    ExamResultRow(number: number + 1, question: question, answer: exam.answer(for: question),
                                  grade: exam.grade(for: question), tint: tint)
                }
            }
        }
    }
}

private struct ExamResultRow: View {
    let number: Int
    let question: ExamQuestion
    let answer: String
    let grade: ExamGrade?
    let tint: Color
    @State private var showsSolution = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(alignment: .firstTextBaseline) {
                Text(ReadableText.rich("\(number). \(question.prompt)", size: 13.5, weight: .semibold)).uiFont(size: 13.5, weight: .semibold, design: .rounded)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: DS.Space.m)
                if let grade {
                    Text(grade.failed ? "–" : "\(grade.score)/\(ExamScoring.maxPerQuestion)")
                        .uiFont(size: 13, weight: .bold, design: .rounded)
                        .monospacedDigit()
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Capsule().fill(scoreColor(grade).opacity(0.15)))
                        .foregroundStyle(scoreColor(grade))
                }
            }
            Text(answerText).uiFont(.callout).foregroundStyle(answer.isEmpty ? .tertiary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let grade, !grade.feedback.isEmpty {
                Text(ReadableText.rich(grade.feedback, size: 12)).uiFont(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let grade, !grade.missing.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Fehlt")).uiFont(.caption, weight: .semibold).foregroundStyle(DS.Accent.rose)
                    ForEach(grade.missing, id: \.self) { item in
                        Text(ReadableText.rich("• " + item, size: 12)).uiFont(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            DisclosureGroup(isExpanded: $showsSolution) {
                Text(ReadableText.rich(question.modelAnswer.isEmpty ? question.rubric : question.modelAnswer, size: 12))
                    .uiFont(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
            } label: {
                Text(L("Musterlösung")).uiFont(.caption, weight: .semibold).foregroundStyle(tint)
            }
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Surface.chip))
    }

    private var answerText: String {
        if answer.isEmpty { return L("Keine Antwort") }
        if question.kind == .choice, let choice = Int(answer), let choices = question.choices, choices.indices.contains(choice) {
            return L("Deine Wahl: \(ReadableText.clean(choices[choice]))")
        }
        return answer
    }

    private func scoreColor(_ grade: ExamGrade) -> Color {
        if grade.failed { return .secondary }
        switch grade.score {
        case 4: return DS.Accent.emerald
        case 3: return tint
        case 2: return DS.Accent.amber
        default: return DS.Accent.rose
        }
    }
}

enum ExamPrompt {
    static func confirmSubmit(openCount: Int) -> Bool {
        let alert = NSAlert()
        alert.messageText = L("Klausur abgeben?")
        alert.informativeText = openCount == 1 ? L("1 Frage ist noch unbeantwortet.") : L("\(openCount) Fragen sind noch unbeantwortet.")
        alert.addButton(withTitle: L("Abgeben"))
        alert.addButton(withTitle: L("Weiter bearbeiten"))
        return ModalActivity.run({ alert.runModal() }) == .alertFirstButtonReturn
    }
}
