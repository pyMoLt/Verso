import AppKit
import Foundation

/// Arbeitsordner der Chats: Anhänge bereitstellen, Bilder fürs Modell, Zurücksetzen beim Archivieren.
extension ChatViewModel {

    // MARK: Anbindung der Datei-Werkzeuge

    func connectFileTools() {
        FileToolContext.shared.inputs = { [weak self] sessionID in self?.workspaceInputs(sessionID: sessionID) ?? [] }
        FileToolContext.shared.modelSeesImages = { [weak self] in self?.modelSeesGeneratedImages ?? false }
    }

    /// Eigene Grafiken bekommt nur ein Modell zu sehen, von dem feststeht, dass es Bilder versteht:
    /// Ein ungefragt mitgeschicktes Bild würde bei anderen Modellen die ganze Anfrage scheitern lassen.
    var modelSeesGeneratedImages: Bool {
        guard let model = (answeringProfile ?? activeProfile)?.model else { return false }
        if let set = ModelSettingsRegistry.shared.settings(for: model).vision { return set }
        return knownVision[ModelSettings.key(for: model)] ?? false
    }

    /// Was im Arbeitsordner eines Chats liegen soll: Anhänge im Original, bei PDF und Office der
    /// ausgelesene Text daneben, Screenshots als Bild.
    func workspaceInputs(sessionID: String?) -> [ChatWorkspace.Input] {
        guard let sessionID, let session = sessions.first(where: { $0.id.uuidString == sessionID }) else { return [] }
        let attachments = session.messages.compactMap(\.documentAttachment).filter { $0.status == .completed }
        let names = ChatWorkspace.uniqueNames(attachments.map { $0.url.lastPathComponent })
        var inputs: [ChatWorkspace.Input] = []
        let textKinds: Set<String> = ["txt", "md", "csv", "tsv", "json", "xml", "html"]
        for (attachment, name) in zip(attachments, names) {
            let ext = (name as NSString).pathExtension.lowercased()
            if FileManager.default.isReadableFile(atPath: attachment.url.path), attachment.url.isFileURL {
                inputs.append(.init(name: name, source: attachment.url, origin: .attachment))
                if textKinds.contains(ext) { continue }
            }
            if !attachment.extractedText.isEmpty {
                inputs.append(.init(name: name + ".txt", data: Data(attachment.extractedText.utf8), origin: .attachment))
            }
        }
        let numbers = Self.screenshotNumbers(in: session.messages)
        let folder = ChatWorkspace(sessionID: sessionID).root
        for message in session.messages {
            guard let number = numbers[message.id] else { continue }
            // Schon da? Dann das Bild nicht noch einmal laden – das läuft vor jedem Datei-Werkzeug.
            guard !FileManager.default.fileExists(atPath: folder.appendingPathComponent("screenshot-\(number).png").path) else { continue }
            guard let base64 = Self.imagePayloadBase64(for: message),
                  let data = Data(base64Encoded: base64) else { continue }
            inputs.append(.init(name: "screenshot-\(number).png", data: data, origin: .screenshot))
        }
        return inputs
    }

    // MARK: Bilder für das Modell

    /// Längste Kante eines Bildes, das nur das Modell sieht. Reicht für Achsen und Beschriftungen.
    static var modelImageSide: CGFloat { CGFloat(Tuning.current.modelImageSide) }

    /// Verkleinertes Bild aus dem Bildspeicher als Base64-PNG.
    static func modelImageBase64(_ id: UUID) -> String? {
        guard let data = try? Data(contentsOf: AppStorageLocation.imageFile(id: id)),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: modelImageSide,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.base64EncodedString()
    }

    /// Beginn einer neuen Frage: Nur die zuletzt gezeigten Bilder gehen weiter mit – Rückfragen meinen fast immer sie, und
    /// der Cache des Servers bleibt gültig. Ältere sieht sich das Modell bei Bedarf mit `read_file` an.
    func releaseModelImages(sessionIdx: Int) {
        let newest = sessions[sessionIdx].messages.lastIndex { $0.toolCalls?.contains { $0.modelImages?.isEmpty == false } == true }
        for m in sessions[sessionIdx].messages.indices where m != newest {
            guard let calls = sessions[sessionIdx].messages[m].toolCalls, calls.contains(where: { $0.modelImages != nil }) else { continue }
            sessions[sessionIdx].messages[m].toolCalls = calls.map { call in
                var call = call
                call.modelImages = nil
                return call
            }
        }
    }

    // MARK: Interaktive Ausgaben im Text

    /// Interaktive Ausgaben bis zu dieser Nachricht: [B#]-Nummer → Nachricht mit dem HTML.
    func htmlOutputs(for messageID: UUID) -> [Int: UUID] {
        guard let session = sessions.first(where: { $0.messages.contains { $0.id == messageID } }),
              let index = session.messages.firstIndex(where: { $0.id == messageID }) else { return [:] }
        return Self.outputNumbers(session.messages[...index])
    }

    /// Nummern der Ausgaben. Hat eine Änderung die Ausgabe ersetzt, führt die alte Nummer zur neuen Fassung derselben Datei.
    static func outputNumbers(_ messages: ArraySlice<ChatMessage>) -> [Int: UUID] {
        let refs = messages.flatMap { $0.toolCalls ?? [] }.flatMap { $0.researchImages ?? [] }.filter(\.isHTML)
        let shown = Set(messages.filter { $0.htmlArtifact != nil }.map(\.id))
        let latest = Dictionary(refs.filter { shown.contains($0.imageID) }.map { ($0.caption, $0.imageID) }, uniquingKeysWith: { $1 })
        return Dictionary(refs.map { ($0.number, shown.contains($0.imageID) ? $0.imageID : latest[$0.caption] ?? $0.imageID) }, uniquingKeysWith: { $1 })
    }

    enum AnswerPart: Equatable {
        case text(String)
        /// Kennung der Nachricht mit der interaktiven Ausgabe.
        case html(UUID)
    }

    /// Nummern, die das Modell als Link schreibt („[B1](kurve.png)“, „[[B1](kurve.png)]“), werden zu „[B1]“.
    static func plainReferences(_ markdown: String) -> String {
        guard markdown.contains("[B") else { return markdown }
        return markdown.replacing(/\[\[B(\d+)\]\([^)\s]*\)\]|\[B(\d+)\]\([^)\s]*\)/) { "[B\($0.1 ?? $0.2 ?? "")]" }
    }

    /// Teilt eine Antwort an Zeilen, die mit der Nummer einer interaktiven Ausgabe beginnen.
    static func answerParts(_ markdown: String, htmlOutputs: [Int: UUID]) -> [AnswerPart] {
        // Übernimmt das Modell den Platzhalter „[B#]“ wörtlich, bleibt die Zeile weg.
        let markdown = markdown.contains("[B#]") ? markdown.replacing(/(?m)^[*_ \t]*\[B#\][*_ \t]*\n?/, with: "") : markdown
        guard !htmlOutputs.isEmpty, markdown.contains("[B") else { return [.text(markdown)] }
        let source = plainReferences(markdown)
        var parts: [AnswerPart] = [], buffer: [String] = [], shown: Set<UUID> = [], inCode = false
        func flush() {
            let text = buffer.joined(separator: "\n")
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(.text(text)) }
            buffer = []
        }
        for line in source.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { inCode.toggle() }
            if !inCode, let match = trimmed.firstMatch(of: /^[*_\s]*\[B(\d+)\][*_.:—–\-\s]*(.*)$/),
               let number = Int(match.1), let id = htmlOutputs[number] {
                flush()
                if shown.insert(id).inserted { parts.append(.html(id)) }
                let rest = withoutFileName(String(match.2))
                if !rest.isEmpty { buffer.append(rest) }
            } else {
                buffer.append(line)
            }
        }
        flush()
        return parts.isEmpty ? [.text(markdown)] : parts
    }

    /// Ausgaben einer Antwort, die ihr Text schon an der passenden Stelle zeigt.
    static func placedOutputs(in turn: [ChatMessage]) -> Set<UUID> {
        guard turn.contains(where: { $0.htmlArtifact != nil }) else { return [] }
        var placed: Set<UUID> = []
        for (index, message) in turn.enumerated() where WorkStep.hasAnswerText(message) {
            for case .html(let id) in answerParts(message.content, htmlOutputs: outputNumbers(turn[..<index])) { placed.insert(id) }
        }
        return placed
    }

    func artifactMessage(_ id: UUID) -> ChatMessage? {
        for session in sessions { if let message = session.messages.first(where: { $0.id == id }) { return message } }
        return nil
    }

    /// Dateien, die in dieser Antwort-Runde entstanden sind (für die Hauptantwort), je Name die letzte Fassung.
    func turnFiles(for messageID: UUID) -> [ChatFileRef] {
        guard let session = sessions.first(where: { $0.messages.contains { $0.id == messageID } }),
              let index = session.messages.firstIndex(where: { $0.id == messageID }), session.messages[index].role == "assistant" else { return [] }
        var start = index, end = index
        while start > 0 && session.messages[start - 1].role == "assistant" { start -= 1 }
        while end + 1 < session.messages.count && session.messages[end + 1].role == "assistant" { end += 1 }
        let turn = Array(session.messages[start...end])
        guard (turn.last(where: WorkStep.hasAnswerText)?.id ?? turn.last?.id) == messageID else { return [] }
        return Self.latestByName(turn.flatMap { $0.toolCalls ?? [] }.flatMap { $0.files ?? [] }, name: \.name)
    }

    static func latestByName<T>(_ items: [T], name: (T) -> String) -> [T] {
        var last: [String: Int] = [:]
        for (index, item) in items.enumerated() { last[name(item)] = index }
        return last.values.sorted().map { items[$0] }
    }

    // MARK: Anhänge dauerhaft ablegen

    /// Kopiert einen Anhang in Versos Ablage, damit er für den Chat auch nach dem Verschieben oder
    /// Löschen des Originals erhalten bleibt.
    static func keepAttachment(_ url: URL, id: UUID) -> URL {
        // Was schon in Versos Ablage liegt (Transkripte, übernommenes Material), bleibt, wo es ist.
        guard url.isFileURL, !url.path.hasPrefix(AppStorageLocation.root.path + "/") else { return url }
        return (try? ChatFileStore.keep(url, id: id)) ?? url
    }

    /// Beanstandete PDF- und Office-Dateien liest Verso trotzdem als Text – aber nur, wenn sie wirklich
    /// das sind, was ihre Endung sagt.
    nonisolated static func canStillRead(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url), let head = try? handle.read(upToCount: 4_096) else { return false }
        try? handle.close()
        return ["PDF", "ZIP-Archiv", "Excel (alt)", "Text"].contains(DataDownloader.classify(head).kind)
    }

    // MARK: Zurücksetzen und Zurückholen

    private func workspace(_ id: UUID) -> ChatWorkspace { ChatWorkspace(sessionID: id.uuidString) }

    /// Chat archiviert oder im Papierkorb: Arbeitsordner zurücksetzen (24 Stunden Schonfrist).
    func retireWorkspace(_ id: UUID) {
        guard workspaceResetOnArchive else { return }
        workspace(id).retire()
    }

    /// Chat zurückgeholt: Innerhalb der Schonfrist ist alles wieder da. Danach legt das nächste Werkzeug
    /// den Ordner mit den Anhängen neu an.
    func reviveWorkspace(_ id: UUID) { workspace(id).revive() }

    /// Knopf „Zurücksetzen“: sofort und endgültig. Ein laufendes Skript dieses Chats wird vorher beendet.
    func resetWorkspace(_ id: UUID) {
        if isStreaming, streamingSessionId == id { cancelStreaming() }
        workspace(id).erase()
    }

    /// Chat endgültig gelöscht: Arbeitsordner und Dateikopien weg, soweit kein Zweig sie noch braucht.
    func eraseFiles(of session: ChatSession) {
        workspace(session.id).erase()
        let others = sessions + archivedSessions + trashedSessions.filter { $0.id != session.id }
        let stillUsed = Set(others.filter { $0.id != session.id }.flatMap(Self.fileIDs))
        for id in Self.fileIDs(in: session) where !stillUsed.contains(id) { ChatFileStore.remove(id) }
    }

    static func fileIDs(in session: ChatSession) -> Set<UUID> {
        var ids = Set(session.messages.compactMap { $0.documentAttachment?.id })
        for message in session.messages {
            ids.formUnion((message.toolCalls ?? []).flatMap { $0.files ?? [] }.map(\.id))
            if message.htmlArtifact != nil { ids.insert(message.id) }
        }
        return ids
    }

    /// Beim Start im Hintergrund. Python wird danach vorgewärmt, damit die erste Grafik schnell kommt.
    func tidyWorkspacesInBackground() {
        let retired = Set((workspaceResetOnArchive ? archivedSessions + trashedSessions : trashedSessions).map(\.id.uuidString))
        let known = Set((sessions + archivedSessions + trashedSessions).map(\.id.uuidString))
        let days = workspaceUnusedDays
        let warm = ToolRegistry.shared.fileToolsEnabled && !AppStorageLocation.isRunningUnitTests
        Task.detached(priority: .background) {
            ChatWorkspace.cleanUp(known: known, retired: retired, unusedAfterDays: days)
            guard warm else { return }
            try? await Task.sleep(for: .seconds(8))
            await CodingEnvironment.shared.warmUp()
        }
    }
}
