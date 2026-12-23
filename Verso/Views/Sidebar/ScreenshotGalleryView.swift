import SwiftUI

struct ScreenshotGalleryView: View {
    @ObservedObject var viewModel: ChatViewModel
    @Environment(\.dismiss) private var sheetDismiss
    @Environment(\.closeOverlay) private var closeOverlay
    /// Schließt die Ansicht als Overlay oder, falls als Sheet gezeigt, das Sheet.
    private func dismiss() { if let closeOverlay { closeOverlay() } else { sheetDismiss() } }
    
    // Wir sammeln alle Screenshots nur aus aktuellen (nicht archivierten) Chats.
    // Filtert auf `imageID` statt `imageBase64`: SessionStore.save() entfernt `imageBase64` bewusst
    // aus der persistierten JSON (nur `imageID` + PNG auf Platte bleiben erhalten, siehe
    // SessionStore-Kommentar). Nach einem Neustart ist `imageBase64` bei allen wiederhergestellten
    // Nachrichten NIL – ein Filter auf `imageBase64 != nil` hätte den Screenshot-Pool nach jedem
    // Neustart faktisch leer gezeigt, obwohl die Bilder (per imageID) weiterhin verfügbar sind.
    private var allImages: [(session: ChatSession, message: ChatMessage)] {
        var results: [(ChatSession, ChatMessage)] = []
        for session in viewModel.sessions {
            for msg in session.messages where msg.imageID != nil {
                results.append((session, msg))
            }
        }
        // Neueste zuerst
        return results.reversed()
    }
    
    let columns = [GridItem(.adaptive(minimum: 150), spacing: 16)]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "photo.on.rectangle.angled")
                    .foregroundStyle(DS.Ink.accent)
                Text(L("Screenshot-Pool"))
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
            
            let images = allImages
            if images.isEmpty {
                VStack {
                    Spacer()
                    Image(systemName: "photo")
                        .uiFont(size: 40)
                        .foregroundStyle(.secondary)
                    Text(L("Noch keine Screenshots vorhanden."))
                        .uiFont(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                    Spacer()
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(images, id: \.message.id) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                if let imgID = item.message.imageID {
                                    OptimizedImageView(imageID: imgID, base64: item.message.imageBase64)
                                        .frame(height: 100)
                                        .cornerRadius(6)
                                        .clipped()
                                }
                                Text(item.session.displayTitle)
                                    .uiFont(.caption2)
                                    .lineLimit(1)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(8)
                            .background(Color.primary.opacity(0.05))
                            .cornerRadius(8)
                            .onTapGesture {
                                // Könnte den Chat öffnen und zum Bild springen
                                if !viewModel.sessions.contains(where: { $0.id == item.session.id }) {
                                    viewModel.unarchiveSession(id: item.session.id)
                                }
                                viewModel.activeSessionId = item.session.id
                                dismiss()
                            }
                        }
                    }
                    .padding()
                }
            }
        }
        .frame(minWidth: 420, idealWidth: 600, maxWidth: 600, minHeight: 340, idealHeight: 480, maxHeight: 500)
    }
}
