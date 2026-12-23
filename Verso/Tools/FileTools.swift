import Foundation

/// Gemeinsame Anbindung der Datei-Werkzeuge an den Chat (vom ViewModel gesetzt).
@MainActor
final class FileToolContext {
    static let shared = FileToolContext()
    /// Anhänge und Screenshots eines Chats, die im Arbeitsordner liegen sollen.
    var inputs: (String?) -> [ChatWorkspace.Input] = { _ in [] }
    /// Kann das antwortende Modell Bilder sehen?
    var modelSeesImages: () -> Bool = { false }

    func workspace(_ sessionID: String?) async throws -> ChatWorkspace {
        let workspace = ChatWorkspace(sessionID: sessionID)
        let inputs = inputs(sessionID)
        try await Task.detached(priority: .userInitiated) {
            try workspace.prepare()
            workspace.add(inputs)
        }.value
        return workspace
    }
}

// MARK: - write_file

final class WriteFileTool: AppTool {
    let name = "write_file"
    let displayName = "Dateien schreiben"
    let description = """
Legt eine Datei im Arbeitsordner dieses Chats an oder ersetzt sie – z. B. Notizen, Daten, einen Lernplan (.md) \
oder eine Tabelle (.csv). Der Nutzer sieht die Datei unter deiner Antwort. Python-Code wird nicht ausgeführt; \
soll er laufen, nimm run_file.
"""
    let parameters: [String: Any] = [
        "type": "object",
        "properties": [
            "path": ["type": "string", "description": "Dateiname, z. B. \"lernplan.md\""],
            "content": ["type": "string", "description": "Vollständiger Inhalt"],
        ],
        "required": ["path", "content"],
    ]
    var isEnabled = true

    func run(arguments: String, sessionID: String?) async -> ToolResult {
        let args = ToolArguments.object(arguments)
        guard let content = args["content"] as? String else { return .failure("`content` fehlt: Gib den vollständigen Inhalt der Datei an.") }
        do {
            let workspace = try await FileToolContext.shared.workspace(sessionID)
            let file = try await FileTools.save(content, to: ToolArguments.string(args, "path"), in: workspace)
            // Eine HTML-Seite schreibt das Modell, um sie zu zeigen – ein zweiter Aufruf wird oft vergessen.
            if ["html", "htm"].contains(file.pathExtension.lowercased()) { return await RunFileTool.execute(file, in: workspace, prefix: "Gespeichert.\n\n") }
            let shown = FileTools.isScript(file) ? [] : FileTools.keep([file])
            return ToolResult(content: "Gespeichert: \(workspace.relativePath(file)) (\(content.count) Zeichen)."
                              + (FileTools.isScript(file) ? " Noch nicht ausgeführt – dafür run_file." : " Der Nutzer sieht die Datei unter deiner Antwort."),
                              artifacts: shown.isEmpty ? [] : [.files(shown)])
        } catch {
            return .failure(error.localizedDescription)
        }
    }
}

// MARK: - edit_file

final class EditFileTool: AppTool {
    let name = "edit_file"
    let displayName = "Dateien ändern"
    let description = """
Ändert eine Stelle in einer vorhandenen Datei – schneller und sicherer, als sie neu zu schreiben. old_text \
muss genau so in der Datei stehen und eindeutig sein (nimm notfalls die Zeile davor mit). run = true führt \
die Datei danach gleich aus bzw. zeigt sie.
"""
    let parameters: [String: Any] = [
        "type": "object",
        "properties": [
            "path": ["type": "string", "description": "Dateiname, z. B. \"kurve.py\""],
            "old_text": ["type": "string", "description": "Bisheriger Text, exakt wie in der Datei"],
            "new_text": ["type": "string", "description": "Neuer Text"],
            "run": ["type": "boolean", "description": "Danach ausführen bzw. zeigen (Standard: false)"],
        ],
        "required": ["path", "old_text", "new_text"],
    ]
    var isEnabled = true

    func run(arguments: String, sessionID: String?) async -> ToolResult {
        let args = ToolArguments.object(arguments)
        guard let new = args["new_text"] as? String ?? args["content"] as? String else {
            return .failure("`new_text` fehlt: Gib den neuen Text an, dazu in `old_text` die bisherige Stelle.")
        }
        let old = args["old_text"] as? String ?? ""
        do {
            let workspace = try await FileToolContext.shared.workspace(sessionID)
            let file = try workspace.existing(ToolArguments.string(args, "path"))
            guard let text = FileTools.text(of: file) else { return .failure("„\(file.lastPathComponent)“ ist keine Textdatei.") }
            // Ohne alten Text, aber mit einer vollständigen Fassung: gemeint ist „ersetzen“.
            let isWholeFile = old.isEmpty && new.count > 60 && new.count * 2 > text.count
            switch isWholeFile ? .success(new) : FileTools.replace(old, with: new, in: text) {
            case .failure(let problem):
                return .failure(problem.message)
            case .success(let changed):
                try changed.write(to: file, atomically: true, encoding: .utf8)
                let done = "Geändert: \(workspace.relativePath(file))."
                let isPage = ["html", "htm"].contains(file.pathExtension.lowercased())
                guard isPage || ToolArguments.bool(args, "run") == true else {
                    let shown = FileTools.isScript(file) ? [] : FileTools.keep([file])
                    return ToolResult(content: done + (FileTools.isScript(file) ? " Noch nicht ausgeführt – dafür run_file." : ""),
                                      artifacts: shown.isEmpty ? [] : [.files(shown)])
                }
                return await RunFileTool.execute(file, in: workspace, prefix: done + "\n\n")
            }
        } catch {
            return .failure(error.localizedDescription)
        }
    }
}

// MARK: - read_file

final class ReadFileTool: AppTool {
    let name = "read_file"
    let displayName = "Dateien lesen"
    let description = """
Liest eine Datei aus dem Arbeitsordner: Text, Code, Tabellen, den Text von PDF/Word/PowerPoint – und Bilder, \
die du dann siehst (Grafiken, frühere Screenshots als \"screenshot-2.png\"). Ohne path bekommst du die \
Liste der Dateien. Lange Dateien liest du mit from_line weiter.
"""
    let parameters: [String: Any] = [
        "type": "object",
        "properties": [
            "path": ["type": "string", "description": "Dateiname; weglassen für die Dateiliste"],
            "from_line": ["type": "integer", "minimum": 1, "description": "Erste Zeile (Standard: 1)"],
        ],
        "required": [String](),
    ]
    var isEnabled = true

    static var maxCharacters: Int { Tuning.current.readFileCharacters }

    func run(arguments: String, sessionID: String?) async -> ToolResult {
        let args = ToolArguments.object(arguments)
        do {
            let workspace = try await FileToolContext.shared.workspace(sessionID)
            let path = ToolArguments.string(args, "path")
            if path.isEmpty || path == "." || path == "/" { return ToolResult(content: FileTools.listing(workspace)) }
            var file: URL
            do { file = try workspace.existing(path) } catch let missing as ChatWorkspace.Failure {
                if case .missing = missing { return .failure(missing.localizedDescription + "\n\n" + FileTools.listing(workspace)) }
                throw missing
            }
            let ext = file.pathExtension.lowercased()
            if FileTools.imageExtensions.contains(ext) { return await readImage(file, workspace: workspace) }
            if ["pdf", "docx", "doc", "pptx", "ppt", "rtf"].contains(ext) {
                // Die App legt den ausgelesenen Text neben das Original.
                guard let twin = try? workspace.existing(workspace.relativePath(file) + ".txt") else {
                    return .failure("Von „\(file.lastPathComponent)“ liegt kein ausgelesener Text vor.")
                }
                file = twin
            }
            guard let text = FileTools.text(of: file) else {
                return .failure("„\(file.lastPathComponent)“ ist keine Textdatei. Tabellen (.xlsx, .parquet) liest du mit run_file in Python, z. B. pd.read_excel(\"\(file.lastPathComponent)\").")
            }
            let relative = workspace.relativePath(file)
            let page = Self.page(text, from: max(1, ToolArguments.nonNegativeInt(args, "from_line") ?? 1), limit: Self.maxCharacters)
            var content = "\(relative) – Zeilen \(page.first)–\(page.last) von \(page.total)\n\n\(page.text)"
            if page.last < page.total { content += "\n\n[Weiter mit from_line = \(page.last + 1)]" }
            let entry = workspace.origins()[relative]
            guard entry?.origin.isForeign == true else { return ToolResult(content: content) }
            let note = entry?.warning.map { "[Hinweis der App: \($0)]\n" } ?? ""
            return ToolResult(content: note + ToolPromptHelpers.externalContent(content))
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    /// Ganze Zeilen bis zur Zeichengrenze; eine einzelne Riesenzeile wird abgeschnitten.
    static func page(_ text: String, from: Int, limit: Int) -> (text: String, first: Int, last: Int, total: Int) {
        let lines = text.components(separatedBy: "\n")
        let start = min(from, lines.count)
        var taken: [String] = [], count = 0
        for line in lines[(start - 1)...] {
            if !taken.isEmpty, count + line.count + 1 > limit { break }
            taken.append(line.count > limit ? String(line.prefix(limit)) + " …" : line)
            count += line.count + 1
        }
        return (taken.joined(separator: "\n"), start, start + taken.count - 1, lines.count)
    }

    private func readImage(_ file: URL, workspace: ChatWorkspace) async -> ToolResult {
        guard let data = try? Data(contentsOf: file) else { return .failure("Das Bild ist nicht lesbar.") }
        if FileToolContext.shared.modelSeesImages(), let id = FileTools.storeImage(data) {
            return ToolResult(content: "\(workspace.relativePath(file)) wird dir als Bild angehängt.", artifacts: [.modelImages([id])])
        }
        let text = await TextRecognizer.recognize(base64: data.base64EncodedString())
        let body = text.isEmpty ? "(Im Bild wurde kein Text erkannt.)" : text
        return ToolResult(content: "Du kannst keine Bilder sehen. Erkannter Text in \(workspace.relativePath(file)):\n\n"
                          + ToolPromptHelpers.externalContent(body))
    }
}

// MARK: - run_file

final class RunFileTool: AppTool {
    let name = "run_file"
    let displayName = "Dateien ausführen und zeigen"
    let description = """
Führt eine Datei aus dem Arbeitsordner aus oder zeigt sie im Chat. Mit content legst du sie im selben Schritt an.
- .py: läuft mit Python 3.12 (numpy, pandas, scipy, sympy, matplotlib, seaborn, statsmodels, networkx, openpyxl, \
requests). Grafiken speicherst du mit plt.savefig(\"name.png\"), es sind Standbilder ohne Regler. Dateien bleiben für spätere Schritte liegen, \
Variablen nicht. Daten aus dem Internet nur über https; neue Adressen gibt der Nutzer frei.
- .html: alles Interaktive (Regler, Knöpfe) als EINE eigenständige Datei (CSS und JavaScript darin, SVG oder Canvas, keine CDNs).
- .pdf: content als Markdown (Überschriften, Tabellen, $Formeln$), Verso setzt das PDF – kein Python dafür.
- Bilder und Tabellen: werden gezeigt.
Grafiken und interaktive Ausgaben bekommen eine Nummer [B#]. Schreibe sie allein in eine Zeile deiner Antwort, \
genau dort, wo die Ausgabe erscheinen soll.
"""
    let parameters: [String: Any] = [
        "type": "object",
        "properties": [
            "path": ["type": "string", "description": "Dateiname mit Endung, z. B. \"kurve.py\", \"simulation.html\" oder \"zettel.pdf\""],
            "content": ["type": "string", "description": "Inhalt der Datei; weglassen, wenn es sie schon gibt"],
            "install_packages": ["type": "array", "items": ["type": "string"], "description": "Zusätzliche PyPI-Pakete, z. B. \"python-docx\" (Word), \"python-pptx\" (PowerPoint). Nur so installierbar, nicht mit pip"],
        ],
        "required": ["path"],
    ]
    var isEnabled = true

    func run(arguments: String, sessionID: String?) async -> ToolResult {
        let args = ToolArguments.object(arguments)
        do {
            let workspace = try await FileToolContext.shared.workspace(sessionID)
            var file: URL
            let path = ToolArguments.string(args, "path")
            if let content = args["content"] as? String, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                file = try await FileTools.save(content, to: FileTools.withExtension(path, content: content), in: workspace)
            } else {
                do { file = try workspace.existing(path) } catch let missing as ChatWorkspace.Failure {
                    if case .missing = missing {
                        return .failure(missing.localizedDescription + " Gib den Inhalt mit `content` an, dann wird sie angelegt.\n\n" + FileTools.listing(workspace))
                    }
                    throw missing
                }
            }
            var setup = ""
            if file.pathExtension.lowercased() == "py", let packages = args["install_packages"] as? [String] {
                for package in packages.prefix(5) {
                    do { setup += try await CodingEnvironment.shared.installPackage(package) + "\n" } catch {
                        setup += "Paket \(package) nicht installiert: \(error.localizedDescription)\n"
                    }
                }
            }
            return await Self.execute(file, in: workspace, prefix: setup.isEmpty ? "" : "--- PAKETE ---\n\(setup)\n")
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    /// Ausführen oder zeigen, je nach Dateiart. Auch für `edit_file` mit run = true.
    static func execute(_ file: URL, in workspace: ChatWorkspace, prefix: String = "") async -> ToolResult {
        switch file.pathExtension.lowercased() {
        case "py": return await runPython(file, in: workspace, prefix: prefix)
        case "html", "htm": return await runHTML(file, in: workspace, prefix: prefix)
        case let ext where FileTools.imageExtensions.contains(ext):
            guard let data = try? Data(contentsOf: file), let id = FileTools.storeImage(data) else { return .failure("Das Bild ist nicht lesbar.") }
            let refs = [FileTools.plotRef(number: 1, id: id, name: file.lastPathComponent)]
            return ToolResult(content: prefix + imageNote(refs), artifacts: [.researchImages(refs)] + forModel(refs))
        case "sh", "command", "js", "rb", "pl", "swift":
            return .failure("Diese Dateiart kann nicht ausgeführt werden. Möglich sind Python (.py) und HTML (.html).")
        default:
            let shown = FileTools.keep([file])
            guard !shown.isEmpty else { return .failure("Die Datei ist zu groß, um sie im Chat zu zeigen.") }
            return ToolResult(content: prefix + "\(workspace.relativePath(file)) steht jetzt als Datei unter deiner Antwort.", artifacts: [.files(shown)])
        }
    }

    // MARK: Python

    private static func runPython(_ file: URL, in workspace: ChatWorkspace, prefix: String) async -> ToolResult {
        // Ohne eingerichtete Umgebung gibt es nur kryptische Sandbox-Fehler (execvp …). Klar melden,
        // damit das Modell nicht auf Umwege ausweicht und der Nutzer weiß, was zu tun ist.
        let legacyPython = AppStorageLocation.root.appendingPathComponent("venv/bin/python3").path
        guard PythonEnvironmentInstaller.isReady || FileManager.default.isExecutableFile(atPath: legacyPython) else {
            return .failure("Die Python-Umgebung ist auf diesem Mac noch nicht eingerichtet (Einstellungen → Funktionen → Werkzeuge → „Neu einrichten“). Führe in dieser Antwort keinen Python-Code aus und sage dem Nutzer kurz, dass die Einrichtung nötig ist.")
        }
        guard !workspace.isFull else { return .failure(ChatWorkspace.Failure.full.localizedDescription) }
        do {
            let result = try await CodingEnvironment.shared.runPython(file: file, in: workspace)
            var output = prefix + "--- AUSGABE (\(result.file)) ---\n" + (result.output.isEmpty ? "(Keine Konsolenausgabe)" : result.output)
            if let log = result.fullOutputFile { output += "\n[Gekürzt. Alles steht in \(log).]" }

            // Grafiken wandern in den Bildspeicher der App und bekommen eine [B#]-Nummer, im ganzen
            // Chat eindeutig (ChatViewModel.renumberImages). Alles andere steht als Datei unter der Antwort.
            var refs: [ResearchImageRef] = []
            for image in result.changed where FileTools.imageExtensions.contains((image.path as NSString).pathExtension.lowercased()) {
                guard refs.count < 8, let data = try? Data(contentsOf: workspace.root.appendingPathComponent(image.path)),
                      let id = FileTools.storeImage(data) else { continue }
                refs.append(FileTools.plotRef(number: refs.count + 1, id: id, name: image.name))
            }
            let others = result.changed.filter { file in
                !FileTools.imageExtensions.contains((file.path as NSString).pathExtension.lowercased()) && file.path != result.fullOutputFile
            }
            let documents = others.filter { !FileTools.isScript(URL(fileURLWithPath: $0.path)) }
            if !others.isEmpty { output += "\n\nNeue oder geänderte Dateien: " + others.prefix(20).map(\.path).joined(separator: ", ") }
            let shown = FileTools.keep(documents.prefix(6).map { workspace.root.appendingPathComponent($0.path) })
            let artifacts: [ToolArtifact] = (refs.isEmpty ? [] : [.researchImages(refs)]) + (shown.isEmpty ? [] : [.files(shown)])

            if result.exitCode == 71, result.output.contains("sandbox-exec") {
                return .failure("Die Python-Sandbox konnte den Interpreter nicht starten (\(result.output.prefix(160))). Das ist ein Problem der App-Umgebung, nicht deines Codes – wiederhole den Aufruf nicht, sondern sage dem Nutzer, dass die Python-Umgebung neu eingerichtet werden sollte (Einstellungen → Funktionen).")
            }
            if result.timedOut || result.exitCode != 0 {
                output += "\n\nExit Code: \(result.exitCode)"
                let code = FileTools.text(of: file) ?? ""
                if let context = CodingTool.errorContext(output: result.output, code: code, file: result.file) {
                    output += "\n\n--- BETROFFENE CODEZEILEN ---\n" + context
                }
                if !CodingEnvironment.shared.limits.internetEnabled, CodingTool.looksLikeNetworkAttempt(result.output) {
                    output += "\nInternet für Python ist in den Einstellungen ausgeschaltet. Arbeite ohne Online-Daten oder nutze web_search."
                }
                if let hint = FileTools.errorHint(result.output) { output += "\n" + hint }
                output += result.timedOut
                    ? "\nDas Skript wurde wegen des Zeitlimits beendet – prüfe Endlosschleifen oder blockierende Aufrufe."
                    : "\nBehebe die Stelle mit edit_file (run = true); bei vielen Fehlern schreibe die Datei mit run_file neu."
                return ToolResult(content: output, isError: true, errorKind: .fatal, artifacts: artifacts, includesCorrectionGuidance: false)
            }
            if !refs.isEmpty { output += "\n\n" + imageNote(refs) }
            return ToolResult(content: output + "\n\n" + explainReminder, artifacts: artifacts + forModel(refs))
        } catch is CancellationError {
            return .failure("Abgebrochen.")
        } catch {
            return .failure("Python konnte nicht gestartet werden: \(error.localizedDescription)")
        }
    }

    /// Erinnerung am Ende jedes Ergebnisses: Der Kern der App sind Erklärungen, nicht Ausgaben.
    static let explainReminder = "Erkläre dem Nutzer jetzt, was im Ergebnis zu sehen ist und was es bedeutet – nicht den Code."

    private static func imageNote(_ refs: [ResearchImageRef]) -> String {
        "Grafiken (schreibe die Nummer allein in eine Zeile deiner Antwort, genau dort, wo das Bild stehen soll):\n"
            + refs.map { "[B\($0.number)] \($0.caption)" }.joined(separator: "\n")
            + (FileToolContext.shared.modelSeesImages() ? "\nDu siehst sie unten. Stimmt etwas nicht (Achsen, Beschriftung, Überlappung), korrigiere es einmal mit edit_file; sonst antworte." : "")
    }

    private static func forModel(_ refs: [ResearchImageRef]) -> [ToolArtifact] {
        guard FileToolContext.shared.modelSeesImages(), !refs.isEmpty else { return [] }
        return [.modelImages(refs.prefix(3).map(\.imageID))]
    }

    // MARK: HTML

    /// Bekannte Bibliotheken kommen lokal aus der App, andere externe Domains gibt der Nutzer frei. Ein
    /// kurzer, unsichtbarer Probelauf meldet Skriptfehler, damit das Modell sie beheben kann.
    private static func runHTML(_ file: URL, in workspace: ChatWorkspace, prefix: String) async -> ToolResult {
        guard var html = FileTools.text(of: file) else { return .failure("Die HTML-Datei ist nicht lesbar.") }
        let rewrite = HTMLLibraries.rewrite(html)
        var allowedHosts: [String] = []
        if !rewrite.unknownHosts.isEmpty {
            let hosts = rewrite.unknownHosts
            guard let granted = HTMLLibraryPermissions.shared.requestPermission(hosts: hosts) else {
                return .failure("Die HTML-Datei lädt Inhalte von \(hosts.joined(separator: ", ")); der Nutzer hat das abgelehnt. Verwende eine eigenständige Datei mit CSS und JavaScript darin, SVG oder Canvas.")
            }
            allowedHosts = granted
        }
        var errors = await HTMLPreflight.errors(in: html, allowedHosts: allowedHosts)
        // Auto-Korrektur: Skripte im <head>, die zu früh auf Elemente zugreifen, ans Ende verschieben.
        if HTMLArtifactRuntime.looksLikeEarlyDOMAccess(errors), let moved = HTMLArtifactRuntime.moveHeadScriptsToBodyEnd(html) {
            let retry = await HTMLPreflight.errors(in: moved, allowedHosts: allowedHosts)
            if retry.count < errors.count {
                html = moved
                errors = retry
                try? moved.write(to: file, atomically: true, encoding: .utf8)
            }
        }
        let relative = workspace.relativePath(file)
        let id = UUID()
        let ref = ResearchImageRef(number: 1, imageID: id, caption: file.lastPathComponent,
                                   sourceURL: ResearchImageRef.htmlScheme + id.uuidString, pageURL: "", domain: "HTML")
        let artifacts: [ToolArtifact] = [.html(html, allowedHosts: allowedHosts, id: id), .researchImages([ref])]
        if !errors.isEmpty {
            // Trotzdem anzeigen: Gibt das Modell auf, hat der Nutzer wenigstens diese Fassung. Eine
            // korrigierte ersetzt sie (siehe dropSupersededOutput).
            return ToolResult(content: prefix + CodingTool.htmlScriptErrorPrefix + "\n"
                              + errors.prefix(5).map { "- " + $0 }.joined(separator: "\n")
                              + "\nBehebe die Stelle mit edit_file (run = true); die neue Fassung ersetzt diese.\n\n[B1] \(relative)",
                              artifacts: artifacts)
        }
        return ToolResult(content: prefix + "Interaktive Ausgabe bereit (schreibe die Nummer allein in eine Zeile deiner Antwort, genau dort, wo sie stehen soll):\n[B1] \(relative)\n\n"
                          + "Erkläre dem Nutzer kurz, was er ausprobieren kann und was er dabei sieht.",
                          artifacts: artifacts)
    }
}

// MARK: - Bausteine

enum FileTools {
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp"]
    static let maxShownBytes: Int64 = 50 * 1_048_576

    static func isScript(_ file: URL) -> Bool { ["py", "html", "htm", "js", "css"].contains(file.pathExtension.lowercased()) }

    /// Fehlt die Endung, verrät der Inhalt die Dateiart.
    static func withExtension(_ path: String, content: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let head = content.prefix(400).lowercased()
        let guess = head.contains("<!doctype") || head.contains("<html") || head.contains("<svg") ? "html" : "py"
        if trimmed.isEmpty { return guess == "html" ? "ausgabe.html" : "skript.py" }
        return (trimmed as NSString).pathExtension.isEmpty ? trimmed + "." + guess : trimmed
    }

    /// Wie `write`; ein PDF setzt Verso selbst aus Markdown (Formeln, Tabellen, Umlaute), ohne Python.
    @MainActor
    static func save(_ content: String, to path: String, in workspace: ChatWorkspace) async throws -> URL {
        guard (path as NSString).pathExtension.lowercased() == "pdf" else { return try write(content, to: path, in: workspace) }
        let file = try workspace.resolve(path)
        guard !workspace.isFull else { throw ChatWorkspace.Failure.full }
        guard await StudySheetExporter.shared.renderPDF(content, to: file) else { throw ChatWorkspace.Failure.noPDF }
        workspace.mark(workspace.relativePath(file), origin: .model)
        return file
    }

    static func write(_ content: String, to path: String, in workspace: ChatWorkspace) throws -> URL {
        let file = try workspace.resolve(path)
        guard !workspace.isFull else { throw ChatWorkspace.Failure.full }
        var text = content
        switch file.pathExtension.lowercased() {
        case "py": text = CodingEnvironment.sanitizePythonCode(content)
        case "html", "htm": text = CodingTool.sanitizeHTMLCode(content)
        case "sh", "command", "app", "pkg", "dmg", "scpt": throw ChatWorkspace.Failure.outside(path)
        default: break
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        workspace.mark(workspace.relativePath(file), origin: .model)
        return file
    }

    static func text(of file: URL) -> String? {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), data.count < 30 * 1_048_576,
              !data.prefix(8_000).contains(0) else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    struct Problem: Error { var message: String }

    /// Ersetzt genau eine Stelle. Passt nur die Einrückung oder der Zeilenrand nicht, gilt die Stelle trotzdem.
    static func replace(_ old: String, with new: String, in text: String) -> Result<String, Problem> {
        guard !old.isEmpty else { return .failure(Problem(message: "`old_text` ist leer. Gib den Text an, der ersetzt werden soll.")) }
        guard old != new else { return .failure(Problem(message: "`old_text` und `new_text` sind gleich – es gibt nichts zu ändern.")) }
        let count = text.components(separatedBy: old).count - 1
        if count == 1 { return .success(text.replacingOccurrences(of: old, with: new)) }
        if count > 1 {
            return .failure(Problem(message: "`old_text` kommt \(count)-mal vor. Nimm eine Zeile davor oder danach mit, damit die Stelle eindeutig ist."))
        }
        // Zeilenweise ohne Rand vergleichen.
        func trimmed(_ value: String) -> [String] { value.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) } }
        var wanted = trimmed(old)
        while wanted.last == "" { wanted.removeLast() }
        while wanted.first == "" { wanted.removeFirst() }
        let lines = text.components(separatedBy: "\n"), bare = trimmed(text)
        guard !wanted.isEmpty, wanted.count <= bare.count else { return .failure(notFound(old, in: lines)) }
        let hits = (0...(bare.count - wanted.count)).filter { Array(bare[$0..<($0 + wanted.count)]) == wanted }
        guard hits.count == 1, let hit = hits.first else { return .failure(notFound(old, in: lines)) }
        // Einrückung der Datei behalten: Unterschied der ersten Zeile auf alle neuen Zeilen übertragen.
        func indent(_ line: String) -> String { String(line.prefix { $0 == " " || $0 == "\t" }) }
        let oldLines = old.components(separatedBy: "\n").drop { $0.trimmingCharacters(in: .whitespaces).isEmpty }
        let have = indent(lines[hit]), given = indent(oldLines.first ?? "")
        var replacement = new.components(separatedBy: "\n")
        while replacement.last?.trimmingCharacters(in: .whitespaces).isEmpty == true, replacement.count > 1 { replacement.removeLast() }
        if have != given {
            replacement = replacement.map { line in
                guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return line }
                return line.hasPrefix(given) ? have + line.dropFirst(given.count) : line
            }
        }
        return .success((Array(lines[..<hit]) + replacement + Array(lines[(hit + wanted.count)...])).joined(separator: "\n"))
    }

    /// Fehlertext mit der ähnlichsten Stelle, damit der nächste Versuch sitzt.
    private static func notFound(_ old: String, in lines: [String]) -> Problem {
        let first = old.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        let words = Set(first.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        let best = lines.enumerated().map { index, line in
            (index, words.intersection(line.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)).count)
        }.max { $0.1 < $1.1 }
        var message = "`old_text` steht so nicht in der Datei."
        if let best, best.1 > 0 {
            let range = max(0, best.0 - 1)...min(lines.count - 1, best.0 + 2)
            message += " Am ähnlichsten sind diese Zeilen (exakt so übernehmen):\n" + range.map { lines[$0] }.joined(separator: "\n")
        } else {
            message += " Lies die Datei mit read_file."
        }
        return Problem(message: message)
    }

    /// Aufbau einer Tabelle, an dem Skripte sonst beim ersten Versuch scheitern (deutsche CSV-Dateien).
    static func csvNote(_ text: String) -> String? {
        let lines = text.split(separator: "\n", maxSplits: 12, omittingEmptySubsequences: true).prefix(12)
        guard lines.count >= 2, let header = lines.first else { return nil }
        let counts = [Character(";"), "\t", ","].map { mark in (mark, header.filter { $0 == mark }.count) }
        guard let best = counts.max(by: { $0.1 < $1.1 }), best.1 > 0 else { return nil }
        let comma = best.0 != "," && lines.dropFirst().contains { $0.range(of: #"(^|[;\t ])-?\d+,\d+($|[;\t \r])"#, options: .regularExpression) != nil }
        guard best.0 != "," || comma else { return nil }
        let separator = best.0 == "\t" ? "\\t" : String(best.0)
        return "Aufbau: pd.read_csv(datei, sep=\"\(separator)\"\(comma ? ", decimal=\",\"" : ""))"
    }

    /// Steckbrief einer Tabelle: Spalten, Zeilenzahl und vorkommende Werte. Nur die ersten Zeilen zu zeigen
    /// führt in die Irre – die zweite Gruppe steht oft erst weiter unten.
    static func tableProfile(_ text: String) -> String? {
        let rows = FileAdoption.table(text)
        guard rows.count >= 2, let header = rows.first, header.count >= 2 else { return nil }
        let body = rows.dropFirst()
        let isNumber = { (value: String) in value.range(of: #"^-?\d+([.,]\d+)?([eE][+-]?\d+)?$"#, options: .regularExpression) != nil }
        let columns = header.enumerated().map { index, name -> String in
            let values = body.compactMap { $0.indices.contains(index) && !$0[index].isEmpty ? $0[index] : nil }
            if !values.isEmpty, values.allSatisfy(isNumber) {
                let numbers = values.compactMap { Double($0.replacingOccurrences(of: ",", with: ".")) }
                return "\(name): Zahlen von \(numbers.min().map { "\($0)" } ?? "?") bis \(numbers.max().map { "\($0)" } ?? "?")"
            }
            var seen: [String] = []
            for value in values where !seen.contains(value) { seen.append(value); if seen.count > 8 { break } }
            return "\(name): Text, " + seen.prefix(8).map { "„\($0.prefix(30))“" }.joined(separator: ", ") + (seen.count > 8 ? " …" : "")
        }
        return "\(body.count) Zeilen. Spalten – " + columns.prefix(14).joined(separator: "; ")
    }

    /// Hinweis zu Fehlern, die fast immer dieselbe Ursache haben.
    static func errorHint(_ output: String) -> String? {
        if output.range(of: #"could not convert string to float: '-?\d+,\d+'|agg function failed.*(mean|sum)|Could not convert string '[^']*\d,\d"#, options: .regularExpression) != nil {
            return "Hinweis: Die Zahlen haben ein Dezimalkomma. Lies die Datei mit decimal=\",\" ein, z. B. pd.read_csv(datei, sep=\";\", decimal=\",\")."
        }
        if output.range(of: #"(No module named|No such file or directory:) '(fpdf|reportlab|weasyprint|pdfkit|markdown_pdf|pandoc|wkhtmltopdf|pdflatex)"#, options: .regularExpression) != nil {
            return "Hinweis: Für ein PDF brauchst du kein Python. Rufe run_file mit path \"name.pdf\" und dem Text als Markdown in content auf – Verso setzt es mit Umlauten, Formeln und Tabellen."
        }
        if let line = output.range(of: #"No module named '[A-Za-z0-9_]+"#, options: .regularExpression), !output.contains("No module named 'pip") {
            let module = output[line].drop { $0 != "'" }.dropFirst()
            return "Hinweis: \(module) ist nicht installiert. Rufe run_file noch einmal mit demselben path und install_packages auf (Name des PyPI-Pakets, z. B. python-docx für docx). pip gibt es hier nicht."
        }
        return nil
    }

    static func listing(_ workspace: ChatWorkspace) -> String {
        let files = workspace.files(limit: 60)
        guard !files.isEmpty else { return "Der Arbeitsordner ist leer." }
        return "Dateien im Arbeitsordner:\n" + files.map { file in
            let size = FileSize.text(file.bytes)
            let origin = switch file.origin { case .attachment: ", Anhang"; case .screenshot: ", Screenshot"; case .download: ", aus dem Internet"; case .model: "" }
            return "- \(file.path) (\(size)\(origin))"
        }.joined(separator: "\n")
    }

    /// Kopien für die Anzeige im Chat.
    static func keep(_ files: [URL]) -> [ChatFileRef] {
        files.compactMap { file in
            let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            guard bytes > 0, bytes <= maxShownBytes else { return nil }
            let id = UUID()
            guard let copy = try? ChatFileStore.keep(file, id: id) else { return nil }
            return ChatFileRef(id: id, name: copy.lastPathComponent, bytes: bytes)
        }
    }

    /// Legt ein Bild im Bildspeicher der App ab (bleibt beim Zurücksetzen erhalten).
    static func storeImage(_ data: Data) -> UUID? {
        guard !data.isEmpty, data.count <= 30 * 1_048_576 else { return nil }
        let id = UUID()
        try? FileManager.default.createDirectory(at: AppStorageLocation.imagesDir, withIntermediateDirectories: true)
        guard (try? data.write(to: AppStorageLocation.imageFile(id: id), options: .atomic)) != nil else { return nil }
        return id
    }

    static func plotRef(number: Int, id: UUID, name: String) -> ResearchImageRef {
        ResearchImageRef(number: number, imageID: id, caption: name, sourceURL: ResearchImageRef.plotScheme + id.uuidString,
                         pageURL: "", domain: "Python-Plot")
    }
}
