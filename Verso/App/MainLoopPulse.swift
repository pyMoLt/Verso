import Foundation

/// Fragt den Haupt-RunLoop nach einem Lebenszeichen.
///
/// Die Anfrage läuft in den `commonModes`. Dazu gehören unter AppKit auch die Modi für offene Menüs,
/// Scrollen, Größenänderung und modale Dialoge: Ein offenes Menü antwortet also sofort.
/// `DispatchQueue.main` ruht dort dagegen, und ein geöffnetes Menü sähe aus wie eine blockierte App.
nonisolated enum MainLoopPulse {
    /// `false`: Der Haupt-Thread hat innerhalb von `timeout` nichts abgearbeitet. Nicht vom Haupt-Thread aufrufen.
    static func answers(within timeout: TimeInterval) -> Bool {
        let tick = DispatchSemaphore(value: 0)
        let loop = CFRunLoopGetMain()
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { tick.signal() }
        CFRunLoopWakeUp(loop)
        return tick.wait(timeout: .now() + timeout) == .success
    }
}
