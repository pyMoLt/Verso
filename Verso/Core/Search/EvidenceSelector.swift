import Foundation

/// Wählt aus allen gefundenen Absätzen die Belege aus: erst eine Vorauswahl nach Stichwörtern in beiden
/// Suchsprachen, dann – falls vorhanden – das Urteil des Rerankers. Ohne Netz und ohne Modell testbar.
nonisolated enum EvidenceSelector {

    struct Candidate: Sendable {
        /// Seite, von der der Absatz stammt.
        let sourceKey: String
        let title: String
        let text: String
        /// Der Absatz stammt aus einer englischen Fachquelle.
        var isEnglish = false
        /// Zuschlag für vertrauenswürdige Seiten.
        var bonus = 0.0
    }

    struct Ranked: Equatable, Sendable {
        let index: Int
        let score: Double
    }

    /// Ab diesem Wert (0…1) hält der Reranker einen Absatz für passend.
    static let minimumRelevance = 0.15
    /// Anteil am besten Stichwort-Treffer, den ein Absatz mindestens erreichen muss.
    static let minimumShare = 0.2
    /// So viele Absätze einer Seite kommen vor den Absätzen anderer Seiten in die Vorauswahl.
    static let passagesPerSource = 5

    /// Die aussichtsreichsten Absätze, beste zuerst; Werte 0…1.
    ///
    /// - Der Seitentitel zählt mit: Absätze nennen ihr Thema oft nicht noch einmal.
    /// - Deutsch und Englisch werden getrennt gewertet, das bessere Ergebnis gilt.
    /// - Werbung fliegt raus, und keine lange Seite verdrängt die anderen.
    static func shortlist(_ candidates: [Candidate], query: String, english: String?, limit: Int) -> [Ranked] {
        guard !candidates.isEmpty else { return [] }
        let documents = candidates.map { PassageRanker.tokens($0.title + " " + $0.text) }
        let queries = [query, english ?? ""].map(PassageRanker.tokens).filter { !$0.isEmpty }
        guard !queries.isEmpty else { return candidates.indices.prefix(limit).map { Ranked(index: $0, score: 1) } }
        var scores = [Double](repeating: 0, count: candidates.count)
        for terms in queries {
            let lexical = PassageRanker.bm25(documents: documents, query: terms)
            guard let best = lexical.max(), best > 0 else { continue }
            for index in scores.indices { scores[index] = max(scores[index], lexical[index] / best) }
        }
        let ignored = Set(queries.joined())
        for index in scores.indices where scores[index] > 0 {
            scores[index] *= PassageRanker.isAdvertising(candidates[index].text, ignoring: ignored) ? 0 : PassageRanker.proseQuality(candidates[index].text)
        }
        let ordered = scores.indices.filter { scores[$0] >= minimumShare }.sorted { scores[$0] > scores[$1] }
        var used: [String: Int] = [:]
        var first: [Int] = [], later: [Int] = []
        for index in ordered {
            used[candidates[index].sourceKey, default: 0] += 1
            if used[candidates[index].sourceKey, default: 0] <= passagesPerSource { first.append(index) } else { later.append(index) }
        }
        return (first + later).prefix(max(1, limit)).map { Ranked(index: $0, score: scores[$0]) }
    }

    /// Endgültige Reihenfolge der Vorauswahl. `relevance` sind die Werte des Rerankers in derselben Reihenfolge.
    static func order(_ shortlist: [Ranked], candidates: [Candidate], relevance: [Double]?) -> [Ranked] {
        guard let relevance, relevance.count == shortlist.count else {
            return shortlist.map { Ranked(index: $0.index, score: $0.score + candidates[$0.index].bonus) }.sorted { $0.score > $1.score }
        }
        let judged = zip(shortlist, relevance).map { item, value in
            (item: item, value: value * PassageRanker.proseQuality(candidates[item.index].text))
        }
        let fitting = judged.filter { $0.value >= minimumRelevance }
            // Reranker-Werte drängen sich oft nahe 1; der Stichwort-Treffer entscheidet dann.
            .map { Ranked(index: $0.item.index, score: $0.value + candidates[$0.item.index].bonus + 0.1 * $0.item.score) }
            .sorted { $0.score > $1.score }
        // Hält der Reranker nichts für passend, bleiben die drei besten Stichwort-Treffer.
        return fitting.isEmpty ? Array(shortlist.prefix(3)) : fitting
    }
}
