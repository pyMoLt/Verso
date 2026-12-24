import Foundation
import os

/// Streamt Chat-Completions über `URLSession.bytes` und liefert einheitliche `LLMEvent`s.
///
/// - Lesen, Zeilen-Splitten und JSON-Parsen laufen in einem Hintergrund-Task, nicht auf main.
/// - Abbruch = Task canceln: Der Consumer bricht die Schleife ab, `onTermination` beendet den
///   Netzwerk-Task.
/// - Nicht-2xx-Antworten werden mit der Fehlermeldung des Servers gemeldet
///   (`{"detail": ...}` bei oMLX/FastAPI, `{"error": {...}}` bei OpenAI/LM Studio).
nonisolated enum LLMClient {

    /// `buffered`: Der Request wurde ohne Streaming gestellt – die Antwort kommt als ein JSON und
    /// wird in dieselben Events übersetzt.
    static func stream(_ request: URLRequest, format: StreamWireFormat, buffered: Bool = false,
                       session: URLSession = .shared) -> AsyncThrowingStream<LLMEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                do {
                    let bytes = try await acceptedBytes(for: request, session: session)

                    var parser = StreamEventParser(format: format)
                    if buffered {
                        var data = Data()
                        for try await byte in bytes { data.append(byte) }
                        try Task.checkCancellation()
                        for event in try parser.consume(completion: data) { continuation.yield(event) }
                        continuation.finish()
                        return
                    }
                    var sawDone = false
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        for event in try parser.consume(line: line) {
                            if event == .done { sawDone = true }
                            continuation.yield(event)
                        }
                        if sawDone { break }
                    }
                    if !sawDone {
                        for event in parser.flush() { continuation.yield(event) }
                        continuation.yield(.done)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Nicht-streamender Request: liefert den Antworttext oder wirft mit Servermeldung.
    static func complete(_ request: URLRequest, session: URLSession = .shared) async throws -> String {
        var (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, rejectsParameters(http.statusCode),
           let reduced = ChatRequestBuilder.withoutOptionalParameters(request),
           let second = try? await session.data(for: reduced.request),
           let retried = second.1 as? HTTPURLResponse, (200...299).contains(retried.statusCode) {
            (data, response) = second
            reportDropped(reduced.dropped)
        }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw EndpointManager.EndpointError.httpError(
                http.statusCode, message: serverMessage(fromBody: String(decoding: data.prefix(8_192), as: UTF8.self)))
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw EndpointManager.EndpointError.parseError
        }
        if let message = StreamEventParser.serverErrorMessage(in: json) {
            throw StreamServerError(message: message)
        }
        guard let content = EndpointManager.extractResponseContent(json) else {
            throw EndpointManager.EndpointError.parseError
        }
        return content
    }

    // MARK: Abgelehnte Parameter

    /// Server entwickeln sich weiter, die App nicht zwingend: Lehnt einer die Anfrage als ungültig ab, geht sie
    /// einmal nur mit den nötigen Feldern hinaus. Scheitert auch das, gilt der erste Fehler.
    private static func acceptedBytes(for request: URLRequest, session: URLSession) async throws -> URLSession.AsyncBytes {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) else { return bytes }
        let body = try await readPrefix(of: bytes, limit: 8_192)
        if rejectsParameters(http.statusCode), let reduced = ChatRequestBuilder.withoutOptionalParameters(request),
           let (second, retried) = try? await session.bytes(for: reduced.request),
           let retried = retried as? HTTPURLResponse, (200...299).contains(retried.statusCode) {
            reportDropped(reduced.dropped)
            return second
        }
        throw EndpointManager.EndpointError.httpError(http.statusCode, message: serverMessage(fromBody: body))
    }

    private static func rejectsParameters(_ status: Int) -> Bool { status == 400 || status == 422 }

    private static func reportDropped(_ names: [String]) {
        AppLog.chat.info("Server lehnt Parameter ab, Anfrage ohne sie beantwortet: \(names.joined(separator: ", "), privacy: .public)")
        Task { @MainActor in
            NotificationCenter.default.post(name: .serverRejectedParameters, object: nil, userInfo: ["names": names])
        }
    }

    // MARK: Hilfen

    private static func readPrefix(of bytes: URLSession.AsyncBytes, limit: Int) async throws -> String {
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count >= limit { break }
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Kurze, lesbare Fehlermeldung aus einem Fehler-Body (JSON oder Text).
    static func serverMessage(fromBody body: String) -> String? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let message = StreamEventParser.serverErrorMessage(in: json) {
            return String(message.prefix(400))
        }
        // HTML-Fehlerseiten (Proxies) nicht in die UI kippen.
        if trimmed.hasPrefix("<") { return nil }
        return String(trimmed.prefix(400))
    }
}
