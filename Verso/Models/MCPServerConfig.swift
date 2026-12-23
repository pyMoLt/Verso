import Foundation
import CryptoKit

// MARK: - Eingetragene MCP-Server
//
// Ein Server läuft entweder als Befehl auf diesem Mac (stdio) oder ist über eine Adresse
// erreichbar (Streamable HTTP). Umgebungsvariablen und Kopfzeilen können Schlüssel enthalten:
// Sie liegen im Schlüsselbund, nicht in settings.json.

nonisolated struct MCPServerConfig: Codable, Equatable, Identifiable, Sendable {
    enum Transport: String, Codable, CaseIterable, Sendable {
        case stdio
        case http
    }

    /// Ein vom Server gemeldetes Werkzeug (zwischengespeichert, damit Anfragen das Schema kennen,
    /// ohne den Server zu starten).
    struct CachedTool: Codable, Equatable, Sendable {
        var name: String
        var description: String
        /// JSON-Schema der Argumente als JSON-Text.
        var inputSchemaJSON: String
    }

    var id = UUID()
    var name: String
    var isEnabled = true
    var transport: Transport = .stdio
    /// stdio: Programm (Pfad oder Name im PATH).
    var command = ""
    /// stdio: Argumente, eins pro Eintrag.
    var arguments: [String] = []
    /// stdio: Arbeitsordner (leer = Benutzerordner).
    var workingDirectory = ""
    /// http: Adresse des Endpunkts.
    var url = ""
    /// Fingerabdruck des Befehls, den der Nutzer zuletzt bestätigt hat.
    var approvedFingerprint: String?
    var tools: [CachedTool] = []
    var lastRefresh: Date?

    init(name: String, transport: Transport = .stdio) {
        self.name = name
        self.transport = transport
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, isEnabled, transport, command, arguments, workingDirectory, url, approvedFingerprint, tools, lastRefresh
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "MCP"
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        transport = (try? c.decodeIfPresent(Transport.self, forKey: .transport)) ?? .stdio
        command = try c.decodeIfPresent(String.self, forKey: .command) ?? ""
        arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? []
        workingDirectory = try c.decodeIfPresent(String.self, forKey: .workingDirectory) ?? ""
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        approvedFingerprint = try c.decodeIfPresent(String.self, forKey: .approvedFingerprint)
        tools = (try? c.decodeIfPresent([CachedTool].self, forKey: .tools)) ?? []
        lastRefresh = try c.decodeIfPresent(Date.self, forKey: .lastRefresh)
    }

    // MARK: Geheimnisse im Schlüsselbund

    /// Umgebung (stdio, `NAME=Wert` je Zeile) bzw. Kopfzeilen (http, `Name: Wert` je Zeile).
    var secretAccount: String { "mcp-\(id.uuidString)" }

    var secretText: String { KeychainStore.secret(account: secretAccount) }

    func storeSecretText(_ text: String) {
        KeychainStore.setSecret(text.trimmingCharacters(in: .whitespacesAndNewlines), account: secretAccount)
    }

    /// `NAME=Wert`-Zeilen → Wörterbuch (Kommentare mit # und leere Zeilen fallen weg).
    static func environment(from text: String) -> [String: String] {
        pairs(from: text, separator: "=")
    }

    /// `Name: Wert`-Zeilen → Kopfzeilen.
    static func headers(from text: String) -> [String: String] {
        pairs(from: text, separator: ":")
    }

    private static func pairs(from text: String, separator: Character) -> [String: String] {
        var result: [String: String] = [:]
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), let index = trimmed.firstIndex(of: separator) else { continue }
            let key = trimmed[..<index].trimmingCharacters(in: .whitespaces)
            let value = trimmed[trimmed.index(after: index)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { result[key] = value }
        }
        return result
    }

    // MARK: Bestätigung

    /// Was vor dem ersten Start gezeigt wird.
    var displayCommand: String {
        switch transport {
        case .stdio:
            return ([command] + arguments.map(Self.quoted)).joined(separator: " ")
        case .http:
            return url
        }
    }

    /// Ändert sich Befehl, Argumente, Ordner, Adresse oder die Namen der Umgebungsvariablen,
    /// muss neu bestätigt werden. Werte der Variablen fließen nicht ein (sie bleiben geheim).
    func fingerprint(secretText: String) -> String {
        let keys: [String]
        switch transport {
        case .stdio: keys = Self.environment(from: secretText).keys.sorted()
        case .http: keys = Self.headers(from: secretText).keys.sorted()
        }
        let material = [transport.rawValue, command, arguments.joined(separator: "\u{1F}"), workingDirectory, url,
                        keys.joined(separator: ",")].joined(separator: "\u{1E}")
        return SHA256.hash(data: Data(material.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func isApproved(secretText: String) -> Bool {
        approvedFingerprint == fingerprint(secretText: secretText)
    }

    /// Argumente aus einer Zeile („-y pkg "mit Leerzeichen"“), Anführungszeichen halten zusammen.
    static func splitArguments(_ line: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character?
        var hasToken = false
        for character in line {
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                hasToken = true
            } else if character.isWhitespace {
                if hasToken || !current.isEmpty { result.append(current) }
                current = ""
                hasToken = false
            } else {
                current.append(character)
                hasToken = true
            }
        }
        if hasToken || !current.isEmpty { result.append(current) }
        return result
    }

    static func quoted(_ argument: String) -> String {
        argument.contains(where: \.isWhitespace) || argument.isEmpty ? "\"\(argument)\"" : argument
    }

    /// Name eines Werkzeugs im Schema des Modells: `mcp_<server>_<werkzeug>`, nur a–z, 0–9, _ und -,
    /// höchstens 64 Zeichen.
    static func toolName(server: String, tool: String) -> String {
        func clean(_ text: String) -> String {
            let allowed = text.lowercased().map { ($0.isLetter && $0.isASCII) || $0.isNumber || $0 == "_" || $0 == "-" ? $0 : "_" }
            return String(allowed).split(separator: "_", omittingEmptySubsequences: true).joined(separator: "_")
        }
        let server = String(clean(server).prefix(20))
        let name = "mcp_" + (server.isEmpty ? "server" : server) + "_" + clean(tool)
        return String(name.prefix(64))
    }
}
