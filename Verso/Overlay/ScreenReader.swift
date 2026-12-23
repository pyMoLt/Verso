import AppKit
import ScreenCaptureKit

// MARK: - Bild des Rahmens

/// Nimmt einen Bereich des Bildschirms auf, ohne Versos eigene Fenster. Nur auf Anforderung, nie laufend.
@MainActor
final class ScreenReader {
    enum Failure: LocalizedError {
        case notAllowed, noDisplay
        var errorDescription: String? {
            switch self {
            case .notAllowed: L("Verso darf den Bildschirm nicht aufnehmen. Erlaube es unter Systemeinstellungen → Datenschutz & Sicherheit → Bildschirmaufnahme.")
            case .noDisplay: L("Der Rahmen liegt auf keinem Bildschirm.")
            }
        }
    }

    /// Fragt einmal je Start nach der Bildschirmaufnahme (macOS zeigt seine eigene Rückfrage).
    static func requestAccessOnce() {
        guard !didRequest, !AppStorageLocation.isRunningUnitTests, !CGPreflightScreenCaptureAccess() else { return }
        didRequest = true
        CGRequestScreenCaptureAccess()
    }
    private static var didRequest = false

    private var filter: (display: CGDirectDisplayID, value: SCContentFilter)?

    /// `rect` in AppKit-Koordinaten (Ursprung unten links am Hauptbildschirm). `scale` 1 = ein Pixel je Punkt.
    func capture(_ rect: NSRect, scale: CGFloat? = nil) async throws -> CGImage {
        guard CGPreflightScreenCaptureAccess() else { throw Failure.notAllowed }
        guard let screen = Self.screen(for: rect), let id = screen.displayID else { throw Failure.noDisplay }
        let source = Self.sourceRect(rect, on: screen.frame)
        let configuration = SCStreamConfiguration()
        let factor = scale ?? screen.backingScaleFactor
        configuration.sourceRect = source
        configuration.width = max(1, Int(source.width * factor))
        configuration.height = max(1, Int(source.height * factor))
        configuration.showsCursor = false
        let filter = try await filter(for: id)
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    private func filter(for id: CGDirectDisplayID) async throws -> SCContentFilter {
        if let filter, filter.display == id { return filter.value }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw Failure.noDisplay }
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let value = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        filter = (id, value)
        return value
    }

    /// Ausschnitt im Bild eines Bildschirms (Ursprung dort oben links), nur der sichtbare Teil.
    nonisolated static func sourceRect(_ rect: NSRect, on screen: NSRect) -> CGRect {
        let area = rect.intersection(screen)
        return area.isNull ? .zero : CGRect(x: area.minX - screen.minX, y: screen.maxY - area.maxY, width: area.width, height: area.height)
    }

    /// Bildschirme können wechseln.
    func reset() { filter = nil }

    /// Der Bildschirm, auf dem der größte Teil liegt.
    static func screen(for rect: NSRect) -> NSScreen? {
        NSScreen.screens.max { area($0, rect) < area($1, rect) }
    }

    private static func area(_ screen: NSScreen, _ rect: NSRect) -> CGFloat {
        let shared = screen.frame.intersection(rect)
        return shared.isNull ? 0 : shared.width * shared.height
    }

    /// Kleiner Abdruck, um Änderungen (Umblättern, Autoscroll) zu bemerken.
    static func fingerprint(_ image: CGImage) -> [UInt8] {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            context?.interpolationQuality = .medium
            context?.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return pixels
    }

    static func differs(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return true }
        // Ein blinkender Cursor ändert höchstens ein, zwei Felder.
        return zip(a, b).filter { abs(Int($0) - Int($1)) > 6 }.count > a.count / 100
    }

    /// Geschützte Inhalte kommen einfarbig schwarz an.
    static func isBlack(_ image: CGImage) -> Bool { fingerprint(image).allSatisfy { $0 < 4 } }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }
}
