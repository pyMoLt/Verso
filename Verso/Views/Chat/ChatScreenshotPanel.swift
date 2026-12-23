import SwiftUI

struct ChatScreenshotPanel: View {
    @ObservedObject var viewModel: ChatViewModel
    @Environment(\.dismiss) private var sheetDismiss
    @Environment(\.closeOverlay) private var closeOverlay
    /// Schließt die Ansicht als Overlay oder, falls als Sheet gezeigt, das Sheet.
    private func dismiss() { if let closeOverlay { closeOverlay() } else { sheetDismiss() } }
    
    var session: ChatSession? {
        viewModel.activeSession
    }
    
    // Filtert auf `imageID` statt `imageBase64` – siehe ausführlicher Kommentar in
    // ScreenshotGalleryView.allImages: `imageBase64` ist bei aus einer vorherigen Session
    // wiederhergestellten Nachrichten immer nil (wird von SessionStore bewusst nicht persistiert),
    // nur `imageID` überlebt einen Neustart.
    private var chatImages: [ChatMessage] {
        session?.messages.filter { $0.imageID != nil } ?? []
    }
    
    let columns = [GridItem(.adaptive(minimum: 150), spacing: 16)]
    
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "photo.stack")
                    .foregroundStyle(DS.Ink.accent)
                Text(L("Bilder dieses Chats"))
                    .uiFont(.headline)
                Spacer()
                Button(action: { dismiss() }) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding()
            .background(Color(NSColor.windowBackgroundColor))
            
            Divider()
            
            let images = chatImages
            if images.isEmpty {
                VStack {
                    Spacer()
                    Image(systemName: "photo")
                        .uiFont(size: 40)
                        .foregroundStyle(.secondary)
                    Text(L("Noch keine Screenshots in diesem Chat vorhanden."))
                        .uiFont(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                    Spacer()
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(images, id: \.id) { msg in
                            // Ohne viewModel-Referenz: Mit einem @ObservedObject würde jede Zelle bei jedem eingehenden Token
                            // des Haupt-Chats neu gezeichnet.
                            ChatImageCell(message: msg, dismiss: { dismiss() })
                        }
                    }
                    .padding()
                }
            }
        }
        .frame(minWidth: 380, idealWidth: 500, maxWidth: 500, minHeight: 300, idealHeight: 400, maxHeight: 400)
    }
}

private struct ChatImageCell: View {
    let message: ChatMessage
    var dismiss: () -> Void
    
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let imgID = message.imageID {
                OptimizedImageView(imageID: imgID, base64: message.imageBase64)
                    .frame(height: 100)
                    .cornerRadius(6)
                    .clipped()
            }
            
            // Bild-zu-Text-Status aus ChatViewModel.describeImage.
            HStack {
                Circle()
                    .fill(message.imageDescription != nil ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(message.imageDescription != nil ? L("Beschrieben") : L("Noch nicht verarbeitet"))
                    .uiFont(.caption2)
                    .foregroundStyle(.secondary)
            }
            
            Divider()
            
            // Aktionen
            HStack(spacing: 8) {
                Button(action: { Task { await copyImage() } }) {
                    Image(systemName: "doc.on.doc")
                }
                .help(L("Bild kopieren"))

                Button(action: { Task { await askQuestion() } }) {
                    Image(systemName: "questionmark.bubble")
                }
                .help(L("Rückfrage stellen"))
            }
            .buttonStyle(.plain)
            .uiFont(.caption)
            .foregroundStyle(DS.Ink.accent)
        }
        .padding(8)
        .background(Color.primary.opacity(0.05))
        .cornerRadius(8)
    }

    /// Lädt das NSImage entweder direkt aus `imageBase64` (frisch in dieser Session angehängt)
    /// oder – für aus einem früheren App-Start wiederhergestellte Nachrichten, deren `imageBase64`
    /// beim Persistieren bewusst entfernt wurde (siehe SessionStore) – per `imageID` von Platte.
    private func resolveImage() async -> NSImage? {
        if let b64 = message.imageBase64, let data = Data(base64Encoded: b64), let img = NSImage(data: data) {
            return img
        }
        guard let imgID = message.imageID else { return nil }
        return await ImageStore.shared.loadFromDisk(for: imgID)
    }

    private func copyImage() async {
        guard let nsImage = await resolveImage() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([nsImage])
    }

    private func askQuestion() async {
        // Übergibt das Bild per Notification an die Eingabe des Chats.
        guard let nsImage = await resolveImage() else { return }
        NotificationCenter.default.post(name: .externalScreenshotCaptured, object: nsImage)
        dismiss()
    }
}
