import Foundation
import Security
import os

/// Übernahme der Daten aus LernAssist (bis 4.x) beim ersten Start von Verso 5.0.
///
/// Regeln: kopieren statt verschieben, der alte Ordner bleibt unangetastet; die Kopie entsteht
/// erst in einem Zwischenordner und wird nur bei Erfolg umbenannt. Läuft nie mit eigener
/// Datenablage (`VERSO_DATA_DIR`) und nie in Unit-Tests.
nonisolated enum LegacyMigration {
    static let legacyFolderName = "LernAssist"
    static let markerFileName = "migrated-from-lernassist.json"
    static let legacyKeychainService = "com.pymolt.LernAssist.apiKeys"
    static let legacyDefaultsDomain = "com.pymolt.LernAssist"

    /// Nicht übernommen: Python-Umgebungen enthalten feste Pfade auf den alten Ordner und
    /// würden brechen, sobald er gelöscht wird. Verso richtet Python beim Start neu ein;
    /// `python-env/cache` (Wheels) und `python-env/tools` (uv) werden mitgenommen, damit das
    /// weitgehend ohne Download geht.
    static let skippedTopLevel: Set<String> = ["venv", ".DS_Store"]
    static let pythonEnvKeep: Set<String> = ["cache", "tools"]

    struct Outcome: Equatable {
        var copied: [String] = []
        var skipped: [String] = []
    }

    /// Kopiert `legacy` nach `target`, wenn `target` noch nicht existiert und `legacy` existiert.
    /// Gibt `nil` zurück, wenn nichts zu tun war.
    @discardableResult
    static func migrateDataFolder(from legacy: URL, to target: URL,
                                  fileManager fm: FileManager = .default) throws -> Outcome? {
        guard !fm.fileExists(atPath: target.path) else { return nil }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: legacy.path, isDirectory: &isDir), isDir.boolValue else { return nil }

        let staging = target.deletingLastPathComponent()
            .appendingPathComponent(target.lastPathComponent + ".migrating-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        var outcome = Outcome()
        do {
            for name in try fm.contentsOfDirectory(atPath: legacy.path).sorted() {
                if skippedTopLevel.contains(name) { outcome.skipped.append(name); continue }
                let source = legacy.appendingPathComponent(name)
                let destination = staging.appendingPathComponent(name)
                if name == "python-env" {
                    try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                    for inner in (try? fm.contentsOfDirectory(atPath: source.path)) ?? [] {
                        if pythonEnvKeep.contains(inner) {
                            try fm.copyItem(at: source.appendingPathComponent(inner), to: destination.appendingPathComponent(inner))
                        } else {
                            outcome.skipped.append("python-env/\(inner)")
                        }
                    }
                    outcome.copied.append(name)
                    continue
                }
                try fm.copyItem(at: source, to: destination)
                outcome.copied.append(name)
            }
            let marker: [String: Any] = [
                "from": legacy.path,
                "date": ISO8601DateFormatter().string(from: Date()),
                "copied": outcome.copied,
                "skipped": outcome.skipped,
            ]
            let data = try JSONSerialization.data(withJSONObject: marker, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: staging.appendingPathComponent(markerFileName), options: .atomic)
            try fm.moveItem(at: staging, to: target)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
        return outcome
    }

    /// Einmalig beim Start: Datenordner übernehmen (aufgerufen aus `AppStorageLocation.root`).
    static func migrateDataFolderIfNeeded(base: URL, target: URL) {
        let legacy = base.appendingPathComponent(legacyFolderName, isDirectory: true)
        // Auf Dateisystemen ohne Groß/Klein-Unterscheidung wären „LernAssist“ und „Verso“ nie
        // derselbe Ordner – trotzdem absichern.
        guard legacy.standardizedFileURL.path.lowercased() != target.standardizedFileURL.path.lowercased() else { return }
        do {
            if let outcome = try migrateDataFolder(from: legacy, to: target) {
                AppLog.persistence.notice("LernAssist-Daten übernommen: \(outcome.copied.count) Einträge, übersprungen: \(outcome.skipped.joined(separator: ", "))")
            }
        } catch {
            AppLog.persistence.error("Übernahme der LernAssist-Daten fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    // MARK: Einstellungen (UserDefaults)

    /// Schlüssel, die aus der alten Domäne übernommen werden. Bewusst NICHT dabei:
    /// `hasCompletedPermissionOnboarding` – Berechtigungen hängen an der Bundle-ID und müssen für
    /// Verso neu erteilt werden, also soll das Onboarding erneut erscheinen.
    static let migratedDefaultsKeys = ["sidebarWidth", "hasSeenHelpIntro"]
    static let defaultsMarkerKey = "migratedFromLernAssistDefaults"

    static func migrateDefaultsIfNeeded(into defaults: UserDefaults = .standard,
                                        legacy: UserDefaults? = UserDefaults(suiteName: legacyDefaultsDomain)) {
        guard !defaults.bool(forKey: defaultsMarkerKey) else { return }
        defer { defaults.set(true, forKey: defaultsMarkerKey) }
        guard let legacy else { return }
        for key in migratedDefaultsKeys where defaults.object(forKey: key) == nil {
            if let value = legacy.object(forKey: key) { defaults.set(value, forKey: key) }
        }
    }

    // MARK: Schlüsselbund

    /// Liest einen Eintrag aus dem alten LernAssist-Dienst (nur zur Übernahme).
    static func legacyKeychainValue(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let value = String(data: data, encoding: .utf8), !value.isEmpty else { return nil }
        return value
    }
}
