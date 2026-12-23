import XCTest
@testable import Verso

/// Misst mit echter Stimme und ohne Ton, wie schnell das Vorlesen in den drei Startarten beginnt
/// (`VERSO_READALOUD_LIVE=1`, `VERSO_SPEECH_MODELS=<Ordner>`).
@MainActor
final class ReadAloudStartLiveTests: XCTestCase {
    private let text = """
    Die Glykolyse baut Glucose im Zytosol in zehn Schritten zu zwei Molekülen Pyruvat ab, wobei netto zwei Moleküle ATP und zwei Moleküle NADH entstehen. \
    Sie braucht keinen Sauerstoff. Zuerst investiert die Zelle Energie: Zwei Moleküle ATP übertragen ihre Phosphatgruppen auf den Zucker. \
    Danach zerfällt er in zwei Teile mit je drei Kohlenstoffatomen. In der zweiten Hälfte gewinnt die Zelle Energie zurück. \
    Das Enzym Phosphofructokinase bestimmt das Tempo. Hohe ATP-Spiegel hemmen es, AMP aktiviert es. \
    Bei Sauerstoffmangel wandelt die Zelle Pyruvat in Laktat um. So steht wieder NAD bereit. Mit Sauerstoff geht Pyruvat in die Mitochondrien.
    """

    func testStartModes() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["VERSO_READALOUD_LIVE"] != nil else { throw XCTSkip("VERSO_READALOUD_LIVE nicht gesetzt") }
        let controller = ReadAloudController.shared
        controller.isMuted = true
        defer { controller.stop(); controller.isMuted = false }
        var lines: [String] = [], times: [ReadAloudStart: Double] = [:]
        // Erst einmal warm laufen lassen: Das Laden des Modells zählt extra.
        for (name, mode, segment) in [("kalt, sofort", ReadAloudStart.instant, 0), ("sofort", .instant, 0), ("mit Vorlauf", .buffered, 0),
                                      ("ganz", .complete, 0), ("sofort ab Satz 6", .instant, 6)] {
            controller.settings.start = mode
            controller.appLanguage = .de
            let session = UUID(), start = Date()
            controller.start(messageId: UUID(), sessionId: session, markdown: text, segment: segment)
            var stalls = 0, began: Double?, previous = controller.state
            while Date().timeIntervalSince(start) < 40 {
                try await Task.sleep(for: .milliseconds(5))
                if controller.state == .playing, began == nil { began = Date().timeIntervalSince(start); if segment == 0 { XCTAssertEqual(controller.currentSegment, 0) } }
                if began != nil, previous == .playing, controller.state == .preparing { stalls += 1 }
                previous = controller.state
                if let began, Date().timeIntervalSince(start) > began + 6 { break }
            }
            let first = try XCTUnwrap(began, "\(name): \(controller.errorMessage ?? "kein Ton nach 40 s")")
            if name != "kalt, sofort" { times[mode] = min(times[mode] ?? .infinity, first) }
            lines.append(String(format: "%@: Ton nach %.2f s, Pausen %d, Sätze %d", name, first, stalls, controller.segments.count))
            controller.stop()
        }
        print("START " + lines.joined(separator: "\nSTART "))
        if let out = env["VERSO_SPEECH_OUT"] { try lines.joined(separator: "\n").write(toFile: out + "/start.txt", atomically: true, encoding: .utf8) }
        XCTAssertLessThan(times[.instant]!, times[.complete]!)
    }
}
