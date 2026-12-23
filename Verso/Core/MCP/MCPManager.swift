import Foundation
import AppKit
import Combine
import os

/// Verwaltet die eingetragenen MCP-Server: Clients je Server, Status für die Einstellungen und die
/// Werkzeuge, die neben den eingebauten im Chat erscheinen.
@MainActor
final class MCPManager: ObservableObject {
    static let shared = MCPManager()

    enum Status: Equatable {
        case idle
        case connecting
        case ready(Int)
        case failed(String)
    }

    @Published private(set) var status: [UUID: Status] = [:]
    private var stdioClients: [UUID: MCPStdioClient] = [:]
    private var httpClients: [UUID: MCPHTTPClient] = [:]
    private(set) var servers: [MCPServerConfig] = []

    // MARK: Konfiguration

    /// Neue Liste aus den Einstellungen: entfernte oder geänderte Server werden beendet.
    func update(servers new: [MCPServerConfig]) {
        for old in servers {
            guard let replacement = new.first(where: { $0.id == old.id }) else { stop(old.id); continue }
            let changed = replacement.transport != old.transport || replacement.command != old.command
                || replacement.arguments != old.arguments || replacement.workingDirectory != old.workingDirectory
                || replacement.url != old.url
            if changed || !replacement.isEnabled { stop(old.id) }
        }
        servers = new
    }

    /// Werkzeuge aller eingeschalteten, bestätigten Server (aus dem Zwischenspeicher).
    func makeTools() -> [AppTool] {
        var used = Set<String>()
        var result: [AppTool] = []
        for server in servers where server.isEnabled {
            for tool in server.tools {
                var name = MCPServerConfig.toolName(server: server.name, tool: tool.name)
                var suffix = 2
                while used.contains(name) {
                    name = String(MCPServerConfig.toolName(server: server.name, tool: tool.name).prefix(60)) + "_\(suffix)"
                    suffix += 1
                }
                used.insert(name)
                result.append(MCPRemoteTool(serverId: server.id, serverName: server.name, cached: tool, exposedName: name))
            }
        }
        return result
    }

    // MARK: Verbinden (Werkzeugliste holen)

    /// Fragt einmal nach, bevor ein Befehl zum ersten Mal läuft. Gibt den neuen Fingerabdruck
    /// zurück oder nil bei „Abbrechen“.
    func confirmLaunch(_ server: MCPServerConfig, secretText: String) -> String? {
        let fingerprint = server.fingerprint(secretText: secretText)
        if server.transport == .http || server.approvedFingerprint == fingerprint { return fingerprint }
        let alert = NSAlert()
        alert.messageText = L("„\(server.name)“ starten?")
        var info = L("Verso führt diesen Befehl auf deinem Mac aus:") + "\n\n" + server.displayCommand
        if !server.workingDirectory.isEmpty { info += "\n\n" + L("Ordner: \(server.workingDirectory)") }
        let keys = MCPServerConfig.environment(from: secretText).keys.sorted()
        if !keys.isEmpty { info += "\n\n" + L("Umgebung: \(keys.joined(separator: ", "))") }
        info += "\n\n" + L("Starte nur Server, denen du vertraust. Er läuft mit deinen Rechten.")
        alert.informativeText = info
        alert.addButton(withTitle: L("Starten"))
        alert.addButton(withTitle: L("Abbrechen"))
        return ModalActivity.run({ alert.runModal() }) == .alertFirstButtonReturn ? fingerprint : nil
    }

    /// Startet den Server (falls nötig) und holt seine Werkzeuge.
    func refreshTools(for server: MCPServerConfig) async throws -> [MCPServerConfig.CachedTool] {
        status[server.id] = .connecting
        do {
            let tools: [MCPServerConfig.CachedTool]
            switch server.transport {
            case .stdio:
                tools = try await stdioClient(for: server).listTools()
            case .http:
                let raw = try await httpClient(for: server).listTools()
                tools = raw.compactMap { tool in
                    guard let name = tool["name"] as? String else { return nil }
                    let schema = tool["inputSchema"] as? [String: Any] ?? ["type": "object", "properties": [:]]
                    let json = (try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys]))
                        .flatMap { String(data: $0, encoding: .utf8) } ?? #"{"type":"object","properties":{}}"#
                    return .init(name: name, description: tool["description"] as? String ?? "", inputSchemaJSON: json)
                }
            }
            status[server.id] = .ready(tools.count)
            return tools
        } catch {
            status[server.id] = .failed(Self.describe(error))
            throw error
        }
    }

    // MARK: Aufruf aus dem Chat

    func call(serverId: UUID, tool: String, argumentsJSON: String) async -> ToolResult {
        guard let server = servers.first(where: { $0.id == serverId }), server.isEnabled else {
            return .failure(L("Der MCP-Server ist ausgeschaltet."))
        }
        if server.transport == .stdio, !server.isApproved(secretText: server.secretText) {
            return .failure(L("„\(server.name)“ ist noch nicht bestätigt. Verbinde ihn einmal unter Einstellungen → Funktionen → MCP-Server."))
        }
        do {
            let result: MCPHTTPClient.ToolResult
            switch server.transport {
            case .stdio:
                result = try await stdioClient(for: server).callTool(tool, argumentsJSON: argumentsJSON)
            case .http:
                let arguments = (argumentsJSON.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
                result = try await httpClient(for: server).callTool(tool, arguments: arguments)
            }
            if case .failed = status[serverId] ?? .idle { status[serverId] = .ready(server.tools.count) }
            let text = result.text.isEmpty ? L("(keine Ausgabe)") : String(result.text.prefix(20_000))
            return result.isError ? .failure(text) : ToolResult(content: text, source: server.name)
        } catch {
            status[serverId] = .failed(Self.describe(error))
            let transient: Bool
            if let clientError = error as? MCPStdioClient.ClientError, case .timeout = clientError { transient = true }
            else { transient = error is URLError }
            return .failure(Self.describe(error), kind: transient ? .transient : .fatal)
        }
    }

    func stderrTail(for serverId: UUID) async -> String {
        await stdioClients[serverId]?.stderrTail ?? ""
    }

    // MARK: Prozesse

    func stop(_ serverId: UUID) {
        if let client = stdioClients.removeValue(forKey: serverId) {
            Task { await client.stop() }
        }
        httpClients[serverId] = nil
        status[serverId] = nil
    }

    /// Beim Beenden der App: alle Kindprozesse sofort beenden.
    func terminateAll() {
        for client in stdioClients.values { client.terminateNow() }
        stdioClients.removeAll()
    }

    private func stdioClient(for server: MCPServerConfig) throws -> MCPStdioClient {
        if let existing = stdioClients[server.id] { return existing }
        guard let executable = MCPStdioClient.resolveExecutable(server.command) else {
            throw MCPStdioClient.ClientError.commandNotFound(server.command)
        }
        let directory = server.workingDirectory.trimmingCharacters(in: .whitespaces)
        let spec = MCPStdioClient.LaunchSpec(
            executable: executable,
            arguments: server.arguments,
            environment: MCPStdioClient.environment(extra: MCPServerConfig.environment(from: server.secretText)),
            workingDirectory: directory.isEmpty ? FileManager.default.homeDirectoryForCurrentUser
                                                : URL(fileURLWithPath: (directory as NSString).expandingTildeInPath))
        let client = MCPStdioClient(spec: spec)
        stdioClients[server.id] = client
        return client
    }

    private func httpClient(for server: MCPServerConfig) throws -> MCPHTTPClient {
        if let existing = httpClients[server.id] { return existing }
        guard let url = URL(string: server.url.trimmingCharacters(in: .whitespaces)), url.scheme?.hasPrefix("http") == true else {
            throw MCPHTTPClient.MCPError.invalidResponse
        }
        let client = MCPHTTPClient(endpoint: url, headers: MCPServerConfig.headers(from: server.secretText), timeout: 60)
        httpClients[server.id] = client
        return client
    }

    static func describe(_ error: Error) -> String {
        if let clientError = error as? MCPStdioClient.ClientError { return clientError.errorDescription ?? L("Unbekannter Fehler") }
        if let mcpError = error as? MCPHTTPClient.MCPError {
            switch mcpError {
            case .http(let code, _): return L("HTTP-Fehler \(code)")
            case .rpc(_, let message): return L("Fehler vom Server: \(message)")
            case .invalidResponse: return L("Unerwartete Antwort des Servers.")
            case .rateLimited: return L("Der Server begrenzt gerade die Anfragen (HTTP 429).")
            }
        }
        return UserFacingError.reason(error)
    }
}

/// Werkzeug eines MCP-Servers im Chat.
final class MCPRemoteTool: AppTool {
    let serverId: UUID
    let serverName: String
    let remoteName: String
    let name: String
    let displayName: String
    let description: String
    let parameters: [String: Any]
    var isEnabled = true

    init(serverId: UUID, serverName: String, cached: MCPServerConfig.CachedTool, exposedName: String) {
        self.serverId = serverId
        self.serverName = serverName
        self.remoteName = cached.name
        self.name = exposedName
        self.displayName = "\(serverName): \(cached.name)"
        let summary = cached.description.trimmingCharacters(in: .whitespacesAndNewlines)
        self.description = "[\(serverName)] " + (summary.isEmpty ? cached.name : String(summary.prefix(1_000)))
        var schema = (cached.inputSchemaJSON.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any])
            ?? [:]
        if schema["type"] == nil { schema["type"] = "object" }
        if schema["properties"] == nil { schema["properties"] = [String: Any]() }
        schema.removeValue(forKey: "$schema")
        self.parameters = schema
    }

    func run(arguments: String, sessionID: String?) async -> ToolResult {
        await MCPManager.shared.call(serverId: serverId, tool: remoteName, argumentsJSON: arguments)
    }
}
