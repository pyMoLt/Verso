import Foundation
import CryptoKit
import SQLite3

/// Anki-Paket (`.apkg`) mit Bildern: ein ZIP mit `collection.anki2` (SQLite, Schema 11, wie es Anki
/// seit 2.1 importiert), der Datei `media` (JSON: Nummer → Dateiname) und den Bildern unter ihrer
/// Nummer. Ohne Abhängigkeit: SQLite aus dem System, ZIP über `ZipArchive`.
///
/// - Stapel `Verso::Thema::Unterthema` (wie der Text-Export), Schlagwörter `verso` + Themen.
/// - Notiztypen „Verso Basic“, „Verso Cloze“ und „Verso Bild“ (Bild mit optionaler Abdeckung als
///   CSS-Rechteck über dem Bild, aufgedeckt auf der Rückseite).
/// - GUID = Karten-ID: Ein erneuter Import aktualisiert die Notizen, statt sie zu verdoppeln.
/// - Karten kommen als neue Karten an (Ankis eigene Planung beginnt von vorn).
enum AnkiPackage {
    struct Result: Equatable {
        var data: Data
        var notes: Int
        var cards: Int
        var media: Int
        var missingImages: Int
    }

    enum PackageError: LocalizedError {
        case database(String)

        var errorDescription: String? {
            switch self {
            case .database(let message): return L("Anki-Paket konnte nicht erstellt werden: \(message)")
            }
        }
    }

    static let basicModelId: Int64 = 1_734_900_000_001
    static let clozeModelId: Int64 = 1_734_900_000_002
    static let imageModelId: Int64 = 1_734_900_000_003

    /// Baut das Paket. `imageData` liefert die PNG-Daten eines Kartenbildes (nil = fehlt).
    static func build(_ cards: [Flashcard], topics: [Topic], noTopicName: String,
                      imageData: (UUID) -> Data?, now: Date = Date()) throws -> Result {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("verso-apkg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let databaseURL = folder.appendingPathComponent("collection.anki2")

        let byId = Dictionary(uniqueKeysWithValues: topics.map { ($0.id, $0) })
        var deckIds: [String: Int64] = [:]
        var media: [(name: String, data: Data)] = []
        var mediaIndex: [UUID: String] = [:]
        var missingImages = 0
        var notes: [Note] = []

        for card in cards {
            let deck = AnkiExporter.deckName(for: card.topicId, topics: byId, noTopicName: noTopicName)
            let deckId = deckIds[deck] ?? stableId(deck)
            deckIds[deck] = deckId
            let tags = ["verso"] + tagNames(for: card.topicId, topics: byId)
            if let imageID = card.imageID {
                var imageHTML = ""
                if let name = mediaIndex[imageID] {
                    imageHTML = "<img src=\"\(name)\">"
                } else if let data = imageData(imageID) {
                    let name = "verso-\(imageID.uuidString.lowercased()).png"
                    media.append((name, data))
                    mediaIndex[imageID] = name
                    imageHTML = "<img src=\"\(name)\">"
                } else {
                    missingImages += 1
                }
                notes.append(Note(card: card, modelId: imageModelId, deckId: deckId, tags: tags,
                                  fields: [AnkiExporter.field(card.front), AnkiExporter.field(card.back),
                                           imageHTML, maskStyle(card.occlusion)],
                                  cardOrdinals: [0]))
            } else if card.kind == .cloze {
                let numbers = clozeNumbers(card.front)
                notes.append(Note(card: card, modelId: clozeModelId, deckId: deckId, tags: tags,
                                  fields: [AnkiExporter.field(card.front), AnkiExporter.field(card.back)],
                                  cardOrdinals: numbers.isEmpty ? [0] : numbers.map { $0 - 1 }))
            } else {
                notes.append(Note(card: card, modelId: basicModelId, deckId: deckId, tags: tags,
                                  fields: [AnkiExporter.field(card.front), AnkiExporter.field(card.back)],
                                  cardOrdinals: [0]))
            }
        }
        // Elternstapel anlegen („Verso“, „Verso::Thema“), damit die Ordnung in Anki stimmt.
        for name in Array(deckIds.keys) {
            let parts = name.components(separatedBy: "::")
            for length in 1..<max(parts.count, 1) {
                let parent = parts.prefix(length).joined(separator: "::")
                if deckIds[parent] == nil { deckIds[parent] = stableId(parent) }
            }
        }

        let cardCount = try writeCollection(at: databaseURL, notes: notes, decks: deckIds, now: now)
        var archive = ZipArchive()
        archive.add(name: "collection.anki2", data: try Data(contentsOf: databaseURL))
        let mapping = Dictionary(uniqueKeysWithValues: media.enumerated().map { (String($0.offset), $0.element.name) })
        archive.add(name: "media", data: try JSONSerialization.data(withJSONObject: mapping, options: [.sortedKeys]))
        for (index, item) in media.enumerated() {
            archive.add(name: String(index), data: item.data, compress: false)
        }
        return Result(data: archive.finish(), notes: notes.count, cards: cardCount, media: media.count,
                      missingImages: missingImages)
    }

    // MARK: Inhalt

    private struct Note {
        let card: Flashcard
        let modelId: Int64
        let deckId: Int64
        let tags: [String]
        let fields: [String]
        let cardOrdinals: [Int]
    }

    /// Lückennummern („c1“, „c3“) in aufsteigender Reihenfolge.
    static func clozeNumbers(_ text: String) -> [Int] {
        guard let regex = try? NSRegularExpression(pattern: #"\{\{c(\d+)::"#) else { return [] }
        let ns = text as NSString
        let numbers = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .compactMap { Int(ns.substring(with: $0.range(at: 1))) }
            .filter { $0 > 0 }
        return Array(Set(numbers)).sorted()
    }

    /// Abdeckung (x, y, Breite, Höhe; 0…1) als CSS-Position in Prozent.
    static func maskStyle(_ rect: [Double]?) -> String {
        guard let rect, rect.count == 4 else { return "" }
        let values = rect.map { String(format: "%.2f%%", max(0, min(1, $0)) * 100) }
        return "left:\(values[0]);top:\(values[1]);width:\(values[2]);height:\(values[3])"
    }

    private static func tagNames(for topicId: UUID?, topics: [UUID: Topic]) -> [String] {
        guard let topicId, let topic = topics[topicId] else { return [] }
        var names = [topic.name]
        if let parent = topic.parentId.flatMap({ topics[$0] }) { names.insert(parent.name, at: 0) }
        return names.map { $0.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: "_") }
    }

    /// Feste ID aus einem Namen (gleicher Stapel → gleiche ID bei jedem Export).
    static func stableId(_ name: String) -> Int64 {
        let digest = Insecure.SHA1.hash(data: Data(name.utf8))
        let value = digest.prefix(6).reduce(Int64(0)) { ($0 << 8) | Int64($1) }
        return 1_000_000_000_000 + value % 8_000_000_000_000
    }

    /// Text ohne HTML (Sortierfeld, Prüfsumme wie in Anki).
    static func stripHTML(_ html: String) -> String {
        html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func checksum(_ field: String) -> Int64 {
        let digest = Insecure.SHA1.hash(data: Data(stripHTML(field).utf8))
        return digest.prefix(4).reduce(Int64(0)) { ($0 << 8) | Int64($1) }
    }

    // MARK: SQLite

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static func writeCollection(at url: URL, notes: [Note], decks: [String: Int64], now: Date) throws -> Int {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else {
            throw PackageError.database("open")
        }
        defer { sqlite3_close(db) }
        func exec(_ sql: String) throws {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
                throw PackageError.database(String(cString: sqlite3_errmsg(db)))
            }
        }
        try exec(schema)
        try exec("BEGIN")

        let nowSeconds = Int64(now.timeIntervalSince1970)
        let nowMillis = Int64(now.timeIntervalSince1970 * 1000)
        let created = Int64(Calendar(identifier: .gregorian).startOfDay(for: now).timeIntervalSince1970)
        let firstDeck = decks.sorted { $0.key < $1.key }.first?.value ?? 1
        let colValues: [Any] = [created, nowMillis, nowMillis, 11, 0, 0, 0,
                                json(configuration(currentDeck: firstDeck)), json(models(now: nowSeconds, deckId: firstDeck)),
                                json(deckTable(decks, now: nowSeconds)), json(deckConfiguration()), "{}"]
        try insert(db, "INSERT INTO col VALUES(1,?,?,?,?,?,?,?,?,?,?,?,?)", colValues)

        var noteId = nowMillis
        var cardId = nowMillis
        var cardCount = 0
        for (position, note) in notes.enumerated() {
            noteId += 1
            let sortField = stripHTML(note.fields.first ?? "")
            try insert(db, "INSERT INTO notes VALUES(?,?,?,?,?,?,?,?,?,?,?)", [
                noteId, note.card.id.uuidString.lowercased(), note.modelId, nowSeconds, -1,
                " " + note.tags.joined(separator: " ") + " ", note.fields.joined(separator: "\u{1f}"),
                sortField, checksum(note.fields.first ?? ""), 0, "",
            ])
            for ordinal in note.cardOrdinals {
                cardId += 1
                cardCount += 1
                let suspended = note.card.suspended
                try insert(db, "INSERT INTO cards VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", [
                    cardId, noteId, note.deckId, ordinal, nowSeconds, -1, 0, suspended ? -1 : 0, position + 1,
                    0, 0, 0, 0, 0, 0, 0, 0, "",
                ])
            }
        }
        try exec("COMMIT")
        return cardCount
    }

    private static func insert(_ db: OpaquePointer, _ sql: String, _ values: [Any]) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw PackageError.database(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case let number as Int64: sqlite3_bind_int64(statement, index, number)
            case let number as Int: sqlite3_bind_int64(statement, index, Int64(number))
            case let text as String: sqlite3_bind_text(statement, index, text, -1, transient)
            default: sqlite3_bind_null(statement, index)
            }
        }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw PackageError.database(String(cString: sqlite3_errmsg(db)))
        }
    }

    private static func json(_ object: Any) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    private static let schema = """
    CREATE TABLE col (id integer primary key, crt integer not null, mod integer not null, scm integer not null,
      ver integer not null, dty integer not null, usn integer not null, ls integer not null, conf text not null,
      models text not null, decks text not null, dconf text not null, tags text not null);
    CREATE TABLE notes (id integer primary key, guid text not null, mid integer not null, mod integer not null,
      usn integer not null, tags text not null, flds text not null, sfld integer not null, csum integer not null,
      flags integer not null, data text not null);
    CREATE TABLE cards (id integer primary key, nid integer not null, did integer not null, ord integer not null,
      mod integer not null, usn integer not null, type integer not null, queue integer not null, due integer not null,
      ivl integer not null, factor integer not null, reps integer not null, lapses integer not null,
      left integer not null, odue integer not null, odid integer not null, flags integer not null, data text not null);
    CREATE TABLE revlog (id integer primary key, cid integer not null, usn integer not null, ease integer not null,
      ivl integer not null, lastIvl integer not null, factor integer not null, time integer not null, type integer not null);
    CREATE TABLE graves (usn integer not null, oid integer not null, type integer not null);
    CREATE INDEX ix_notes_usn on notes (usn);
    CREATE INDEX ix_cards_usn on cards (usn);
    CREATE INDEX ix_revlog_usn on revlog (usn);
    CREATE INDEX ix_cards_nid on cards (nid);
    CREATE INDEX ix_cards_sched on cards (did, queue, due);
    CREATE INDEX ix_revlog_cid on revlog (cid);
    CREATE INDEX ix_notes_csum on notes (csum);
    """

    // MARK: Sammlungs-JSON

    private static func configuration(currentDeck: Int64) -> [String: Any] {
        ["activeDecks": [currentDeck], "addToCur": true, "collapseTime": 1200, "curDeck": currentDeck,
         "curModel": String(basicModelId), "dueCounts": true, "estTimes": true, "newBury": true, "newSpread": 0,
         "nextPos": 1, "sortBackwards": false, "sortType": "noteFld", "timeLim": 0]
    }

    private static func deckTable(_ decks: [String: Int64], now: Int64) -> [String: Any] {
        var table: [String: Any] = ["1": deck(id: 1, name: "Default", now: now)]
        for (name, id) in decks { table[String(id)] = deck(id: id, name: name, now: now) }
        return table
    }

    private static func deck(id: Int64, name: String, now: Int64) -> [String: Any] {
        ["collapsed": false, "conf": 1, "desc": "", "dyn": 0, "extendNew": 10, "extendRev": 50, "id": id,
         "lrnToday": [0, 0], "mod": now, "name": name, "newToday": [0, 0], "revToday": [0, 0],
         "timeToday": [0, 0], "usn": -1]
    }

    private static func deckConfiguration() -> [String: Any] {
        ["1": ["autoplay": true, "id": 1, "maxTaken": 60, "mod": 0, "name": "Default", "replayq": true, "timer": 0, "usn": 0,
               "lapse": ["delays": [10], "leechAction": 0, "leechFails": 8, "minInt": 1, "mult": 0] as [String: Any],
               "new": ["bury": true, "delays": [1, 10], "initialFactor": 2500, "ints": [1, 4, 7], "order": 1,
                       "perDay": 20, "separate": true] as [String: Any],
               "rev": ["bury": true, "ease4": 1.3, "fuzz": 0.05, "ivlFct": 1, "maxIvl": 36500, "minSpace": 1,
                       "perDay": 200] as [String: Any]] as [String: Any]]
    }

    static let css = """
    .card { font-family: -apple-system, "Helvetica Neue", Arial, sans-serif; font-size: 20px; text-align: center;
      color: #1d1d1f; background-color: #ffffff; }
    .nightMode .card, .card.nightMode { color: #f5f5f7; background-color: #1c1c1e; }
    .verso-img { position: relative; display: inline-block; max-width: 100%; }
    .verso-img img { display: block; max-width: 100%; height: auto; }
    .verso-mask { position: absolute; background: #7C5CFF; border: 2px solid #7C5CFF; border-radius: 4px; box-sizing: border-box; }
    .verso-mask.revealed { background: transparent; }
    .cloze { font-weight: bold; color: #6A3FD6; }
    """

    private static func field(_ name: String, _ ordinal: Int) -> [String: Any] {
        ["font": "Arial", "media": [String](), "name": name, "ord": ordinal, "rtl": false, "size": 20, "sticky": false]
    }

    private static func template(_ name: String, question: String, answer: String) -> [String: Any] {
        ["afmt": answer, "bafmt": "", "bqfmt": "", "did": NSNull(), "name": name, "ord": 0, "qfmt": question]
    }

    private static func models(now: Int64, deckId: Int64) -> [String: Any] {
        let latexPre = "\\documentclass[12pt]{article}\n\\special{papersize=3in,5in}\n\\usepackage[utf8]{inputenc}\n"
            + "\\usepackage{amssymb,amsmath}\n\\pagestyle{empty}\n\\setlength{\\parindent}{0in}\n\\begin{document}\n"
        func model(_ id: Int64, _ name: String, type: Int, fields: [String], template: [String: Any], req: [Any]) -> [String: Any] {
            ["css": css, "did": deckId, "flds": fields.enumerated().map { field($0.element, $0.offset) }, "id": id,
             "latexPost": "\\end{document}", "latexPre": latexPre, "mod": now, "name": name, "req": req, "sortf": 0,
             "tags": [String](), "tmpls": [template], "type": type, "usn": -1, "vers": [Any]()]
        }
        let mask = "{{#Mask}}<div class=\"verso-mask\" style=\"{{Mask}}\"></div>{{/Mask}}"
        let revealed = "{{#Mask}}<div class=\"verso-mask revealed\" style=\"{{Mask}}\"></div>{{/Mask}}"
        return [
            String(basicModelId): model(basicModelId, "Verso Basic", type: 0, fields: ["Front", "Back"],
                                        template: template("Card 1", question: "{{Front}}",
                                                           answer: "{{FrontSide}}\n\n<hr id=answer>\n\n{{Back}}"),
                                        req: [[0, "any", [0]]]),
            String(clozeModelId): model(clozeModelId, "Verso Cloze", type: 1, fields: ["Text", "Back Extra"],
                                        template: template("Cloze", question: "{{cloze:Text}}",
                                                           answer: "{{cloze:Text}}<br>\n{{Back Extra}}"),
                                        req: [[0, "any", [0]]]),
            String(imageModelId): model(imageModelId, "Verso Bild", type: 0, fields: ["Front", "Back", "Image", "Mask"],
                                        template: template("Card 1",
                                                           question: "<div class=\"verso-img\">{{Image}}\(mask)</div>\n<div>{{Front}}</div>",
                                                           answer: "<div class=\"verso-img\">{{Image}}\(revealed)</div>\n<div>{{Front}}</div>\n\n<hr id=answer>\n\n{{Back}}"),
                                        req: [[0, "any", [0, 2]]]),
        ]
    }
}

// MARK: - ZIP

/// Minimaler ZIP-Schreiber (PKZIP 2.0): gespeicherte oder per Deflate gepackte Einträge, UTF-8-Namen.
struct ZipArchive {
    private var body = Data()
    private var directory = Data()
    private var count: UInt16 = 0

    mutating func add(name: String, data: Data, compress: Bool = true, date: Date = Date()) {
        let nameData = Data(name.utf8)
        let crc = CRC32.checksum(data)
        var method: UInt16 = 0
        var payload = data
        if compress, let packed = try? (data as NSData).compressed(using: .zlib) as Data, packed.count < data.count {
            method = 8
            payload = packed
        }
        let (time, day) = Self.dosDateTime(date)
        let offset = UInt32(body.count)
        var local = Data()
        local.append(le32: 0x0403_4b50)
        local.append(le16: 20)
        local.append(le16: 0x0800)
        local.append(le16: method)
        local.append(le16: time)
        local.append(le16: day)
        local.append(le32: crc)
        local.append(le32: UInt32(payload.count))
        local.append(le32: UInt32(data.count))
        local.append(le16: UInt16(nameData.count))
        local.append(le16: 0)
        local.append(nameData)
        body.append(local)
        body.append(payload)

        directory.append(le32: 0x0201_4b50)
        directory.append(le16: 20)
        directory.append(le16: 20)
        directory.append(le16: 0x0800)
        directory.append(le16: method)
        directory.append(le16: time)
        directory.append(le16: day)
        directory.append(le32: crc)
        directory.append(le32: UInt32(payload.count))
        directory.append(le32: UInt32(data.count))
        directory.append(le16: UInt16(nameData.count))
        directory.append(le16: 0)
        directory.append(le16: 0)
        directory.append(le16: 0)
        directory.append(le16: 0)
        directory.append(le32: 0)
        directory.append(le32: offset)
        directory.append(nameData)
        count += 1
    }

    func finish() -> Data {
        var result = body
        result.append(directory)
        result.append(le32: 0x0605_4b50)
        result.append(le16: 0)
        result.append(le16: 0)
        result.append(le16: count)
        result.append(le16: count)
        result.append(le32: UInt32(directory.count))
        result.append(le32: UInt32(body.count))
        result.append(le16: 0)
        return result
    }

    static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let time = UInt16((parts.hour ?? 0) << 11 | (parts.minute ?? 0) << 5 | (parts.second ?? 0) / 2)
        let day = UInt16(max(0, (parts.year ?? 1980) - 1980) << 9 | (parts.month ?? 1) << 5 | (parts.day ?? 1))
        return (time, day)
    }
}

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func append(le16 value: UInt16) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
    mutating func append(le32 value: UInt32) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
}
