import Foundation

// MARK: - Lernzettel je Thema
//
// Markdown aus Lernplan, Glossar, Karten und den Antworten der Chats. Export als PDF oder
// Markdown über den vorhandenen `StudySheetExporter`.

enum TopicStudySheet {
    struct ChatPart {
        var title: String
        var answers: [String]
    }

    static func markdown(topicName: String, examDate: Date?, plan: StudyPlan?, glossary: [GlossaryEntry],
                         cards: [Flashcard], chats: [ChatPart], now: Date = Date()) -> String {
        var parts: [String] = ["# " + L("Lernzettel: \(topicName)")]
        var meta = L("Stand: \(now.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: Loc.locale)))")
        if let examDate { meta += " · " + L("Prüfung: \(examDate.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: Loc.locale)))") }
        parts.append("_\(meta)_")

        if let plan, !plan.steps.isEmpty {
            let lines = plan.steps.map { step in
                let due = step.dueDate.map { " (\($0.formatted(.dateTime.day().month(.abbreviated).locale(Loc.locale))))" } ?? ""
                let detail = step.detail.isEmpty ? "" : " – \(step.detail)"
                return "- [\(step.isDone ? "x" : " ")] **\(step.title)**\(due)\(detail)"
            }
            parts.append("## " + L("Lernplan") + "\n\n" + lines.joined(separator: "\n"))
        }
        if !glossary.isEmpty {
            let lines = glossary.map { "- **\($0.term)**: \($0.definition)" }
            parts.append("## " + L("Glossar") + "\n\n" + lines.joined(separator: "\n"))
        }
        let active = cards.filter { !$0.suspended }
        if !active.isEmpty {
            let lines = active.map { card -> String in
                if card.kind == .cloze { return "- \(Cloze.answer(card.front))" + (card.back.isEmpty ? "" : " – \(card.back)") }
                return "- **\(oneLine(card.front))** → \(oneLine(card.back))"
            }
            parts.append("## " + L("Karten") + "\n\n" + lines.joined(separator: "\n"))
        }
        let filled = chats.filter { !$0.answers.isEmpty }
        if !filled.isEmpty {
            let sections = filled.map { chat in
                "### \(chat.title)\n\n" + chat.answers.joined(separator: "\n\n")
            }
            parts.append("## " + L("Aus den Chats") + "\n\n" + sections.joined(separator: "\n\n"))
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    /// Längere Antworten werden gekürzt, damit der Zettel ein Zettel bleibt.
    static func trimmedAnswer(_ text: String, limit: Int = 1_500) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        let cut = trimmed.prefix(limit)
        let end = cut.lastIndex(of: "\n").map { cut[..<$0] } ?? cut
        return String(end) + " …"
    }

    private static func oneLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }
}
