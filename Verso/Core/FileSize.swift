import CryptoKit
import Foundation

/// Größenangabe in der Oberfläche: „0 kB“ statt des englischen „Zero KB“, die Einheit überall gleich, Zahlen in der App-Sprache.
nonisolated enum FileSize {
    static func text(_ bytes: Int64) -> String {
        if bytes < 1_000 { return bytes == 0 ? "0 kB" : "\(bytes) B" }
        return bytes.formatted(.byteCount(style: .file).locale(Loc.locale))
    }
}

/// Prüfsumme großer Dateien, stückweise gelesen.
nonisolated enum FileChecksum {
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try autoreleasepool(invoking: { try handle.read(upToCount: 4 * 1_048_576) }), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
