import XCTest
@testable import Verso

/// Datenübernahme mit einer Kopie eines LernAssist-Ordners. Läuft nur mit Umgebungsvariablen (sonst
/// übersprungen) und in zwei Schritten, weil der Datenordner beim Start des Test-Hosts feststeht:
/// 1. `TEST_RUNNER_VERSO_MIGRATION_SOURCE=<Kopie>/LernAssist TEST_RUNNER_VERSO_MIGRATION_TARGET=<leer>/Verso`
///    → `testCopyLegacyFolder` kopiert wie beim ersten Start.
/// 2. `TEST_RUNNER_VERSO_DATA_DIR=<…>/Verso TEST_RUNNER_VERSO_MIGRATION_EXPECT=<JSON mit Zählungen>`
///    → `testMigratedDataLoads` lädt den Ordner wie die App und vergleicht.
/// Ausgegeben werden nur Zählungen, keine Inhalte.
@MainActor
final class MigrationCopyTests: XCTestCase {
    func testCopyLegacyFolder() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let source = environment["VERSO_MIGRATION_SOURCE"], let target = environment["VERSO_MIGRATION_TARGET"] else {
            throw XCTSkip("VERSO_MIGRATION_SOURCE/TARGET nicht gesetzt")
        }
        let from = URL(fileURLWithPath: source, isDirectory: true)
        let to = URL(fileURLWithPath: target, isDirectory: true)
        let outcome = try XCTUnwrap(try LegacyMigration.migrateDataFolder(from: from, to: to))
        for name in ["sessions", "archive", "trash", "images"] {
            XCTAssertTrue(outcome.copied.contains(name), "\(name) übernommen")
            let before = try FileManager.default.contentsOfDirectory(atPath: from.appendingPathComponent(name).path).count
            let after = try FileManager.default.contentsOfDirectory(atPath: to.appendingPathComponent(name).path).count
            XCTAssertEqual(before, after, "\(name): gleich viele Dateien")
        }
        XCTAssertFalse(outcome.copied.contains("venv"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: from.path), "alter Ordner bleibt")
        print("Übernahme: kopiert \(outcome.copied.sorted()), übersprungen \(outcome.skipped.sorted())")
    }

    func testMigratedDataLoads() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["VERSO_DATA_DIR"] != nil, let expectPath = environment["VERSO_MIGRATION_EXPECT"] else {
            throw XCTSkip("VERSO_DATA_DIR/VERSO_MIGRATION_EXPECT nicht gesetzt")
        }
        let expected = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: expectPath))) as? [String: Int] ?? [:]
        let vm = ChatViewModel()
        XCTAssertEqual(vm.archivedSessions.count, expected["archive"], "Archiv vollständig")
        XCTAssertEqual(vm.trashedSessions.count, expected["trash"], "Papierkorb vollständig")
        XCTAssertGreaterThanOrEqual(vm.sessions.count, expected["sessions"] ?? 0, "aktive Chats vollständig")
        XCTAssertEqual(vm.cards.count, expected["cards_unique"], "alle Karten in Themen-Stapeln")
        XCTAssertFalse(vm.topics.isEmpty, "Themen aus den Fach-Badges angelegt")
        XCTAssertLessThanOrEqual(vm.topics.count, expected["subjects"] ?? 0)
        let root = AppStorageLocation.root
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("topics.json").path))
        let report: [String: Int] = ["sessions": vm.sessions.count, "archive": vm.archivedSessions.count,
                                     "trash": vm.trashedSessions.count, "cards": vm.cards.count, "topics": vm.topics.count,
                                     "withTopic": (vm.sessions + vm.archivedSessions).filter { $0.topicId != nil }.count]
        if let out = environment["VERSO_MIGRATION_REPORT"] {
            try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]).write(to: URL(fileURLWithPath: out))
        }
    }
}
