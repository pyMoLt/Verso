import SwiftUI

// MARK: - MCP-Server
//
// Eigene Werkzeuge anschließen: als Befehl auf diesem Mac (stdio) oder über eine Adresse (HTTP).
// Vor dem ersten Start eines Befehls zeigt Verso ihn vollständig und fragt nach.

/// Kurzanleitung, zugeklappt am Ende der Seite.
struct MCPGuide: View {
    var body: some View {
        SettingsDisclosureSection(title: L("So geht's"), subtitle: L("Kurzanleitung für MCP-Server")) {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text(L("Ein MCP-Server stellt dem Modell zusätzliche Werkzeuge bereit, zum Beispiel deine Notizen, Dateien oder eine eigene Wissensdatenbank."))
                Text(L("Beispiel für einen Befehl: npx mit den Argumenten -y @modelcontextprotocol/server-filesystem ~/Dokumente."))
                Text(L("Umgebungsvariablen (z. B. API-Schlüssel) und Kopfzeilen liegen im Schlüsselbund, nicht in den Einstellungsdateien."))
            }
            .uiFont(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct MCPServersView: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject private var manager = MCPManager.shared
    @State private var editing: MCPServerConfig?
    @State private var isNew = false
    @State private var logs: [UUID: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            if viewModel.answerMode != .agentic {
                Label(L("Das aktive Modell arbeitet gerade im Modus „\(viewModel.answerMode.title)“. MCP-Werkzeuge stehen nur im agentischen Modus bereit (Server & KI → Arbeitsweise)."), systemImage: "info.circle")
                    .uiFont(size: 12.5).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            FeatureSwitchCard(viewModel: viewModel, feature: .mcp)
            settingsSection(icon: "point.3.connected.trianglepath.dotted", title: L("MCP-Server"), tint: DS.Accent.indigo) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    if viewModel.mcpServers.isEmpty {
                        Text(L("Noch kein Server eingetragen. Ohne Server hat dieser Schalter keine Wirkung."))
                            .uiFont(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(Array(viewModel.mcpServers.enumerated()), id: \.element.id) { index, server in
                        if index > 0 { SettingsHairline() }
                        serverRow(server)
                    }
                    if editing == nil {
                        Button {
                            isNew = true
                            editing = MCPServerConfig(name: L("Neuer Server"))
                        } label: {
                            Label(L("Server hinzufügen"), systemImage: "plus")
                        }
                        .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent))
                        .padding(.top, DS.Space.xs)
                    }
                }
            }

            if let editing {
                MCPServerEditor(server: editing, isNew: isNew) { saved, secret in
                    save(saved, secret: secret)
                } onCancel: {
                    self.editing = nil
                }
                .id(editing.id)
            }
        }
    }

    // MARK: Zeile eines Servers

    private func serverRow(_ server: MCPServerConfig) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                Image(systemName: server.transport == .stdio ? "terminal" : "network")
                    .foregroundStyle(DS.Accent.indigo)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(server.name).uiFont(size: 13.5, weight: .semibold, design: .rounded)
                    Text(server.displayCommand.isEmpty ? L("Noch kein Befehl") : server.displayCommand)
                        .uiFont(size: 11, design: .monospaced)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                Spacer(minLength: DS.Space.s)
                Toggle("", isOn: Binding(
                    get: { server.isEnabled },
                    set: { value in update(server.id) { $0.isEnabled = value } }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .accessibilityLabel(L("\(server.name) einschalten"))
            }
            HStack(spacing: DS.Space.s) {
                statusLabel(server)
                Spacer(minLength: DS.Space.s)
                Button(server.tools.isEmpty ? L("Verbinden") : L("Neu laden")) { connect(server) }
                    .disabled(!server.isEnabled || manager.status[server.id] == .connecting)
                Button(L("Bearbeiten")) {
                    isNew = false
                    editing = server
                }
                Button(L("Entfernen"), role: .destructive) { remove(server) }
            }
            .buttonStyle(.plain)
            .uiFont(.caption, weight: .semibold)
            .foregroundStyle(DS.Ink.accent)
            if !server.tools.isEmpty {
                Text(server.tools.map(\.name).joined(separator: " · "))
                    .uiFont(size: 11, design: .monospaced)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            if let log = logs[server.id], !log.isEmpty {
                Text(log)
                    .uiFont(size: 10.5, design: .monospaced)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .textSelection(.enabled)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(DS.Surface.control))
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func statusLabel(_ server: MCPServerConfig) -> some View {
        switch manager.status[server.id] ?? .idle {
        case .connecting:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(L("Verbinde …"))
            }
            .uiFont(.caption).foregroundStyle(.secondary)
        case .ready(let count):
            Label(count == 1 ? L("Bereit · 1 Werkzeug") : L("Bereit · \(count) Werkzeuge"), systemImage: "checkmark.circle.fill")
                .uiFont(.caption).foregroundStyle(DS.Accent.emerald)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .uiFont(.caption).foregroundStyle(DS.Accent.amber)
                .lineLimit(2)
        case .idle:
            Text(server.tools.isEmpty ? L("Noch nicht verbunden")
                 : (server.tools.count == 1 ? L("1 Werkzeug gespeichert – startet beim ersten Aufruf")
                    : L("\(server.tools.count) Werkzeuge gespeichert – startet beim ersten Aufruf")))
                .uiFont(.caption).foregroundStyle(Color.secondary)
        }
    }

    // MARK: Aktionen

    private func update(_ id: UUID, _ change: (inout MCPServerConfig) -> Void) {
        guard let index = viewModel.mcpServers.firstIndex(where: { $0.id == id }) else { return }
        var servers = viewModel.mcpServers
        change(&servers[index])
        viewModel.mcpServers = servers
        viewModel.saveSettings()
    }

    private func save(_ server: MCPServerConfig, secret: String) {
        server.storeSecretText(secret)
        var servers = viewModel.mcpServers
        if let index = servers.firstIndex(where: { $0.id == server.id }) {
            servers[index] = server
        } else {
            servers.append(server)
        }
        viewModel.mcpServers = servers
        viewModel.saveSettings()
        editing = nil
    }

    private func remove(_ server: MCPServerConfig) {
        MCPManager.shared.stop(server.id)
        server.storeSecretText("")
        viewModel.mcpServers.removeAll { $0.id == server.id }
        viewModel.saveSettings()
    }

    /// Fragt vor dem ersten Start nach, holt dann die Werkzeuge und speichert sie.
    private func connect(_ server: MCPServerConfig) {
        let secret = server.secretText
        guard let fingerprint = manager.confirmLaunch(server, secretText: secret) else { return }
        update(server.id) { $0.approvedFingerprint = fingerprint }
        guard let approved = viewModel.mcpServers.first(where: { $0.id == server.id }) else { return }
        logs[server.id] = nil
        Task {
            do {
                let tools = try await manager.refreshTools(for: approved)
                update(server.id) {
                    $0.tools = tools
                    $0.lastRefresh = Date()
                }
            } catch {
                let tail = await manager.stderrTail(for: server.id)
                logs[server.id] = tail.split(separator: "\n").suffix(4).joined(separator: "\n")
            }
        }
    }
}

// MARK: - Server bearbeiten

private struct MCPServerEditor: View {
    @State var server: MCPServerConfig
    let isNew: Bool
    let onSave: (MCPServerConfig, String) -> Void
    let onCancel: () -> Void
    @State private var argumentsLine = ""
    @State private var secret = ""
    @State private var loaded = false

    var body: some View {
        settingsSection(icon: isNew ? "plus.circle" : "pencil", title: isNew ? L("Server hinzufügen") : L("Server bearbeiten"),
                        tint: DS.Accent.indigo) {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                field(L("Name")) {
                    TextField(L("z. B. Notizen"), text: $server.name).modifier(SettingsFieldStyle())
                }
                PillPicker(options: MCPServerConfig.Transport.allCases, selection: $server.transport,
                           label: { $0 == .stdio ? L("Befehl auf diesem Mac") : L("Adresse (HTTP)") }, compact: true)
                if server.transport == .stdio {
                    field(L("Befehl")) {
                        TextField(L("z. B. npx oder /opt/homebrew/bin/mein-server"), text: $server.command)
                            .modifier(SettingsFieldStyle(monospaced: true))
                    }
                    field(L("Argumente")) {
                        TextField(L("z. B. -y @modelcontextprotocol/server-filesystem ~/Dokumente"), text: $argumentsLine)
                            .modifier(SettingsFieldStyle(monospaced: true))
                    }
                    field(L("Ordner (optional)")) {
                        TextField(L("Standard: dein Benutzerordner"), text: $server.workingDirectory)
                            .modifier(SettingsFieldStyle())
                    }
                    field(L("Umgebung (optional, eine Zeile je NAME=Wert)")) { secretEditor }
                } else {
                    field(L("Adresse")) {
                        TextField("https://…/mcp", text: $server.url)
                            .modifier(SettingsFieldStyle(monospaced: true))
                    }
                    field(L("Kopfzeilen (optional, eine Zeile je Name: Wert)")) { secretEditor }
                }
                HStack {
                    Spacer()
                    Button(L("Abbrechen"), action: onCancel).buttonStyle(SoftActionButtonStyle(tint: DS.Ink.primary))
                    Button(L("Sichern")) {
                        var result = server
                        result.name = result.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        result.command = result.command.trimmingCharacters(in: .whitespacesAndNewlines)
                        result.arguments = MCPServerConfig.splitArguments(argumentsLine)
                        onSave(result, secret)
                    }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
                    .disabled(!isValid)
                }
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            argumentsLine = server.arguments.map(MCPServerConfig.quoted).joined(separator: " ")
            secret = isNew ? "" : server.secretText
        }
    }

    private var secretEditor: some View {
        TextEditor(text: $secret)
            .uiFont(size: 12, design: .monospaced)
            .frame(height: 60)
            .scrollContentBackground(.hidden)
            .padding(4)
            .background(RoundedRectangle(cornerRadius: DS.Radius.small).fill(DS.Surface.control))
    }

    private var isValid: Bool {
        guard !server.name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        switch server.transport {
        case .stdio: return !server.command.trimmingCharacters(in: .whitespaces).isEmpty
        case .http: return URL(string: server.url.trimmingCharacters(in: .whitespaces))?.scheme?.hasPrefix("http") == true
        }
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).uiFont(.caption, weight: .medium).foregroundStyle(.secondary)
            content()
        }
    }
}
