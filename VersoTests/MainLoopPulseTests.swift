import AppKit
import XCTest
@testable import Verso

/// Lebenszeichen des Haupt-Threads: Ein offenes Menü zählt als lebendig, eine echte Blockade nicht.
final class MainLoopPulseTests: XCTestCase {
    private final class Result: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Bool?
        var answered: Bool? { lock.withLock { value } }
        func set(_ value: Bool) { lock.withLock { self.value = value } }
    }

    /// Während ein Menü offen ist, läuft der Haupt-RunLoop nur im Modus `eventTracking`.
    @MainActor func testAnswersWhileMenuIsOpen() {
        let result = Result()
        Thread.detachNewThread { result.set(MainLoopPulse.answers(within: 2)) }
        let end = Date().addingTimeInterval(3)
        while result.answered == nil, Date() < end {
            RunLoop.main.run(mode: .eventTracking, before: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(result.answered, true)
    }

    @MainActor func testReportsBlockedMainThread() {
        let result = Result()
        Thread.detachNewThread { result.set(MainLoopPulse.answers(within: 0.3)) }
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertEqual(result.answered, false)
    }
}
