import Foundation
import AppKit
import Darwin
import os

/// Verwaltet das eine app-weite Python Virtual Environment für Verso.
/// Chats teilen diese Installation; ihre Dateien liegen getrennt in CodingOutput/<session> und
/// bleiben dort (siehe `ChatWorkspace`).
///
/// `nonisolated`, weil das Projekt `-default-isolation=MainActor` nutzt: Diese Klasse macht
/// ausschließlich blockierendes Prozess- und Datei-I/O (venv, Python, pip) und darf die Oberfläche
/// nicht anhalten.
nonisolated final class CodingEnvironment {
    static let shared = CodingEnvironment()

    private let fileManager = FileManager.default

    /// Basisordner in Application Support
    var baseDirectory: URL { AppStorageLocation.root }

    /// Aktive Umgebung: die eigene Python-3.12-Umgebung (PythonEnvironmentInstaller), bis sie fertig
    /// ist das venv aus dem System-Python.
    var venvDirectory: URL {
        PythonEnvironmentInstaller.isReady ? PythonEnvironmentInstaller.venv : baseDirectory.appendingPathComponent("venv")
    }

    /// Pakete ohne Rückfrage installieren (Einstellung; Standard: nachfragen).
    var autoInstallPackages = false

    var outputDirectory: URL {
        baseDirectory.appendingPathComponent("CodingOutput")
    }

    var pythonPath: String {
        venvDirectory.appendingPathComponent("bin").appendingPathComponent("python3").path
    }

    var pipPath: String {
        venvDirectory.appendingPathComponent("bin").appendingPathComponent("pip3").path
    }

    private init() {}

    /// Initialisiert das Environment (erstellt Ordner und venv falls nötig).
    /// Bewusst `async` statt `waitUntilExit()` — wird per `Task.detached` beim App-Start
    /// angestoßen und darf dabei niemals die UI blockieren (venv-Erstellung kann Sekunden dauern).
    func setupEnvironmentIfNeeded(onStatus: @escaping @Sendable (PythonEnvironmentStatus) -> Void = { _ in }) async {
        do {
            if !fileManager.fileExists(atPath: outputDirectory.path) {
                try fileManager.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
            }
        } catch {
            AppLog.services.error("CodingOutput konnte nicht angelegt werden: \(error.localizedDescription)")
        }
        await PythonEnvironmentInstaller.shared.ensureInstalled(onStatus: onStatus)
    }

    /// Ergebnis eines Python-Laufs: rohe Bestandteile. Die Formulierung für das Modell macht `RunFileTool`.
    struct PythonRunResult {
        let output: String
        let exitCode: Int32
        let timedOut: Bool
        /// Ausgeführte Datei, relativ zum Arbeitsordner.
        let file: String
        /// Neu angelegte oder geänderte Dateien (ohne das Skript selbst).
        let changed: [WorkspaceFile]
        /// Datei mit der vollständigen Ausgabe, falls sie gekürzt wurde.
        let fullOutputFile: String?
    }

    /// Einstellbare Grenzen (Einstellungen → Tools → Erweitert). Werden vom Main-Thread gesetzt
    /// und während eines laufenden Skripts gelesen – daher hinter einem Lock.
    struct Limits: Sendable {
        /// Max. gespeicherte Skript-Versionen pro Session-Ordner: Cap gegen endloses Anwachsen;
        /// die ältesten Versionen fliegen zuerst raus.
        var maxScriptVersions = 10
        /// Ausgabe-Kappung: volle stdout/stderr inkl. Traceback, aber mit Cap gegen Kontext-Flut.
        /// Das ENDE bleibt erhalten – Tracebacks stehen typischerweise am Ende der Ausgabe.
        var maxOutputCharacters = 10_000
        /// Sandbox-Timeout in Sekunden.
        var sandboxTimeout: Double = 150
        /// Matplotlib-Plot-Auflösung in DPI.
        var plotDpi = 150
        /// Internet für Python (über den Proxy der App, siehe PythonNetworkProxy).
        var internetEnabled = true
        /// Höchstgröße pro Download und Höchstzahl an Verbindungen pro Lauf.
        var downloadMaxMB = 25
        var maxDownloadsPerRun = 10
        /// Erlaubte Dateitypen (Content-Type-Prüfung im Python-Vorspann).
        var downloadTypes: [DownloadFileType] = DownloadFileType.defaults
    }
    private let limitsLock = NSLock()
    private var storedLimits = Limits()
    var limits: Limits {
        get { limitsLock.lock(); defer { limitsLock.unlock() }; return storedLimits }
        set { limitsLock.lock(); storedLimits = newValue; limitsLock.unlock() }
    }

    /// Führt eine Python-Datei aus dem Arbeitsordner aus. Dateien aus früheren Läufen bleiben liegen,
    /// neue erkennt der Vergleich vor und nach dem Lauf. Läufe desselben Chats warten aufeinander.
    func runPython(file: URL, in workspace: ChatWorkspace) async throws -> PythonRunResult {
        await PythonRunQueue.shared.enter(workspace.sessionID)
        defer { Task { await PythonRunQueue.shared.leave(workspace.sessionID) } }
        try Task.checkCancellation()
        try workspace.prepare()

        // Kleine Reparaturen landen in der Datei selbst, damit Zeilennummern und Inhalt zusammenpassen.
        if let code = try? String(contentsOf: file, encoding: .utf8) {
            let clean = Self.sanitizePythonCode(code)
            if clean != code.trimmingCharacters(in: .whitespacesAndNewlines) { try clean.write(to: file, atomically: true, encoding: .utf8) }
        }
        let limits = self.limits
        let starter = workspace.meta.appendingPathComponent("start.py")
        try Self.makeStarter(dpi: limits.plotDpi).write(to: starter, atomically: true, encoding: .utf8)
        let before = workspace.snapshot()

        // Internet nur über den Proxy der App: eigener Proxy pro Lauf, Sandbox erlaubt nur ihn.
        var proxy: PythonNetworkProxy?
        var proxyPort: UInt16?
        if limits.internetEnabled {
            let candidate = PythonNetworkProxy(
                policy: .init(maxConnections: max(1, limits.maxDownloadsPerRun),
                              maxBytesPerConnection: max(1, limits.downloadMaxMB) * 1_048_576),
                permission: { host in await DownloadPermissions.shared.requestPermission(host: host) })
            if let port = try? await candidate.start(), port > 0 {
                proxy = candidate
                proxyPort = port
            }
        }
        defer { proxy?.stop() }
        let runStart = Date()
        let profileURL = try writeSandboxProfile(for: workspace, proxyPort: proxyPort)
        let name = workspace.relativePath(file)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-f", profileURL.path, pythonPath, "-B", starter.path, name]
        process.currentDirectoryURL = workspace.root

        // Minimal-Environment statt vollständiger Vererbung: Das vom Modell geschriebene Skript darf die
        // Umgebung der App (samt möglicher API-Keys) nicht über `os.environ` lesen. Enthalten ist nur, was
        // Python und seine Bibliotheken brauchen.
        let private_ = workspace.meta.appendingPathComponent("tmp", isDirectory: true)
        let plotCache = private_.appendingPathComponent("mpl", isDirectory: true)
        Self.seedPlotCache(into: plotCache)
        var env: [String: String] = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": private_.path,
            "TMPDIR": private_.path,
            "MPLCONFIGDIR": plotCache.path,
            "XDG_CACHE_HOME": private_.path, // Verhindert Fontconfig Cache Errors
            "PYTHONIOENCODING": "utf-8",
        ]
        if let proxyPort {
            let proxyURL = "http://127.0.0.1:\(proxyPort)"
            for key in ["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy", "ALL_PROXY", "all_proxy"] { env[key] = proxyURL }
            env["NO_PROXY"] = ""
            let mime = limits.downloadTypes.flatMap(\.mimePrefixes)
            env["VERSO_ALLOWED_MIME"] = (try? JSONSerialization.data(withJSONObject: mime))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
            env["VERSO_MAX_BYTES"] = String(max(1, limits.downloadMaxMB) * 1_048_576)
        }
        process.environment = env

        // Konfigurierbares Timeout: standardmäßig 150 s, großzügig für normale Datenanalyse,
        // verhindert aber ein für immer hängendes Skript.
        let timeout = max(10, limits.sandboxTimeout)
        let runProxy = proxy
        let result = try await runProcess(process, timeout: timeout, extraTime: { runProxy?.waitingTime ?? 0 })
        var output = result.output
        var changed = workspace.changes(since: before).filter { $0.path != name }
        // Internet-Protokoll und Prüfung der neuen Dateien (Programme, Installer, Skripte raus).
        if let proxy, !proxy.eventLog.isEmpty {
            output += "\n\n--- INTERNET ---\n" + proxy.eventLog.joined(separator: "\n")
            if proxy.usedConnections > 0 {
                let removed = DataDownloader.sweep(directory: workspace.root, modifiedSince: runStart,
                                                   keep: Set(before.keys),
                                                   allowArchives: limits.downloadTypes.contains(.archives))
                for item in removed {
                    output += "\nEntfernt: \(item.name) – \(item.reason) sind nicht erlaubt."
                }
                changed = Self.markDownloads(changed, in: workspace, output: &output)
            }
        }
        if result.timedOut {
            output += "\n\n[Skript nach \(Int(timeout))s abgebrochen – vermutlich eine Endlosschleife oder ein blockierender Aufruf (z.B. ein natives GUI-Fenster).]"
        } else if output.isEmpty && result.exitCode != 0 {
            output = "Exit Code: \(result.exitCode)"
        }
        output = output.trimmingCharacters(in: .whitespacesAndNewlines)

        // Zu lang für das Modell: Alles steht in einer Datei, im Ergebnis Anfang, Ende und der Name.
        var logName: String?
        if output.count > limits.maxOutputCharacters {
            let target = (name as NSString).deletingPathExtension + ".ausgabe.txt"
            if (try? output.write(to: workspace.root.appendingPathComponent(target), atomically: true, encoding: .utf8)) != nil { logName = target }
        }
        return PythonRunResult(output: Self.cappedOutput(output, limit: limits.maxOutputCharacters),
                               exitCode: result.exitCode, timedOut: result.timedOut,
                               file: name, changed: changed, fullOutputFile: logName)
    }

    /// Neue Dateien aus einem Lauf mit Internet gelten als fremd und werden geprüft.
    private static func markDownloads(_ files: [WorkspaceFile], in workspace: ChatWorkspace, output: inout String) -> [WorkspaceFile] {
        files.compactMap { file in
            let url = workspace.root.appendingPathComponent(file.path)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let finding = FileInspector.inspect(url)
            if finding?.isBlocked == true {
                try? FileManager.default.removeItem(at: url)
                output += "\nEntfernt: \(file.path) – \(finding!.message)"
                return nil
            }
            workspace.mark(file.path, origin: .download, warning: finding?.message)
            var marked = file
            marked.origin = .download
            marked.warning = finding?.message
            return marked
        }
    }

    // MARK: Schriftliste von Matplotlib

    /// Ohne fertige Liste durchsucht Matplotlib beim ersten Plot alle Schriften des Macs. Einmal
    /// erzeugt, bekommt jeder Chat eine Kopie.
    static var sharedPlotCache: URL { PythonEnvironmentInstaller.root.appendingPathComponent("mpl", isDirectory: true) }

    private static func seedPlotCache(into folder: URL) {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: folder.path) else { return }
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in (try? fm.contentsOfDirectory(at: sharedPlotCache, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "json" {
            try? fm.copyItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent))
        }
    }

    /// Im Leerlauf nach dem Start: legt die Schriftliste an und holt Python samt Paketen in den
    /// Speicher des Systems. Der erste Plot kommt dadurch deutlich schneller.
    func warmUp() async {
        guard PythonEnvironmentInstaller.isReady else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: pythonPath)
        process.arguments = ["-B", "-c", "import numpy, pandas, matplotlib; matplotlib.use('Agg'); import matplotlib.pyplot, matplotlib.font_manager"]
        process.environment = ["PATH": "/usr/bin:/bin", "MPLCONFIGDIR": Self.sharedPlotCache.path, "HOME": Self.sharedPlotCache.path]
        process.qualityOfService = .background
        try? fileManager.createDirectory(at: Self.sharedPlotCache, withIntermediateDirectories: true)
        _ = try? await runProcess(process, timeout: 120)
    }

    /// Vorspann jedes Skripts: Headless-Matplotlib, plt.show() → PNG. 150 dpi statt 300: Die
    /// Bilder gehen remote über Tailscale und als Base64 in den Chat – 300 dpi bei 12×8 Zoll
    /// ergaben 3600×2400 px (mehrere MB) ohne sichtbaren Gewinn im Chat.
    static func makePrelude(dpi: Int = 150) -> String {
        """
    import os as _la_os, sys as _la_sys
    _la_target = _la_sys.argv[1] if len(_la_sys.argv) > 1 else _la_sys.argv[0]
    if _la_os.environ.get('VERSO_ALLOWED_MIME'):
        import json as _la_json, http.client as _la_http
        _la_allowed = _la_json.loads(_la_os.environ['VERSO_ALLOWED_MIME'])
        _la_max = int(_la_os.environ.get('VERSO_MAX_BYTES') or 0)
        _la_begin = _la_http.HTTPResponse.begin
        def _la_checked_begin(self):
            _la_begin(self)
            if 200 <= self.status < 300:
                ctype = (self.getheader('Content-Type') or '').split(';')[0].strip().lower()
                if ctype and ctype != 'application/octet-stream' and not any(ctype.startswith(p) or (p.startswith('+') and ctype.endswith(p)) for p in _la_allowed):
                    self.close()
                    raise PermissionError(f"Verso: Dateityp '{ctype}' ist in den Einstellungen nicht erlaubt.")
                size = self.getheader('Content-Length')
                if _la_max and size and size.isdigit() and int(size) > _la_max:
                    self.close()
                    raise PermissionError(f"Verso: Die Datei ist größer als {_la_max // 1048576} MB.")
        _la_http.HTTPResponse.begin = _la_checked_begin
    import builtins as _la_builtins
    def _la_input(prompt=''):
        print(str(prompt) + '[Verso: input() ist hier nicht verfügbar – leere Eingabe verwendet]')
        return ''
    _la_builtins.input = _la_input
    try:
        import ast as _la_ast, importlib as _la_importlib
        _la_tree = _la_ast.parse(open(_la_target, encoding='utf-8').read())
        _la_used = {n.id for n in _la_ast.walk(_la_tree) if isinstance(n, _la_ast.Name)}
        _la_bound = {n.id for n in _la_ast.walk(_la_tree) if isinstance(n, _la_ast.Name) and isinstance(n.ctx, _la_ast.Store)}
        _la_bound |= {(a.asname or a.name).split('.')[0] for n in _la_ast.walk(_la_tree) if isinstance(n, (_la_ast.Import, _la_ast.ImportFrom)) for a in n.names}
        _la_bound |= {n.name for n in _la_ast.walk(_la_tree) if isinstance(n, (_la_ast.FunctionDef, _la_ast.ClassDef, _la_ast.AsyncFunctionDef))}
        for _la_alias, _la_module in {'np': 'numpy', 'pd': 'pandas', 'plt': 'matplotlib.pyplot', 'sns': 'seaborn', 'nx': 'networkx', 'sm': 'statsmodels.api', 'stats': 'scipy.stats', 'math': 'math', 'random': 'random', 'json': 'json', 're': 're', 'os': 'os', 'time': 'time', 'datetime': 'datetime'}.items():
            if _la_alias in _la_used and _la_alias not in _la_bound:
                try: globals()[_la_alias] = _la_importlib.import_module(_la_module)
                except Exception: pass
    except Exception:
        pass
    try:
        import matplotlib
        matplotlib.use('Agg')
        import matplotlib.pyplot as plt
        import matplotlib.figure as _la_mfig
        import atexit as _la_atexit
        plt.rcParams['figure.dpi'] = \(dpi)
        plt.rcParams['figure.figsize'] = (10, 6)
        plt.rcParams['font.size'] = 12
        _la_cwd = _la_os.path.realpath(_la_os.getcwd())
        _la_orig_savefig = _la_mfig.Figure.savefig
        _la_saved = set()
        _la_stem = _la_os.path.splitext(_la_os.path.basename(_la_target))[0] or 'grafik'
        def _la_savefig(self, fname, *args, **kwargs):
            if isinstance(fname, (str, bytes, _la_os.PathLike)):
                _la_p = _la_os.fspath(fname)
                if isinstance(_la_p, str):
                    _la_abs = _la_os.path.realpath(_la_os.path.abspath(_la_p))
                    if not _la_abs.startswith(_la_cwd + _la_os.sep) and _la_abs != _la_cwd:
                        fname = _la_os.path.join(_la_cwd, _la_os.path.basename(_la_p) or 'output_plot.png')
            _la_saved.add(id(self))
            return _la_orig_savefig(self, fname, *args, **kwargs)
        _la_mfig.Figure.savefig = _la_savefig
        _la_shown = [0]
        def _la_save_open():
            # Offene Grafiken, die das Skript nicht selbst gespeichert hat: kurve.png, kurve_2.png …
            for _la_num in plt.get_fignums():
                _la_fig = plt.figure(_la_num)
                if id(_la_fig) in _la_saved or not _la_fig.get_axes(): continue
                _la_shown[0] += 1
                _la_fig.savefig(_la_stem + ('' if _la_shown[0] == 1 else f'_{_la_shown[0]}') + '.png', bbox_inches='tight')
        def custom_show(*args, **kwargs):
            _la_save_open()
        plt.show = custom_show
        def _la_autosave():
            if not _la_saved: _la_save_open()
        _la_atexit.register(_la_autosave)
    except ImportError:
        pass
    """
    }

    static let pythonPrelude = makePrelude(dpi: 150)

    /// Startskript in `.verso/`: Vorspann, dann die Datei des Modells unverändert. Fehlermeldungen
    /// nennen dadurch deren Namen und echte Zeilennummern, ohne Umweg über den Vorspann.
    static func makeStarter(dpi: Int = 150) -> String {
        makePrelude(dpi: dpi) + """


    _la_sys.argv = [_la_target]
    _la_sys.path.insert(0, _la_os.getcwd())
    __file__ = _la_target
    try:
        exec(compile(open(_la_target, encoding='utf-8').read(), _la_target, 'exec'), globals())
    except SystemExit:
        raise
    except BaseException:
        import traceback as _la_traceback
        _la_t, _la_v, _la_tb = _la_sys.exc_info()
        _la_sys.stdout.flush()
        # Nur Zeilen aus dem eigenen Skript: Das Innere von pandas & Co. hilft beim Beheben nicht.
        _la_te = _la_traceback.TracebackException(_la_t, _la_v, _la_tb.tb_next if _la_tb else None)
        _la_e, _la_seen = _la_te, 0
        while _la_e is not None and _la_seen < 6:
            _la_own = [f for f in _la_e.stack if '/lib/python3' not in f.filename and 'start.py' not in f.filename]
            if _la_own: _la_e.stack = _la_traceback.StackSummary.from_list(_la_own)
            _la_e, _la_seen = _la_e.__cause__ or _la_e.__context__, _la_seen + 1
        print(''.join(_la_te.format()), file=_la_sys.stderr)
        _la_sys.exit(1)

    """
    }

    /// Zeilen vor dem Nutzer-Code im Skript (für Traceback-Zeilennummern).
    static var preludeLineCount: Int { pythonPrelude.components(separatedBy: "\n").count }

    /// Automatische Syntax-Bereinigung für Code kleinerer lokaler LLMs vor dem Speichern/Ausführen:
    /// - Entfernt Markdown-Codefences (```python ... ```)
    /// - Entfernt Pseudo-Tags wie <python>, <code>, <script> etc.
    /// - Entfernt ein streunendes führendes '<' vor Variablenzuweisungen/Bezeichnern
    ///   (z.B. `<html_content = open(...)` -> `html_content = open(...)`), das in Python
    ///   einen unvermeidlichen SyntaxError auslösen würde.
    static func sanitizePythonCode(_ rawCode: String) -> String {
        var code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Markdown-Codeblöcke abstreifen (```python ... ``` oder ``` ... ```)
        if code.hasPrefix("```") {
            let lines = code.components(separatedBy: "\n")
            if lines.count >= 2 {
                let startIdx = 1
                let endIdx = lines.last?.trimmingCharacters(in: .whitespaces) == "```" ? lines.count - 1 : lines.count
                if startIdx < endIdx {
                    code = lines[startIdx..<endIdx].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }

        // 2. Streunende öffnende/schließende Tags am Skript-Anfang
        let pseudoTags = ["<python>", "<?python", "<code>", "<script>", "</python>", "</code>", "</script>"]
        for tag in pseudoTags {
            if code.lowercased().hasPrefix(tag) {
                code = String(code.dropFirst(tag.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // 3. Typischer Syntaxfehler kleiner lokaler LLMs: ein versehentliches '<' vor dem ersten Bezeichner
        // z.B. "<html_content = ...", "<data = ...", "<import os", "<def solve():"
        if let regex = try? NSRegularExpression(pattern: #"^\s*<([a-zA-Z_][a-zA-Z0-9_]*)"#) {
            let range = NSRange(code.startIndex..., in: code)
            if let match = regex.firstMatch(in: code, range: range),
               let fullRange = Range(match.range, in: code),
               let captureRange = Range(match.range(at: 1), in: code) {
                let identifier = String(code[captureRange])
                code = code.replacingCharacters(in: fullRange, with: identifier)
            }
        }

        return repairCommonMistakes(code)
    }

    /// Kleinigkeiten aus Modell-Code, die Python sonst mit einem Fehler beantwortet. Die Zeilenzahl
    /// bleibt gleich, damit Traceback-Zeilen weiter zum Code des Modells passen.
    /// - geschützte Leerzeichen und unsichtbare Zeichen → normale Leerzeichen bzw. weg
    /// - Einrückung mit Tabs UND Leerzeichen gemischt → Tabs zu 4 Leerzeichen
    /// - IPython-Befehle (`%matplotlib inline`, `!pip install …`) → Kommentar
    static func repairCommonMistakes(_ code: String) -> String {
        var text = code.replacingOccurrences(of: "\u{00A0}", with: " ")
        for invisible in ["\u{200B}", "\u{200C}", "\u{200D}", "\u{FEFF}"] {
            text = text.replacingOccurrences(of: invisible, with: "")
        }
        var lines = text.components(separatedBy: "\n")
        let indents = lines.compactMap { line -> Character? in line.first == "\t" || line.first == " " ? line.first : nil }
        let mixedIndent = indents.contains("\t") && indents.contains(" ")
        lines = lines.map { line in
            var line = line
            if mixedIndent {
                let leading = line.prefix { $0 == "\t" || $0 == " " }
                line = leading.replacingOccurrences(of: "\t", with: "    ") + line.dropFirst(leading.count)
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("%") || trimmed.hasPrefix("!pip") || trimmed.hasPrefix("!conda") || trimmed.hasPrefix("!python") {
                let indent = line.prefix { $0 == " " || $0 == "\t" }
                // `pass` statt reinem Kommentar: Der Befehl kann die einzige Zeile eines Blocks sein.
                line = indent + "pass  # (von Verso entfernt: " + trimmed + ")"
            }
            return line
        }
        return lines.joined(separator: "\n")
    }

    /// Erzeugt das gemeinsam verwendete Sandbox-Profil.
    ///
    /// Eine pauschale `(deny file-read*)`-Allowlist ist auf macOS 27 für Prozessstarts nicht
    /// zuverlässig: dyld/Framework-Ladevorgänge brechen bereits vor dem Python-Entry-Point ab.
    /// Deshalb werden sensible Pfade gezielt gesperrt, während Prozessstarts strikt auf die
    /// freigegebenen Interpreter/Coreutils begrenzt bleiben.
    /// Pfad mit und ohne `/private`-Präfix (macOS: /tmp, /var und /etc sind Symlinks nach /private).
    nonisolated static func pathVariants(_ path: String) -> [String] {
        if path.hasPrefix("/private/") { return [path, String(path.dropFirst("/private".count))] }
        for prefix in ["/tmp/", "/var/", "/etc/"] where path.hasPrefix(prefix) { return [path, "/private" + path] }
        return [path]
    }

    private func writeSandboxProfile(for workspace: ChatWorkspace, proxyPort: UInt16? = nil) throws -> URL {
        let outputDirectory = workspace.root
        let profileURL = workspace.meta.appendingPathComponent("sandbox.sb")
        // Die Sandbox prüft echte Pfade; /tmp und /var sind Verknüpfungen nach /private.
        let folders = Self.pathVariants(outputDirectory.path)
        var profileLines: [String] = [
            "(version 1)",
            "(allow default)",
            "(deny network*)",
        ]
        // Internet nur über den Proxy der App auf diesem Mac (eigener Port pro Lauf).
        if let proxyPort {
            profileLines.append("(allow network-outbound (remote ip \"localhost:\(proxyPort)\"))")
        }
        profileLines += [
            "(deny file-write*)",
            "(allow file-write* (subpath \"/dev\"))",
            "(deny process-exec*)",
            "(allow process-exec* (subpath \"\(venvDirectory.path)\"))",
        ]

        // Schreiben nur im eigenen Ordner; die Angaben der App in `.verso/` bleiben unberührbar.
        // Gemeinsame Ablagen (/tmp) sind zu: Darüber könnten Chats sonst Dateien austauschen.
        for folder in folders {
            profileLines.append("(allow file-write* (subpath \"\(folder)\"))")
            profileLines.append("(deny file-write* (subpath \"\(folder)/\(ChatWorkspace.metaName)\"))")
            profileLines.append("(allow file-write* (subpath \"\(folder)/\(ChatWorkspace.metaName)/tmp\"))")
        }

        let resolvedPython = URL(fileURLWithPath: pythonPath).resolvingSymlinksInPath().path
        var pythonExecutables = [resolvedPython]
        pythonExecutables.append(contentsOf: Self.pythonRuntimeExecutables(for: resolvedPython))
        // resolvingSymlinksInPath kürzt /private/tmp|var zu /tmp|var, die Sandbox prüft aber den
        // echten Pfad – beide Schreibweisen freigeben.
        for executable in Set(pythonExecutables.flatMap(Self.pathVariants)) {
            profileLines.append("(allow process-exec* (literal \"\(executable)\"))")
        }
        for executable in Self.terminalExecAllowlist {
            profileLines.append("(allow process-exec* (literal \"\(executable)\"))")
        }
        // Lesezugriff im Home-Verzeichnis: Inhalte (file-read-data) sind gesperrt, Metadaten (stat) bleiben
        // erlaubt, damit Python und Matplotlib starten. Freigegeben sind nur das venv und der eigene
        // Arbeitsordner.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for blocked in [home, "/private/tmp", "/private/var/folders", "/Volumes"] {
            profileLines.append("(deny file-read-data (subpath \"\(blocked)\"))")
        }
        for allowed in Self.pathVariants(venvDirectory.path) + folders {
            profileLines.append("(allow file-read-data (subpath \"\(allowed)\"))")
        }
        if resolvedPython.hasPrefix(home) || resolvedPython.hasPrefix("/tmp") || resolvedPython.hasPrefix("/private/") || resolvedPython.hasPrefix("/var/") {
            let pythonRoot = URL(fileURLWithPath: resolvedPython)
                .deletingLastPathComponent().deletingLastPathComponent().path
            for root in Self.pathVariants(pythonRoot) { profileLines.append("(allow file-read-data (subpath \"\(root)\"))") }
        }
        for path in Self.sensitiveReadDenyPaths {
            profileLines.append("(deny file-read* (subpath \"\(path)\"))")
        }

        let profileContent = profileLines.joined(separator: "\n") + "\n"
        try profileContent.write(to: profileURL, atomically: true, encoding: .utf8)
        return profileURL
    }

    /// Der Python-Launcher des macOS-CommandLineTools startet nach dem eigentlichen
    /// `python3.9`-Binary noch `Resources/Python.app/.../Python`. Ohne diese Freigabe meldet
    /// `posix_spawn` nur „Undefined error: 0“, obwohl der Interpreter vorhanden ist.
    private static func pythonRuntimeExecutables(for resolvedPython: String) -> [String] {
        let pythonURL = URL(fileURLWithPath: resolvedPython)
        let versionDirectory = pythonURL
            .deletingLastPathComponent() // bin
            .deletingLastPathComponent() // 3.9
        let candidates = [
            versionDirectory.appendingPathComponent("Resources/Python.app/Contents/MacOS/Python").path
        ]
        return candidates.filter { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func cappedOutput(_ output: String, limit: Int = 10_000) -> String {
        guard output.count > limit else { return output }
        let headCount = limit / 3
        let tailCount = limit - headCount
        let head = String(output.prefix(headCount))
        let tail = String(output.suffix(tailCount))
        return "\(head)\n[… Ausgabe für den Modellkontext gekürzt …]\n\(tail)"
    }

    /// Installiert ein Python-Paket via pip.
    ///
    /// Der Paketname kommt vom Modell, und pip läuft mit vollen Nutzerrechten. Deshalb:
    /// (1) strenge Syntax-Prüfung des Paket-Specs (keine URLs, lokalen Pfade, Shell- oder
    /// pip-Argumente), (2) Bestätigung durch den Nutzer per Dialog und (3) ein Minimal-Environment
    /// ohne die Umgebung der App.
    func installPackage(_ package: String) async throws -> String {
        let spec = package.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidPackageSpec(spec) else {
            throw NSError(domain: "CodingEnvironment", code: 1,
                          userInfo: [NSLocalizedDescriptionKey:
                                "Ungültiger Paketname: '\(spec)'. Erlaubt sind nur Paketname mit optionaler Version, z.B. 'pandas==2.0'."])
        }
        if !autoInstallPackages {
            guard await Self.requestInstallConfirmation(package: spec) else {
                return "Installation von '\(spec)' wurde vom Nutzer abgelehnt."
            }
        }
        // uv installiert nur fertige Wheels (--only-binary): Es läuft kein Setup-Code des Pakets
        // außerhalb der Sandbox.
        return try await PythonEnvironmentInstaller.shared.installPackage(spec)
    }

    /// Nur "name" oder "name==1.2.3" – alles andere (URLs, git+/lokalen Pfade, -Flags,
    /// Mehrfach-Specs) wird abgelehnt, damit pip nie mit kontrollierbaren Argumenten läuft.
    private static func isValidPackageSpec(_ spec: String) -> Bool {
        let pattern = "^[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?(==[A-Za-z0-9][A-Za-z0-9._-]*)?$"
        return spec.range(of: pattern, options: .regularExpression) != nil
    }

    /// Bestätigung für die Paket-Installation: pip lädt Code aus dem Internet, das darf das Modell
    /// nicht von sich aus anstoßen.
    private static func requestInstallConfirmation(package: String) async -> Bool {
        await MainActor.run {
            let alert = NSAlert()
            alert.messageText = L("Python-Paket installieren?")
            alert.informativeText = L("Das Modell möchte das Paket „\(package)“ laden, um die Aufgabe zu erledigen. Es kommt aus dem Internet (PyPI) und bleibt in Versos eigener Python-Umgebung.")
            alert.alertStyle = .warning
            alert.addButton(withTitle: L("Installieren"))
            alert.addButton(withTitle: L("Abbrechen"))
            return ModalActivity.run({ alert.runModal() }) == .alertFirstButtonReturn
        }
    }

    // MARK: - Nicht-blockierende Prozessausführung

    /// Startet einen Prozess und wartet asynchron auf sein Ende (kein `waitUntilExit()`).
    /// Liest stdout/stderr fortlaufend, während der Prozess läuft: Ein Skript mit viel Ausgabe würde
    /// sonst blockieren, sobald der 64-KB-Pipe-Puffer voll ist.
    ///
    /// `timeout`: Ein Watchdog-Task beendet den Prozess nach `timeout` Sekunden zwangsweise, falls er
    /// dann noch läuft (Endlosschleife, natives GUI-Fenster). Der normale `terminationHandler` bleibt
    /// der einzige Pfad, der die Continuation auflöst.
    private func runProcess(_ process: Process, timeout: TimeInterval,
                            extraTime: @escaping @Sendable () -> TimeInterval = { 0 }) async throws -> (output: String, exitCode: Int32, timedOut: Bool) {
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let buffer = OutputBuffer()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if !data.isEmpty { buffer.append(data) }
        }

        // „Stopp“ im Chat beendet auch das laufende Skript, nicht nur die Antwort.
        return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            // Explizites Timeout-Flag: Ein extern getöteter Prozess ist kein Timeout. SIGKILL folgt für
            // Skripte, die SIGTERM ignorieren.
            let state = ProcessState()
            let watchdog = Task {
                // Zeit in Freigabe-Dialogen (Internet) zählt nicht gegen das Zeitlimit.
                let start = Date()
                while !Task.isCancelled, Date().timeIntervalSince(start) < timeout + extraTime() {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
                guard !Task.isCancelled, process.isRunning else { return }
                state.markTimedOut()
                process.terminate() // SIGTERM
                // Gnadenfrist: immer noch am Leben → hart beenden.
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard process.isRunning else { return }
                kill(process.processIdentifier, SIGKILL)
            }
            process.terminationHandler = { proc in
                watchdog.cancel()
                pipe.fileHandleForReading.readabilityHandler = nil
                // Prozess ist beendet, es kommt nichts mehr nach: Restdaten synchron abholen.
                let remaining = pipe.fileHandleForReading.readDataToEndOfFile()
                if !remaining.isEmpty { buffer.append(remaining) }
                let output = String(data: buffer.data, encoding: .utf8) ?? ""
                continuation.resume(returning: (output, proc.terminationStatus, state.didTimeOut))
            }
            do {
                try process.run()
            } catch {
                watchdog.cancel()
                pipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(throwing: error)
            }
        }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    /// Zustandsübergabe zwischen Watchdog-Task und terminationHandler (laufen auf
    /// verschiedenen Threads/Queues – NSLock statt ungeschütztem Bool).
    private final class ProcessState: @unchecked Sendable {
        private let lock = NSLock()
        private var _timedOut = false

        func markTimedOut() {
            lock.lock(); _timedOut = true; lock.unlock()
        }

        var didTimeOut: Bool {
            lock.lock(); defer { lock.unlock() }
            return _timedOut
        }
    }

    /// Exec-Allowlist der Sandbox: was ein Skript per subprocess starten darf. Nur lesende Coreutils und
    /// der Python-Interpreter; `/usr/sbin/screencapture` und `pbpaste` sind nicht enthalten, damit
    /// Bildschirm und Zwischenablage nicht erreichbar sind.
    static let terminalExecAllowlist: [String] = [
        "/bin/ls",
        "/bin/cat",
        "/bin/pwd",
        "/usr/bin/grep",
        "/usr/bin/head",
        "/usr/bin/tail",
        "/usr/bin/wc",
        "/usr/bin/find",
        "/usr/bin/sort",
        "/usr/bin/du",
        "/usr/bin/file",
    ]

    /// Sensible Pfade, die die Sandbox dem Skript nicht lesbar macht: Tokens, Zugangsdaten und Verläufe
    /// sollen nicht per stdout in den Chat gelangen.
    static var sensitiveReadDenyPaths: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var paths = [
            "\(home)/.ssh",
            "\(home)/.gnupg",
            "\(home)/.aws",
            "\(home)/.kube",
            "\(home)/.netrc",
            "\(home)/.env",
            "\(home)/Library/Keychains",
            "\(home)/Library/Cookies",
            "\(home)/Library/Safari",
            "\(home)/Library/Mail",
            "\(home)/Library/Messages",
            "\(home)/Library/Application Support/MobileSync",
            "\(home)/Library/Application Support/Google/Chrome",
            "\(home)/Library/Application Support/Firefox",
            "\(home)/Library/Application Support/Microsoft Edge",
            "\(home)/Library/Application Support/1Password",
            "\(home)/Library/Application Support/BraveSoftware",
        ]
        // Eigene App-Daten: enthalten u. a. gespeicherte Sessions.
        paths.append("\(home)/Library/Application Support/Verso/sessions")
        return paths
    }

    /// Thread-sicherer Byte-Akkumulator für den `readabilityHandler`-Callback (läuft auf einer
    /// internen Dispatch-Queue von Foundation, parallel zum `terminationHandler`).
    private final class OutputBuffer: @unchecked Sendable {
        private var _data = Data()
        private let lock = NSLock()

        func append(_ chunk: Data) {
            lock.lock()
            _data.append(chunk)
            lock.unlock()
        }

        var data: Data {
            lock.lock()
            defer { lock.unlock() }
            return _data
        }
    }
}

/// Python-Läufe desselben Chats nacheinander: Sie teilen sich einen Ordner.
actor PythonRunQueue {
    static let shared = PythonRunQueue()
    private var busy: Set<String> = []
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]

    func enter(_ id: String) async {
        if busy.insert(id).inserted { return }
        await withCheckedContinuation { waiting[id, default: []].append($0) }
    }

    func leave(_ id: String) {
        if var queue = waiting[id], !queue.isEmpty {
            let next = queue.removeFirst()
            waiting[id] = queue.isEmpty ? nil : queue
            next.resume()
        } else {
            busy.remove(id)
        }
    }
}
