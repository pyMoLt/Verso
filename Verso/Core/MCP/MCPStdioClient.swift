import Foundation
import os

/// MCP-Client über stdio: Der Server läuft als Kindprozess, JSON-RPC 2.0 geht zeilenweise über
/// stdin/stdout (eine Nachricht pro Zeile), stderr landet im Protokoll.
///
/// - Start bei Bedarf: erst der erste Aufruf startet den Prozess und führt `initialize` aus.
/// - Neustart nach Absturz: Beendet sich der Prozess, scheitern offene Aufrufe; der nächste
///   Aufruf startet neu (höchstens drei Abstürze pro Minute).
/// - Ende: `stop()` bzw. `terminateNow()` beim Beenden der App.
actor MCPStdioClient {
    struct LaunchSpec: Sendable, Equatable {
        var executable: URL
        var arguments: [String]
        var environment: [String: String]
        var workingDirectory: URL?
    }

    enum ClientError: LocalizedError, Equatable {
        case commandNotFound(String)
        case launchFailed(String)
        case timeout(String)
        case rpc(Int, String)
        case invalidResponse
        case exited(Int32, String)
        case crashLoop

        var errorDescription: String? {
            switch self {
            case .commandNotFound(let command): return L("Befehl nicht gefunden: \(command)")
            case .launchFailed(let reason): return L("Der Server ließ sich nicht starten: \(reason)")
            case .timeout(let method): return L("Der Server hat nicht rechtzeitig geantwortet (\(method)).")
            case .rpc(_, let message): return L("Fehler vom Server: \(message)")
            case .invalidResponse: return L("Unerwartete Antwort des Servers.")
            case .exited(let code, let detail):
                return detail.isEmpty ? L("Der Server wurde beendet (Code \(Int(code))).")
                                      : L("Der Server wurde beendet (Code \(Int(code))): \(detail)")
            case .crashLoop: return L("Der Server stürzt wiederholt ab und wird vorerst nicht neu gestartet.")
            }
        }
    }

    static let protocolVersion = "2025-06-18"

    let spec: LaunchSpec
    private let requestTimeout: TimeInterval
    private let startupTimeout: TimeInterval

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var buffer = Data()
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    private var nextID = 1
    private var isInitialized = false
    private var readerTask: Task<Void, Never>?
    private var crashTimes: [Date] = []
    private(set) var stderrTail = ""
    /// Für das sofortige Beenden beim Schließen der App (ohne await).
    private nonisolated let processBox = ProcessBox()

    init(spec: LaunchSpec, requestTimeout: TimeInterval = 120, startupTimeout: TimeInterval = 60) {
        self.spec = spec
        self.requestTimeout = requestTimeout
        self.startupTimeout = startupTimeout
    }

    var isRunning: Bool { process?.isRunning == true }

    // MARK: Aufrufe

    func listTools() async throws -> [MCPServerConfig.CachedTool] {
        let result = try await request("tools/list", params: [:])
        let tools = (result["tools"] as? [[String: Any]]) ?? []
        return tools.compactMap { tool in
            guard let name = tool["name"] as? String, !name.isEmpty else { return nil }
            let schema = tool["inputSchema"] as? [String: Any] ?? ["type": "object", "properties": [:]]
            let json = (try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys]))
                .flatMap { String(data: $0, encoding: .utf8) } ?? #"{"type":"object","properties":{}}"#
            return MCPServerConfig.CachedTool(name: name, description: tool["description"] as? String ?? "",
                                              inputSchemaJSON: json)
        }
    }

    /// `arguments` als JSON-Text (Sendable über die Actor-Grenze).
    func callTool(_ name: String, argumentsJSON: String) async throws -> MCPHTTPClient.ToolResult {
        let arguments = (argumentsJSON.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let result = try await request("tools/call", params: ["name": name, "arguments": arguments])
        let content = (result["content"] as? [[String: Any]]) ?? []
        let text = content.compactMap { item -> String? in
            switch item["type"] as? String {
            case "text": return item["text"] as? String
            case "resource": return (item["resource"] as? [String: Any])?["text"] as? String
            default: return nil
            }
        }.joined(separator: "\n")
        return MCPHTTPClient.ToolResult(text: text, isError: result["isError"] as? Bool == true)
    }

    // MARK: Lebenszyklus

    func stop() {
        readerTask?.cancel()
        readerTask = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        processBox.set(nil)
        cleanUp(error: ClientError.exited(0, ""))
    }

    /// Beendet den Prozess sofort (z. B. in `applicationWillTerminate`).
    nonisolated func terminateNow() {
        processBox.terminate()
    }

    private func ensureStarted() async throws {
        if process?.isRunning == true, isInitialized { return }
        if process?.isRunning != true { try launch() }
        let result = try await send("initialize", params: [
            "protocolVersion": Self.protocolVersion,
            "capabilities": [:],
            "clientInfo": ["name": "Verso", "version": "5.0"],
        ], timeout: startupTimeout)
        guard result["protocolVersion"] != nil || result["capabilities"] != nil || result["serverInfo"] != nil else {
            throw ClientError.invalidResponse
        }
        try write(["jsonrpc": "2.0", "method": "notifications/initialized"])
        isInitialized = true
    }

    private func launch() throws {
        let now = Date()
        crashTimes = crashTimes.filter { now.timeIntervalSince($0) < 60 }
        guard crashTimes.count < 3 else { throw ClientError.crashLoop }

        let process = Process()
        process.executableURL = spec.executable
        process.arguments = spec.arguments
        process.environment = spec.environment
        if let directory = spec.workingDirectory { process.currentDirectoryURL = directory }
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        let (stream, continuation) = AsyncStream<Data>.makeStream()
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                continuation.finish()
            } else {
                continuation.yield(data)
            }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            Task { await self?.appendStderr(text) }
        }
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            let processID = ObjectIdentifier(finished)
            Task { await self?.handleExit(status: status, processID: processID) }
        }
        do {
            try process.run()
        } catch {
            throw ClientError.launchFailed(error.localizedDescription)
        }
        self.process = process
        processBox.set(process)
        stdinHandle = input.fileHandleForWriting
        buffer = Data()
        isInitialized = false
        readerTask = Task { [weak self] in
            for await chunk in stream {
                await self?.receive(chunk)
            }
        }
        AppLog.tools.info("MCP stdio gestartet: \(self.spec.executable.lastPathComponent, privacy: .public)")
    }

    private func handleExit(status: Int32, processID: ObjectIdentifier) {
        guard let current = process, ObjectIdentifier(current) == processID else { return }
        let detail = stderrTail.split(separator: "\n").last.map(String.init) ?? ""
        if status != 0 && status != 15 { crashTimes.append(Date()) }
        AppLog.tools.info("MCP stdio beendet (Code \(status))")
        process = nil
        processBox.set(nil)
        cleanUp(error: ClientError.exited(status, String(detail.prefix(300))))
    }

    private func cleanUp(error: Error) {
        isInitialized = false
        try? stdinHandle?.close()
        stdinHandle = nil
        let waiting = pending
        pending = [:]
        for (_, continuation) in waiting { continuation.resume(throwing: error) }
    }

    private func appendStderr(_ text: String) {
        stderrTail = String((stderrTail + text).suffix(4_000))
    }

    // MARK: JSON-RPC

    private func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        try await ensureStarted()
        return try await send(method, params: params, timeout: requestTimeout)
    }

    private func send(_ method: String, params: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        let id = nextID
        nextID += 1
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            do {
                try write(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
            } catch {
                pending[id] = nil
                continuation.resume(throwing: error)
                return
            }
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                await self?.expire(id, method: method)
            }
        }
        guard let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ClientError.invalidResponse
        }
        if let error = message["error"] as? [String: Any] {
            throw ClientError.rpc(error["code"] as? Int ?? 0, error["message"] as? String ?? L("Unbekannter Fehler"))
        }
        guard let result = message["result"] as? [String: Any] else { throw ClientError.invalidResponse }
        return result
    }

    private func expire(_ id: Int, method: String) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(throwing: ClientError.timeout(method))
    }

    private func write(_ message: [String: Any]) throws {
        guard let stdinHandle else { throw ClientError.launchFailed(L("Keine Verbindung zum Prozess.")) }
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(0x0A)
        try stdinHandle.write(contentsOf: data)
    }

    private func receive(_ chunk: Data) {
        buffer.append(chunk)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer = Data(buffer[buffer.index(after: newline)...])
            handleLine(Data(line))
        }
    }

    private func handleLine(_ line: Data) {
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
            // Server, die Text auf stdout schreiben: ins Protokoll statt abzubrechen.
            appendStderr(String(decoding: line, as: UTF8.self) + "\n")
            return
        }
        if let method = message["method"] as? String {
            // Anfrage des Servers an den Client.
            guard let id = message["id"] else { return }  // Mitteilung: nichts zu tun
            if method == "ping" {
                try? write(["jsonrpc": "2.0", "id": id, "result": [:]])
            } else {
                try? write(["jsonrpc": "2.0", "id": id,
                            "error": ["code": -32601, "message": "Method not supported by Verso"]])
            }
            return
        }
        let id = (message["id"] as? Int) ?? (message["id"] as? NSNumber)?.intValue ?? (message["id"] as? String).flatMap(Int.init)
        guard let id, let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(returning: line)
    }

    // MARK: Programm finden

    /// Sucht das Programm: Pfad mit „/“ direkt (auch `~`), sonst in PATH und den üblichen
    /// Homebrew-/Benutzerordnern (Apps vom Dock bekommen nur einen kurzen PATH).
    nonisolated static func resolveExecutable(_ command: String, path: String? = ProcessInfo.processInfo.environment["PATH"],
                                              fileManager: FileManager = .default) -> URL? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("/") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            return fileManager.isExecutableFile(atPath: expanded) ? URL(fileURLWithPath: expanded) : nil
        }
        for directory in searchPath(path) {
            let candidate = (directory as NSString).appendingPathComponent(trimmed)
            if fileManager.isExecutableFile(atPath: candidate) { return URL(fileURLWithPath: candidate) }
        }
        return nil
    }

    nonisolated static func searchPath(_ path: String?) -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extra = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.cargo/bin",
                     "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var seen = Set<String>()
        return ((path ?? "").split(separator: ":").map(String.init) + extra).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Umgebung für den Kindprozess: die der App, PATH ergänzt, dazu die eigenen Variablen.
    nonisolated static func environment(extra: [String: String]) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = searchPath(environment["PATH"]).joined(separator: ":")
        for (key, value) in extra { environment[key] = value }
        return environment
    }
}

/// Hält den laufenden Prozess für das synchrone Beenden.
private nonisolated final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?

    func set(_ process: Process?) {
        lock.lock(); defer { lock.unlock() }
        self.process = process
    }

    func terminate() {
        lock.lock(); defer { lock.unlock() }
        if let process, process.isRunning { process.terminate() }
        process = nil
    }
}
