import SwiftUI

// MARK: - Lernrunde mit Papier-Karte

struct ReviewSessionView: View {
    @ObservedObject var viewModel: ChatViewModel
    /// Karten anhören: Vorderseite vorlesen, Pause, umdrehen, Rückseite vorlesen.
    @State private var listening = false

    var body: some View {
        if let session = viewModel.reviewSession {
            VStack(spacing: DS.Space.l) {
                topBar(session)
                if let card = viewModel.currentReviewCard {
                    PaperCard(card: card, isRevealed: session.isRevealed,
                              tint: viewModel.topic(id: card.topicId)?.color.color ?? DS.Ink.accent,
                              reduceMotion: viewModel.appearance.motion == .reduced)
                        .onTapGesture { reveal() }
                        .id(card.id)
                        .task(id: "\(card.id)-\(listening)") { await listen(to: card) }
                    if session.isRevealed {
                        if session.practice { practiceBar } else { GradeBar(viewModel: viewModel, card: card) }
                        actions(card)
                    } else {
                        Button { reveal() } label: {
                            Text(L("Umdrehen")).uiFont(size: 13, weight: .semibold, design: .rounded)
                                .frame(maxWidth: 360).padding(.vertical, 9)
                        }
                        .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
                        .keyboardShortcut(.space, modifiers: [])
                    }
                    Text(session.practice ? L("Leertaste: umdrehen · 1: Nochmal · 2: Gewusst")
                                          : L("Leertaste: umdrehen · 1–4: bewerten · E: nochmal erklären"))
                        .uiFont(.caption2).foregroundStyle(.tertiary)
                } else {
                    finished(session)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Space.xl)
            .padding(.top, DS.Space.s)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func topBar(_ session: ReviewSession) -> some View {
        let remaining = session.queue.count
        let total = session.reviewed + remaining
        return HStack(spacing: DS.Space.s) {
            if let card = viewModel.currentReviewCard {
                let topic = viewModel.topic(id: card.topicId)
                TopicDot(color: topic?.color.color ?? NoTopicStyle.color, hollow: topic == nil)
                Text(topic?.name ?? L("Ohne Thema")).foregroundStyle(.secondary)
            }
            if session.practice {
                Text(L("· Frei üben, ändert keine Planung")).foregroundStyle(.tertiary)
            }
            Spacer()
            if viewModel.readAloudEnabled, remaining > 0 {
                Button { listening.toggle() } label: {
                    Label(listening ? L("Anhören aus") : L("Anhören"), systemImage: listening ? "headphones.circle.fill" : "headphones")
                }
                .buttonStyle(.plain)
                .foregroundStyle(listening ? DS.Ink.accent : Color.secondary)
                .help(L("Karten freihändig: Frage vorlesen, Pause, Antwort vorlesen, dann mit 1–4 bewerten"))
            }
            if remaining > 0 {
                Text(L("\(min(session.reviewed + 1, total)) von \(total)")).foregroundStyle(.secondary)
                ProgressView(value: Double(session.reviewed), total: Double(max(1, total)))
                    .frame(width: 120)
            }
            Button { viewModel.endReview() } label: {
                Image(systemName: "xmark").uiFont(size: 11, weight: .bold).frame(width: 26, height: 26)
                    .background(Circle().fill(DS.Surface.chip))
            }
            .buttonStyle(.plain)
            .help(L("Lernrunde beenden"))
            .accessibilityLabel(L("Lernrunde beenden"))
        }
        .uiFont(size: 12, design: .rounded)
        .frame(maxWidth: 640)
    }

    private var practiceBar: some View {
        HStack(spacing: DS.Space.s) {
            gradeButton(L("Nochmal"), detail: L("kommt wieder"), tint: DS.Accent.rose, key: "1") { viewModel.answerPracticeCard(known: false) }
            gradeButton(L("Gewusst"), detail: "", tint: DS.Accent.emerald, key: "2") { viewModel.answerPracticeCard(known: true) }
        }
        .frame(maxWidth: 640)
    }

    /// In schmalen Fenstern zwei Zeilen statt zerrissener Wörter.
    private func actions(_ card: Flashcard) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Space.m) { explainActions(card); cardActions(card) }
            VStack(spacing: DS.Space.s) {
                HStack(spacing: DS.Space.m) { explainActions(card) }
                HStack(spacing: DS.Space.m) { cardActions(card) }
            }
        }
        .buttonStyle(.plain)
        .lineLimit(1)
        .fixedSize(horizontal: false, vertical: true)
        .uiFont(size: 12, design: .rounded)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func explainActions(_ card: Flashcard) -> some View {
        Button { viewModel.explainCardAgain(card) } label: { Label(L("Nochmal erklären"), systemImage: "bubble.left.and.text.bubble.right") }
            .keyboardShortcut("e", modifiers: [])
        Button { viewModel.startExplainBack(term: card.kind == .cloze ? Cloze.answer(card.front) : card.front, topicId: card.topicId) } label: { Label(L("Erklär's mir zurück"), systemImage: "graduationcap") }
            .help(L("Du erklärst, Verso sagt dir, was fehlt. Die Lernrunde wartet solange."))
    }

    @ViewBuilder
    private func cardActions(_ card: Flashcard) -> some View {
        Button { viewModel.openSource(of: card) } label: { Label(L("Quelle öffnen"), systemImage: "text.bubble") }
            .disabled(!viewModel.sourceExists(card))
            .help(viewModel.sourceExists(card) ? L("Chat öffnen, aus dem die Karte stammt") : L("Der Quell-Chat wurde gelöscht"))
        Button { viewModel.overlay = .cardEditor(cardId: card.id, topicId: card.topicId) } label: { Label(L("Bearbeiten"), systemImage: "pencil") }
        Button {
            viewModel.setSuspended([card.id], true)
            if viewModel.reviewSession?.practice == true { viewModel.answerPracticeCard(known: true) }
            else { viewModel.reviewSession?.queue.removeFirst(); viewModel.reviewSession?.isRevealed = false }
        } label: { Label(L("Pausieren"), systemImage: "pause.circle") }
            .help(L("Karte aus der Wiederholung nehmen (im Kartenbrowser wieder aufnehmbar)"))
    }

    private func finished(_ session: ReviewSession) -> some View {
        VStack(spacing: DS.Space.m) {
            Image(systemName: "checkmark.seal").uiFont(size: 38, weight: .light).foregroundStyle(DS.Ink.accent)
            Text(session.practice ? L("Runde beendet – \(session.known) gewusst") : L("Geschafft – \(session.reviewed) Bewertungen"))
                .uiFont(size: 17, weight: .semibold, design: .rounded)
            if !session.practice, session.again > 0 {
                Text(L("\(session.again)× „Nochmal“ – diese Karten kommen bald wieder.")).uiFont(.callout).foregroundStyle(.secondary)
            }
            if let next = viewModel.flashcardDueDates.filter({ $0 > Date() }).min() {
                Text(L("Nächste Karte fällig ") + next.formatted(.relative(presentation: .named).locale(Loc.locale)) + ".")
                    .uiFont(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: DS.Space.s) {
                if !viewModel.openMistakes.isEmpty {
                    Button(L("Fehler üben")) { viewModel.endReview(); viewModel.startMistakeTraining() }
                        .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.rose))
                }
                Button(L("Fertig")) { viewModel.endReview() }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .layoutPriority(1)   // mittig statt vom Spacer darunter nach oben oder unten gedrückt
    }

    /// Freihändig: Vorderseite, Pause, Rückseite. Bewertet wird weiter per Taste.
    private func listen(to card: Flashcard) async {
        guard listening, viewModel.readAloudEnabled, viewModel.reviewSession?.isRevealed == false else { return }
        let controller = ReadAloudController.shared
        viewModel.applyReadAloudSettings()
        let front = card.kind == .cloze ? Cloze.prompt(card.front).replacingOccurrences(of: #"\[[^\]]*\]"#, with: "…", options: .regularExpression)
                                        : card.front
        let back = card.kind == .cloze ? Cloze.answer(card.front) + (card.back.isEmpty ? "" : ". " + card.back) : card.back
        await withTaskCancellationHandler {
            do {
                try await controller.speakAndWait(front)
                try await Task.sleep(nanoseconds: UInt64(viewModel.readAloudSettings.cardPauseSeconds * 1_000_000_000))
                guard !Task.isCancelled, viewModel.currentReviewCard?.id == card.id else { return }
                reveal()
                try await controller.speakAndWait(back)
            } catch {
                if !(error is CancellationError) {
                    controller.errorMessage = (error as? LocalizedError)?.errorDescription
                    listening = false
                }
            }
        } onCancel: {
            Task { @MainActor in controller.stopSpeaking() }
        }
    }

    private func reveal() {
        guard viewModel.reviewSession?.isRevealed == false else { return }
        viewModel.revealCurrentCard()
    }

    fileprivate func gradeButton(_ title: String, detail: String, tint: Color, key: Character, action: @escaping () -> Void) -> some View {
        GradeButton(title: title, detail: detail, tint: tint, key: key, action: action)
    }
}

/// Bewertung „Nochmal · Schwer · Gut · Leicht“ mit nächstem Termin und Tasten 1–4.
struct GradeBar: View {
    @ObservedObject var viewModel: ChatViewModel
    let card: Flashcard

    var body: some View {
        HStack(spacing: DS.Space.s) {
            ForEach(FlashcardRating.allCases) { rating in
                GradeButton(title: rating.label, detail: preview(rating), tint: color(rating),
                            key: Character(String(rating.grade))) { viewModel.gradeCurrentCard(rating) }
            }
        }
        .frame(maxWidth: 640)
        .transition(.opacity)
    }

    private func preview(_ rating: FlashcardRating) -> String {
        var copy = card
        copy.applyReview(rating, scheduler: FSRS(desiredRetention: viewModel.flashcardRetention),
                         againDelayMinutes: viewModel.flashcardAgainDelayMinutes)
        let seconds = copy.dueDate.timeIntervalSinceNow
        if seconds < 3600 { return L("\(max(1, Int(seconds / 60))) min") }
        let days = Int((seconds / 86_400).rounded())
        if days < 31 { return L("\(max(1, days)) T") }
        if days < 365 { return L("\(days / 30) Mon") }
        return String(format: L("%.1f J"), locale: Loc.locale, Double(days) / 365)
    }

    private func color(_ rating: FlashcardRating) -> Color {
        switch rating {
        case .again: DS.Accent.rose
        case .hard: DS.Accent.amber
        case .good: DS.Accent.emerald
        case .easy: DS.Accent.blue
        }
    }
}

private struct GradeButton: View {
    let title: String
    let detail: String
    let tint: Color
    let key: Character
    let action: () -> Void
    @Environment(\.uiScale) private var scale

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(title).uiFont(size: 13, weight: .semibold, design: .rounded)
                if !detail.isEmpty { Text(detail).uiFont(size: 10.5, design: .rounded).opacity(0.75) }
            }
            // Gleich hoch, auch wenn nur einer eine zweite Zeile hat.
            .frame(maxWidth: .infinity, minHeight: 30 * max(1, scale))
            .padding(.vertical, 7)
            .foregroundStyle(tint)
            .background(RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous).fill(tint.opacity(0.13)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(KeyEquivalent(key), modifiers: [])
        .help(L("\(title) (Taste \(String(key)))"))
    }
}

/// Lernkarte als Blatt: Umdrehen zeigt die Rückseite (*verso*). Bei reduzierter Bewegung blendet sie über.
struct PaperCard: View {
    let card: Flashcard
    let isRevealed: Bool
    var tint: Color = DS.Ink.accent
    var reduceMotion = false
    /// Klein für die Übersicht in der Menüleiste.
    var isCompact = false

    private var frontSize: CGFloat { isCompact ? 14.5 : 22 }
    private var backSize: CGFloat { isCompact ? 13 : 17 }

    var body: some View {
        ZStack {
            face(revealed: false)
                .opacity(isRevealed ? 0 : 1)
            face(revealed: true)
                .rotation3DEffect(.degrees(reduceMotion ? 0 : 180), axis: (x: 0, y: 1, z: 0))
                .opacity(isRevealed ? 1 : 0)
        }
        .rotation3DEffect(.degrees(reduceMotion ? 0 : (isRevealed ? 180 : 0)), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .easeInOut(duration: 0.45), value: isRevealed)
        // Beide Seiten gleich hoch: Beim Umdrehen springt nichts.
        .fixedSize(horizontal: false, vertical: isCompact)
        .frame(maxWidth: 600)
        .accessibilityElement(children: .combine)
    }

    private func face(revealed: Bool) -> some View {
        VStack(spacing: DS.Space.m) {
            if let imageID = card.imageID {
                if let rect = card.occlusion, rect.count == 4 {
                    OcclusionImageView(imageID: imageID, rect: rect, isRevealed: revealed).frame(maxHeight: 240)
                } else {
                    CardImageView(imageID: imageID).frame(maxHeight: 220)
                }
            }
            Text(ReadableText.rich(card.kind == .cloze ? (revealed ? Cloze.answer(card.front) : Cloze.prompt(card.front)) : card.front, size: revealed ? backSize : frontSize, weight: .semibold))
                .uiFont(size: revealed ? backSize : frontSize, weight: .semibold, design: .rounded)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if revealed, !(card.kind == .cloze && card.back.isEmpty) {
                Rectangle().fill(tint.opacity(0.35)).frame(width: 60, height: 2)
                Text(ReadableText.rich(card.back, size: backSize))
                    .uiFont(size: backSize, design: .rounded)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .textSelection(.enabled)
        .padding(isCompact ? DS.Space.l : DS.Space.xxl)
        .frame(maxWidth: .infinity, minHeight: isCompact ? 120 : 260, maxHeight: isCompact ? .infinity : nil)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.sheet, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor).opacity(0.92))
        )
        .overlay(alignment: .top) {
            UnevenRoundedRectangle(topLeadingRadius: DS.Radius.sheet, topTrailingRadius: DS.Radius.sheet, style: .continuous)
                .fill(tint.opacity(0.7))
                .frame(height: 4)
        }
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.sheet, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: isCompact ? 5 : 14, y: isCompact ? 2 : 6)
        .contentShape(Rectangle())
    }
}

/// Lernrunde in der Übersicht: Karte, umdrehen, bewerten. Dieselbe Runde wie im Hauptfenster.
struct CompactReview: View {
    @ObservedObject var viewModel: ChatViewModel
    var openMain: () -> Void = {}

    var body: some View {
        if let session = viewModel.reviewSession {
            VStack(spacing: DS.Space.m) {
                HStack(spacing: DS.Space.s) {
                    let total = session.reviewed + session.queue.count
                    Text(session.queue.isEmpty ? L("Lernrunde") : L("\(min(session.reviewed + 1, total)) von \(total)"))
                        .uiFont(size: 12, weight: .semibold, design: .rounded).foregroundStyle(.secondary).monospacedDigit()
                    ProgressView(value: Double(session.reviewed), total: Double(max(1, total)))
                    button("arrow.up.left.and.arrow.down.right", L("Im Hauptfenster öffnen"), openMain)
                    button("xmark", L("Lernrunde beenden")) { viewModel.endReview() }
                }
                if let card = viewModel.currentReviewCard {
                    let paper = PaperCard(card: card, isRevealed: session.isRevealed,
                                          tint: viewModel.topic(id: card.topicId)?.color.color ?? DS.Ink.accent,
                                          reduceMotion: true, isCompact: true)
                        .onTapGesture { reveal() }
                        .id(card.id)
                        .padding(4)
                    // Kurze Karten nehmen nur ihren Platz ein, lange lassen sich scrollen.
                    AtMost(height: 300) { ScrollView { paper }.scrollBounceBehavior(.basedOnSize) }
                    if session.isRevealed, !session.practice {
                        GradeBar(viewModel: viewModel, card: card)
                    } else if session.isRevealed {
                        Button(L("Weiter")) { viewModel.answerPracticeCard(known: true) }
                            .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true)).keyboardShortcut(.space, modifiers: [])
                    } else {
                        Button { reveal() } label: { Text(L("Umdrehen")).frame(maxWidth: .infinity) }
                            .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
                            .keyboardShortcut(.space, modifiers: [])
                    }
                } else {
                    VStack(spacing: DS.Space.s) {
                        Image(systemName: "checkmark.seal").uiFont(size: 28, weight: .light).foregroundStyle(DS.Ink.accent)
                        Text(L("Geschafft – \(session.reviewed) Bewertungen")).uiFont(size: 14, weight: .semibold, design: .rounded)
                        Button(L("Fertig")) { viewModel.endReview() }
                            .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true)).keyboardShortcut(.defaultAction)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, DS.Space.l)
                }
            }
        }
    }

    private func reveal() { if viewModel.reviewSession?.isRevealed == false { viewModel.revealCurrentCard() } }

    private func button(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).uiFont(size: 11, weight: .semibold).frame(width: 22, height: 22).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(.secondary).help(help).accessibilityLabel(help)
    }
}

/// So hoch wie der Inhalt, höchstens `height`. (`frame(maxHeight:)` nimmt sich sonst immer alles.)
struct AtMost: Layout {
    var height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let ideal = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width, height: min(ideal.height, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
