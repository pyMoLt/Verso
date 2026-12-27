import Foundation
import Combine
import SwiftUI

struct SlashCommand: Identifiable {
    let id: String
    let aliases: [String]
    let description: String
    let paramHint: String?
    let action: (String) -> Void
}

/// Registry der Slash-Befehle. Jede ChatViewModel-Instanz hält ihre eigene (siehe
/// `ChatViewModel.slashCommandRegistry`), weil die Befehle `weak self` der Instanz erfassen.
class SlashCommandRegistry {
    var commands: [SlashCommand] = []
    /// Lernbefehle: Die schlichte Oberfläche schlägt sie nicht vor (getippt funktionieren sie weiter).
    static let learning: Set<String> = ["quiz", "lernplan", "fall"]

    init() {
        // Die Registrierung der konkreten Befehle erfolgt durch das ChatViewModel,
        // da viele Befehle den App-State brauchen.
    }
    
    func matching(prefix: String) -> [SlashCommand] {
        let cleanPrefix = prefix.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        // Entfernt führenden Slash falls vorhanden, um die Suche zu vereinfachen
        let search = cleanPrefix.hasPrefix("/") ? String(cleanPrefix.dropFirst()) : cleanPrefix
        
        guard !search.isEmpty else { return commands }
        
        return commands.filter { cmd in
            cmd.id.lowercased().hasPrefix(search) ||
            cmd.aliases.contains(where: { $0.lowercased().hasPrefix(search) })
        }
    }
    
    func register(command: SlashCommand) {
        commands.append(command)
    }
}
