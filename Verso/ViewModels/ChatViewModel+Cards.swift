import Foundation
import AppKit
import UniformTypeIdentifiers
import os

// MARK: - Themen-Stapel, Lernrunde und freies Üben

/// Bereich einer Lernrunde oder Ansicht.
enum LearnScope: Hashable {
    case all
    case topic(UUID)
    case noTopic
}

/// Laufende Lernrunde. Liegt im ViewModel, damit sie erhalten bleibt, wenn man zwischendurch
/// „Nochmal erklären“ im Chat nutzt.
struct ReviewSession: Equatable {
    var scope: LearnScope
    /// Freies Üben: ändert keine Planung.
    var practice: Bool
    var queue: [UUID]
    var reviewed = 0
    var known = 0
    var again = 0
    var shownAt = Date()
    var isRevealed = false
}

/// Auswahl für „Frei üben“: Quelle und Kartenart.
struct PracticeOptions: Equatable {
    enum Source: Equatable {
        case currentChat
        case all
        case topics(Set<UUID?>)
        case chats(Set<UUID>)
    }
    var source: Source = .all
    var onlyMistakes = false
    /// nil = alle passenden Karten.
    var limit: Int? = 20
}

extension ChatViewModel {
    static let defaultNewCardsPerDay = 20

    // MARK: Laden und Umzug

    /// Lädt die Stapel; fehlt der Ordner, ziehen die Karten aus den Chats um (einmalig).
    func loadOrMigrateDecks() {
        reviewLog = ReviewLogStore.load()
        purgeExpiredCards()
        if let stored = DeckStore.loadAll() {
            cards = stored
            return
        }
        TopicMigration.backup(root: AppStorageLocation.root)
        let migrated = CardMigration.collect(active: sessions, archived: archivedSessions, trashed: trashedSessions)
        cards = migrated
        DeckStore.saveAll(migrated)
        // Fehlerprotokoll: Thema aus dem Chat nachtragen.
        let topicBySession = Dictionary((sessions + archivedSessions + trashedSessions).map { ($0.id, $0.topicId) },
                                        uniquingKeysWith: { first, _ in first })
        var changed = false
        for index in mistakes.indices where mistakes[index].topicId == nil {
            if let sessionId = mistakes[index].sessionId, let topic = topicBySession[sessionId] ?? nil {
                mistakes[index].topicId = topic
                changed = true
            }
        }
        if changed { MistakeStore.save(mistakes) }
        AppLog.persistence.notice("Karten-Umzug: \(migrated.count) Karten in Themen-Stapel übernommen")
    }

    // MARK: Abfragen

    func matches(_ card: Flashcard, _ scope: LearnScope) -> Bool {
        switch scope {
        case .all: return true
        case .noTopic: return card.topicId == nil || topic(id: card.topicId) == nil
        case .topic(let id): return card.topicId.map(topicFamily(id).contains) ?? false
        }
    }

    /// Suche in Vorder- und Rückseite, gleich im Kartenbrowser und in der Seitenleiste.
    static func matches(_ card: Flashcard, search: String) -> Bool {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return query.isEmpty || card.front.lowercased().contains(query) || card.back.lowercased().contains(query)
    }

    func cardSearchHits(_ search: String) -> Int {
        search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : cards.count { Self.matches($0, search: search) }
    }

    func showCards(matching search: String) {
        learnScope = .all
        cardBrowserSessionFilter = nil
        cardBrowserSearch = search
        navigate(to: .learn(.cards))
    }

    func cards(in scope: LearnScope) -> [Flashcard] { cards.filter { matches($0, scope) } }

    func newCardLimit(topicId: UUID?) -> Int {
        topic(id: topicId)?.newCardsPerDay ?? Self.defaultNewCardsPerDay
    }

    /// Heute schon eingeführte neue Karten je Thema (aus dem Protokoll).
    func newCardsIntroducedToday(now: Date = Date()) -> [UUID?: Int] {
        let start = Calendar.current.startOfDay(for: now)
        return Dictionary(grouping: reviewLog.filter { $0.wasNew && $0.date >= start }, by: \.topicId).mapValues(\.count)
    }

    /// Heute schon wiederholte (nicht neue) Karten je Thema.
    func reviewsDoneToday(now: Date = Date()) -> [UUID?: Int] {
        let start = Calendar.current.startOfDay(for: now)
        return Dictionary(grouping: reviewLog.filter { !$0.wasNew && $0.date >= start }, by: \.topicId)
            .mapValues { Set($0.map(\.cardId)).count }
    }

    /// Fällige Karten, die heute nur wegen des Tageslimits fehlen.
    func heldBackByLimit(_ scope: LearnScope, now: Date = Date()) -> Int {
        let due = withoutPausedTopics(cards(in: scope)).filter { !$0.suspended && $0.dueDate <= now }.count
        return max(0, due - studyQueue(scope, now: now).count)
    }

    /// Heutige Lernrunde: fällige Wiederholungen und neue Karten bis zum Tageslimit je Thema,
    /// Themen gemischt (Interleaving).
    func studyQueue(_ scope: LearnScope, now: Date = Date()) -> [Flashcard] {
        let introduced = newCardsIntroducedToday(now: now), done = reviewsDoneToday(now: now)
        return Self.studyQueue(cards: withoutPausedTopics(cards(in: scope)),
                               newLimit: { [self] in newCardLimit(topicId: $0) },
                               introducedToday: { introduced[$0] ?? 0 },
                               reviewLimit: { [self] in topic(id: $0)?.reviewsPerDay },
                               reviewedToday: { done[$0] ?? 0 },
                               now: now)
    }

    static func studyQueue(cards: [Flashcard], newLimit: (UUID?) -> Int, introducedToday: (UUID?) -> Int,
                           reviewLimit: (UUID?) -> Int? = { _ in nil }, reviewedToday: (UUID?) -> Int = { _ in 0 },
                           now: Date) -> [Flashcard] {
        let active = cards.filter { !$0.suspended && $0.dueDate <= now }
        let grouped = Dictionary(grouping: active, by: \.topicId)
        let keys = grouped.keys.sorted { ($0?.uuidString ?? "~") < ($1?.uuidString ?? "~") }
        let lists: [[Flashcard]] = keys.map { key in
            let group = grouped[key] ?? []
            let due = group.filter { !$0.isNew }.sorted { $0.dueDate < $1.dueDate }
            let reviews = reviewLimit(key).map { Array(due.prefix(max(0, $0 - reviewedToday(key)))) } ?? due
            let remaining = max(0, newLimit(key) - introducedToday(key))
            let fresh = group.filter(\.isNew)
                .sorted { ($0.createdAt ?? .distantPast, $0.front) < ($1.createdAt ?? .distantPast, $1.front) }
                .prefix(remaining)
            return reviews + fresh
        }
        return interleave(lists)
    }

    /// Reißverschluss über mehrere Listen: a1, b1, c1, a2, b2 …
    static func interleave<T>(_ lists: [[T]]) -> [T] {
        var result: [T] = []
        let longest = lists.map(\.count).max() ?? 0
        for index in 0..<longest {
            for list in lists where index < list.count { result.append(list[index]) }
        }
        return result
    }

    /// Bilder-Karten eines Chats (Obergrenze beim Erzeugen).
    func imageCardCount(in session: ChatSession) -> Int {
        cards.filter { $0.sourceSessionId == session.id && $0.imageID != nil }.count
    }

    func cardCount(in scope: LearnScope) -> Int { cards(in: scope).count }

    /// Neue Karten pro Tag, damit vor der Prüfung jede neue Karte mindestens zweimal drankommt.
    /// nil ohne Prüfungsdatum oder wenn das Limit reicht.
    func examSuggestion(for topic: Topic, now: Date = Date()) -> Int? {
        guard let days = topic.daysUntilExam(from: now), days > 0 else { return nil }
        let newCards = cards(in: .topic(topic.id)).filter { $0.isNew && !$0.suspended }.count
        guard newCards > 0 else { return nil }
        let needed = Int((Double(newCards) / Double(max(1, days - 2))).rounded(.up))
        return needed > topic.newCardsPerDay ? needed : nil
    }

    // MARK: Ändern

    /// Neue Karten in den Stapel des Themas (Standard: Thema des Quell-Chats).
    @discardableResult
    func addCards(_ new: [Flashcard], fromSession sessionId: UUID?, group: String?, topicId explicitTopic: UUID?? = nil) -> [UUID] {
        guard !new.isEmpty else { return [] }
        let session = sessionId.flatMap { id in (sessions + archivedSessions).first { $0.id == id } }
        let target: UUID? = explicitTopic ?? session?.topicId
        let prepared = new.map { card -> Flashcard in
            var copy = card
            copy.topicId = target
            copy.sourceSessionId = copy.sourceSessionId ?? sessionId
            copy.sourceTitle = copy.sourceTitle ?? session?.title
            copy.groupTitle = copy.groupTitle ?? group
            copy.createdAt = copy.createdAt ?? Date()
            if copy.kind == .basic, Cloze.isCloze(copy.front) { copy.kind = .cloze }
            return copy
        }
        cards.append(contentsOf: prepared)
        saveDecks([target])
        refreshFlashcardIndex()
        return prepared.map(\.id)
    }

    func updateCard(_ card: Flashcard) {
        guard let index = cards.firstIndex(where: { $0.id == card.id }) else { return }
        let old = cards[index]
        if let oldImage = old.imageID, card.imageID != oldImage { removeCardImage(oldImage) }
        var updated = card
        if updated.kind == .basic, Cloze.isCloze(updated.front) { updated.kind = .cloze }
        cards[index] = updated
        saveDecks([old.topicId, updated.topicId])
        refreshFlashcardIndex()
    }

    /// Löscht Karten in den Papierkorb; `permanently` nur für gerade erst angelegte („Rückgängig“).
    func deleteCards(_ ids: Set<UUID>, permanently: Bool = false, now: Date = Date()) {
        let removed = cards.filter { ids.contains($0.id) }
        guard !removed.isEmpty else { return }
        cards.removeAll { ids.contains($0.id) }
        if permanently {
            removed.compactMap(\.imageID).forEach(removeCardImage)
        } else {
            trashedCards.insert(contentsOf: removed.map { TrashedCard(card: $0, deletedAt: now) }, at: 0)
            CardTrashStore.save(trashedCards)
        }
        saveDecks(Set(removed.map(\.topicId)))
        refreshFlashcardIndex()
    }

    /// Holt Karten samt Lernstand zurück; gibt es ihr Thema nicht mehr, liegen sie unter „Ohne Thema“.
    func restoreTrashedCards(_ ids: Set<UUID>) {
        let restored = trashedCards.filter { ids.contains($0.id) }.map { entry -> Flashcard in
            var card = entry.card
            if topic(id: card.topicId) == nil { card.topicId = nil }
            return card
        }
        guard !restored.isEmpty else { return }
        trashedCards.removeAll { ids.contains($0.id) }
        cards.append(contentsOf: restored.filter { card in !cards.contains { $0.id == card.id } })
        // Erst der Stapel, dann der Papierkorb: Bei einem Abbruch ist die Karte doppelt statt weg.
        saveDecks(Set(restored.map(\.topicId)))
        CardTrashStore.save(trashedCards)
        refreshFlashcardIndex()
    }

    func deleteTrashedCardsPermanently(_ ids: Set<UUID>) {
        let removed = trashedCards.filter { ids.contains($0.id) }
        guard !removed.isEmpty else { return }
        trashedCards.removeAll { ids.contains($0.id) }
        removed.compactMap(\.card.imageID).forEach(removeCardImage)
        CardTrashStore.save(trashedCards)
    }

    func purgeExpiredCards(now: Date = Date()) {
        deleteTrashedCardsPermanently(Set(trashedCards.filter { $0.isExpired(now: now) }.map(\.id)))
    }

    // MARK: Karte aus dem Fehlerlog

    func hasCard(for entry: MistakeEntry) -> Bool {
        cards.contains { $0.front == entry.question && $0.topicId == entry.topicId }
    }

    /// Frage vorn, richtige Antwort mit Erklärung hinten; die Karte landet im Thema des Fehlers.
    @discardableResult
    func addCard(from entry: MistakeEntry) -> UUID? {
        guard !hasCard(for: entry) else { return nil }
        let back = [entry.correctAnswer, entry.explanation].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        return addCards([Flashcard(front: entry.question, back: back)], fromSession: entry.sessionId,
                        group: L("Aus Fehlern"), topicId: .some(entry.topicId)).first
    }

    func setSuspended(_ ids: Set<UUID>, _ suspended: Bool) {
        var touched = Set<UUID?>()
        for index in cards.indices where ids.contains(cards[index].id) {
            cards[index].suspended = suspended
            touched.insert(cards[index].topicId)
        }
        saveDecks(touched)
        refreshFlashcardIndex()
    }

    func moveCards(_ ids: Set<UUID>, toTopic topicId: UUID?) {
        var touched: Set<UUID?> = [topicId]
        for index in cards.indices where ids.contains(cards[index].id) {
            touched.insert(cards[index].topicId)
            cards[index].topicId = topicId
        }
        saveDecks(touched)
        refreshFlashcardIndex()
    }

    /// Ein Chat wechselt das Thema: seine Karten, die noch im alten Thema liegen, ziehen mit.
    func moveCardsOfSession(_ sessionId: UUID, from oldTopic: UUID?, to newTopic: UUID?) {
        guard oldTopic != newTopic else { return }
        let ids = Set(cards.filter { $0.sourceSessionId == sessionId && $0.topicId == oldTopic }.map(\.id))
        guard !ids.isEmpty else { return }
        moveCards(ids, toTopic: newTopic)
    }

    /// Schreibt die Stapel der genannten Themen.
    func saveDecks(_ topicIds: Set<UUID?>) {
        for topicId in topicIds {
            DeckStore.save(cards.filter { $0.topicId == topicId }, topicId: topicId)
        }
    }

    private func removeCardImage(_ id: UUID) {
        // Bilder von Karten sind immer eigene Kopien (siehe storeCardImage).
        ImageStore.shared.removeImage(for: id)
        try? FileManager.default.removeItem(at: AppStorageLocation.imageFile(id: id))
    }

    // MARK: Bewerten

    /// FSRS-Bewertung, Protokoll und Fehlerlog (vergessene, nicht neue Karten).
    func recordReview(cardId: UUID, rating: FlashcardRating, seconds: Double? = nil, now: Date = Date()) {
        guard let index = cards.firstIndex(where: { $0.id == cardId }) else { return }
        let before = cards[index]
        cards[index].applyReview(rating, now: now, scheduler: FSRS(desiredRetention: flashcardRetention),
                                 againDelayMinutes: flashcardAgainDelayMinutes)
        let entry = ReviewLogEntry(date: now, cardId: cardId, topicId: before.topicId, rating: rating.rawValue,
                                   wasNew: before.isNew, seconds: seconds.map { min($0, 300) })
        reviewLog.append(entry)
        ReviewLogStore.append(entry)
        if rating == .again, !before.isNew {
            recordMistake(MistakeEntry(kind: .flashcard, sessionId: before.sourceSessionId,
                                       subject: topic(id: before.topicId)?.name,
                                       question: before.kind == .cloze ? Cloze.prompt(before.front) : before.front,
                                       correctAnswer: before.kind == .cloze ? Cloze.answers(before.front).joined(separator: ", ") : before.back,
                                       flashcardId: before.id, topicId: before.topicId))
        }
        saveDecks([before.topicId])
        refreshFlashcardIndex()
    }

    // MARK: Lernrunde

    func startReview(_ scope: LearnScope, practice: Bool = false, options: PracticeOptions? = nil) {
        let queue: [Flashcard]
        if practice {
            var opts = options ?? PracticeOptions()
            if options == nil {
                switch scope {
                case .all: opts.source = .all
                case .noTopic: opts.source = .topics([nil])
                case .topic(let id): opts.source = .topics(Set(topicFamily(id).map { Optional($0) }))
                }
            }
            // „Alle“ lässt archivierte Themen aus; ein gezielt gewähltes Thema darf man weiter üben.
            queue = Self.practiceCards(from: opts.source == .all ? withoutPausedTopics(cards) : cards,
                                       options: opts, activeSessionId: activeSessionId)
        } else {
            queue = studyQueue(scope)
        }
        reviewSession = ReviewSession(scope: scope, practice: practice, queue: queue.map(\.id))
        if case .learn = route {} else { navigate(to: .learn(.today)) }
    }

    var currentReviewCard: Flashcard? {
        guard let id = reviewSession?.queue.first else { return nil }
        return cards.first { $0.id == id }
    }

    func revealCurrentCard() { reviewSession?.isRevealed = true }

    /// Lernrunde: Karte bewerten. „Nochmal“ bringt sie in dieser Runde später noch einmal.
    func gradeCurrentCard(_ rating: FlashcardRating) {
        guard var session = reviewSession, !session.practice, let id = session.queue.first else { return }
        recordReview(cardId: id, rating: rating, seconds: Date().timeIntervalSince(session.shownAt))
        session.queue.removeFirst()
        session.reviewed += 1
        if rating == .again {
            session.again += 1
            session.queue.append(id)
        }
        session.isRevealed = false
        session.shownAt = Date()
        reviewSession = session
    }

    /// Freies Üben: nur „Nochmal“ (kommt am Ende wieder) und „Gewusst“; ändert nichts an der Karte.
    func answerPracticeCard(known: Bool) {
        guard var session = reviewSession, session.practice, let id = session.queue.first else { return }
        session.queue.removeFirst()
        session.reviewed += 1
        if known { session.known += 1 } else { session.queue.append(id) }
        session.isRevealed = false
        session.shownAt = Date()
        reviewSession = session
    }

    func endReview() { reviewSession = nil }

    /// „Nochmal erklären“: neuer Chat im Thema der Karte mit der Karte als Auftrag. Die Lernrunde
    /// bleibt stehen und läuft an derselben Stelle weiter.
    func explainCardAgain(_ card: Flashcard) {
        let question = card.kind == .cloze ? Cloze.prompt(card.front) : card.front
        let answer = card.kind == .cloze ? Cloze.answer(card.front) + (card.back.isEmpty ? "" : "\n" + card.back) : card.back
        createNewChat(inTopic: card.topicId)
        sendMessage(text: """
            Erkläre mir diese Lernkarte noch einmal anders und ausführlicher – mit einem Beispiel und dem \
            Zusammenhang, warum die Antwort stimmt.

            Frage: \(question)
            Antwort: \(answer)
            """, displayText: L("Nochmal erklären: \(question)"))
    }

    /// Quell-Chat einer Karte öffnen (aktiv: im Chat, archiviert: im Archiv).
    func openSource(of card: Flashcard) {
        guard let id = card.sourceSessionId else { return }
        if sessions.contains(where: { $0.id == id }) {
            activeSessionId = id
            showChat()
        } else if let archived = archivedSessions.first(where: { $0.id == id }) {
            navigate(to: .archive(search: archived.title))
        }
    }

    func sourceExists(_ card: Flashcard) -> Bool {
        guard let id = card.sourceSessionId else { return false }
        return sessions.contains { $0.id == id } || archivedSessions.contains { $0.id == id }
    }

    // MARK: Erzeugen und Exportieren

    /// Karten aus einem ganzen Chat erzeugen (Kartenbrowser). Gibt eine Meldung zurück.
    func generateCards(fromSession sessionId: UUID, count: Int) async -> String {
        guard let session = (sessions + archivedSessions).first(where: { $0.id == sessionId }) else { return L("Chat nicht gefunden.") }
        let dialog = session.messages.filter { $0.role == "user" || $0.role == "assistant" }
        let context = Self.compactionTranscript(of: dialog, characterBudget: 120_000)
        return await generateCards(context: context, count: count, sessionId: sessionId, group: L("Aus dem Chat"))
    }

    /// Karten aus einem Dokument (Dokument-Badge → „Karten“) in den Stapel des aktiven Chats.
    func generateCardsFromDocument(_ text: String) {
        let sessionId = activeSessionId
        backgroundJobStatus = L("Erstelle Karteikarten …")
        Task {
            let message = await generateCards(context: String(text.prefix(12_000)), count: 10, sessionId: sessionId, group: L("Aus Dokument"))
            if backgroundJobStatus == L("Erstelle Karteikarten …") { backgroundJobStatus = nil }
            let created = cards.filter { $0.sourceSessionId == sessionId && $0.groupTitle == L("Aus Dokument") }
            flashcardNotice = FlashcardNotice(text: message, sessionId: sessionId, cardIds: created.suffix(10).map(\.id),
                                              isError: created.isEmpty)
        }
    }

    private func generateCards(context: String, count: Int, sessionId: UUID, group: String) async -> String {
        let generated = await generateFlashcards(
            instruction: "Erstelle \(count) Karteikarten, die die wichtigsten Inhalte des GESAMTEN Materials abdecken (auch frühe Abschnitte).",
            context: context)?.map(\.card)
        guard let generated else {
            return lastInvisiblePromptError.map { L("Karten konnten nicht erstellt werden – \($0)") }
                ?? L("Endpunkt nicht erreichbar – bitte erneut versuchen.")
        }
        guard !generated.isEmpty else { return L("Die Antwort enthielt keine gültigen Karten – bitte erneut versuchen.") }
        addCards(generated, fromSession: sessionId, group: group)
        return L("\(generated.count) Karten erzeugt.")
    }

    /// Anki-Export (Text) des Bereichs; fragt nach dem Speicherort. Gibt eine Meldung zurück.
    func exportAnki(_ scope: LearnScope) -> String? {
        let result = AnkiExporter.export(cards(in: scope), topics: topics, noTopicName: L("Ohne Thema"))
        guard result.exported > 0 else { return L("Keine Karten zum Exportieren.") }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Verso-Karten.txt"
        panel.allowedContentTypes = [.plainText]
        panel.level = .floating + 1
        guard ModalActivity.run({ panel.runModal() }) == .OK, let url = panel.url else { return nil }
        do {
            try result.text.write(to: url, atomically: true, encoding: .utf8)
            return result.skipped > 0
                ? L("\(result.exported) Karten exportiert, \(result.skipped) Bildkarten übersprungen.")
                : L("\(result.exported) Karten exportiert.")
        } catch {
            return L("Export fehlgeschlagen: \(UserFacingError.message(error))")
        }
    }

    /// Anki-Paket (.apkg) des Bereichs mit Bildern und Abdeckungen; fragt nach dem Speicherort.
    func exportAnkiPackage(_ scope: LearnScope) -> String? {
        let selected = cards(in: scope)
        guard !selected.isEmpty else { return L("Keine Karten zum Exportieren.") }
        let result: AnkiPackage.Result
        do {
            result = try AnkiPackage.build(selected, topics: topics, noTopicName: L("Ohne Thema"),
                                           imageData: { Self.cardImagePNG($0) })
        } catch {
            return L("Export fehlgeschlagen: \(UserFacingError.message(error))")
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Verso-Karten.apkg"
        panel.allowedContentTypes = [UTType(filenameExtension: "apkg") ?? .data]
        panel.level = .floating + 1
        guard ModalActivity.run({ panel.runModal() }) == .OK, let url = panel.url else { return nil }
        do {
            try result.data.write(to: url, options: .atomic)
            var message = result.media > 0
                ? L("\(result.notes) Karten mit \(result.media) Bildern exportiert.")
                : L("\(result.notes) Karten exportiert.")
            if result.missingImages > 0 { message += " " + L("\(result.missingImages) Bilder fehlten.") }
            return message
        } catch {
            return L("Export fehlgeschlagen: \(UserFacingError.message(error))")
        }
    }

    /// PNG eines Kartenbildes: Datei im Bilderordner, sonst aus dem Zwischenspeicher.
    static func cardImagePNG(_ id: UUID) -> Data? {
        if let data = try? Data(contentsOf: AppStorageLocation.imageFile(id: id)) { return data }
        guard let image = ImageStore.shared.getImage(for: id), let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }

    // MARK: Freies Üben

    /// Karten für eine freie Übungsrunde, gemischt. `activeSessionId` gilt für `.currentChat`.
    static func practiceCards(from cards: [Flashcard], options: PracticeOptions, activeSessionId: UUID?) -> [Flashcard] {
        var pool = cards.filter { card in
            guard !card.suspended else { return false }
            switch options.source {
            case .currentChat: return card.sourceSessionId == activeSessionId
            case .all: return true
            case .topics(let topics): return topics.contains(card.topicId)
            case .chats(let ids): return card.sourceSessionId.map(ids.contains) ?? false
            }
        }
        if options.onlyMistakes { pool = pool.filter { $0.lapses > 0 } }
        pool.shuffle()
        if let limit = options.limit { pool = Array(pool.prefix(limit)) }
        return pool
    }
}
