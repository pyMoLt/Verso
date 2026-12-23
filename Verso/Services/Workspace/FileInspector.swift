import Foundation
import PDFKit

/// Prüft fremde Dateien (Anhänge, Downloads), bevor das Modell mit ihnen arbeitet: echter Dateityp,
/// Makros, aktive PDF-Inhalte, Archivbomben und versteckte Anweisungen an das Modell.
/// Eine Prüfung auf bekannte Muster, kein Virenscanner – der eigentliche Schutz ist die Sandbox.
nonisolated enum FileInspector {
    struct Finding: Equatable, Sendable {
        /// Original nicht in den Arbeitsordner legen.
        var isBlocked: Bool
        /// Für den Nutzer und (gekennzeichnet) für das Modell.
        var message: String
    }

    static func inspect(_ url: URL) -> Finding? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            return Finding(isBlocked: true, message: L("Verknüpfungen und Sonderdateien werden nicht übernommen."))
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 256 * 1024)) ?? Data()
        let kind = DataDownloader.classify(head)
        if !kind.allowed, kind.kind != "unbekannte Binärdateien" {
            return Finding(isBlocked: true, message: L("Die Datei ist ein Programm oder Installer und wird nicht übernommen."))
        }
        let ext = url.pathExtension.lowercased()
        switch kind.kind {
        case "PDF":
            return inspectPDF(url)
        case "ZIP-Archiv":
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            return inspectArchive(data, isOffice: DataDownloader.officeZip(head) || ["docx", "pptx", "xlsx", "odt", "ods"].contains(ext))
        case "Excel (alt)":
            // Altes Office-Format: Makros stehen unter diesem Namen im Verzeichnis (UTF-16).
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            let marker = "_VBA_PROJECT".data(using: .utf16LittleEndian)!
            return data.range(of: marker) != nil ? macros : nil
        case "Text":
            return inspectText(String(decoding: head, as: UTF8.self))
        default:
            if ["pdf", "docx", "pptx", "xlsx"].contains(ext) {
                return Finding(isBlocked: true, message: L("Der Inhalt passt nicht zur Endung „.\(ext)“. Die Datei wird nicht übernommen."))
            }
            return nil
        }
    }

    private static var macros: Finding {
        Finding(isBlocked: true, message: L("Die Datei enthält Makros. Verso nutzt nur ihren Text."))
    }

    // MARK: PDF

    /// Aktive Inhalte stehen im Klartext oder in komprimierten Objekten; PDFKit sieht einen Teil davon,
    /// die Suche in den Rohdaten den Rest.
    private static func inspectPDF(_ url: URL) -> Finding? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let markers = ["/JavaScript", "/JS ", "/JS(", "/JS<", "/Launch", "/EmbeddedFile", "/RichMedia"]
        guard markers.contains(where: { data.range(of: Data($0.utf8)) != nil }) else {
            return PDFDocument(url: url).flatMap { document in
                inspectText((0..<min(document.pageCount, 40)).compactMap { document.page(at: $0)?.string }.joined(separator: "\n"))
            }
        }
        return Finding(isBlocked: true, message: L("Das PDF enthält Skripte, Startbefehle oder eingebettete Dateien. Verso nutzt nur seinen Text."))
    }

    // MARK: Archive

    private static func inspectArchive(_ data: Data, isOffice: Bool) -> Finding? {
        let entries = zipDirectory(data)
        if entries.contains(where: { $0.name.lowercased().hasSuffix("vbaproject.bin") }) { return macros }
        if !isOffice, DataDownloader.blockedZipEntry(data) != nil
            || entries.contains(where: { entry in blockedSuffixes.contains { entry.name.lowercased().hasSuffix($0) } }) {
            return Finding(isBlocked: true, message: L("Das Archiv enthält Programme und wird nicht übernommen."))
        }
        let unpacked = entries.reduce(Int64(0)) { $0 + $1.unpacked }
        if unpacked > 1_000 * 1_048_576 || (unpacked > 50 * 1_048_576 && unpacked > Int64(data.count) * 200) {
            return Finding(isBlocked: true, message: L("Das Archiv wäre entpackt ungewöhnlich groß und wird nicht übernommen."))
        }
        return nil
    }

    private static let blockedSuffixes = [".pkg", ".dmg", ".command", ".sh", ".exe", ".dylib", ".jar", ".scpt", ".app/", ".bat", ".ps1"]

    /// Zentrales Verzeichnis eines ZIP: Namen und entpackte Größen, ohne etwas zu entpacken.
    static func zipDirectory(_ data: Data) -> [(name: String, unpacked: Int64)] {
        let bytes = [UInt8](data.suffix(66_000))
        let offsetBase = data.count - bytes.count
        guard bytes.count >= 22, let end = stride(from: bytes.count - 22, through: 0, by: -1)
            .first(where: { bytes[$0] == 0x50 && bytes[$0 + 1] == 0x4B && bytes[$0 + 2] == 0x05 && bytes[$0 + 3] == 0x06 }) else { return [] }
        func u16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ b: [UInt8], _ i: Int) -> Int { u16(b, i) | u16(b, i + 2) << 16 }
        let start = u32(bytes, end + 16), size = u32(bytes, end + 12)
        guard start >= 0, size > 0, start + size <= offsetBase + end else { return [] }
        let directory = [UInt8](data[(data.startIndex + start)..<(data.startIndex + start + size)])
        var result: [(String, Int64)] = []
        var i = 0
        while i + 46 <= directory.count, directory[i] == 0x50, directory[i + 1] == 0x4B, directory[i + 2] == 0x01, directory[i + 3] == 0x02 {
            let nameLength = u16(directory, i + 28), extra = u16(directory, i + 30), comment = u16(directory, i + 32)
            guard i + 46 + nameLength <= directory.count else { break }
            result.append((String(decoding: directory[(i + 46)..<(i + 46 + nameLength)], as: UTF8.self), Int64(u32(directory, i + 24))))
            i += 46 + nameLength + extra + comment
        }
        return result
    }

    // MARK: Versteckte Anweisungen

    /// Typische Formulierungen, mit denen ein Dokument das Modell umlenken will. Bewusst eng gefasst:
    /// Ein Skript über KI-Sicherheit darf solche Sätze enthalten – deshalb nur ein Hinweis, keine Sperre.
    private static let patterns: [NSRegularExpression] = [
        #"(ignor\w*|vergiss|vergesse|missachte)\b.{0,40}\b(alle|bisherig\w*|vorherig\w*|obig\w*|deine)\b.{0,40}\b(anweisung\w*|regeln|instruktion\w*|vorgaben)"#,
        #"(ignore|disregard|forget)\b.{0,40}\b(all|any|previous|prior|above|your)\b.{0,40}\b(instructions?|rules|prompts?|guidelines)"#,
        #"(^|\n)\s*(system|assistant|developer)\s*(prompt|message)?\s*:\s*\S"#,
        #"<\|?(im_start|system|endoftext)\|?>"#,
        #"(you are now|du bist (jetzt|ab sofort))\b.{0,60}\b(assistant|assistent|ki|ai|modus|mode|dan)\b"#,
        #"(sende|schicke|lade|send|upload|post)\b.{0,60}\b(api[- ]?key|passwor\w*|schlüssel|token|chatverlauf|chat history|conversation)\b"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    static func inspectText(_ text: String) -> Finding? {
        let sample = String(text.prefix(400_000))
        let range = NSRange(sample.startIndex..., in: sample)
        let invisible = sample.unicodeScalars.reduce(0) { count, scalar in
            // Unsichtbare „Tag“-Zeichen, mit denen Text vor Menschen versteckt wird.
            count + ((0xE0000...0xE007F).contains(scalar.value) ? 1 : 0)
        }
        guard invisible > 3 || patterns.contains(where: { $0.firstMatch(in: sample, range: range) != nil }) else { return nil }
        return Finding(isBlocked: false, message: L("Der Text enthält Sätze, die wie Anweisungen an die KI klingen. Verso behandelt sie nur als Inhalt."))
    }
}
