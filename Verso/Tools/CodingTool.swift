import Foundation

// MARK: - CodingTool

/// Sammelwerkzeug älterer Fassungen. Es steht nicht in der Werkzeugliste, wird aber ausgeführt, wenn
/// ein Modell es aus dem Verlauf eines älteren Chats übernimmt. Dazu die Helfer für Fehlertexte, die
/// auch `RunFileTool` nutzt.
final class CodingTool: AppTool {
    let name = "coding_sandbox"
    let displayName = "Python-Sandbox"
    let description = "Führt Python- oder HTML-Code aus. Ersetzt durch run_file."
    let parameters: [String: Any] = [
        "type": "object",
        "properties": ["code": ["type": "string"], "language": ["type": "string", "enum": ["python", "html"]]],
        "required": ["code", "language"],
    ]
    var isEnabled: Bool = true

    func run(arguments: String, sessionID: String?) async -> ToolResult {
        let args = ToolArguments.object(arguments)
        guard let code = args["code"] as? String, !code.isEmpty else { return .failure("Fehler: Ungültige Code-Übergabe.") }
        let isHTML = ToolArguments.string(args, "language").lowercased() == "html"
        var forwarded: [String: Any] = ["path": isHTML ? "ausgabe.html" : "skript.py", "content": code]
        if let packages = args["install_packages"] { forwarded["install_packages"] = packages }
        guard let data = try? JSONSerialization.data(withJSONObject: forwarded) else { return .failure("Fehler: Ungültige Code-Übergabe.") }
        return await RunFileTool().run(arguments: String(decoding: data, as: UTF8.self), sessionID: sessionID)
    }

    /// Hat der Code versucht, selbst ins Netz zu gehen (requests, urllib, socket)?
    static func looksLikeNetworkAttempt(_ output: String) -> Bool {
        let markers = ["ConnectionError", "NewConnectionError", "urlopen error", "getaddrinfo", "gaierror",
                       "Max retries exceeded", "Network is unreachable", "nodename nor servname",
                       "socket.error", "Failed to establish a new connection", "PermissionError: [Errno 1]"]
        return markers.contains { output.contains($0) }
    }

    static let htmlScriptErrorPrefix = "Die interaktive HTML-Ausgabe wird angezeigt, das Skript meldet beim Laden aber Fehler:"

    /// Bereinigt HTML-Code von Code-Block-Markern (```html ... ```), falls ein Modell
    /// das HTML in Markdown-Fences verpackt hat.
    static func sanitizeHTMLCode(_ rawCode: String) -> String {
        var code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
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
        return code
    }

    /// Zeilen rund um die letzte Fehlerstelle im Code des Modells. `file`: Name der ausgeführten Datei –
    /// ohne Angabe gelten die Zeilen früherer Skripte, die noch den Vorspann der App enthielten.
    static func errorContext(output: String, code: String, file: String? = nil, radius: Int = 2) -> String? {
        let pattern = file.map { "File \"" + NSRegularExpression.escapedPattern(for: $0) + "\", line (\\d+)" } ?? #"script_v\d+\.py\", line (\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = regex.matches(in: output, range: NSRange(output.startIndex..., in: output))
        guard let last = matches.last, let range = Range(last.range(at: 1), in: output),
              let scriptLine = Int(output[range]) else { return nil }
        let codeLines = (file == nil ? CodingEnvironment.sanitizePythonCode(code) : code).components(separatedBy: "\n")
        let line = file == nil ? scriptLine - CodingEnvironment.preludeLineCount : scriptLine
        guard line >= 1, line <= codeLines.count else { return nil }
        let lower = max(1, line - radius), upper = min(codeLines.count, line + radius)
        return (lower...upper).map { number in
            String(format: "%@%4d | %@", number == line ? "→" : " ", number, codeLines[number - 1])
        }.joined(separator: "\n")
    }
}
