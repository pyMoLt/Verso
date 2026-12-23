import XCTest
import SwiftUI
import AppKit
@testable import Verso

/// Vektor-Symbol `VersoBrandIcon` (Seitenleiste, Avatar, Assistent).
/// Mit `TEST_RUNNER_VERSO_ICON_OUT=<Ordner>` landen die Bilder dort zum Ansehen.
@MainActor
final class BrandIconTests: XCTestCase {
    func testBrandIconDrawsCardsOnGradient() throws {
        for size in [20.0, 30.0, 256.0] {
            let renderer = ImageRenderer(content: VersoBrandIcon(size: size).padding(size * 0.2))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage)
            let bitmap = NSBitmapImageRep(cgImage: image)
            let inset = size * 0.2 * 2
            // Ecke oben links: Verlauf (violett); Mitte des Papier-Kärtchens: hell.
            let corner = try XCTUnwrap(bitmap.colorAt(x: Int(inset + size * 0.08), y: Int(inset + size * 0.08)))
            XCTAssertGreaterThan(corner.blueComponent, corner.greenComponent + 0.2, "Hintergrund violett (\(size))")
            let paper = try XCTUnwrap(bitmap.colorAt(x: Int(inset + size * 2 * 0.60), y: Int(inset + size * 2 * 0.30)))
            XCTAssertGreaterThan(paper.greenComponent, 0.75, "Papier-Kärtchen hell (\(size))")
            if let out = ProcessInfo.processInfo.environment["VERSO_ICON_OUT"] {
                try bitmap.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: out).appendingPathComponent("brand-\(Int(size)).png"))
            }
        }
    }
}
