import Foundation

/// Anmeldung bei Hugging Face für geschützte Modelle (Phonon 40m).
/// Der Token liegt im Schlüsselbund; fehlt er, nimmt Verso den der `hf`-Kommandozeile.
nonisolated enum HuggingFaceAccount {
    static let keychainAccount = "huggingface-token"

    /// Test-Haken: ersetzt Schlüsselbund und Kommandozeile.
    nonisolated(unsafe) static var tokenOverride: String??

    static var token: String? {
        if let tokenOverride { return tokenOverride }
        return keychainToken ?? cliToken
    }

    static var hasToken: Bool { token?.isEmpty == false }

    /// Woher der Token kommt (für die Einstellungen).
    static var tokenSource: String? {
        if keychainToken != nil { return L("Schlüsselbund") }
        if cliToken != nil { return L("Hugging-Face-Kommandozeile") }
        return nil
    }

    static func save(_ token: String) {
        KeychainStore.setSecret(token.trimmingCharacters(in: .whitespacesAndNewlines), account: keychainAccount)
    }

    static func delete() { KeychainStore.setSecret("", account: keychainAccount) }

    private static var keychainToken: String? {
        let value = KeychainStore.secret(account: keychainAccount)
        return value.isEmpty ? nil : value
    }

    private static var cliToken: String? {
        if let fromEnv = ProcessInfo.processInfo.environment["HF_TOKEN"], !fromEnv.isEmpty { return fromEnv }
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface/token")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    enum AccessState: Equatable, Sendable {
        case granted
        /// Angemeldet, aber die Bedingungen des Modells sind noch nicht akzeptiert.
        case termsRequired
        case signedOut
        case unreachable
    }

    /// Darf das Konto `repo` laden? Prüft nur eine kleine Datei.
    static func access(to repo: String, file: String = "config.json", session: URLSession = .shared) async -> AccessState {
        guard let url = URL(string: "https://huggingface.co/\(repo)/resolve/main/\(file)") else { return .unreachable }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 15
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        guard let (_, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse else {
            return .unreachable
        }
        return accessState(statusCode: http.statusCode, hasToken: hasToken)
    }

    static func accessState(statusCode: Int, hasToken: Bool) -> AccessState {
        switch statusCode {
        case 200..<400: .granted
        case 401: hasToken ? .termsRequired : .signedOut
        case 403: .termsRequired
        default: .unreachable
        }
    }

    static func modelPageURL(_ repo: String) -> URL { URL(string: "https://huggingface.co/\(repo)")! }
    static let tokenSettingsURL = URL(string: "https://huggingface.co/settings/tokens")!

    /// Lädt eine Datei eines Repos nach `destination` (mit Token, falls vorhanden).
    static func download(repo: String, revision: String = "main", file: String, to destination: URL, session: URLSession = .shared) async throws {
        guard let url = URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(file)") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (temporary, response) = try await resumingDownload(request, session: session)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: temporary)
            throw HuggingFaceError.http(http.statusCode, repo: repo)
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    /// Bricht die Verbindung ab, geht es an derselben Stelle weiter (große Modelle, langsames Netz).
    static func resumingDownload(_ request: URLRequest, session: URLSession, attempts: Int = 6,
                                 pause: Duration = .seconds(2)) async throws -> (URL, URLResponse) {
        var resumeData: Data?
        for attempt in 1... {
            do {
                if let resumeData { return try await session.download(resumeFrom: resumeData) }
                return try await session.download(for: request)
            } catch let error as URLError where attempt < attempts && isTransient(error.code) {
                resumeData = error.downloadTaskResumeData
                try await Task.sleep(for: pause)
            }
        }
        throw URLError(.networkConnectionLost)
    }

    static func isTransient(_ code: URLError.Code) -> Bool {
        [.networkConnectionLost, .timedOut, .notConnectedToInternet, .cannotConnectToHost, .dnsLookupFailed].contains(code)
    }

    enum HuggingFaceError: LocalizedError, Equatable {
        case http(Int, repo: String)

        var errorDescription: String? {
            switch self {
            case .http(401, let repo), .http(403, let repo):
                L("Kein Zugriff auf \(repo). Bedingungen auf Hugging Face akzeptieren und Token prüfen.")
            case .http(let code, let repo):
                L("Hugging Face antwortete mit HTTP \(code) (\(repo)).")
            }
        }

        var needsAccess: Bool {
            if case .http(let code, _) = self { return code == 401 || code == 403 }
            return false
        }
    }
}
