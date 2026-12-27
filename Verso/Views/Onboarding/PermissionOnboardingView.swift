import SwiftUI
import AppKit
import UserNotifications
import AVFoundation
import ApplicationServices
import CoreGraphics

// MARK: - Berechtigungs-Assistent (erster App-Start)
//
// Zeigt beim allerersten Start ein kleines Fenster mit allen Berechtigungen, die Verso
// braucht – mit Live-Status und direktem Anforderungs-Button. Bewusst NUR die zwei
// Berechtigungen, die die App tatsächlich verwendet (Bedienungshilfen für „Auswahl erklären“,
// Bildschirmaufnahme für Screenshots): Kein Anfordern von Rechten, die nicht gebraucht
// werden (z.B. Input Monitoring – die App liest keine Tastatur, die globalen Hotkeys laufen
// über Carbon ohne diese Berechtigung).

// MARK: - Berechtigungs-Definitionen

struct AppPermission: Identifiable {
    let id: String
    let title: String
    let featureDescription: String
    let icon: String
    let isGranted: () -> Bool
    /// Gilt erst, wenn die App neu geöffnet ist.
    var needsRestart = false
    /// Fordert die Berechtigung an: öffnet den nativen System-Dialog bzw. die passende
    /// Systemeinstellung mit vorbereiteter App-Auswahl.
    let request: () -> Void
}

enum AppPermissions {
    // Berechnet statt gespeichert: Die Sprache kann sich in der Einrichtung ändern.
    static var accessibility: AppPermission { AppPermission(
        id: "accessibility",
        title: L("Bedienungshilfen"),
        featureDescription: L("Für „Auswahl erklären“ (⌘⌥E): liest die markierte Textauswahl aus beliebigen anderen Apps. Im Overlay erkennt Verso damit Datei und Textbereich. Greift sofort nach Erteilung."),
        icon: "text.magnifyingglass",
        isGranted: { AXIsProcessTrusted() },
        request: {
            // Trägt Verso in die Liste ein. Die Rückfrage dazu liegt oft hinter anderen Fenstern oder kommt gar
            // nicht mehr – deshalb immer auch die Einstellung öffnen, sonst wirkt der Knopf tot.
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(options) { openSystemSettings("com.apple.preference.security?Privacy_Accessibility") }
        }) }

    static var screenRecording: AppPermission { AppPermission(
        id: "screenRecording",
        title: L("Bildschirmaufnahme"),
        featureDescription: L("Für Screenshots und das Overlay (Text im Rahmen erkennen). Greift erst, wenn du Verso neu öffnest."),
        icon: "camera.viewfinder",
        isGranted: { CGPreflightScreenCaptureAccess() },
        needsRestart: true,
        request: {
            // macOS fragt nur beim allerersten Mal; danach hilft nur die Einstellung selbst.
            if !CGRequestScreenCaptureAccess() { openSystemSettings("com.apple.preference.security?Privacy_ScreenCapture") }
        }) }

    /// Nur mit Diktat.
    static var microphone: AppPermission { AppPermission(
        id: "microphone",
        title: L("Mikrofon"),
        featureDescription: L("Für das Diktat im Eingabefeld. Die Aufnahme bleibt auf diesem Mac."),
        icon: "mic",
        isGranted: { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized },
        request: {
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                Task { _ = await AVCaptureDevice.requestAccess(for: .audio) }
            } else {
                openSystemSettings("com.apple.preference.security?Privacy_Microphone")
            }
        }) }

    /// Nur mit Lernerinnerung. macOS meldet den Stand asynchron, daher der Zwischenspeicher.
    static var notifications: AppPermission { AppPermission(
        id: "notifications",
        title: L("Mitteilungen"),
        featureDescription: L("Für die Lernerinnerung zur gewählten Uhrzeit."),
        icon: "bell",
        isGranted: {
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                let granted = settings.authorizationStatus == .authorized
                Task { @MainActor in notificationsGranted = granted }
            }
            return notificationsGranted
        },
        request: {
            LearningReminder.requestAuthorization { granted in
                if !granted { openSystemSettings("com.apple.Notifications-Settings.extension") }
            }
        }) }
    private static var notificationsGranted = false

    private static func openSystemSettings(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:\(pane)") else { return }
        StepAside.begin()
        NSWorkspace.shared.open(url)
    }

    static var all: [AppPermission] { [screenRecording, accessibility] }

    static var allGranted: Bool { all.allSatisfy { $0.isGranted() } }
}

// MARK: - PermissionOnboardingView

struct PermissionOnboardingView: View {
    /// `true` = Nutzer hat mit „Fertig“ bestätigt (Fenster erscheint beim nächsten Start
    /// nicht mehr). `false` = „Später“ – Fenster kommt beim nächsten Start erneut.
    var onClose: (_ completed: Bool) -> Void

    @AppStorage("hasCompletedPermissionOnboarding") private var completed: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            // Kopf
            VStack(spacing: DS.Space.s) {
                VersoBrandIcon(size: 52)
                    .shadow(color: DS.Accent.indigo.opacity(0.24), radius: 12, y: 4)
                Text(L("Berechtigungen einrichten"))
                    .uiFont(.title2, weight: .semibold, design: .rounded)
                Text(L("Beide sind freiwillig und jederzeit unter Einstellungen → Erweitert & Daten → Berechtigungen zu finden."))
                    .uiFont(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, DS.Space.m)
            }
            .padding(.top, DS.Space.xl)
            .padding(.bottom, DS.Space.l)

            // Berechtigungen – Status im Sekundentakt live neu geprüft, damit das
            // Erteilen in den Systemeinstellungen sofort sichtbar wird.
            TimelineView(.periodic(from: .now, by: 1.0)) { _ in
                VStack(spacing: DS.Space.m) {
                    ForEach(AppPermissions.all) { permission in
                        PermissionRow(permission: permission)
                    }
                }
                .padding(.vertical, DS.Space.m)
                .padding(.horizontal, DS.Space.l)
            }

            // Fuß
            VStack(spacing: DS.Space.s) {
                HStack(spacing: DS.Space.s) {
                    if !AppPermissions.allGranted {
                        Button(L("Später nachholen")) {
                            onClose(false)
                        }
                        .buttonStyle(SoftActionButtonStyle())
                    }

                    Button(L("Fertig")) {
                        completed = true
                        onClose(true)
                    }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.indigo, prominent: true))
                }
            }
            .padding(.vertical, DS.Space.l)
        }
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .background(DS.Surface.canvas)
    }
}

// MARK: - PermissionRow

struct PermissionRow: View {
    let permission: AppPermission
    @State private var didRequest = false

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            Image(systemName: permission.icon)
                .uiFont(size: 17, weight: .medium)
                .foregroundStyle(DS.Ink.accent.gradient)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                FlowRow(spacing: DS.Space.s) {
                    Text(permission.title)
                        .uiFont(.headline, design: .rounded)
                        .fixedSize()
                    statusBadge
                }
                Text(permission.featureDescription)
                    .uiFont(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: DS.Space.s)

            if permission.isGranted() {
                Label(L("Erteilt"), systemImage: "checkmark.circle.fill")
                    .uiFont(.caption, weight: .medium)
                    .foregroundStyle(.green)
                    .padding(.vertical, DS.Space.xs)
            } else {
                VStack(alignment: .trailing, spacing: 6) {
                    Button(L("Berechtigen …")) {
                        permission.request()
                        didRequest = true
                    }
                    .buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: !didRequest))
                    // Die Bildschirmaufnahme gilt erst nach einem Neustart der App.
                    if didRequest, permission.needsRestart {
                        Button(L("Verso neu öffnen")) { AppRelaunch.run() }.buttonStyle(SoftActionButtonStyle(tint: DS.Ink.accent, prominent: true))
                    }
                }
                .fixedSize()
            }
        }
        .padding(DS.Space.m)
        .background(RoundedRectangle(cornerRadius: DS.Radius.medium).fill(DS.Surface.chip))
    }

    private var statusBadge: some View {
        Group {
            if permission.isGranted() {
                EmptyView()
            } else {
                Text(L("Ausstehend"))
                    .uiFont(.caption2, weight: .medium)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, DS.Space.xs)
                    .padding(.vertical, DS.Space.xxs)
                    .background(Capsule().fill(Color.orange.opacity(0.12)))
            }
        }
    }
}

// MARK: - Zentraler Ort in den Einstellungen

/// Einstellungen → Erweitert → Berechtigungen: alles, was Verso von macOS braucht, mit aktuellem Stand.
struct PermissionsSection: View {
    @ObservedObject var viewModel: ChatViewModel

    private var permissions: [AppPermission] {
        AppPermissions.all + (viewModel.transcriptionEnabled ? [AppPermissions.microphone] : []) + (viewModel.reminderEnabled ? [AppPermissions.notifications] : [])
    }

    var body: some View {
        settingsSection(icon: "lock.shield.fill", title: L("Berechtigungen"), tint: DS.Accent.emerald, trailing: {
            Button(L("Assistent öffnen")) { NotificationCenter.default.post(name: .showPermissionOnboarding, object: nil) }
                .buttonStyle(SoftActionButtonStyle(tint: DS.Accent.emerald))
        }) {
            // Der Stand ändert sich in den Systemeinstellungen: nachsehen, solange etwas fehlt.
            TimelineView(.periodic(from: .now, by: permissions.allSatisfy { $0.isGranted() } ? 60 : 1.5)) { _ in
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    ForEach(permissions) { PermissionRow(permission: $0) }
                    if !permissions.allSatisfy({ $0.isGranted() }) {
                        Text(L("Steht Verso in den Systemeinstellungen auf „ein“ und hier trotzdem „Ausstehend“? Dann gehört der Eintrag zu einer älteren Fassung: Verso dort mit „−“ entfernen, neu erlauben und neu öffnen."))
                            .uiFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

/// Beendet Verso und öffnet es wieder.
enum AppRelaunch {
    static func run() {
        let script = "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; open \"$0\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, Bundle.main.bundlePath]
        try? process.run()
        NSApp.terminate(nil)
    }
}

/// Verso liegt mit „Im Vordergrund“ über allem und verdeckte so die Systemeinstellungen, die es selbst öffnet.
/// Bis man zurückkommt oder zu einer anderen App geht, liegen seine Fenster deshalb auf der normalen Ebene.
enum StepAside {
    private static var lowered: [(window: NSWindow, level: NSWindow.Level)] = []
    private static var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    static let settingsApp = "com.apple.systempreferences"
    /// Bis die Systemeinstellungen offen sind, kann Verso selbst noch einmal nach vorn kommen; das zählt nicht als Rückkehr.
    static var grace = 1.5
    private static var begun = Date.distantPast
    private static var isBack: Bool { Date().timeIntervalSince(begun) > grace }

    static func begin(_ windows: [NSWindow]? = nil) {
        end()
        lowered = (windows ?? NSApp.windows.filter(\.isVisible)).filter { $0.level == .floating }.map { ($0, $0.level) }
        guard !lowered.isEmpty else { return }
        begun = Date()
        for entry in lowered { entry.window.level = .normal }
        let workspace = NSWorkspace.shared.notificationCenter
        observers = [
            (workspace, workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let isSettings = app?.bundleIdentifier == settingsApp
                MainActor.assumeIsolated { if !isSettings, isBack { end() } }
            }),
            (.default, NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { if isBack { end() } }
            })
        ]
    }

    static func end() {
        for entry in lowered { entry.window.level = entry.level }
        lowered = []
        for entry in observers { entry.center.removeObserver(entry.token) }
        observers = []
    }
}
