import XCTest
import AppKit
@testable import Verso

/// `.apkg`-Export. Geprüft wird das Paket unabhängig vom eigenen Code mit Pythons `zipfile` und
/// `sqlite3` (so, wie Anki es öffnet).
@MainActor
final class AnkiPackageTests: XCTestCase {
    private func samplePNG() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    private func inspect(_ data: Data) throws -> [String: Any] {
        let python = URL(fileURLWithPath: "/usr/bin/python3")
        guard FileManager.default.isExecutableFile(atPath: python.path) else { throw XCTSkip("python3 fehlt") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("verso-apkg-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let package = folder.appendingPathComponent("test.apkg")
        try data.write(to: package)
        // Für den Abgleich mit echtem Anki: Pakete zusätzlich ablegen.
        if let keep = ProcessInfo.processInfo.environment["VERSO_APKG_OUT"] {
            try data.write(to: URL(fileURLWithPath: keep).appendingPathComponent("\(UUID().uuidString).apkg"))
        }
        let script = """
        import json, sqlite3, sys, zipfile, os
        z = zipfile.ZipFile(sys.argv[1])
        assert z.testzip() is None
        names = z.namelist()
        media = json.loads(z.read("media"))
        db = os.path.join(sys.argv[2], "c.anki2")
        open(db, "wb").write(z.read("collection.anki2"))
        c = sqlite3.connect(db)
        col = c.execute("select ver, models, decks from col").fetchone()
        notes = c.execute("select guid, mid, flds, tags, sfld, csum from notes order by id").fetchall()
        cards = c.execute("select nid, did, ord, queue from cards order by id").fetchall()
        integrity = c.execute("pragma integrity_check").fetchone()[0]
        print(json.dumps({"names": names, "media": media, "ver": col[0],
          "models": {k: {"name": v["name"], "type": v["type"], "flds": [f["name"] for f in v["flds"]]} for k, v in json.loads(col[1]).items()},
          "decks": sorted(d["name"] for d in json.loads(col[2]).values()),
          "deckIds": {d["name"]: d["id"] for d in json.loads(col[2]).values()},
          "notes": [list(n) for n in notes], "cards": [list(x) for x in cards], "integrity": integrity,
          "mediaSizes": {k: len(z.read(k)) for k in media}}))
        """
        let process = Process()
        process.executableURL = python
        process.arguments = ["-I", "-c", script, package.path, folder.path]
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        let text = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let error = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(process.terminationStatus, 0, error)
        return try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] ?? [:]
    }

    func testPackageWithDecksClozeAndImages() throws {
        let bio = Topic(name: "Biochemie", color: .violet)
        let enzymes = Topic(name: "Enzyme & Kinetik", parentId: bio.id, color: .violet)
        let imageId = UUID()
        var basic = Flashcard(front: "Was ist $K_m$?", back: "Substratkonzentration bei <½ v_max>")
        basic.topicId = enzymes.id
        var cloze = Flashcard(front: "Die {{c1::Hexokinase}} phosphoryliert {{c2::Glucose}}.", back: "Glykolyse")
        cloze.kind = .cloze
        cloze.topicId = bio.id
        var occlusion = Flashcard(front: "Welche Struktur?", back: "Mitochondrium")
        occlusion.imageID = imageId
        occlusion.occlusion = [0.1, 0.2, 0.3, 0.25]
        var sameImage = Flashcard(front: "Zweite Frage zum Bild", back: "Zellkern")
        sameImage.imageID = imageId
        var missing = Flashcard(front: "Bild fehlt", back: "x")
        missing.imageID = UUID()
        missing.suspended = true

        let png = samplePNG()
        let result = try AnkiPackage.build([basic, cloze, occlusion, sameImage, missing], topics: [bio, enzymes],
                                           noTopicName: "Ohne Thema", imageData: { $0 == imageId ? png : nil })
        XCTAssertEqual(result.notes, 5)
        XCTAssertEqual(result.cards, 6, "Lückentext mit c1 und c2 ergibt zwei Karten")
        XCTAssertEqual(result.media, 1, "ein Bild, zweimal verwendet, nur einmal im Paket")
        XCTAssertEqual(result.missingImages, 1)

        let info = try inspect(result.data)
        XCTAssertEqual(info["integrity"] as? String, "ok")
        XCTAssertEqual(info["ver"] as? Int, 11)
        XCTAssertEqual(Set(info["names"] as? [String] ?? []), ["collection.anki2", "media", "0"])
        let media = info["media"] as? [String: String] ?? [:]
        XCTAssertEqual(media, ["0": "verso-\(imageId.uuidString.lowercased()).png"])
        XCTAssertEqual((info["mediaSizes"] as? [String: Int])?["0"], png.count)
        XCTAssertEqual(info["decks"] as? [String], ["Default", "Verso", "Verso::Biochemie", "Verso::Biochemie::Enzyme & Kinetik",
                                                    "Verso::Ohne Thema"])

        let notes = info["notes"] as? [[Any]] ?? []
        XCTAssertEqual(notes.count, 5)
        XCTAssertEqual(notes[0][0] as? String, basic.id.uuidString.lowercased(), "GUID = Karten-ID")
        let basicFields = (notes[0][2] as? String ?? "").components(separatedBy: "\u{1f}")
        XCTAssertEqual(basicFields, [#"Was ist \(K_m\)?"#, "Substratkonzentration bei &lt;½ v_max&gt;"])
        XCTAssertEqual(notes[0][3] as? String, " verso Biochemie Enzyme_&_Kinetik ")
        XCTAssertEqual(notes[0][5] as? Int, Int(AnkiPackage.checksum(basicFields[0])))
        let occlusionFields = (notes[2][2] as? String ?? "").components(separatedBy: "\u{1f}")
        XCTAssertEqual(occlusionFields[2], "<img src=\"\(media["0"]!)\">", "Bild-Referenz zeigt auf die Mediendatei")
        XCTAssertEqual(occlusionFields[3], "left:10.00%;top:20.00%;width:30.00%;height:25.00%")
        let sameFields = (notes[3][2] as? String ?? "").components(separatedBy: "\u{1f}")
        XCTAssertEqual(sameFields[2], occlusionFields[2])
        XCTAssertEqual(sameFields[3], "", "ohne Abdeckung keine Maske")

        let models = info["models"] as? [String: [String: Any]] ?? [:]
        XCTAssertEqual(models[String(AnkiPackage.clozeModelId)]?["type"] as? Int, 1)
        XCTAssertEqual(models[String(AnkiPackage.imageModelId)]?["flds"] as? [String], ["Front", "Back", "Image", "Mask"])

        let cards = info["cards"] as? [[Int]] ?? []
        XCTAssertEqual(cards.filter { $0[0] == cards[1][0] }.map { $0[2] }, [0, 1], "Lücke c1 → ord 0, c2 → ord 1")
        XCTAssertEqual(cards.last?[3], -1, "ausgesetzte Karte bleibt ausgesetzt")
        let deckIds = info["deckIds"] as? [String: Int] ?? [:]
        XCTAssertEqual(cards[0][1], deckIds["Verso::Biochemie::Enzyme & Kinetik"])
    }

    func testStableIdsAndHelpers() {
        XCTAssertEqual(AnkiPackage.stableId("Verso::Biochemie"), AnkiPackage.stableId("Verso::Biochemie"))
        XCTAssertNotEqual(AnkiPackage.stableId("Verso::Biochemie"), AnkiPackage.stableId("Verso::Physiologie"))
        XCTAssertGreaterThan(AnkiPackage.stableId("x"), 999_999_999_999)
        XCTAssertEqual(AnkiPackage.clozeNumbers("{{c2::b}} {{c1::a}} {{c2::c}}"), [1, 2])
        XCTAssertEqual(AnkiPackage.maskStyle(nil), "")
        XCTAssertEqual(AnkiPackage.stripHTML("a<br>b &amp; c"), "a b & c")
    }

    func testZipIsReadableByUnzip() throws {
        var archive = ZipArchive()
        archive.add(name: "text.txt", data: Data(String(repeating: "Verso ", count: 500).utf8))
        archive.add(name: "raw", data: Data([0, 1, 2, 3]), compress: false)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("verso-\(UUID().uuidString).zip")
        try archive.finish().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-tq", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(process.terminationStatus, 0, output)
        XCTAssertTrue(output.contains("No errors"), output)
        XCTAssertEqual(CRC32.checksum(Data("123456789".utf8)), 0xCBF4_3926)
    }
}
