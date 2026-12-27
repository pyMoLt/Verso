import SwiftUI

/// Dateien, die eine Antwort erzeugt hat – als ruhige Zeilen unter dem Text, mit Übernahme in Verso.
struct AnswerFilesView: View {
    let files: [ChatFileRef]
    let messageId: UUID
    let viewModel: ChatViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(files) { file in
                AnswerFileRow(file: file, messageId: messageId, viewModel: viewModel)
            }
        }
        .frame(maxWidth: 520, alignment: .leading)
    }
}

private struct AnswerFileRow: View {
    let file: ChatFileRef
    let messageId: UUID
    let viewModel: ChatViewModel
    @State private var offer = ChatViewModel.FileOffer()

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Button { NSWorkspace.shared.open(file.url) } label: {
                HStack(spacing: DS.Space.s) {
                    Image(systemName: Self.symbol(file.name)).foregroundStyle(DS.Ink.accent).frame(width: 18)
                    Text(file.name).uiFont(size: 12.5, weight: .medium, design: .rounded).lineLimit(1).truncationMode(.middle)
                    Text(FileSize.text(file.bytes))
                        .uiFont(.caption).foregroundStyle(.secondary).fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("„\(file.name)“ öffnen"))
            Spacer(minLength: DS.Space.s)
            if offer.planSteps > 0 {
                Button(L("Als Lernplan übernehmen")) { viewModel.adoptPlan(from: file, messageId: messageId) }
                    .help(L("Legt \(offer.planSteps) Schritte im Thema dieses Chats an; du kannst sie danach noch ändern"))
            }
            if offer.cards > 0 {
                Button(L("Als Karten übernehmen")) { viewModel.adoptCards(from: file, messageId: messageId) }
                    .help(L("\(offer.cards) Karten in den Stapel dieses Themas legen"))
            }
            Menu {
                Button(L("Öffnen")) { NSWorkspace.shared.open(file.url) }
                Button(L("Sichern unter …")) { Self.save(file) }
                Button(L("Im Finder zeigen")) { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(L("Weitere Aktionen"))
        }
        .buttonStyle(SoftActionButtonStyle())
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous).fill(DS.Surface.chip))
        .task(id: file.id) { offer = ChatViewModel.offer(for: file) }
    }

    static func symbol(_ name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "csv", "tsv", "xlsx", "xls", "parquet": "tablecells"
        case "json", "xml": "curlybraces"
        case "py", "html", "js", "css": "chevron.left.forwardslash.chevron.right"
        case "png", "jpg", "jpeg", "gif", "webp": "photo"
        case "pdf": "doc.richtext"
        default: "doc.text"
        }
    }

    private static func save(_ file: ChatFileRef) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.name
        guard panel.runModal() == .OK, let target = panel.url else { return }
        try? FileManager.default.removeItem(at: target)
        try? FileManager.default.copyItem(at: file.url, to: target)
    }
}

/// Eine interaktive Ausgabe an ihrer Stelle im Antworttext.
struct PlacedHTMLOutput: View {
    let messageId: UUID
    @ObservedObject var viewModel: ChatViewModel

    var body: some View {
        if let message = viewModel.artifactMessage(messageId), let html = message.htmlArtifact {
            HTMLArtifactView(html: html, allowedHosts: message.htmlAllowedHosts ?? [],
                             isCollapsed: message.artifactCollapsed ?? false,
                             onToggleCollapse: { viewModel.toggleArtifactCollapsed(messageId: messageId) },
                             fileURL: { viewModel.artifactFileURL(for: message) },
                             heightKey: "artifact-\(messageId)")
        }
    }
}

/// Dialog „Dateien“: Arbeitsordner des geöffneten Chats.
struct ChatFilesDialog: View {
    @ObservedObject var viewModel: ChatViewModel
    @State private var files: [WorkspaceFile] = []
    @State private var bytes: Int64 = 0
    @State private var confirmReset = false

    private var workspace: ChatWorkspace { ChatWorkspace(sessionID: viewModel.activeSessionId.uuidString) }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack {
                Image(systemName: "folder").foregroundStyle(DS.Ink.accent)
                Text(L("Dateien dieses Chats")).uiFont(size: 15, weight: .semibold, design: .rounded)
                Spacer()
                Text(FileSize.text(bytes)).uiFont(.caption).foregroundStyle(.secondary)
            }
            Text(L("Hier arbeitet das Modell. Die Dateien bleiben bis zum Archivieren des Chats. Was du im Chat siehst, bleibt immer."))
                .uiFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if files.isEmpty {
                VStack(spacing: DS.Space.s) {
                    Image(systemName: "folder").uiFont(size: 26, weight: .light).foregroundStyle(.tertiary)
                    Text(L("Noch keine Dateien")).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(files) { file in
                            row(file)
                            Divider().opacity(0.4)
                        }
                    }
                }
                .frame(minHeight: 160, maxHeight: 360)
            }
            HStack {
                Button(L("Zurücksetzen …")) { confirmReset = true }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.rose))
                    .disabled(files.isEmpty)
                Spacer()
                Button(L("Im Finder zeigen")) { NSWorkspace.shared.open(workspace.root) }
                    .buttonStyle(SoftActionButtonStyle()).disabled(files.isEmpty)
                Button(L("Fertig")) { viewModel.overlay = nil }
                    .buttonStyle(SoftActionButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(DS.Space.l)
        .frame(maxWidth: 520)
        .task { await reload() }
        .confirmationDialog(L("Arbeitsordner dieses Chats zurücksetzen?"), isPresented: $confirmReset) {
            Button(L("Zurücksetzen"), role: .destructive) {
                viewModel.resetWorkspace(viewModel.activeSessionId)
                Task { await reload() }
            }
        } message: {
            Text(L("Zwischendateien des Modells werden gelöscht. Anhänge, Bilder und gezeigte Dateien bleiben im Chat."))
        }
    }

    private func row(_ file: WorkspaceFile) -> some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: AnswerFileRow.symbol(file.name)).foregroundStyle(DS.Ink.accent).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(file.path).uiFont(size: 12.5, design: .rounded).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 4) {
                    Text(originLabel(file.origin))
                    Text("·")
                    Text(file.modified.formatted(.dateTime.day().month().hour().minute().locale(Loc.locale)))
                }
                .uiFont(.caption).foregroundStyle(.secondary)
                if let warning = file.warning {
                    Label(warning, systemImage: "exclamationmark.triangle").uiFont(.caption).foregroundStyle(DS.Accent.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Text(FileSize.text(file.bytes)).uiFont(.caption).foregroundStyle(.secondary)
            Button { NSWorkspace.shared.activateFileViewerSelecting([workspace.root.appendingPathComponent(file.path)]) } label: {
                Image(systemName: "arrow.up.forward.square")
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .help(L("Im Finder zeigen")).accessibilityLabel(L("Im Finder zeigen"))
        }
        .padding(.vertical, 6)
    }

    private func originLabel(_ origin: WorkspaceOrigin) -> String {
        switch origin {
        case .attachment: L("Anhang")
        case .screenshot: L("Screenshot")
        case .download: L("Aus dem Internet")
        case .model: L("Vom Modell")
        }
    }

    private func reload() async {
        let workspace = workspace
        let result = await Task.detached(priority: .userInitiated) { (workspace.files(), workspace.totalBytes) }.value
        (files, bytes) = result
    }
}
