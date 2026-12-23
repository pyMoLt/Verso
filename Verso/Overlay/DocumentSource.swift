import AppKit

// MARK: - Welches Dokument liegt unter dem Rahmen?

/// Das Dokument, zu dem gefragt wird: Datei oder Adresse, sonst App und Fenstertitel.
nonisolated struct DocumentSource: Codable, Equatable, Hashable, Sendable {
    var appName: String
    var title: String
    /// Dateipfad oder Adresse, wenn die App sie verrät.
    var location: String?
    var bundleID: String?

    /// Kennung zum Wiederfinden des Chats.
    var key: String {
        if let location { return location.split(separator: "#").first.map(String.init) ?? location }
        return (bundleID ?? appName) + "|" + Self.cleanTitle(title)
    }

    var name: String {
        if let location, let url = URL(string: location), url.isFileURL { return url.lastPathComponent }
        let title = Self.cleanTitle(title)
        return title.isEmpty ? appName : title
    }

    /// Fenstertitel ohne Seitenangaben: „Biochemie.pdf – Seite 3 von 20“ → „Biochemie.pdf“.
    static func cleanTitle(_ title: String) -> String {
        var text = title.replacingOccurrences(of: #"\s*[–—\-·|]?\s*\(?\b(?:Seite|Page|Folie|Slide|S\.|p\.)\s*\d+(?:\s*(?:von|of|/)\s*\d+)?\)?"#, with: "", options: [.regularExpression, .caseInsensitive])
        // Zähler am Anfang: „(3) Posteingang“.
        text = text.replacingOccurrences(of: #"^\(\d+\)\s*"#, with: "", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Fenster einer anderen App, um das sich der Rahmen legt.
nonisolated struct TargetWindow: Sendable {
    var pid: pid_t
    /// AppKit-Koordinaten.
    var frame: NSRect
    /// Der Bereich mit dem Inhalt, ohne Werkzeug- und Seitenleiste.
    var content: NSRect
    var source: DocumentSource
}

/// Sucht das vorderste fremde Fenster und liest über die Bedienungshilfen, was darin der Inhalt ist.
nonisolated enum WindowFinder {
    /// Vorderstes Fenster, bei `rect` das vorderste unter dessen Mitte. Fragt die fremde App, deshalb nicht im Hauptthread.
    @concurrent static func front(under rect: NSRect? = nil) async -> TargetWindow? {
        let top = await MainActor.run { NSScreen.screens.first?.frame.maxY ?? 0 }
        func flipped(_ rect: CGRect) -> NSRect { Self.flipped(rect, top: top) }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let own = ProcessInfo.processInfo.processIdentifier
        for info in list {
            guard info[kCGWindowLayer as String] as? Int == 0, let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != own,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary, let box = CGRect(dictionaryRepresentation: bounds),
                  box.width > 200, box.height > 150 else { continue }
            let frame = flipped(box)
            if let rect, !frame.contains(NSPoint(x: rect.midX, y: rect.midY)) { continue }
            let app = NSRunningApplication(processIdentifier: pid)
            // Systemhinweise und Hilfsprogramme ohne Dock-Symbol sind kein Dokument.
            guard app?.activationPolicy == .regular else { continue }
            var source = DocumentSource(appName: app?.localizedName ?? info[kCGWindowOwnerName as String] as? String ?? "", title: info[kCGWindowName as String] as? String ?? "",
                                        location: nil, bundleID: app?.bundleIdentifier)
            var content = withoutTitleBar(frame)
            if let inside = AccessibleWindow(pid: pid, frame: box) {
                source.location = inside.location
                if let title = inside.title, !title.isEmpty { source.title = title }
                if let area = inside.contentArea, area.width > 160, area.height > 120 { content = flipped(area).intersection(frame) }
            }
            return TargetWindow(pid: pid, frame: frame, content: content, source: source)
        }
        return nil
    }

    /// Zwischen den Koordinaten des Fensterservers (oben links) und AppKit (unten links).
    static func flipped(_ rect: CGRect, top: CGFloat) -> NSRect {
        NSRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
    }

    enum ScrollResult: Sendable { case moved, atEnd, impossible }

    /// Scrollt das Fenster von `pid` unter `rect` weiter.
    @concurrent static func scroll(pid: pid_t, frame: NSRect, share: Double) async -> ScrollResult {
        let top = await MainActor.run { NSScreen.screens.first?.frame.maxY ?? 0 }
        guard let window = AccessibleWindow(pid: pid, frame: flipped(frame, top: top)), window.canScroll else { return .impossible }
        return window.scroll(by: share)
    }

    /// Ohne Bedienungshilfen: übliche Höhe von Titel- und Werkzeugleiste weglassen.
    static func withoutTitleBar(_ frame: NSRect) -> NSRect {
        NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: max(120, frame.height - 52))
    }
}

/// Ein fremdes Fenster über die Bedienungshilfen: Dokument, Inhaltsbereich und Rollbalken.
nonisolated struct AccessibleWindow {
    private(set) var title: String?
    private(set) var location: String?
    private(set) var contentArea: CGRect?
    private var scrollBar: AXUIElement?
    private var pageFraction: Double?

    /// `frame` in Koordinaten des Fensterservers. `nil` ohne Berechtigung oder wenn die App nicht antwortet.
    init?(pid: pid_t, frame: CGRect) {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        guard let windows = Self.value(app, kAXWindowsAttribute) as? [AXUIElement],
              let window = windows.min(by: { Self.distance(Self.frame($0), frame) < Self.distance(Self.frame($1), frame) }) else { return nil }
        title = Self.value(window, kAXTitleAttribute) as? String
        location = Self.value(window, kAXDocumentAttribute) as? String
        // Größter Scrollbereich oder die Webseite selbst; Zeit und Tiefe sind begrenzt.
        let end = Date().addingTimeInterval(0.35)
        var best: (element: AXUIElement, area: CGFloat)?, web: AXUIElement?, areas: [CGRect] = []
        func walk(_ element: AXUIElement, _ depth: Int) {
            guard depth < 16, web == nil, Date() < end else { return }
            let role = Self.value(element, kAXRoleAttribute) as? String
            if role == "AXWebArea" { web = element; return }
            if role == kAXScrollAreaRole {
                let box = Self.frame(element), area = box.width * box.height
                areas.append(box)
                if area > (best?.area ?? 0) { best = (element, area) }
            }
            // In Tabellen und Listen (Seitenleisten) steckt kein Dokument.
            if [kAXTableRole, kAXOutlineRole, kAXToolbarRole, kAXMenuBarRole].contains(role) { return }
            for child in Self.value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] { walk(child, depth + 1) }
        }
        walk(window, 0)
        var area = best?.element
        if let web {
            if let url = Self.value(web, "AXURL") { location = (url as? URL)?.absoluteString ?? url as? String ?? location }
            area = Self.value(web, kAXParentAttribute).map { $0 as! AXUIElement } ?? web
        }
        if let area {
            contentArea = Self.withoutSidebars(Self.frame(area), others: areas)
            if let web, let main = Self.mainPart(of: web) { contentArea = Self.narrowed(contentArea!, to: main) }
            if let bar = Self.value(area, kAXVerticalScrollBarAttribute) {
                scrollBar = (bar as! AXUIElement)
                let height = web.map(Self.frame)?.height ?? (Self.value(area, kAXChildrenAttribute) as? [AXUIElement])?.map { Self.frame($0).height }.max() ?? 0
                if height > contentArea!.height * 1.05 { pageFraction = contentArea!.height / (height - contentArea!.height) }
            }
        }
        if location?.hasPrefix("about:") == true || location?.isEmpty == true { location = nil }
    }

    /// Schmale Scrollbereiche am Rand (Miniaturen, Inhaltsverzeichnis) liegen oft über dem Dokument: abziehen.
    static func withoutSidebars(_ content: CGRect, others: [CGRect]) -> CGRect {
        var minX = content.minX, maxX = content.maxX
        for other in others where other != content && other.intersects(content) && other.width < content.width * 0.45 && other.height > content.height * 0.5 {
            if other.minX <= content.minX + 6 { minX = max(minX, other.maxX) } else if other.maxX >= content.maxX - 6 { maxX = min(maxX, other.minX) }
        }
        return maxX - minX > content.width * 0.4 ? CGRect(x: minX, y: content.minY, width: maxX - minX, height: content.height) : content
    }

    /// Hauptbereich einer Webseite (`<main>`), falls sie einen nennt.
    private static func mainPart(of web: AXUIElement) -> CGRect? {
        let end = Date().addingTimeInterval(0.15)
        var level = [web]
        for _ in 0..<6 {
            var next: [AXUIElement] = []
            for element in level {
                guard Date() < end else { return nil }
                if value(element, kAXSubroleAttribute) as? String == "AXLandmarkMain" { return frame(element) }
                next += (value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(40)
            }
            level = next
        }
        return nil
    }

    /// Nur links und rechts: Die Höhe des Hauptbereichs reicht weit über das Fenster hinaus.
    static func narrowed(_ content: CGRect, to main: CGRect) -> CGRect {
        let minX = max(content.minX, main.minX - 16), maxX = min(content.maxX, main.maxX + 16)
        guard maxX - minX > max(320, content.width * 0.3) else { return content }
        return CGRect(x: minX, y: content.minY, width: maxX - minX, height: content.height)
    }

    var canScroll: Bool { scrollBar != nil }

    /// Scrollt um einen Teil der sichtbaren Höhe weiter.
    func scroll(by share: Double) -> WindowFinder.ScrollResult {
        guard let scrollBar, let current = (Self.value(scrollBar, kAXValueAttribute) as? NSNumber)?.doubleValue else { return .impossible }
        guard current < 0.999 else { return .atEnd }
        let target = min(1, current + (pageFraction ?? 0.05) * share)
        return AXUIElementSetAttributeValue(scrollBar, kAXValueAttribute as CFString, NSNumber(value: target)) == .success ? .moved : .impossible
    }

    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func frame(_ element: AXUIElement) -> CGRect {
        var rect = CGRect.zero
        if let value = value(element, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() { AXValueGetValue(value as! AXValue, .cgRect, &rect) }
        return rect
    }

    private static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height)
    }
}
