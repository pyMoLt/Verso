import XCTest
@testable import Verso

/// Fehlermeldungen erscheinen nur in der App-Sprache – keine angehängten Systemtexte.
final class UserFacingErrorTests: XCTestCase {
    func testURLErrorsMapToTranslatedReasons() {
        XCTAssertEqual(UserFacingError.reason(URLError(.cannotConnectToHost)), L("Verbindung abgelehnt"))
        XCTAssertEqual(UserFacingError.reason(URLError(.timedOut)), L("keine Antwort innerhalb der Wartezeit"))
        XCTAssertEqual(UserFacingError.reason(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost)),
                       L("Rechnername nicht gefunden"))
        XCTAssertEqual(UserFacingError.message(URLError(.notConnectedToInternet)), capitalized(L("keine Netzwerkverbindung")) + ".")
    }

    func testAppErrorsKeepTheirTranslatedText() {
        let own = NSError(domain: "Verso.YouTube", code: 1, userInfo: [NSLocalizedDescriptionKey: L("Ungültige YouTube-URL")])
        XCTAssertEqual(UserFacingError.reason(own), L("Ungültige YouTube-URL"))
        XCTAssertEqual(UserFacingError.reason(EndpointManager.EndpointError.invalidURL), L("Ungültige Endpunkt-URL"))
    }

    func testSystemTextsAreNeverPassedThrough() {
        // Systemfehler mit eigenem Text in der Systemsprache: nicht anzeigen, sondern abbilden.
        let system = NSError(domain: NSCocoaErrorDomain, code: NSFileNoSuchFileError,
                             userInfo: [NSLocalizedDescriptionKey: "The file couldn’t be opened because it doesn’t exist."])
        XCTAssertEqual(UserFacingError.reason(system), L("Datei nicht gefunden"))
        let posix = NSError(domain: NSPOSIXErrorDomain, code: 1, userInfo: [NSLocalizedDescriptionKey: "Operation not permitted"])
        XCTAssertEqual(UserFacingError.reason(posix), L("unerwarteter Fehler"))
    }

    func testServerHintsAreTranslated() {
        XCTAssertEqual(UserFacingError.serverHint(code: 400, serverMessage: "This model's maximum context length is 32768 tokens"),
                       L("Der Chat ist zu lang für das Kontextfenster des Modells. Fasse ihn zusammen oder starte einen neuen Chat."))
        XCTAssertEqual(UserFacingError.serverHint(code: 401, serverMessage: nil), L("API-Key fehlt oder wurde abgelehnt."))
        XCTAssertTrue(UserFacingError.serverHint(code: 507, serverMessage: "Model does not fit under the dynamic memory ceiling").contains(L("Dem Server fehlt Arbeitsspeicher für dieses Modell. Schließe andere Modelle oder Programme oder nimm ein kleineres Modell.")))
        // Echte Meldung von oMLX, wenn für die Anfrage kein Speicher mehr frei ist (kam als 400).
        let guardMessage = "oMLX prefill memory guard rejected this prompt: Prefill would require ~21.57 GB peak but the prefill limit is 21.47 GB. Close other apps to free RAM or reduce context."
        XCTAssertTrue(UserFacingError.serverHint(code: 400, serverMessage: guardMessage).hasPrefix(L("Dem Server fehlt Arbeitsspeicher für dieses Modell. Schließe andere Modelle oder Programme oder nimm ein kleineres Modell.")))
        XCTAssertTrue(UserFacingError.reason(EndpointManager.EndpointError.httpError(400, message: guardMessage)).hasPrefix(L("HTTP-Fehler \(400)")))
        XCTAssertFalse(UserFacingError.reason(EndpointManager.EndpointError.httpError(401, message: nil)).hasSuffix("."))
        XCTAssertEqual(UserFacingError.serverHint(code: 503, serverMessage: "boom"), L("Der Server hat einen internen Fehler gemeldet."))
    }

    func testUnreachableEndpointMessageHasNoSystemText() async {
        // Port 9 (discard) ist auf dem Mac geschlossen → Verbindung sofort abgelehnt.
        let profile = EndpointProfile(name: "Test", baseURL: "http://127.0.0.1:9", model: "x")
        let diagnosis = await EndpointDiagnostics.diagnose(profile)
        XCTAssertEqual(diagnosis.status, .unreachable)
        XCTAssertEqual(diagnosis.message, L("Nicht erreichbar (\(L("Verbindung abgelehnt"))). Läuft der Server auf diesem Mac?"))
    }

    private func capitalized(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}
