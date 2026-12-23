import XCTest
@testable import Verso

/// Datenübernahme LernAssist → Verso: kopiert, lässt das Original stehen, überspringt
/// Python-Umgebungen und läuft nur einmal.
final class LegacyMigrationTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("LegacyMigrationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ text: String, _ relative: String, in base: URL) throws {
        let url = base.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func testCopiesDataKeepsOriginalAndSkipsPythonEnvironments() throws {
        let legacy = root.appendingPathComponent("LernAssist", isDirectory: true)
        let target = root.appendingPathComponent("Verso", isDirectory: true)
        try write("{}", "settings.json", in: legacy)
        try write("{\"id\":1}", "sessions/A.json", in: legacy)
        try write("png", "images/B.png", in: legacy)
        try write("x", "venv/bin/python3", in: legacy)
        try write("x", "python-env/venv/bin/python3", in: legacy)
        try write("x", "python-env/python/bin/python3.12", in: legacy)
        try write("wheel", "python-env/cache/w.whl", in: legacy)
        try write("uv", "python-env/tools/uv", in: legacy)

        let outcome = try XCTUnwrap(LegacyMigration.migrateDataFolder(from: legacy, to: target))

        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: target.appendingPathComponent("settings.json").path))
        XCTAssertTrue(fm.fileExists(atPath: target.appendingPathComponent("sessions/A.json").path))
        XCTAssertTrue(fm.fileExists(atPath: target.appendingPathComponent("images/B.png").path))
        XCTAssertTrue(fm.fileExists(atPath: target.appendingPathComponent("python-env/cache/w.whl").path))
        XCTAssertTrue(fm.fileExists(atPath: target.appendingPathComponent("python-env/tools/uv").path))
        XCTAssertFalse(fm.fileExists(atPath: target.appendingPathComponent("venv").path))
        XCTAssertFalse(fm.fileExists(atPath: target.appendingPathComponent("python-env/venv").path))
        XCTAssertFalse(fm.fileExists(atPath: target.appendingPathComponent("python-env/python").path))
        XCTAssertTrue(fm.fileExists(atPath: target.appendingPathComponent(LegacyMigration.markerFileName).path))
        XCTAssertTrue(outcome.skipped.contains("venv"))
        XCTAssertTrue(outcome.skipped.contains("python-env/venv"))

        // Original bleibt vollständig erhalten.
        XCTAssertTrue(fm.fileExists(atPath: legacy.appendingPathComponent("sessions/A.json").path))
        XCTAssertTrue(fm.fileExists(atPath: legacy.appendingPathComponent("python-env/venv/bin/python3").path))
        // Kein Zwischenordner bleibt liegen.
        let leftovers = try fm.contentsOfDirectory(atPath: root.path).filter { $0.contains(".migrating-") }
        XCTAssertEqual(leftovers, [])
    }

    func testDoesNothingWhenTargetExistsOrLegacyMissing() throws {
        let legacy = root.appendingPathComponent("LernAssist", isDirectory: true)
        let target = root.appendingPathComponent("Verso", isDirectory: true)
        XCTAssertNil(try LegacyMigration.migrateDataFolder(from: legacy, to: target))

        try write("{}", "settings.json", in: legacy)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try write("neu", "sessions/N.json", in: target)
        XCTAssertNil(try LegacyMigration.migrateDataFolder(from: legacy, to: target))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("settings.json").path))
    }

    func testDefaultsMigrationCopiesOnlyListedKeysOnce() throws {
        let suite = "LegacyMigrationTests-\(UUID().uuidString)"
        let legacySuite = suite + ".legacy"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let legacy = try XCTUnwrap(UserDefaults(suiteName: legacySuite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            legacy.removePersistentDomain(forName: legacySuite)
        }
        legacy.set(300.0, forKey: "sidebarWidth")
        legacy.set(true, forKey: "hasCompletedPermissionOnboarding")

        LegacyMigration.migrateDefaultsIfNeeded(into: defaults, legacy: legacy)
        XCTAssertEqual(defaults.double(forKey: "sidebarWidth"), 300)
        XCTAssertNil(defaults.object(forKey: "hasCompletedPermissionOnboarding"), "Berechtigungen müssen für Verso neu erteilt werden")

        legacy.set(500.0, forKey: "sidebarWidth")
        defaults.removeObject(forKey: "sidebarWidth")
        LegacyMigration.migrateDefaultsIfNeeded(into: defaults, legacy: legacy)
        XCTAssertNil(defaults.object(forKey: "sidebarWidth"), "läuft nur einmal")
    }
}
