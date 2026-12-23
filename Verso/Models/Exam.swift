import Foundation
import os

// MARK: - Probeklausur

nonisolated enum ExamQuestionKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case explain
    case short
    case caseStudy = "case"
    case choice

    var id: String { rawValue }

    var title: String {
        switch self {
        case .explain: L("Erklären")
        case .short: L("Kurzantwort")
        case .caseStudy: L("Fallaufgabe")
        case .choice: L("Multiple Choice")
        }
    }

    static func parse(_ raw: String?) -> ExamQuestionKind {
        let value = (raw ?? "").lowercased()
        if value.contains("choice") || value.contains("mc") || value.contains("auswahl") { return .choice }
        if value.contains("case") || value.contains("fall") { return .caseStudy }
        if value.contains("short") || value.contains("kurz") { return .short }
        return .explain
    }
}

nonisolated struct ExamQuestion: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var prompt: String
    var kind: ExamQuestionKind
    /// Bewertungshinweise: welche Punkte eine volle Antwort enthält.
    var rubric: String
    var modelAnswer: String
    /// Nur Multiple Choice.
    var choices: [String]?
    var correctChoice: Int?
}

nonisolated struct ExamGrade: Codable, Equatable, Sendable {
    /// 0–4 Punkte.
    var score: Int
    var feedback: String
    var missing: [String] = []
    /// Bewertung war nicht möglich (Modell nicht erreichbar oder Antwort unlesbar).
    var failed = false
}

nonisolated enum ExamStatus: String, Codable, Sendable {
    case running, grading, done
}

nonisolated struct ExamSession: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var topicId: UUID?
    var title: String
    var createdAt = Date()
    var questions: [ExamQuestion]
    /// Antworten je Frage (Schlüssel: Frage-ID).
    var answers: [String: String] = [:]
    var grades: [String: ExamGrade] = [:]
    var timeLimitMinutes: Int?
    var startedAt: Date?
    var finishedAt: Date?
    var status: ExamStatus = .running

    func answer(for question: ExamQuestion) -> String { answers[question.id.uuidString] ?? "" }
    func grade(for question: ExamQuestion) -> ExamGrade? { grades[question.id.uuidString] }

    var totalScore: Int { ExamScoring.total(questions.compactMap { grade(for: $0) }) }
    /// Höchstpunktzahl ohne Fragen, deren Bewertung scheiterte (die zählen erst nach „Erneut bewerten“).
    var maxScore: Int { questions.filter { grade(for: $0)?.failed != true }.count * ExamScoring.maxPerQuestion }
    var hasFailedGrades: Bool { questions.contains { grade(for: $0)?.failed == true } }
    var percent: Int { ExamScoring.percent(score: totalScore, max: maxScore) }

    /// Fragen mit höchstens 2 von 4 Punkten (Schwachstellen).
    var weakQuestions: [ExamQuestion] {
        questions.filter { question in
            guard let grade = grade(for: question), !grade.failed else { return false }
            return grade.score <= 2
        }
    }
}

nonisolated enum ExamScoring {
    static let maxPerQuestion = 4

    /// Summe ohne gescheiterte Bewertungen; jede Note auf 0–4 begrenzt.
    static func total(_ grades: [ExamGrade]) -> Int {
        grades.filter { !$0.failed }.reduce(0) { $0 + min(max($1.score, 0), maxPerQuestion) }
    }

    static func percent(score: Int, max: Int) -> Int {
        guard max > 0 else { return 0 }
        return Int((Double(score) / Double(max) * 100).rounded())
    }

    /// Note als Orientierung (übliche Skala, bestanden ab 50 %).
    static func grade(percent: Int) -> String {
        let table: [(Int, String)] = [(95, "1,0"), (90, "1,3"), (85, "1,7"), (80, "2,0"), (75, "2,3"), (70, "2,7"),
                                      (65, "3,0"), (60, "3,3"), (55, "3,7"), (50, "4,0")]
        let value = table.first { percent >= $0.0 }?.1 ?? "5,0"
        return Loc.current == .german ? value : value.replacingOccurrences(of: ",", with: ".")
    }
}

// MARK: Antworten des Modells lesen

nonisolated enum ExamParser {
    static let questionsSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "questions": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "q": ["type": "string"],
                        "kind": ["type": "string", "enum": ["explain", "short", "case", "choice"]],
                        "rubric": ["type": "string"],
                        "model_answer": ["type": "string"],
                        "choices": ["type": "array", "items": ["type": "string"]],
                        "answer_index": ["type": "integer"]
                    ],
                    "required": ["q", "kind", "rubric", "model_answer", "choices", "answer_index"],
                    "additionalProperties": false
                ]
            ]
        ],
        "required": ["questions"],
        "additionalProperties": false
    ]

    static let gradeSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "score": ["type": "integer"],
            "feedback": ["type": "string"],
            "missing": ["type": "array", "items": ["type": "string"]]
        ],
        "required": ["score", "feedback", "missing"],
        "additionalProperties": false
    ]

    /// Fragen aus 7.4. Multiple Choice ohne gültige Auswahl wird zur Kurzantwort.
    static func questions(from raw: String, allowed: Set<ExamQuestionKind>? = nil) -> [ExamQuestion] {
        guard let object = StudyPlanParser.jsonObject(in: raw) else { return [] }
        let items = (object["questions"] as? [[String: Any]]) ?? []
        return items.compactMap { item in
            let prompt = StudyPlanParser.clean(item["q"] as? String ?? item["question"] as? String ?? "")
            guard !prompt.isEmpty else { return nil }
            var kind = ExamQuestionKind.parse(item["kind"] as? String)
            let choices = (item["choices"] as? [String])?.map(StudyPlanParser.clean).filter { !$0.isEmpty }
            let index = (item["answer_index"] as? NSNumber)?.intValue
            var question = ExamQuestion(prompt: String(prompt.prefix(1_000)), kind: kind,
                                        rubric: String((item["rubric"] as? String ?? "").prefix(1_000)),
                                        modelAnswer: String((item["model_answer"] as? String ?? item["answer"] as? String ?? "").prefix(2_000)))
            if kind == .choice {
                if let choices, choices.count >= 2, let index, choices.indices.contains(index) {
                    question.choices = Array(choices.prefix(6))
                    question.correctChoice = index < 6 ? index : nil
                    if question.correctChoice == nil { kind = .short }
                } else {
                    kind = .short
                }
                question.kind = kind
                if kind != .choice { question.choices = nil; question.correctChoice = nil }
            }
            if let allowed, !allowed.contains(question.kind), !allowed.isEmpty {
                // Unerwünschte Art: als Erklären-Frage behalten statt verwerfen.
                question.kind = allowed.contains(.explain) ? .explain : (allowed.first ?? .explain)
                if question.kind != .choice { question.choices = nil; question.correctChoice = nil }
            }
            return question
        }
    }

    /// Bewertung aus 7.5; nil, wenn die Antwort keine Punktzahl enthält.
    static func grade(from raw: String) -> ExamGrade? {
        guard let object = StudyPlanParser.jsonObject(in: raw) else { return nil }
        let score: Int?
        if let number = object["score"] as? NSNumber { score = number.intValue }
        else if let text = object["score"] as? String { score = Int(text.filter(\.isNumber).prefix(1)) }
        else { score = nil }
        guard let score else { return nil }
        let missing = ((object["missing"] as? [Any]) ?? []).compactMap { ($0 as? String).map(StudyPlanParser.clean) }.filter { !$0.isEmpty }
        return ExamGrade(score: min(max(score, 0), ExamScoring.maxPerQuestion),
                         feedback: (object["feedback"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                         missing: Array(missing.prefix(8)))
    }
}

// MARK: Ablage `exams/<id>.json`

nonisolated enum ExamStore {
    static var directory: URL { AppStorageLocation.root.appendingPathComponent("exams", isDirectory: true) }

    static func loadAll(from directory: URL = directory) -> [ExamSession] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(ExamSession.self, from: Data(contentsOf: $0)) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    static func save(_ exam: ExamSession, to directory: URL = directory) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try AppStorageLocation.writeAtomically(encoder.encode(exam), to: directory.appendingPathComponent("\(exam.id.uuidString).json"))
        } catch {
            AppLog.persistence.error("Probeklausur konnte nicht gespeichert werden: \(error.localizedDescription)")
        }
    }

    static func delete(_ id: UUID, from directory: URL = directory) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(id.uuidString).json"))
    }
}
