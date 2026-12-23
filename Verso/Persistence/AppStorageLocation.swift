import Foundation

/// Zentrale Pfade für die lokale Ablage von Einstellungen, Chats und Bildern.
/// Alles liegt unter `~/Library/Application Support/Verso/` – reine JSON-/PNG-Dateien,
/// bewusst ohne Datenbank, damit es unkompliziert bleibt und einfach zu inspizieren/sichern ist.
nonisolated enum AppStorageLocation {
    static let root: URL = {
        // Test-/Demo-Ablage: Mit VERSO_DATA_DIR läuft die App komplett getrennt von den echten Chats.
        if let custom = ProcessInfo.processInfo.environment["VERSO_DATA_DIR"], !custom.isEmpty {
            let dir = URL(fileURLWithPath: custom, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }
        // Unit-Tests laufen im App-Prozess (Test-Host): nie in die echte Ablage schreiben – sonst
        // landen Test-Chats und Einstellungen in den Daten des Nutzers.
        if isRunningUnitTests {
            atexit {
                guard AppStorageLocation.root.lastPathComponent.hasPrefix(AppStorageLocation.testFolderPrefix) else { return }
                try? FileManager.default.removeItem(at: AppStorageLocation.root)
            }
            return testFolder(in: FileManager.default.temporaryDirectory)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Verso", isDirectory: true)
        // Erster Start nach der Umbenennung: Daten aus `LernAssist` kopieren (der alte Ordner bleibt).
        LegacyMigration.migrateDataFolderIfNeeded(base: base, target: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static let testFolderPrefix = "Verso-UnitTests-"

    /// Eigener Ordner je Testlauf. Ordner beendeter Läufe werden dabei gelöscht; der eigene verschwindet
    /// beim Beenden. Gleichzeitig laufende Testprozesse behalten ihren.
    static func testFolder(in parent: URL, processID: Int32 = ProcessInfo.processInfo.processIdentifier) -> URL {
        let manager = FileManager.default
        for name in (try? manager.contentsOfDirectory(atPath: parent.path)) ?? [] where name.hasPrefix(testFolderPrefix) {
            guard let owner = Int32(name.dropFirst(testFolderPrefix.count)), owner != processID,
                  kill(owner, 0) != 0, errno == ESRCH else { continue }
            try? manager.removeItem(at: parent.appendingPathComponent(name))
        }
        let folder = parent.appendingPathComponent("\(testFolderPrefix)\(processID)", isDirectory: true)
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static let settingsFile = root.appendingPathComponent("settings.json")

    /// Läuft der Prozess als Host für XCTest?
    static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    static let sessionsDir: URL = {
        let dir = root.appendingPathComponent("sessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static let archiveDir: URL = {
        let dir = root.appendingPathComponent("archive", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static let trashDir: URL = {
        let dir = root.appendingPathComponent("trash", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static let imagesDir: URL = {
        let dir = root.appendingPathComponent("images", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func sessionFile(id: UUID, archived: Bool) -> URL {
        (archived ? archiveDir : sessionsDir).appendingPathComponent("\(id.uuidString).json")
    }

    static func trashedSessionFile(id: UUID) -> URL {
        trashDir.appendingPathComponent("\(id.uuidString).json")
    }

    static func imageFile(id: UUID) -> URL {
        imagesDir.appendingPathComponent("\(id.uuidString).png")
    }

    /// Schreibt Daten atomar (Temp-Datei + Rename), damit ein Absturz während des Schreibens
    /// nie eine halb geschriebene / korrupte Datei hinterlässt.
    static func writeAtomically(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
    }
}
