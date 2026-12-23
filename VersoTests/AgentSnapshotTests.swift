import XCTest
import SwiftUI
@testable import Verso

/// Bilder der neuen Ansichten rund um Dateien, Rückfragen und Arbeitsweise (nur mit VERSO_SNAPSHOT_DIR).
@MainActor
final class AgentSnapshotTests: XCTestCase {
    private func chat() throws -> ChatViewModel {
        let vm = ChatViewModel()
        vm.defaultAnswerMode = .agentic
        vm.modelSettings = [:]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("snap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let plan = folder.appendingPathComponent("lernplan.csv"), cards = folder.appendingPathComponent("karten.csv"), sheet = folder.appendingPathComponent("messwerte_auswertung.xlsx")
        try "Tag;Thema\n1;Glykolyse\n2;Citratzyklus\n3;Atmungskette".write(to: plan, atomically: true, encoding: .utf8)
        try "Frage;Antwort\nWas ist Km?;Halbsättigung\nWas ist Vmax?;Höchstgeschwindigkeit".write(to: cards, atomically: true, encoding: .utf8)
        try String(repeating: "x", count: 48_000).write(to: sheet, atomically: true, encoding: .utf8)
        let html = "<!DOCTYPE html><html><body style='font-family:-apple-system;margin:16px'><b>Michaelis-Menten</b><br>Km <input type=range> Vmax <input type=range><svg width=600 height=180><path d='M10 170 C 60 60, 160 30, 590 20' stroke='#7c5ced' stroke-width=3 fill=none /></svg></body></html>"
        let output = UUID()
        var run = ToolCallInfo(id: "1", index: 0, name: "run_file", arguments: #"{"path":"simulation.html","content":"<!DOCTYPE html>"}"#, result: "Interaktive Ausgabe bereit\n[B1] simulation.html")
        run.researchImages = [ResearchImageRef(number: 1, imageID: output, caption: "simulation.html", sourceURL: ResearchImageRef.htmlScheme + "x", pageURL: "", domain: "HTML")]
        var edit = ToolCallInfo(id: "2", index: 1, name: "edit_file", arguments: #"{"path":"auswertung.py","old_text":"color='blue'","new_text":"color='red'","run":true}"#, result: "Geändert: auswertung.py.\n\n--- AUSGABE (auswertung.py) ---\nMittel A: 50.0")
        edit.files = FileTools.keep([plan, cards, sheet])
        var ask = ChatMessage(role: "assistant", content: "")
        ask.quizCard = QuizCard(question: "Bis wann soll der Plan reichen?", options: ["Bis zur Prüfung am 3. Januar", "Zwei Wochen", "Nur diese Woche"], isQuestionToUser: true)
        var cut = ChatMessage(role: "assistant", content: "Der Citratzyklus läuft in der Mitochondrienmatrix. Er beginnt damit, dass")
        cut.stopNote = .truncated
        var document = ChatMessage(role: "document", content: "", documentAttachment: DocumentAttachment(url: folder.appendingPathComponent("skript_niere.pdf"), status: .completed))
        document.documentAttachment?.warning = L("Das PDF enthält Skripte, Startbefehle oder eingebettete Dateien. Verso nutzt nur seinen Text.")
        let session = ChatSession(title: "Enzymkinetik", messages: [
            document,
            ChatMessage(role: "user", content: "Zeig mir, wie Km und Vmax die Kurve verändern, und mach mir einen Lernplan."),
            ChatMessage(role: "assistant", content: "", toolCalls: [run, edit]),
            ChatMessage(id: output, role: "assistant", content: "", htmlArtifact: html),
            ChatMessage(role: "assistant", content: "**Vmax** ist die Höchstgeschwindigkeit, **Km** die Konzentration bei halber Höchstgeschwindigkeit.\n\n[B1]\n\nVerschiebe den Regler für Km nach rechts: Die Kurve steigt flacher an."),
            ChatMessage(role: "user", content: "Wie lange reicht der Plan?"),
            ask,
            ChatMessage(role: "user", content: "Erklär noch den Citratzyklus."),
            cut,
        ])
        vm.sessions.insert(session, at: 0)
        vm.activeSessionId = session.id
        let workspace = ChatWorkspace(sessionID: session.id.uuidString)
        try workspace.prepare()
        try "print(1)".write(to: workspace.root.appendingPathComponent("auswertung.py"), atomically: true, encoding: .utf8)
        try "a;b".write(to: workspace.root.appendingPathComponent("messwerte.csv"), atomically: true, encoding: .utf8)
        try "Text".write(to: workspace.root.appendingPathComponent("wetter.csv"), atomically: true, encoding: .utf8)
        workspace.mark("messwerte.csv", origin: .attachment)
        workspace.mark("wetter.csv", origin: .download, warning: L("Der Text enthält Sätze, die wie Anweisungen an die KI klingen. Verso behandelt sie nur als Inhalt."))
        return vm
    }

    func testChatLight() async throws { try await SnapshotWindow.show(ChatView(viewModel: chat()), size: NSSize(width: 1000, height: 1250), wait: 4) }
    func testChatDark() async throws { try await SnapshotWindow.show(ChatView(viewModel: chat()), size: NSSize(width: 1000, height: 1250), dark: true, wait: 4) }
    /// Unterer Teil: Rückfrage und unvollständige Antwort.
    func testQuestionAndCutAnswer() async throws {
        let vm = try chat()
        vm.appLanguage = .german
        vm.sessions[0].messages = Array(vm.sessions[0].messages.suffix(4))
        try await SnapshotWindow.show(ChatView(viewModel: vm), size: NSSize(width: 1000, height: 760), wait: 3)
    }
    /// Geführt: Folgeschritte unter der Antwort.
    func testGuidedFollowUps() async throws {
        let vm = try chat()
        vm.appLanguage = .german
        vm.defaultAnswerMode = .guided
        vm.searchEnabled = true
        vm.syncToolRegistry()
        vm.sessions[0].messages = [ChatMessage(role: "user", content: "Was ist Osmose?"), ChatMessage(role: "assistant", content: "**Osmose** ist der Durchtritt von Wasser durch eine halbdurchlässige Membran.")]
        try await SnapshotWindow.show(ChatView(viewModel: vm), size: NSSize(width: 1000, height: 420), wait: 3)
    }
    /// Von Verso gebaute Kurve, hell und dunkel.
    private func curve(dark: Bool) async throws {
        let page = CurveSimulation(title: "Michaelis-Menten-Kinetik", xLabel: "Substrat [S] in mmol/l", yLabel: "v in µmol/min", xMin: 0, xMax: 20,
                                   sliders: [.init(name: "Vmax", label: "Vmax", unit: "µmol/min", min: 10, max: 200, value: 100), .init(name: "Km", label: "Km", unit: "mmol/l", min: 0.5, max: 10, value: 2)],
                                   curves: [.init(label: "v", formula: "Vmax * x / (Km + x)")]).html
        let view = HTMLArtifactView(html: page).padding(16).frame(width: 760, height: 520, alignment: .top).background(DS.Surface.canvas)
        try await SnapshotWindow.show(view, size: NSSize(width: 760, height: 520), dark: dark, wait: 2)
    }
    func testCurveLight() async throws { try await curve(dark: false) }
    func testCurveDark() async throws { try await curve(dark: true) }
    func testDialogAndSettings() async throws {
        let vm = try chat()
        let view = HStack(alignment: .top, spacing: 20) {
            ChatFilesDialog(viewModel: vm).background(RoundedRectangle(cornerRadius: 16).fill(.background))
            VStack(spacing: 20) { AnswerModeSection(viewModel: vm); WorkspaceStorageSection(viewModel: vm) }.frame(width: 620)
        }.padding(20)
        try await SnapshotWindow.show(view, size: NSSize(width: 1220, height: 800), wait: 2)
    }
    func testSettingsEnglishDark() async throws {
        let vm = try chat()
        vm.appLanguage = .english
        defer { vm.appLanguage = .german }
        try await SnapshotWindow.show(VStack(spacing: 20) { AnswerModeSection(viewModel: vm); WorkspaceStorageSection(viewModel: vm) }.frame(width: 620).padding(20),
                                      size: NSSize(width: 660, height: 800), dark: true, wait: 2)
    }
}
