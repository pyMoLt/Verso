import Foundation

/// Fehlertexte für die Oberfläche – immer in der App-Sprache. Systemmeldungen
/// (`localizedDescription` von URLError & Co.) kommen in der Sprache des Systems und werden
/// deshalb auf eigene, übersetzte Gründe abgebildet. Die Rohmeldung gehört ins Protokoll (AppLog).
nonisolated enum UserFacingError {
    /// Kurzer Grund ohne Satzzeichen am Ende, z. B. für „Nicht erreichbar (Verbindung abgelehnt)“.
    static func reason(_ error: Error) -> String {
        if error is CancellationError { return L("abgebrochen") }
        if let urlError = error as? URLError { return reason(urlError.code) }
        if case EndpointManager.EndpointError.httpError(let code, let message) = error {
            // Ohne Schlusspunkt: Der Grund steht oft mitten in einer Meldung.
            return L("HTTP-Fehler \(code)") + " – " + String(serverHint(code: code, serverMessage: message).dropLast())
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain { return reason(URLError.Code(rawValue: ns.code)) }
        if error is DecodingError { return L("unerwartetes Antwortformat") }
        // Eigene Fehler der App (eigene Domain) tragen schon übersetzte Texte (mit L() erzeugt).
        if !systemDomains.contains(ns.domain) {
            if let own = (error as? LocalizedError)?.errorDescription, !own.isEmpty { return own }
            if let own = ns.userInfo[NSLocalizedDescriptionKey] as? String, !own.isEmpty { return own }
        }
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return L("Datei nicht gefunden")
            case NSFileWriteOutOfSpaceError: return L("nicht genug Speicherplatz")
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError: return L("keine Berechtigung für diese Datei")
            case NSFileReadCorruptFileError: return L("Datei beschädigt oder unlesbar")
            default: break
            }
        }
        return L("unerwarteter Fehler")
    }

    /// Ganzer Satz für Meldungen: Grund mit großem Anfangsbuchstaben und Punkt.
    static func message(_ error: Error) -> String {
        let text = reason(error)
        guard let first = text.first else { return text }
        let sentence = first.uppercased() + text.dropFirst()
        return sentence.hasSuffix(".") || sentence.hasSuffix("?") ? sentence : sentence + "."
    }

    static func reason(_ code: URLError.Code) -> String {
        switch code {
        case .cannotConnectToHost: return L("Verbindung abgelehnt")
        case .timedOut: return L("keine Antwort innerhalb der Wartezeit")
        case .cannotFindHost, .dnsLookupFailed: return L("Rechnername nicht gefunden")
        case .notConnectedToInternet: return L("keine Netzwerkverbindung")
        case .networkConnectionLost: return L("Verbindung unterbrochen")
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected:
            return L("sichere Verbindung fehlgeschlagen")
        case .badURL, .unsupportedURL: return L("ungültige Adresse")
        case .cancelled: return L("abgebrochen")
        case .badServerResponse, .cannotParseResponse: return L("ungültige Antwort des Servers")
        case .userAuthenticationRequired, .userCancelledAuthentication: return L("Anmeldung erforderlich")
        case .resourceUnavailable, .fileDoesNotExist: return L("nicht verfügbar")
        default: return L("Netzwerkfehler")
        }
    }

    /// Übersetzter Hinweis zu einer HTTP-Fehlerantwort. Die Servermeldung (meist englisch) wird
    /// nicht angezeigt, sondern auf bekannte Ursachen abgebildet.
    static func serverHint(code: Int, serverMessage: String?) -> String {
        let text = (serverMessage ?? "").lowercased()
        if code == 401 || code == 403 || text.contains("api key") || text.contains("unauthorized") {
            return L("API-Key fehlt oder wurde abgelehnt.")
        }
        // oMLX & Co.: Modell oder Anfrage passt nicht mehr in den freien Speicher. Vor „zu lang“ prüfen:
        // Der Hinweis nennt oft auch den Kontext, mit dem kürzere Chats noch gingen.
        if code == 507 || text.contains("memory") && ["fit", "insufficient", "out of", "guard", "free ram", "ceiling"].contains(where: text.contains) {
            return L("Dem Server fehlt Arbeitsspeicher für dieses Modell. Schließe andere Modelle oder Programme oder nimm ein kleineres Modell.")
        }
        if text.contains("context") || text.contains("too long") || text.contains("too many tokens") || code == 413 {
            return L("Der Chat ist zu lang für das Kontextfenster des Modells. Fasse ihn zusammen oder starte einen neuen Chat.")
        }
        if text.contains("model") && (text.contains("not found") || text.contains("does not exist") || text.contains("not loaded")) || code == 404 {
            return L("Das Modell ist auf dem Server nicht bekannt oder nicht geladen. Modellnamen prüfen.")
        }
        if code == 429 || text.contains("rate limit") || text.contains("busy") {
            return L("Der Server ist ausgelastet. Gleich noch einmal versuchen.")
        }
        if code >= 500 {
            return L("Der Server hat einen internen Fehler gemeldet.")
        }
        return L("Prüfe API-Key, Modellnamen und Endpoint-URL.")
    }

    /// Fehler-Domains des Systems: deren Texte kommen in der Systemsprache.
    private static let systemDomains: Set<String> = [
        NSCocoaErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain, NSURLErrorDomain, NSMachErrorDomain,
    ]
}
