import Foundation
import Security
import os

/// Geheimnisse (API-Keys, Tokens) im macOS-Schlüsselbund – alle in einem Eintrag.
///
/// macOS fragt je Eintrag und je App-Fassung nach. Ein gemeinsamer Eintrag, einmal je Start gelesen
/// und im Speicher gehalten, bedeutet höchstens eine Rückfrage. Einzeleinträge älterer Fassungen
/// (Verso 5.0, LernAssist) werden beim ersten Bedarf übernommen und danach nicht mehr angefasst.
///
/// `nonisolated`, weil das Projekt `-default-isolation=MainActor` nutzt: SecItem-Aufrufe
/// sind thread-sicher und sollen den Main-Actor nie blockieren.
nonisolated enum KeychainStore {
    /// Tests und Testfassungen (eigene Kennung) rühren den Schlüsselbund nicht an.
    static let shared = SecretVault(backend: AppStorageLocation.isRunningUnitTests || Bundle.main.bundleIdentifier != "com.pymolt.Verso" ? .memory() : .system)

    /// Ergebnis eines Lesezugriffs. `failed` (z. B. anders signierte Fassung, gesperrter Schlüsselbund)
    /// ist von `notFound` getrennt: Ein Lesefehler darf nie als „Profil ohne Key“ gelten und beim
    /// nächsten Speichern den Key löschen.
    enum ReadResult: Equatable {
        case found(String)
        case notFound
        case failed(OSStatus)
    }

    // MARK: API-Keys der Endpunkt-Profile (Konto = Profil-ID)

    /// Speichert den API-Key eines Profils. Leerstring löscht den Eintrag (Profil ohne Key).
    static func setAPIKey(_ key: String, forProfileID id: UUID) { shared.set(key, .profile(id)) }
    static func readAPIKey(forProfileID id: UUID) -> ReadResult { shared.read(.profile(id)) }
    static func deleteAPIKey(forProfileID id: UUID) { shared.set("", .profile(id)) }

    /// Liest den API-Key eines Profils. Gibt "" zurück, wenn kein Eintrag existiert oder das
    /// Lesen fehlschlägt (für reine Anzeige-/Request-Zwecke).
    static func apiKey(forProfileID id: UUID) -> String {
        if case .found(let key) = readAPIKey(forProfileID: id) { return key }
        return ""
    }

    // MARK: Benannte Geheimnisse (z. B. Exa-API-Key)

    static func setSecret(_ value: String, account: String) { shared.set(value, .secret(account)) }
    static func secret(account: String) -> String {
        if case .found(let value) = shared.read(.secret(account)) { return value }
        return ""
    }
}

/// Der gemeinsame Eintrag samt Übernahme alter Einzeleinträge.
nonisolated final class SecretVault: @unchecked Sendable {
    enum Slot: Hashable {
        case profile(UUID)
        case secret(String)

        /// Schlüssel im gemeinsamen Eintrag.
        var key: String {
            switch self {
            case .profile(let id): "profile/" + id.uuidString
            case .secret(let name): "secret/" + name
            }
        }

        /// Einzeleintrag älterer Fassungen (Dienst-Endung und Konto).
        var old: (suffix: String, account: String) {
            switch self {
            case .profile(let id): ("", id.uuidString)
            case .secret(let name): (".secrets", name)
            }
        }
    }

    /// Zugriff auf den Schlüsselbund, für Tests austauschbar.
    struct Backend: Sendable {
        var read: @Sendable (_ service: String, _ account: String) -> (OSStatus, Data?)
        var write: @Sendable (_ service: String, _ account: String, _ data: Data) -> OSStatus
        var delete: @Sendable (_ service: String, _ account: String) -> OSStatus
    }

    static let service = "com.pymolt.Verso.vault"
    static let account = "verso"
    static let oldService = "com.pymolt.Verso.apiKeys"

    private struct Content: Codable, Equatable {
        var values: [String: String] = [:]
        /// Schon übernommene Schlüssel (auch solche ohne alten Eintrag): nie wieder nachsehen.
        var adopted: Set<String> = []
    }

    private let backend: Backend
    private let lock = NSLock()
    private var content: Content?
    /// Lesen schlug in diesem Lauf fehl (abgelehnt, gesperrt): nicht bei jedem Zugriff erneut fragen.
    private var failure: OSStatus?

    init(backend: Backend) { self.backend = backend }

    func read(_ slot: Slot) -> KeychainStore.ReadResult {
        lock.lock(); defer { lock.unlock() }
        guard var vault = loaded(retry: false) else { return .failed(failure ?? errSecInternalError) }
        if let value = vault.values[slot.key] { return .found(value) }
        if vault.adopted.contains(slot.key) { return .notFound }
        // Einzeleintrag älterer Fassungen: erst Verso 5.0, dann LernAssist.
        for service in [Self.oldService, LegacyMigration.legacyKeychainService] {
            let (status, data) = backend.read(service + slot.old.suffix, slot.old.account)
            if status == errSecItemNotFound { continue }
            guard status == errSecSuccess, let data, let value = String(data: data, encoding: .utf8) else {
                AppLog.persistence.error("Schlüsselbund: alter Eintrag nicht lesbar (Status \(status))")
                return .failed(status)
            }
            if value.isEmpty { continue }
            vault.values[slot.key] = value
            break
        }
        vault.adopted.insert(slot.key)
        store(vault)
        return vault.values[slot.key].map { .found($0) } ?? .notFound
    }

    /// Leerstring löscht.
    func set(_ value: String, _ slot: Slot) {
        lock.lock(); defer { lock.unlock() }
        guard var vault = loaded(retry: true) else {
            // Nicht mit einem unvollständigen Eintrag überschreiben: Die übrigen Keys gingen verloren.
            AppLog.persistence.error("Schlüsselbund: nicht gespeichert, Eintrag nicht lesbar (Status \(self.failure ?? 0))")
            return
        }
        vault.values[slot.key] = value.isEmpty ? nil : value
        vault.adopted.insert(slot.key)
        store(vault)
        if value.isEmpty { _ = backend.delete(Self.oldService + slot.old.suffix, slot.old.account) }
    }

    private func loaded(retry: Bool) -> Content? {
        if let content { return content }
        if failure != nil, !retry { return nil }
        let (status, data) = backend.read(Self.service, Self.account)
        if status == errSecItemNotFound {
            failure = nil
            content = Content()
            return content
        }
        guard status == errSecSuccess, let data, let decoded = try? JSONDecoder().decode(Content.self, from: data) else {
            failure = status == errSecSuccess ? errSecDecode : status
            AppLog.persistence.error("Schlüsselbund: nicht lesbar (Status \(status))")
            return nil
        }
        failure = nil
        content = decoded
        return decoded
    }

    private func store(_ vault: Content) {
        guard vault != content else { return }
        content = vault
        guard let data = try? JSONEncoder().encode(vault) else { return }
        let status = backend.write(Self.service, Self.account, data)
        if status != errSecSuccess { AppLog.persistence.error("Schlüsselbund: Speichern fehlgeschlagen (Status \(status))") }
    }
}

extension SecretVault.Backend {
    private nonisolated static func query(_ service: String, _ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    nonisolated static let system = SecretVault.Backend(
        read: { service, account in
            var query = query(service, account)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            return (status, result as? Data)
        },
        write: { service, account, data in
            let query = query(service, account)
            let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            guard status == errSecItemNotFound else { return status }
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "Verso"
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            return SecItemAdd(add as CFDictionary, nil)
        },
        delete: { service, account in SecItemDelete(query(service, account) as CFDictionary) })

    /// Nur im Speicher (Tests).
    nonisolated static func memory(_ initial: [String: String] = [:], onRead: (@Sendable (String) -> OSStatus?)? = nil) -> SecretVault.Backend {
        let box = OSAllocatedUnfairLock(initialState: initial.mapValues { Data($0.utf8) })
        return SecretVault.Backend(
            read: { service, account in
                if let status = onRead?(service + "|" + account) { return (status, nil) }
                let data = box.withLock { $0[service + "|" + account] }
                return data.map { (errSecSuccess, $0) } ?? (errSecItemNotFound, nil)
            },
            write: { service, account, data in box.withLock { $0[service + "|" + account] = data }; return errSecSuccess },
            delete: { service, account in box.withLock { $0[service + "|" + account] = nil }; return errSecSuccess })
    }
}
