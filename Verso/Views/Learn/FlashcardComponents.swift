import SwiftUI

// MARK: - Bausteine für Karten

/// Auswahl-Chip im Stil der Tab-Leiste (statt AppKit-Segmented-Control).
struct ChoiceChip: View {
    let title: String
    var icon: String? = nil
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon).uiFont(size: 10.5, weight: .semibold) }
                Text(title).uiFont(size: 12, weight: isSelected ? .semibold : .medium, design: .rounded)
            }
            .foregroundStyle(isSelected ? DS.Ink.accent : .secondary)
            .padding(.horizontal, DS.Space.m)
            .padding(.vertical, 5)
            .background(Capsule().fill(isSelected ? DS.Surface.selection : DS.Surface.chip))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}



/// Vorder-/Rückseite einer Karte; bei Abdeckkarten das Bild mit verdecktem oder markiertem Bereich.
struct FlashcardFace: View {
    let card: Flashcard
    let isRevealed: Bool

    var body: some View {
        VStack(spacing: DS.Space.m) {
            if let imageID = card.imageID {
                if let rect = card.occlusion, rect.count == 4 {
                    OcclusionImageView(imageID: imageID, rect: rect, isRevealed: isRevealed)
                        .frame(maxHeight: 260)
                } else {
                    CardImageView(imageID: imageID)
                        .frame(maxHeight: 240)
                }
            }
            Text(ReadableText.rich(card.kind == .cloze ? (isRevealed ? Cloze.answer(card.front) : Cloze.prompt(card.front)) : card.front, size: 16, weight: .semibold))
                .uiFont(size: 16, weight: .semibold, design: .rounded)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if isRevealed, !(card.kind == .cloze && card.back.isEmpty) {
                Divider().opacity(0.5)
                Text(ReadableText.rich(card.back, size: 14.5))
                    .uiFont(size: 14.5, design: .rounded)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .textSelection(.enabled)
        .padding(DS.Space.xl)
        .frame(maxWidth: .infinity, minHeight: 200)
        .glassSurface(cornerRadius: DS.Radius.extraLarge, elevated: true)
        .contentShape(Rectangle())
    }
}

/// Bild einer Bildkarte (steht auf der Vorderseite).
struct CardImageView: View {
    let imageID: UUID
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(image.size, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous))
                    .accessibilityLabel(L("Bild zur Karte"))
            } else {
                RoundedRectangle(cornerRadius: DS.Radius.medium).fill(DS.Surface.chip).frame(height: 120)
            }
        }
        .task(id: imageID) {
            image = await ImageStore.shared.loadFromDisk(for: imageID)
        }
    }
}

/// Bild einer Abdeckkarte: der gefragte Bereich ist verdeckt bzw. nach dem Aufdecken markiert.
struct OcclusionImageView: View {
    let imageID: UUID
    let rect: [Double]
    let isRevealed: Bool
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(image.size, contentMode: .fit)
                    .overlay {
                        GeometryReader { geo in
                            let frame = CGRect(x: rect[0] * geo.size.width, y: rect[1] * geo.size.height,
                                               width: rect[2] * geo.size.width, height: rect[3] * geo.size.height)
                            RoundedRectangle(cornerRadius: 4)
                                .fill(isRevealed ? Color.clear : DS.Accent.brand)
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(DS.Accent.brand, lineWidth: 2))
                                .overlay { if !isRevealed { Text("?").uiFont(.headline).foregroundStyle(.white) } }
                                .frame(width: frame.width, height: frame.height)
                                .position(x: frame.midX, y: frame.midY)
                        }
                    }
            } else {
                RoundedRectangle(cornerRadius: DS.Radius.medium).fill(DS.Surface.chip).frame(height: 120)
            }
        }
        .task(id: imageID) {
            image = ImageStore.shared.getImage(for: imageID) ?? NSImage(contentsOf: AppStorageLocation.imageFile(id: imageID))
        }
    }
}

/// Karte anlegen oder bearbeiten (Overlay im Fenster). Lückentext: `{{c1::Antwort}}` in der
/// Vorderseite, die Rückseite ist dann optionaler Zusatz.
struct FlashcardEditor: View {
    @ObservedObject var viewModel: ChatViewModel
    @State var card: Flashcard
    let isNew: Bool
    @Environment(\.closeOverlay) private var closeOverlay

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text(isNew ? L("Neue Karte") : L("Karte bearbeiten")).uiFont(.headline)
            // Große Schrift: Thema und Kartenart untereinander.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Space.m) {
                    topicPicker
                    Spacer(minLength: 0)
                    kindPicker.fixedSize()
                }
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    topicPicker
                    kindPicker
                }
            }
            if let imageID = card.imageID, card.occlusion == nil {
                HStack(alignment: .top, spacing: DS.Space.s) {
                    CardImageView(imageID: imageID).frame(maxHeight: 120)
                    Button(L("Bild entfernen")) { card.imageID = nil }
                        .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.rose))
                }
            }
            Text(card.kind == .cloze ? L("Text mit Lücken – z. B. Die {{c1::Hexokinase}} phosphoryliert Glucose.") : L("Vorderseite"))
                .uiFont(.caption).foregroundStyle(.secondary)
            TextEditor(text: $card.front).uiFont(.body).frame(height: 70).scrollContentBackground(.hidden)
                .padding(6).background(RoundedRectangle(cornerRadius: DS.Radius.small).fill(DS.Surface.control))
            if card.kind == .cloze, !card.front.isEmpty {
                Text(Cloze.isCloze(card.front) ? L("Vorschau: \(Cloze.prompt(card.front))") : L("Noch keine Lücke – markiere sie mit {{c1::…}}."))
                    .uiFont(.caption).foregroundStyle(Cloze.isCloze(card.front) ? Color.secondary : DS.Accent.rose)
            }
            Text(card.kind == .cloze ? L("Zusatz (optional)") : L("Rückseite")).uiFont(.caption).foregroundStyle(.secondary)
            TextEditor(text: $card.back).uiFont(.body).frame(height: 90).scrollContentBackground(.hidden)
                .padding(6).background(RoundedRectangle(cornerRadius: DS.Radius.small).fill(DS.Surface.control))
            HStack {
                Spacer()
                Button(L("Abbrechen")) { closeOverlay?() }.buttonStyle(SoftActionButtonStyle(tint: DS.Ink.primary)).keyboardShortcut(.cancelAction)
                Button(L("Sichern")) { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
                    .disabled(!isValid)
            }
        }
        .padding(DS.Space.l)
        .frame(maxWidth: 500)
    }

    private var topicPicker: some View {
        HStack(spacing: DS.Space.s) {
            Text(L("Thema")).uiFont(.body)
            SettingsPicker(options: topicChoices, selection: $card.topicId, label: { id in
                guard let topic = viewModel.topic(id: id) else { return L("Ohne Thema") }
                return topic.parentId == nil ? topic.name : "– " + topic.name
            }, width: 170)
        }
    }

    /// Themen, jeweils gefolgt von ihren Unterthemen.
    private var topicChoices: [UUID?] {
        [nil] + viewModel.rootTopics.flatMap { topic in [topic.id] + viewModel.subtopics(of: topic.id).map(\.id) }
    }

    private var kindPicker: some View {
        PillPicker(options: FlashcardKind.allCases, selection: $card.kind,
                   label: { $0 == .basic ? L("Frage und Antwort") : L("Lückentext") }, compact: true)
    }

    private var isValid: Bool {
        let front = card.front.trimmingCharacters(in: .whitespacesAndNewlines)
        if card.kind == .cloze { return Cloze.isCloze(front) }
        return !front.isEmpty && !card.back.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func save() {
        guard isValid else { return }
        card.front = card.front.trimmingCharacters(in: .whitespacesAndNewlines)
        card.back = card.back.trimmingCharacters(in: .whitespacesAndNewlines)
        if isNew {
            viewModel.addCards([card], fromSession: nil, group: L("Eigene Karten"), topicId: .some(card.topicId))
        } else {
            viewModel.updateCard(card)
        }
        closeOverlay?()
    }
}

// MARK: - Fehlerlog

struct MistakeLogView: View {
    @ObservedObject var viewModel: ChatViewModel
    var scope: LearnScope = .all
    let onStartTraining: () -> Void
    @State private var showResolved = false

    private var entries: [MistakeEntry] {
        viewModel.mistakes.filter { (showResolved || !$0.isResolved) && inScope($0) }
    }

    private func inScope(_ entry: MistakeEntry) -> Bool {
        switch scope {
        case .all: return true
        case .noTopic: return entry.topicId == nil
        case .topic(let id): return entry.topicId.map(viewModel.topicFamily(id).contains) ?? false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            FlowRow(spacing: DS.Space.m) {
                Button {
                    viewModel.startMistakeTraining()
                    onStartTraining()
                } label: {
                    Label(L("Training aus Fehlern (\(viewModel.openMistakes.count))"), systemImage: "figure.strengthtraining.traditional")
                }
                .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
                .disabled(viewModel.openMistakes.isEmpty)
                .help(L("Startet einen neuen Chat, der genau diese Fehler mit abgewandelten Quizfragen übt"))
                Toggle(L("Erledigte zeigen"), isOn: $showResolved).toggleStyle(.switch).smallControl().uiFont(.caption)
                Button(L("Erledigte entfernen")) { viewModel.removeResolvedMistakes() }
                    .buttonStyle(.plain).uiFont(.caption).foregroundStyle(.secondary)
                    .disabled(!viewModel.mistakes.contains(where: \.isResolved))
            }
            if entries.isEmpty {
                Spacer()
                VStack(spacing: DS.Space.s) {
                    Image(systemName: "checkmark.circle").uiFont(size: 30, weight: .light).foregroundStyle(DS.Ink.accent)
                    Text(L("Keine offenen Fehler")).uiFont(.callout).foregroundStyle(.secondary)
                    Text(L("Falsche Quizantworten und mit „Nochmal“ bewertete Karten landen automatisch hier."))
                        .uiFont(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DS.Space.s) {
                        ForEach(entries) { entry in row(entry) }
                    }
                }
            }
        }
        .padding(.vertical, DS.Space.l)
    }

    private func row(_ entry: MistakeEntry) -> some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            Image(systemName: entry.kind == .quiz ? "questionmark.bubble" : (entry.kind == .exam ? "doc.text.magnifyingglass" : "rectangle.on.rectangle.angled"))
                .foregroundStyle(entry.isResolved ? Color.secondary : DS.Accent.rose)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(ReadableText.rich(entry.question, size: 13, weight: .semibold)).uiFont(size: 13, weight: .semibold, design: .rounded)
                if let given = entry.givenAnswer { Text(L("Deine Antwort: \(ReadableText.clean(given))")).uiFont(.caption).foregroundStyle(DS.Accent.rose) }
                if let correct = entry.correctAnswer { Text(L("Richtig: \(ReadableText.clean(correct))")).uiFont(.caption).foregroundStyle(.secondary) }
                HStack(spacing: DS.Space.s) {
                    Text(entry.date.formatted(.dateTime.day().month(.abbreviated).locale(Loc.locale)))
                    if let subject = entry.subject { Text(subject) }
                    if entry.count > 1 { Text("\(entry.count)×") }
                }
                .uiFont(.caption2).foregroundStyle(.tertiary)
            }
            .strikethrough(entry.isResolved)
            .textSelection(.enabled)
            Spacer(minLength: 0)
            if entry.kind != .flashcard {
                Button { viewModel.addCard(from: entry) } label: { Image(systemName: "rectangle.stack.badge.plus") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .disabled(viewModel.hasCard(for: entry))
                    .help(viewModel.hasCard(for: entry) ? L("Karte ist schon da") : L("Als Karte merken"))
                    .accessibilityLabel(L("Als Karte merken"))
            }
            Button { viewModel.setMistakeResolved(entry.id, resolved: !entry.isResolved) } label: {
                Image(systemName: entry.isResolved ? "arrow.uturn.backward" : "checkmark")
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .help(entry.isResolved ? L("Wieder öffnen") : L("Als erledigt markieren"))
            .accessibilityLabel(entry.isResolved ? L("Wieder öffnen") : L("Als erledigt markieren"))
            Button { viewModel.deleteMistake(entry.id) } label: { Image(systemName: "trash") }
                .buttonStyle(.plain).foregroundStyle(.secondary).help(L("Löschen")).accessibilityLabel(L("Eintrag löschen"))
        }
        .padding(DS.Space.m)
        .background(RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous).fill(DS.Surface.chip))
        .opacity(entry.isResolved ? 0.6 : 1)
    }
}
