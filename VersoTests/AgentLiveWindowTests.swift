import XCTest
import SwiftUI
@testable import Verso

/// Kernfunktionen mit echtem Modell in einem Fenster ohne Tastaturfokus. Nach jedem Schritt wartet der
/// Test auf ein Foto (`foto-<n>` → `ok-<n>`). Nur mit VERSO_LIVE_WINDOW=<Ordner>, dazu wie bei der Messung
/// VERSO_BENCH_URL, VERSO_BENCH_MODELS und VERSO_BENCH_MODE.
@MainActor
final class AgentLiveWindowTests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    func testCoreFlow() async throws {
        guard let folder = env["VERSO_LIVE_WINDOW"], let url = env["VERSO_BENCH_URL"], let model = env["VERSO_BENCH_MODELS"] else { throw XCTSkip("VERSO_LIVE_WINDOW nicht gesetzt") }
        let vm = ChatViewModel()
        vm.appLanguage = .german
        vm.autoLabelingEnabled = true
        vm.autoGlossary = false
        vm.modelSettings = [:]
        vm.modesWithoutThinking = env["VERSO_BENCH_NOTHINK"] == nil ? [] : AnswerMode.allCases
        vm.defaultAnswerMode = env["VERSO_BENCH_MODE"].flatMap(AnswerMode.init) ?? .agentic
        var profile = EndpointProfile(name: "Lab", baseURL: url, model: model, params: .init(), isRemote: false, provider: .omlx)
        profile.contextSizeOverride = 32_768
        vm.profiles = [profile]
        vm.activeProfileID = profile.id
        vm.setSearchAndBrowsingEnabled(true)
        vm.syncToolRegistry()
        vm.sessions.insert(ChatSession(title: "Neuer Chat"), at: 0)
        vm.activeSessionId = vm.sessions[0].id

        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 1100, height: 1000), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: env["VERSO_LIVE_DARK"] == nil ? .aqua : .darkAqua)
        window.contentView = NSHostingView(rootView: ChatView(viewModel: vm))
        window.orderFrontRegardless()
        defer { window.close() }

        var number = 0
        func photo(_ name: String) async throws {
            number += 1
            try await Task.sleep(for: .seconds(2.5))
            try "\(window.windowNumber) \(name)".write(toFile: "\(folder)/foto-\(number)", atomically: true, encoding: .utf8)
            let end = Date().addingTimeInterval(20)
            while !FileManager.default.fileExists(atPath: "\(folder)/ok-\(number)"), Date() < end { try await Task.sleep(for: .milliseconds(100)) }
        }
        func settle() async throws {
            let end = Date().addingTimeInterval(300)
            repeat { try await Task.sleep(for: .milliseconds(300)) } while vm.isStreaming && Date() < end
            XCTAssertFalse(vm.isStreaming, "wird nicht fertig")
            XCTAssertNil(vm.activeSession?.messages.last?.errorMessage)
        }
        let steps = Set((env["VERSO_LIVE_STEPS"] ?? "plot,edit,html,web,quiz,ask,csv").split(separator: ",").map(String.init))
        func ask(_ id: String, _ text: String, during: Double? = nil) async throws {
            guard steps.contains(id) else { return }
            vm.sendMessage(text: text)
            if let during { try await Task.sleep(for: .seconds(during)); try await photo(id + "-laeuft") }
            try await settle()
            try await photo(id)
        }
        try await ask("plot", "Zeichne die Michaelis-Menten-Kurve mit Vmax = 100 und Km = 2 und erkläre sie kurz.", during: 4)
        try await ask("edit", "Mach die Linie rot und zeichne bei Km eine gestrichelte Linie ein.")
        try await ask("html", "Baue mir dazu eine interaktive Simulation mit Reglern für Vmax und Km.")
        try await ask("web", "Such im Web, welche Medikamente als kompetitive Hemmer wirken, und nenne drei mit Belegen.")
        if steps.contains("csv") {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("messwerte.csv")
            try AgentBenchTests.csv.write(to: file, atomically: true, encoding: .utf8)
            vm.addDocument(url: file)
            try await Task.sleep(for: .seconds(2))
            try await ask("csv", "Welche Gruppe hat die höhere mittlere Geschwindigkeit? Zeig es auch als Balkendiagramm.")
        }
        if steps.contains("quiz") {
            try await ask("quiz", "Frag mich mit 2 Fragen zur Enzymkinetik ab.")
            for round in 1...2 {
                guard let open = vm.activeSession?.messages.last(where: { $0.quizCard?.isAnswered == false }), let card = open.quizCard else { XCTFail("Karte \(round) fehlt"); break }
                vm.answerQuizCard(messageId: open.id, optionIndex: card.options.isEmpty ? nil : ((card.correctIndex ?? 0) + (round == 1 ? 1 : 0)) % card.options.count, freeText: card.options.isEmpty ? "Weiß ich nicht" : nil)
                try await settle()
                try await photo("quiz-antwort-\(round)")
            }
        }
        if steps.contains("ask") {
            vm.sessions.insert(ChatSession(title: "Neuer Chat"), at: 0)
            vm.activeSessionId = vm.sessions[0].id
            try await ask("ask", "Kannst du mir dazu eine Grafik machen?")
        }
        var text = ""
        for session in vm.sessions { for message in session.messages {
            text += "=== \(message.role) \(message.quizCard?.question ?? "")\n\(message.content)\n"
            for call in message.toolCalls ?? [] { text += "--> \(call.name) \(call.arguments.prefix(300))\n<-- \(call.result?.prefix(300) ?? "nil")\n" }
        } }
        try text.write(toFile: folder + "/verlauf.txt", atomically: true, encoding: .utf8)
    }
}
