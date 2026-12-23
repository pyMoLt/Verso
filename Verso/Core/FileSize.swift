import Foundation

/// Größenangabe in der Oberfläche: „0 KB“ statt des englischen „Zero KB“, Zahlen in der App-Sprache.
nonisolated enum FileSize {
    static func text(_ bytes: Int64) -> String {
        if bytes < 1_000 { return bytes == 0 ? "0 KB" : "\(bytes) B" }
        return bytes.formatted(.byteCount(style: .file).locale(Loc.locale))
    }
}
