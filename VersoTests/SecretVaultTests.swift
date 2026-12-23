import XCTest
import os
@testable import Verso

/// Ein Eintrag im Schlüsselbund statt einer Rückfrage je Key.
final class SecretVaultTests: XCTestCase {
    private let first = UUID(), second = UUID()
    private var old: [String: String] {
        ["com.pymolt.Verso.apiKeys|\(first.uuidString)": "a", LegacyMigration.legacyKeychainService + "|\(second.uuidString)": "b",
         "com.pymolt.Verso.apiKeys.secrets|exa": "c"]
    }

    func testAdoptsOldEntriesThenReadsOnlyOnce() {
        let reads = OSAllocatedUnfairLock(initialState: [String]())
        let backend = SecretVault.Backend.memory(old, onRead: { key in reads.withLock { $0.append(key) }; return nil })
        let vault = SecretVault(backend: backend)
        XCTAssertEqual(vault.read(.profile(first)), .found("a"))
        XCTAssertEqual(vault.read(.profile(second)), .found("b"))
        XCTAssertEqual(vault.read(.secret("exa")), .found("c"))
        XCTAssertEqual(vault.read(.secret("brave")), .notFound)
        // Nächster Start: genau ein Zugriff, egal wie viele Keys gebraucht werden.
        reads.withLock { $0 = [] }
        let next = SecretVault(backend: backend)
        XCTAssertEqual(next.read(.profile(first)), .found("a"))
        XCTAssertEqual(next.read(.profile(second)), .found("b"))
        XCTAssertEqual(next.read(.secret("exa")), .found("c"))
        XCTAssertEqual(next.read(.secret("brave")), .notFound)
        XCTAssertEqual(reads.withLock { $0 }, ["com.pymolt.Verso.vault|verso"])
    }

    func testDeniedAccessAsksOnceAndLosesNothing() {
        let denied = OSAllocatedUnfairLock(initialState: false), count = OSAllocatedUnfairLock(initialState: 0)
        let backend = SecretVault.Backend.memory(onRead: { _ in
            count.withLock { $0 += 1 }
            return denied.withLock { $0 } ? errSecAuthFailed : nil
        })
        let vault = SecretVault(backend: backend)
        vault.set("geheim", .profile(first))
        denied.withLock { $0 = true }; count.withLock { $0 = 0 }
        let next = SecretVault(backend: backend)
        XCTAssertEqual(next.read(.profile(first)), .failed(errSecAuthFailed))
        XCTAssertEqual(next.read(.secret("exa")), .failed(errSecAuthFailed))
        XCTAssertEqual(count.withLock { $0 }, 1)
        next.set("neu", .secret("exa"))   // darf den vorhandenen Eintrag nicht überschreiben
        denied.withLock { $0 = false }
        XCTAssertEqual(SecretVault(backend: backend).read(.profile(first)), .found("geheim"))
    }

    func testDeletedKeyStaysDeleted() {
        let backend = SecretVault.Backend.memory(old)
        SecretVault(backend: backend).set("", .profile(first))
        XCTAssertEqual(SecretVault(backend: backend).read(.profile(first)), .notFound)
    }
}
