import Foundation
import os

/// Eine Datei im Arbeitsordner eines Chats.
nonisolated struct WorkspaceFile: Identifiable, Equatable, Sendable {
    /// Pfad relativ zum Ordner („daten/werte.csv“).
    var path: String
    var bytes: Int64
    var modified: Date
    var origin: WorkspaceOrigin
    /// Befund der Dateiprüfung (nil = unauffällig).
    var warning: String?

    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
}

/// Woher eine Datei stammt. Alles außer `.model` gilt als fremder Inhalt.
nonisolated enum WorkspaceOrigin: String, Codable, Sendable {
    case attachment, download, screenshot, model

    var isForeign: Bool { self != .model }
}

/// Größe und letzte Nutzung eines Arbeitsordners (Einstellungen → Speicher).
nonisolated struct WorkspaceUsage: Identifiable, Equatable, Sendable {
    var id: String
    var bytes: Int64
    var lastUsed: Date
}

/// Arbeitsordner je Chat (Plan „Agentisch, Geführt, Nur Text“, Abschnitt 4): flach, bleibt über
/// Nachrichten und Neustarts erhalten, wird beim Archivieren zurückgesetzt. Angaben der App
/// (Herkunft, Startskript, Sandbox-Regeln) liegen in `.verso/`, das Python nicht verändern darf.
nonisolated struct ChatWorkspace: Sendable {
    static let metaName = ".verso"
    static let trashName = ".zurueckgesetzt"
    /// Schonfrist nach dem Archivieren.
    static let grace: TimeInterval = 24 * 3600
    /// Obergrenze je Chat. Darüber wird nichts Neues mehr angelegt, aber nie etwas gelöscht.
    static var limitBytes: Int64 { Int64(Tuning.current.workspaceLimitMB) * 1_048_576 }

    enum Failure: LocalizedError, Equatable {
        case outside(String), missing(String), isFolder(String), full, invalidName, noPDF

        /// Texte für das Modell: sagen, was falsch ist und was stattdessen geht.
        var errorDescription: String? {
            switch self {
            case .outside(let path): "Der Pfad „\(path)“ liegt außerhalb des Arbeitsordners. Verwende nur einen Dateinamen, z. B. \"kurve.py\"."
            case .missing(let path): "Die Datei „\(path)“ gibt es im Arbeitsordner nicht."
            case .isFolder(let path): "„\(path)“ ist ein Ordner, keine Datei."
            case .full: "Der Arbeitsordner dieses Chats hat seine Obergrenze von \(ChatWorkspace.limitBytes / 1_048_576) MB erreicht. Sage dem Nutzer, dass er ihn über „Dateien“ im Chat-Menü zurücksetzen kann."
            case .noPDF: "Das PDF konnte nicht erstellt werden. Lege den Text stattdessen als .md an."
            case .invalidName: "Gib einen Dateinamen an, z. B. \"kurve.py\"."
            }
        }
    }

    let root: URL
    let sessionID: String

    init(sessionID: String?, base: URL = CodingEnvironment.shared.outputDirectory) {
        self.sessionID = Self.safeID(sessionID)
        root = base.appendingPathComponent(self.sessionID, isDirectory: true)
    }

    var meta: URL { root.appendingPathComponent(Self.metaName, isDirectory: true) }
    var exists: Bool { FileManager.default.fileExists(atPath: root.path) }

    /// Chat-ID als Pfadkomponente: Ein konstruierter Wert wie „../../x“ darf den Ordner nicht verlassen.
    static func safeID(_ id: String?) -> String {
        guard let id, !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            return "default_session"
        }
        return id
    }

    /// Legt den Ordner an (erst beim ersten Gebrauch, damit leere Chats keinen haben).
    func prepare() throws {
        try FileManager.default.createDirectory(at: meta.appendingPathComponent("tmp", isDirectory: true), withIntermediateDirectories: true)
    }

    // MARK: Pfade

    /// Wandelt eine Angabe des Modells in eine Datei im Ordner um. Großzügig bei „./x“ und beim
    /// vollen Pfad des eigenen Ordners, streng bei allem, was hinausführt (auch über Verknüpfungen).
    func resolve(_ raw: String) throws -> URL {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"'`"))
        if path.hasPrefix("file://") { path = URL(string: path)?.path ?? path }
        for prefix in [root.path + "/", root.resolvingSymlinksInPath().path + "/", "/mnt/data/", "/workspace/"] where path.hasPrefix(prefix) {
            path = String(path.dropFirst(prefix.count))
        }
        while path.hasPrefix("./") { path = String(path.dropFirst(2)) }
        guard !path.isEmpty, path != ".", !path.contains("\0") else { throw Failure.invalidName }
        guard !path.hasPrefix("/"), !path.hasPrefix("~") else { throw Failure.outside(raw) }
        let parts = path.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { throw Failure.invalidName }
        guard !parts.contains(".."), parts.first != Self.metaName else { throw Failure.outside(raw) }
        let url = root.appendingPathComponent(parts.joined(separator: "/"))
        guard contains(url) else { throw Failure.outside(raw) }
        return url
    }

    /// Wie `resolve`, die Datei muss aber existieren. Findet auch bei abweichender Groß-/Kleinschreibung.
    func existing(_ raw: String) throws -> URL {
        let url = try resolve(raw)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            if isDirectory.boolValue { throw Failure.isFolder(relativePath(url)) }
            return url
        }
        let wanted = relativePath(url).lowercased()
        if let match = files().first(where: { $0.path.lowercased() == wanted || $0.name.lowercased() == wanted }) {
            return root.appendingPathComponent(match.path)
        }
        throw Failure.missing(relativePath(url))
    }

    /// Liegt die Datei auch nach dem Auflösen von Verknüpfungen im Ordner? Prüft den nächsten
    /// vorhandenen Oberordner mit, damit ein verknüpfter Unterordner nicht hinausführt.
    private func contains(_ url: URL) -> Bool {
        let base = Self.realPath(root.path) ?? root.standardizedFileURL.path
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), !Self.isLink(probe), probe.path.count > root.path.count {
            probe.deleteLastPathComponent()
        }
        guard probe.path.count > root.path.count else { return true }
        guard let real = Self.realPath(probe.path) else { return false }
        return real == base || real.hasPrefix(base + "/")
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func isLink(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    func relativePath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path, base = root.standardizedFileURL.path + "/"
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : url.lastPathComponent
    }

    // MARK: Inhalt

    /// Alle normalen Dateien (keine versteckten, keine Verknüpfungen), zuletzt geänderte zuerst.
    func files(limit: Int = 500) -> [WorkspaceFile] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { return [] }
        let known = origins()
        var result: [WorkspaceFile] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let path = relativePath(url)
            guard !Self.isLegacyInternal(path) else { continue }
            let entry = known[path]
            result.append(WorkspaceFile(path: path, bytes: Int64(values.fileSize ?? 0), modified: values.contentModificationDate ?? .distantPast,
                                        origin: entry?.origin ?? .model, warning: entry?.warning))
            if result.count >= limit { break }
        }
        return result.sorted { ($0.modified, $1.path) > ($1.modified, $0.path) }
    }

    /// Reste älterer Fassungen (Sandbox-Regeln, Schriftlisten von Matplotlib).
    static func isLegacyInternal(_ path: String) -> Bool {
        path == "sandbox.sb" || path.hasPrefix("fontlist-") || path.hasPrefix("fontconfig/") || path.hasPrefix("matplotlib/")
    }

    /// Größe und Änderungszeit je Datei – vor und nach einem Lauf verglichen ergibt das die neuen Dateien.
    func snapshot() -> [String: String] {
        Dictionary(files(limit: 5_000).map { ($0.path, "\($0.bytes)-\($0.modified.timeIntervalSince1970)") }, uniquingKeysWith: { first, _ in first })
    }

    func changes(since before: [String: String]) -> [WorkspaceFile] {
        let after = snapshot()
        return files(limit: 5_000).filter { before[$0.path] != after[$0.path] }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    var totalBytes: Int64 { Self.size(of: root) }
    var isFull: Bool { totalBytes > Self.limitBytes }

    // MARK: Herkunft und Prüfbefund

    struct OriginEntry: Codable, Sendable { var origin: WorkspaceOrigin; var warning: String? }
    private var originsFile: URL { meta.appendingPathComponent("dateien.json") }

    func origins() -> [String: OriginEntry] {
        (try? Data(contentsOf: originsFile)).flatMap { try? JSONDecoder().decode([String: OriginEntry].self, from: $0) } ?? [:]
    }

    func mark(_ path: String, origin: WorkspaceOrigin, warning: String? = nil) {
        var all = origins()
        all[path] = OriginEntry(origin: origin, warning: warning)
        if let data = try? JSONEncoder().encode(all) { try? data.write(to: originsFile, options: .atomic) }
    }

    // MARK: Anhänge hineinlegen

    /// Material des Chats, das im Ordner liegen soll.
    struct Input: Sendable {
        var name: String
        var source: URL?
        /// Inhalt, falls es keine Datei gibt (ausgelesener Text, Screenshot).
        var data: Data?
        var origin: WorkspaceOrigin
    }

    /// Legt fehlende Anhänge an. Vorhandene bleiben unberührt: Das Modell darf mit ihnen gearbeitet haben.
    func add(_ inputs: [Input]) {
        guard !inputs.isEmpty else { return }
        try? prepare()
        let known = origins()
        for input in inputs {
            let name = Self.cleanName(input.name)
            let target = root.appendingPathComponent(name)
            guard !FileManager.default.fileExists(atPath: target.path), !isFull else { continue }
            var finding: FileInspector.Finding?
            if let source = input.source {
                finding = FileInspector.inspect(source)
                // Bedenkliche Originale bleiben draußen; der ausgelesene Text kommt als eigener Eintrag.
                if finding?.isBlocked == true { continue }
                do { try FileManager.default.copyItem(at: source, to: target) } catch { continue }
                try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
            } else if let data = input.data {
                guard (try? data.write(to: target, options: .atomic)) != nil else { continue }
                finding = FileInspector.inspectText(String(decoding: data.prefix(400_000), as: UTF8.self))
            }
            if known[name] == nil { mark(name, origin: input.origin, warning: finding?.message) }
        }
    }

    /// Dateiname ohne Pfadanteile und Steuerzeichen.
    static func cleanName(_ raw: String) -> String {
        let last = (raw as NSString).lastPathComponent
        let cleaned = String(last.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0 != "/" && $0 != ":" })
            .trimmingCharacters(in: .whitespaces)
        let name = cleaned.hasPrefix(".") ? String(cleaned.drop(while: { $0 == "." })) : cleaned
        return name.isEmpty ? "datei" : String(name.suffix(120))
    }

    /// Gleiche Namen unterscheiden: „a.csv“, „a (2).csv“.
    static func uniqueNames(_ names: [String]) -> [String] {
        var used: [String: Int] = [:]
        return names.map { raw in
            let name = cleanName(raw)
            let count = (used[name.lowercased()] ?? 0) + 1
            used[name.lowercased()] = count
            guard count > 1 else { return name }
            let ext = (name as NSString).pathExtension, stem = (name as NSString).deletingPathExtension
            return ext.isEmpty ? "\(stem) (\(count))" : "\(stem) (\(count)).\(ext)"
        }
    }

    // MARK: Zurücksetzen, wiederherstellen, löschen

    private var trashURL: URL {
        root.deletingLastPathComponent().appendingPathComponent(Self.trashName, isDirectory: true).appendingPathComponent(sessionID, isDirectory: true)
    }

    /// Archivieren und Papierkorb: Der Ordner verschwindet aus dem Chat und ist 24 Stunden lang noch zu retten.
    func retire(now: Date = Date()) {
        guard exists else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: trashURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: trashURL)
        do {
            try fm.moveItem(at: root, to: trashURL)
            try? fm.setAttributes([.modificationDate: now], ofItemAtPath: trashURL.path)
        } catch {
            AppLog.services.error("Arbeitsordner konnte nicht zurückgesetzt werden: \(error.localizedDescription)")
        }
    }

    /// Chat zurückgeholt: innerhalb der Schonfrist kommt der Ordner mit.
    @discardableResult
    func revive() -> Bool {
        let fm = FileManager.default
        guard !exists, fm.fileExists(atPath: trashURL.path) else { return false }
        return (try? fm.moveItem(at: trashURL, to: root)) != nil
    }

    /// Sofort und endgültig (Knopf „Zurücksetzen“, Chat endgültig gelöscht).
    func erase() {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: trashURL)
    }

    // MARK: Übersicht und Aufräumen

    static func usage(base: URL = CodingEnvironment.shared.outputDirectory) -> [WorkspaceUsage] {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return items.compactMap { url in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
            return WorkspaceUsage(id: url.lastPathComponent, bytes: size(of: url), lastUsed: lastChange(in: url))
        }
        .sorted { ($0.bytes, $1.id) > ($1.bytes, $0.id) }
    }

    /// Beim Start im Hintergrund: abgelaufene Schonfristen, Ordner ohne Chat und lange unbenutzte.
    /// - known: alle Chats der App (aktiv, Archiv, Papierkorb); retired: davon Archiv und Papierkorb.
    static func cleanUp(base: URL = CodingEnvironment.shared.outputDirectory, known: Set<String>, retired: Set<String>,
                        unusedAfterDays: Int, now: Date = Date()) {
        let fm = FileManager.default
        let trash = base.appendingPathComponent(trashName, isDirectory: true)
        for url in (try? fm.contentsOfDirectory(at: trash, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if now.timeIntervalSince(date) > grace { try? fm.removeItem(at: url) }
        }
        for url in (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [] {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let id = url.lastPathComponent
            // Nur Ordner mit Chat-Kennung anfassen, nie etwas, das jemand selbst hineingelegt hat.
            guard UUID(uuidString: id) != nil else { continue }
            let workspace = ChatWorkspace(sessionID: id, base: base)
            let idle = now.timeIntervalSince(lastChange(in: url))
            if !known.contains(id) || retired.contains(id) {
                // Frisch angelegte Ordner nie treffen (ein neuer Chat ist evtl. noch nicht gespeichert).
                if idle > 3600 { workspace.retire(now: now) }
            } else if unusedAfterDays > 0, idle > Double(unusedAfterDays) * 86_400 {
                workspace.retire(now: now)
            }
        }
    }

    static func size(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    private static func lastChange(in url: URL) -> Date {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        var latest = (try? url.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
        if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) {
            for case let file as URL in enumerator {
                if let date = try? file.resourceValues(forKeys: keys).contentModificationDate, date > latest { latest = date }
            }
        }
        return latest
    }
}

/// Dateien, die zum Chat gehören und das Zurücksetzen überleben: Kopien der Anhänge und Ergebnisse,
/// die im Chat gezeigt werden. Je Datei ein Ordner mit ihrer Kennung, damit der Name erhalten bleibt.
nonisolated enum ChatFileStore {
    static var root: URL { AppStorageLocation.root.appendingPathComponent("files", isDirectory: true) }

    static func url(id: UUID, name: String) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true).appendingPathComponent(ChatWorkspace.cleanName(name))
    }

    /// Kopiert (auf demselben Laufwerk ohne zusätzlichen Platz) und liefert den neuen Ort.
    static func keep(_ source: URL, id: UUID) throws -> URL {
        let target = url(id: id, name: source.lastPathComponent)
        let fm = FileManager.default
        if fm.fileExists(atPath: target.path) { return target }
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: source, to: target)
        return target
    }

    static func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent(id.uuidString, isDirectory: true))
    }
}
