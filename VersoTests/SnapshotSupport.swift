import XCTest
import SwiftUI
import AppKit

/// Bildschirmbild einer Ansicht: Der Test öffnet ein Fenster (ohne die App nach vorn zu holen),
/// schreibt dessen Nummer nach `window-id` und wartet, bis `captured` existiert (Aufnahme per
/// `screencapture -l`). Nur mit `TEST_RUNNER_VERSO_SNAPSHOT_DIR`.
@MainActor
enum SnapshotWindow {
    static func show(_ view: some View, size: NSSize, dark: Bool = false, wait: Double = 1.5,
                     whenVisible: () -> Void = {}) async throws {
        guard let dir = ProcessInfo.processInfo.environment["VERSO_SNAPSHOT_DIR"] else {
            throw XCTSkip("VERSO_SNAPSHOT_DIR nicht gesetzt")
        }
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: 60, y: 60), size: size),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        whenVisible()
        try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        try "\(window.windowNumber)".write(toFile: dir + "/window-id", atomically: true, encoding: .utf8)
        let captured = dir + "/captured"
        let deadline = Date().addingTimeInterval(60)
        while !FileManager.default.fileExists(atPath: captured), Date() < deadline {
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: captured))
    }
}
