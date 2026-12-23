import SwiftUI

/// Einstellungen → Erweitert → „Arbeitsordner der Chats“.
struct WorkspaceStorageSection: View {
    @ObservedObject var viewModel: ChatViewModel
    @State private var usage: [WorkspaceUsage] = []
    @State private var showsAll = false
    @State private var confirmAll = false
    @State private var pending: WorkspaceUsage?

    private static let unusedChoices = [0, 7, 30, 90]

    var body: some View {
        settingsSection(icon: "folder.badge.gearshape", title: L("Arbeitsordner der Chats"), tint: DS.Accent.indigo) {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                SettingsRow(title: L("Belegt"), subtitle: L("Hier legt das Modell je Chat Skripte und Zwischendaten ab. Anhänge, Bilder und gezeigte Dateien gehören zum Chat und bleiben beim Zurücksetzen."),
                            icon: "internaldrive", tint: DS.Accent.indigo) {
                    HStack(spacing: DS.Space.s) {
                        Text(format(usage.reduce(0) { $0 + $1.bytes })).uiFont(.caption, design: .monospaced).foregroundStyle(.secondary)
                        Button(L("Alle zurücksetzen …")) { confirmAll = true }
                            .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.rose)).disabled(usage.isEmpty)
                    }
                }
                SettingsHairline()
                SettingsRow(title: L("Beim Archivieren zurücksetzen"), subtitle: L("Holst du den Chat innerhalb von 24 Stunden zurück, sind die Dateien noch da."),
                            icon: "archivebox", tint: DS.Accent.indigo) {
                    Toggle("", isOn: $viewModel.workspaceResetOnArchive).toggleStyle(.switch).labelsHidden()
                        .accessibilityLabel(L("Beim Archivieren zurücksetzen"))
                }
                SettingsHairline()
                SettingsRow(title: L("Unbenutzte zurücksetzen"), subtitle: L("Wenn in dieser Zeit keine Datei angelegt oder geändert wurde."),
                            icon: "calendar.badge.clock", tint: DS.Accent.indigo) {
                    Picker("", selection: $viewModel.workspaceUnusedDays) {
                        ForEach(Self.unusedChoices, id: \.self) { days in Text(days == 0 ? L("Nie") : L("Nach \(days) Tagen")).tag(days) }
                    }
                    .labelsHidden().fixedSize()
                    .accessibilityLabel(L("Unbenutzte zurücksetzen"))
                }
                SettingsHairline()
                SettingsRow(title: L("Obergrenze je Chat"), subtitle: L("Darüber legt das Modell nichts Neues mehr an. Gelöscht wird nichts."),
                            icon: "gauge.with.dots.needle.67percent", tint: DS.Accent.indigo) {
                    TuningStepper(viewModel, \.workspaceLimitMB, "workspaceLimitMB", step: 50, unit: "MB")
                }
                if !usage.isEmpty {
                    SettingsHairline()
                    ForEach(showsAll ? usage : Array(usage.prefix(5))) { entry in row(entry) }
                    if usage.count > 5 {
                        Button(showsAll ? L("Weniger zeigen") : L("Alle \(usage.count) zeigen")) { showsAll.toggle() }
                            .buttonStyle(.plain).uiFont(.caption, weight: .medium).foregroundStyle(DS.Ink.accent)
                    }
                }
            }
        }
        .task { await reload() }
        .confirmationDialog(L("Alle Arbeitsordner zurücksetzen?"), isPresented: $confirmAll) {
            Button(L("Alle zurücksetzen"), role: .destructive) {
                if viewModel.isStreaming { viewModel.cancelStreaming() }
                for entry in usage { ChatWorkspace(sessionID: entry.id).erase() }
                Task { await reload() }
            }
        } message: {
            Text(L("Zwischendateien des Modells werden in allen Chats gelöscht. Anhänge, Bilder und gezeigte Dateien bleiben."))
        }
        .confirmationDialog(L("Arbeitsordner dieses Chats zurücksetzen?"), isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            Button(L("Zurücksetzen"), role: .destructive) {
                if let entry = pending, let id = UUID(uuidString: entry.id) { viewModel.resetWorkspace(id) }
                pending = nil
                Task { await reload() }
            }
        }
    }

    private func row(_ entry: WorkspaceUsage) -> some View {
        HStack(spacing: DS.Space.s) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title(entry.id)).uiFont(size: 12.5, design: .rounded).lineLimit(1)
                Text(L("Zuletzt benutzt \(entry.lastUsed.formatted(.relative(presentation: .named).locale(Loc.locale)))"))
                    .uiFont(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(format(entry.bytes)).uiFont(.caption, design: .monospaced).foregroundStyle(.secondary)
            Button(L("Zurücksetzen")) { pending = entry }.buttonStyle(SoftActionButtonStyle())
        }
        .padding(.vertical, 2)
    }

    private func title(_ id: String) -> String {
        let all = viewModel.sessions + viewModel.archivedSessions + viewModel.trashedSessions
        return all.first { $0.id.uuidString == id }?.displayTitle ?? L("Chat nicht mehr vorhanden")
    }

    private func format(_ bytes: Int64) -> String { FileSize.text(bytes) }

    private func reload() async { usage = await Task.detached(priority: .utility) { ChatWorkspace.usage() }.value }
}
