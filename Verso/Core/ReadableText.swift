import SwiftUI

/// Kurze Texte ohne Markdown-Anzeige (Karten, Fehlerlog): Formatzeichen weg, einfache Formeln lesbar.
nonisolated enum ReadableText {
    /// Unsichtbare Marken für `rich`: fett, kursiv, Code, tief- und hochgestellt.
    private enum Mark {
        static let bold = ("\u{E000}", "\u{E001}"), italic = ("\u{E002}", "\u{E003}"), code = ("\u{E004}", "\u{E005}")
        static let lower = ("\u{E006}", "\u{E007}"), upper = ("\u{E008}", "\u{E009}")
    }

    static func clean(_ raw: String) -> String { convert(raw, rich: false) }

    /// Wie `clean`, aber mit fett, kursiv, Code und echten Tief-/Hochstellungen („K_{cat}“, „V_{max,app}“).
    static func rich(_ raw: String, size: CGFloat, weight: Font.Weight = .regular) -> AttributedString {
        let text = convert(raw, rich: true), size = size * Theme.fontScale
        var result = AttributedString(), run = "", bold = false, italic = false, code = false, shift = 0
        func flush() {
            guard !run.isEmpty else { return }
            var piece = AttributedString(run)
            if bold || italic || code || shift != 0 {
                var font = Font.system(size: shift == 0 ? size : size * 0.72, weight: bold ? .bold : weight, design: code ? .monospaced : .rounded)
                if italic { font = font.italic() }
                piece.font = font
                if shift != 0 { piece.baselineOffset = shift > 0 ? size * 0.34 : -size * 0.16 }
            }
            result += piece
            run = ""
        }
        for character in text {
            switch String(character) {
            case Mark.bold.0: flush(); bold = true
            case Mark.bold.1: flush(); bold = false
            case Mark.italic.0: flush(); italic = true
            case Mark.italic.1: flush(); italic = false
            case Mark.code.0: flush(); code = true
            case Mark.code.1: flush(); code = false
            case Mark.lower.0: flush(); shift = -1
            case Mark.upper.0: flush(); shift = 1
            case Mark.lower.1, Mark.upper.1: flush(); shift = 0
            default: run.append(character)
            }
        }
        flush()
        return result
    }

    private static func convert(_ raw: String, rich: Bool) -> String {
        guard raw.contains(where: { "*`$\\_^".contains($0) }) else { return raw }
        var text = raw
        for (open, close) in [("$$", "$$"), ("\\[", "\\]"), ("\\(", "\\)"), ("$", "$")] {
            var from = text.startIndex
            while let start = text.range(of: open, range: from..<text.endIndex), let end = text.range(of: close, range: start.upperBound..<text.endIndex) {
                let inner = String(text[start.upperBound..<end.lowerBound])
                // „kostet 5 $ und 7 $“ ist keine Formel.
                if open == "$", inner.first?.isWhitespace != false || inner.last?.isWhitespace != false || inner.contains("\n") { from = end.lowerBound; continue }
                let formula = formula(inner, rich: rich)
                let offset = text.distance(from: text.startIndex, to: start.lowerBound)
                text.replaceSubrange(start.lowerBound..<end.upperBound, with: formula)
                from = text.index(text.startIndex, offsetBy: offset + formula.count)
            }
        }
        text = text.replacingOccurrences(of: #"\*\*(.+?)\*\*"#, with: rich ? Mark.bold.0 + "$1" + Mark.bold.1 : "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?<![\w*])\*(?!\s)([^*\n]+?)(?<!\s)\*(?![\w*])"#, with: rich ? Mark.italic.0 + "$1" + Mark.italic.1 : "$1", options: .regularExpression)
        // In Code bleibt jeder Unterstrich, wie er ist.
        guard text.contains("`") else { return bareIndices(text, rich: rich) }
        return text.replacingOccurrences(of: #"`([^`\n]+)`"#, with: rich ? Mark.code.0 + "$1" + Mark.code.1 : "$1", options: .regularExpression)
    }

    /// Formelzeichen ohne Dollarzeichen: „λ_min“, „U_a“, „x^2“. Nur ein einzelner Buchstabe vor dem
    /// Unterstrich zählt, damit Namen wie „snake_case“ bleiben.
    private static func bareIndices(_ raw: String, rich: Bool) -> String {
        var text = raw
        for (pattern, plain, glyphs, marks) in [(#"(?<![\p{L}\p{N}_])(\p{L})_([A-Za-z0-9]{1,4})(?![\p{L}\p{N}_])"#, subscripts, subscriptGlyphs, Mark.lower),
                                                (#"([\p{L}\p{N})\]}])\^(-?\d{1,3}|n)(?![\p{L}\p{N}])"#, superscripts, superscriptGlyphs, Mark.upper)] {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
                guard let whole = Range(match.range, in: text), let base = Range(match.range(at: 1), in: text), let index = Range(match.range(at: 2), in: text) else { continue }
                let value = String(text[index]), mapped = value.compactMap { character in plain.firstIndex(of: character).map { glyphs[$0] } }
                guard rich || mapped.count == value.count else { continue }
                text.replaceSubrange(whole, with: text[base] + (rich ? marks.0 + value + marks.1 : String(mapped)))
            }
        }
        return text
    }

    private static let symbols: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "Delta": "Δ", "epsilon": "ε", "varepsilon": "ε", "theta": "θ", "lambda": "λ", "mu": "µ", "nu": "ν", "pi": "π",
        "rho": "ρ", "sigma": "σ", "Sigma": "Σ", "tau": "τ", "phi": "φ", "varphi": "φ", "omega": "ω", "Omega": "Ω", "eta": "η", "kappa": "κ", "psi": "ψ", "cdot": "·", "times": "×",
        "pm": "±", "approx": "≈", "neq": "≠", "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥", "rightarrow": "→", "to": "→", "Rightarrow": "⇒", "rightleftharpoons": "⇌", "leftarrow": "←",
        "infty": "∞", "sum": "Σ", "int": "∫", "partial": "∂", "in": "∈", "sqrt": "√", "circ": "°", "ln": "ln", "log": "log", "exp": "exp", "sin": "sin", "cos": "cos", "quad": " ", "left": "", "right": "", "propto": "∝",
    ]
    private static let subscripts = Array("0123456789+-=()aehijklmnoprstuvx"), subscriptGlyphs = Array("₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ")
    private static let superscripts = Array("0123456789+-=()ni"), superscriptGlyphs = Array("⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿⁱ")

    static func formula(_ latex: String, rich: Bool = false) -> String {
        var text = latex.replacingOccurrences(of: #"\\(?:text|mathrm|mathbf|mathit|operatorname|ce)\{([^{}]*)\}"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\\[dt]?frac\{([^{}]*)\}\{([^{}]*)\}"#, with: "($1)/($2)", options: .regularExpression)
        // Klammern um einzelne Zeichen sind überflüssig: (a)/(b) → a/b
        text = text.replacingOccurrences(of: #"\((\w)\)/"#, with: "$1/", options: .regularExpression).replacingOccurrences(of: #"/\((\w)\)"#, with: "/$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\\[,;:! ]"#, with: " ", options: .regularExpression)
        if let regex = try? NSRegularExpression(pattern: #"\\([A-Za-z]+)"#) {
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
                guard let whole = Range(match.range, in: text), let name = Range(match.range(at: 1), in: text) else { continue }
                text.replaceSubrange(whole, with: symbols[String(text[name])] ?? QuizText.symbols[String(text[name])] ?? String(text[name]))
            }
        }
        for (mark, plain, glyphs, marks) in [("_", subscripts, subscriptGlyphs, Mark.lower), ("\\^", superscripts, superscriptGlyphs, Mark.upper)] {
            guard let regex = try? NSRegularExpression(pattern: mark + #"(?:\{([^{}]*)\}|(\S))"#) else { continue }
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
                guard let whole = Range(match.range, in: text), let inner = Range(match.range(at: 1), in: text) ?? Range(match.range(at: 2), in: text) else { continue }
                let value = String(text[inner])
                // Komma und Punkt gibt es nicht tiefgestellt, sie bleiben stehen: „K_{0,5}“ wird „K₀,₅“.
                let mapped = value.compactMap { character in plain.firstIndex(of: character).map { glyphs[$0] } ?? (value.count > 1 && ",.".contains(character) ? character : nil) }
                // Nicht alles hat ein tiefgestelltes Zeichen („K_cat“): dann bleibt der Unterstrich.
                text.replaceSubrange(whole, with: rich ? marks.0 + value + marks.1
                                     : mapped.count == value.count ? String(mapped) : String(mark.last ?? "_") + value)
            }
        }
        return text.replacingOccurrences(of: #"[{}]"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }
}
