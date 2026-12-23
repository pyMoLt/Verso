import XCTest
@testable import Verso

/// Funktionsschalter, MCP-Konfiguration und stdio-Client.
@MainActor
final class MCPTests: XCTestCase {

    // MARK: Funktionsschalter

    func testFeatureSwitchesHideToolsFromRequests() {
        let vm = ChatViewModel()
        let registry = ToolRegistry.shared
        let before = registry.enabledStates()
        let searchBefore = vm.searchEnabled
        defer {
            registry.loadEnabledStates(from: before)
            vm.searchEnabled = searchBefore
            vm.syncToolRegistry()
        }

        FeatureSwitches.set(.python, false, vm)
        XCTAssertFalse(FeatureSwitches.isOn(.python, vm))
        XCTAssertFalse(registry.enabledTools.contains { ToolRegistry.fileTools.contains($0.name) })
        XCTAssertFalse(registry.systemPromptAddition.contains("run_file"), "auch nicht im Modell-Auftrag")

        FeatureSwitches.set(.tools, false, vm)
        let names = Set(registry.enabledTools.map(\.name))
        XCTAssertTrue(names.isDisjoint(with: ["calculate", "recall_screenshot", "quiz_card"]))

        FeatureSwitches.set(.tools, true, vm)
        XCTAssertTrue(FeatureSwitches.isOn(.tools, vm))
        XCTAssertTrue(registry.enabledTools.contains { $0.name == "quiz_card" })

        FeatureSwitches.set(.research, false, vm)
        XCTAssertFalse(vm.searchEnabled)
        XCTAssertFalse(registry.enabledTools.contains { $0.name == "web_search" || $0.name == "browse_url" })
    }

    func testMCPSwitchControlsExternalTools() {
        let vm = ChatViewModel()
        let previous = vm.mcpServers
        let previousEnabled = vm.mcpEnabled
        defer {
            vm.mcpServers = previous
            vm.mcpEnabled = previousEnabled
        }
        var server = MCPServerConfig(name: "Notizen")
        server.command = "/bin/echo"
        server.tools = [.init(name: "search notes", description: "Sucht in Notizen",
                              inputSchemaJSON: #"{"type":"object","properties":{"q":{"type":"string"}}}"#)]
        vm.mcpEnabled = true
        vm.mcpServers = [server]
        let name = "mcp_notizen_search_notes"
        XCTAssertNotNil(ToolRegistry.shared.tool(named: name))
        XCTAssertTrue(ToolRegistry.shared.schemas.contains { (($0["function"] as? [String: Any])?["name"] as? String) == name })
        XCTAssertTrue(ToolRegistry.shared.systemPromptAddition.contains("mcp_"))

        vm.mcpEnabled = false
        XCTAssertNil(ToolRegistry.shared.tool(named: name), "Schalter aus: keine externen Werkzeuge")

        vm.mcpEnabled = true
        server.isEnabled = false
        vm.mcpServers = [server]
        XCTAssertNil(ToolRegistry.shared.tool(named: name), "ausgeschalteter Server: keine Werkzeuge")
    }

    func testUnconfirmedServerIsNotStarted() async {
        let vm = ChatViewModel()
        let previous = vm.mcpServers
        defer { vm.mcpServers = previous }
        var server = MCPServerConfig(name: "Ungeprüft")
        server.command = "/bin/cat"
        server.tools = [.init(name: "t", description: "", inputSchemaJSON: "{}")]
        vm.mcpServers = [server]
        let result = await MCPManager.shared.call(serverId: server.id, tool: "t", argumentsJSON: "{}")
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.content.contains("Ungeprüft"))
    }

    // MARK: Konfiguration

    func testArgumentsEnvironmentAndFingerprint() {
        XCTAssertEqual(MCPServerConfig.splitArguments(#"-y pkg "mit Leerzeichen" '' ~/Ordner"#),
                       ["-y", "pkg", "mit Leerzeichen", "", "~/Ordner"])
        XCTAssertEqual(MCPServerConfig.environment(from: "API_KEY=abc=def\n# Kommentar\n\nLEER=\nkaputt"),
                       ["API_KEY": "abc=def", "LEER": ""])
        XCTAssertEqual(MCPServerConfig.headers(from: "Authorization: Bearer x:y"), ["Authorization": "Bearer x:y"])

        var server = MCPServerConfig(name: "S")
        server.command = "npx"
        server.arguments = ["-y", "server"]
        let first = server.fingerprint(secretText: "TOKEN=1")
        XCTAssertEqual(first, server.fingerprint(secretText: "TOKEN=2"), "Werte der Variablen ändern nichts")
        XCTAssertNotEqual(first, server.fingerprint(secretText: "TOKEN=1\nOTHER=2"), "neue Variable: neu bestätigen")
        server.approvedFingerprint = first
        XCTAssertTrue(server.isApproved(secretText: "TOKEN=1"))
        server.arguments.append("--extra")
        XCTAssertFalse(server.isApproved(secretText: "TOKEN=1"), "geänderter Befehl: neu bestätigen")
        XCTAssertEqual(server.displayCommand, "npx -y server --extra")
    }

    func testToolNamesAreSafeAndShort() {
        XCTAssertEqual(MCPServerConfig.toolName(server: "Meine Notizen!", tool: "search.notes"), "mcp_meine_notizen_search_notes")
        let long = MCPServerConfig.toolName(server: String(repeating: "x", count: 50), tool: String(repeating: "y", count: 80))
        XCTAssertLessThanOrEqual(long.count, 64)
        XCTAssertTrue(long.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") })
    }

    func testResolveExecutable() {
        XCTAssertEqual(MCPStdioClient.resolveExecutable("sh", path: "/nicht/da:/bin")?.path, "/bin/sh")
        XCTAssertEqual(MCPStdioClient.resolveExecutable("/bin/sh")?.path, "/bin/sh")
        XCTAssertNil(MCPStdioClient.resolveExecutable("verso-gibt-es-nicht-\(UUID().uuidString)", path: "/bin"))
        XCTAssertNil(MCPStdioClient.resolveExecutable("  "))
        XCTAssertTrue(MCPStdioClient.environment(extra: ["X": "1"])["PATH"]?.contains("/opt/homebrew/bin") ?? false)
    }

    // MARK: stdio-Client gegen einen kleinen Test-Server

    private static let serverScript = #"""
    import json, sys
    for line in sys.stdin:
        msg = json.loads(line)
        mid = msg.get("id")
        method = msg.get("method")
        if mid is None:
            continue
        if method == "initialize":
            result = {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}}, "serverInfo": {"name": "echo"}}
        elif method == "tools/list":
            sys.stdout.write("Hinweis auf stdout, kein JSON\n")
            result = {"tools": [{"name": "echo", "description": "Gibt Text zurück",
                                 "inputSchema": {"type": "object", "properties": {"text": {"type": "string"}}}}]}
        elif method == "tools/call":
            args = msg["params"].get("arguments", {})
            if msg["params"]["name"] == "crash":
                sys.exit(3)
            if msg["params"]["name"] == "fail":
                result = {"content": [{"type": "text", "text": "kaputt"}], "isError": True}
            else:
                result = {"content": [{"type": "text", "text": "echo: " + args.get("text", "")}]}
        else:
            sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": "unbekannt"}}) + "\n")
            sys.stdout.flush()
            continue
        sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": mid, "result": result}) + "\n")
        sys.stdout.flush()
    """#

    private func makeClient() throws -> (MCPStdioClient, URL) {
        let python = URL(fileURLWithPath: "/usr/bin/python3")
        guard FileManager.default.isExecutableFile(atPath: python.path) else { throw XCTSkip("python3 fehlt") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("server.py")
        try Self.serverScript.write(to: script, atomically: true, encoding: .utf8)
        let spec = MCPStdioClient.LaunchSpec(executable: python, arguments: ["-I", script.path],
                                             environment: MCPStdioClient.environment(extra: [:]), workingDirectory: directory)
        return (MCPStdioClient(spec: spec, requestTimeout: 10, startupTimeout: 20), directory)
    }

    func testStdioClientListsAndCallsTools() async throws {
        let (client, directory) = try makeClient()
        defer { try? FileManager.default.removeItem(at: directory) }

        let tools = try await client.listTools()
        XCTAssertEqual(tools.map(\.name), ["echo"])
        XCTAssertTrue(tools[0].inputSchemaJSON.contains("text"))

        let result = try await client.callTool("echo", argumentsJSON: #"{"text":"Hallo"}"#)
        XCTAssertEqual(result.text, "echo: Hallo")
        XCTAssertFalse(result.isError)
        let failing = try await client.callTool("fail", argumentsJSON: "{}")
        XCTAssertTrue(failing.isError)
        let stderr = await client.stderrTail
        XCTAssertTrue(stderr.contains("Hinweis auf stdout"), "Text auf stdout landet im Protokoll statt zu stören")
        await client.stop()
        let running = await client.isRunning
        XCTAssertFalse(running)
    }

    func testStdioClientRestartsAfterCrash() async throws {
        let (client, directory) = try makeClient()
        defer { try? FileManager.default.removeItem(at: directory) }

        do {
            _ = try await client.callTool("crash", argumentsJSON: "{}")
            XCTFail("Absturz muss als Fehler ankommen")
        } catch let error as MCPStdioClient.ClientError {
            if case .exited(let code, _) = error { XCTAssertEqual(code, 3) } else { XCTFail("falscher Fehler: \(error)") }
        }
        // Der nächste Aufruf startet den Server neu.
        let result = try await client.callTool("echo", argumentsJSON: #"{"text":"wieder da"}"#)
        XCTAssertEqual(result.text, "echo: wieder da")
        await client.stop()
    }

    func testMissingCommandReportsClearly() async {
        let vm = ChatViewModel()
        let previous = vm.mcpServers
        defer { vm.mcpServers = previous }
        var server = MCPServerConfig(name: "Fehlt")
        server.command = "verso-gibt-es-nicht-\(UUID().uuidString)"
        server.approvedFingerprint = server.fingerprint(secretText: "")
        vm.mcpServers = [server]
        do {
            _ = try await MCPManager.shared.refreshTools(for: server)
            XCTFail("Ohne Programm kein Start")
        } catch {
            XCTAssertTrue(MCPManager.describe(error).contains(server.command))
            if case .failed = MCPManager.shared.status[server.id] ?? .idle {} else { XCTFail("Status muss Fehler zeigen") }
        }
    }
}
