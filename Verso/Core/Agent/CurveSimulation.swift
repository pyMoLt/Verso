import Foundation

/// Interaktive Kurve aus wenigen Angaben. Kleine Modelle liefern Formel, Achsen und Regler zuverlässig,
/// an 150 Zeilen Zeichen-Code scheitern sie – den schreibt deshalb die App.
nonisolated struct CurveSimulation: Equatable, Sendable {
    struct Slider: Equatable, Sendable { var name: String, label: String, unit: String; var min: Double, max: Double, value: Double }
    struct Curve: Equatable, Sendable { var label: String, formula: String }
    var title: String, xLabel: String, yLabel: String
    var xMin: Double, xMax: Double
    var sliders: [Slider], curves: [Curve]

    static let schema: [String: Any] = {
        func object(_ properties: [String: Any]) -> [String: Any] {
            ["type": "object", "properties": properties, "required": Array(properties.keys).sorted(), "additionalProperties": false]
        }
        let text = ["type": "string"], number = ["type": "number"]
        return object([
            "is_curve": ["type": "boolean"], "title": text, "x_label": text, "y_label": text, "x_min": number, "x_max": number,
            "sliders": ["type": "array", "minItems": 0, "maxItems": 4,
                        "items": object(["name": text, "label": text, "unit": text, "min": number, "max": number, "value": number])] as [String: Any],
            "curves": ["type": "array", "minItems": 0, "maxItems": 3, "items": object(["label": text, "formula": text])] as [String: Any],
        ])
    }()

    static func prompt(_ question: String, context: String) -> String {
        """
        Der Nutzer möchte eine interaktive Darstellung mit Schiebereglern. Lässt sie sich als Kurve y(x) zeigen? Dann is_curve = true und:
        - formula: rechte Seite in JavaScript-Schreibweise mit x und den Namen der Regler, z. B. "Vmax * x / (Km + x)". Erlaubt sind + - * / ** \\
        Klammern und exp, log (natürlicher Logarithmus), sqrt, pow, sin, cos, tan, abs, min, max, PI.
          Die waagerechte Größe heißt in der Formel immer x (auch wenn es Zeit oder Konzentration ist); alles andere ist Regler oder Zahl.
        - sliders: ein Regler je Größe, die der Nutzer verändern will (name ohne Leerzeichen, wie in der Formel; sinnvolle Grenzen und Startwert)
        - x_min, x_max: Bereich, in dem man den Verlauf gut sieht; Achsen mit Größe und Einheit
        Geht es nicht als Kurve (z. B. Teilchen, Ablauf, Aufbau), dann is_curve = false und alles andere leer oder 0.
        \(context.isEmpty ? "" : "Verlauf: \(context)\n")
        Bitte: \(question)
        Antworte nur mit JSON: {"is_curve": true, "title": "…", "x_label": "…", "y_label": "…", "x_min": 0, "x_max": 20, \
        "sliders": [{"name": "Km", "label": "Km", "unit": "mmol/l", "min": 0.5, "max": 10, "value": 2}], "curves": [{"label": "v", "formula": "…"}]}
        """
    }

    init?(_ json: [String: Any]) {
        func text(_ key: String, in object: [String: Any]) -> String { (object[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        func number(_ key: String, in object: [String: Any]) -> Double? { (object[key] as? NSNumber)?.doubleValue ?? Double(text(key, in: object)) }
        guard json["is_curve"] as? Bool == true, let low = number("x_min", in: json), let high = number("x_max", in: json), high > low else { return nil }
        let sliders = (json["sliders"] as? [[String: Any]] ?? []).compactMap { item -> Slider? in
            let name = text("name", in: item)
            guard name.range(of: #"^[A-Za-z][A-Za-z0-9_]{0,20}$"#, options: .regularExpression) != nil, name != "x",
                  let min = number("min", in: item), let max = number("max", in: item), max > min else { return nil }
            let label = text("label", in: item)
            return Slider(name: name, label: label.isEmpty ? name : label, unit: text("unit", in: item), min: min, max: max,
                          value: Swift.min(max, Swift.max(min, number("value", in: item) ?? (min + max) / 2)))
        }
        guard !sliders.isEmpty, Set(sliders.map(\.name)).count == sliders.count else { return nil }
        let names = Set(sliders.map(\.name))
        let curves = (json["curves"] as? [[String: Any]] ?? []).compactMap { item -> Curve? in
            Self.checked(text("formula", in: item), names: names).map { Curve(label: text("label", in: item), formula: $0) }
        }
        guard !curves.isEmpty else { return nil }
        self.init(title: text("title", in: json), xLabel: text("x_label", in: json), yLabel: text("y_label", in: json), xMin: low, xMax: high, sliders: sliders, curves: curves)
    }

    init(title: String, xLabel: String, yLabel: String, xMin: Double, xMax: Double, sliders: [Slider], curves: [Curve]) {
        self.title = title; self.xLabel = xLabel; self.yLabel = yLabel; self.xMin = xMin; self.xMax = xMax; self.sliders = sliders; self.curves = curves
    }

    private static let functions: Set<String> = ["exp", "log", "log10", "log2", "sqrt", "pow", "sin", "cos", "tan", "atan", "tanh", "sinh", "cosh", "abs", "min", "max", "PI", "E"]

    /// Nur Rechnen mit x, den Reglern und bekannten Funktionen; alles andere verwirft die Formel.
    static func checked(_ raw: String, names: Set<String>) -> String? {
        var formula = raw.replacingOccurrences(of: "Math.", with: "").replacingOccurrences(of: "^", with: "**").replacingOccurrences(of: "·", with: "*")
        if let equals = formula.range(of: "=", options: .backwards) { formula = String(formula[equals.upperBound...]) }
        formula = formula.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "").trimmingCharacters(in: .whitespaces)
        formula = aligned(formula, names: names)
        guard (1...300).contains(formula.count), formula.range(of: #"^[A-Za-z0-9_+\-*/(). ,]+$"#, options: .regularExpression) != nil, formula.range(of: #"\.\s*[A-Za-z_]"#, options: .regularExpression) == nil, !formula.contains("//"), !formula.contains("/*"),
              let regex = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_.])[A-Za-z_][A-Za-z0-9_]*"#) else { return nil }
        let words = regex.matches(in: formula, range: NSRange(formula.startIndex..., in: formula)).compactMap { Range($0.range, in: formula).map { String(formula[$0]) } }
        guard words.allSatisfy({ $0 == "x" || names.contains($0) || functions.contains($0) }), words.contains("x") else { return nil }
        var result = formula
        for word in Set(words).intersection(functions) where !names.contains(word) {
            result = result.replacingOccurrences(of: #"(?<![A-Za-z0-9_.])\#(word)(?![A-Za-z0-9_])"#, with: "Math.\(word)", options: .regularExpression)
        }
        return result
    }

    /// Runde Schrittweite, höchstens ein Hundertstel des Bereichs.
    static func step(_ min: Double, _ max: Double) -> Double {
        let raw = (max - min) / 100, power = pow(10, floor(log10(raw)))
        return ([5, 2, 1].first { $0 * power <= raw * 1.0001 } ?? 1) * power
    }

    /// Gleicht Schreibweisen an: `ln` heißt in JavaScript `log`, und `V_max` meint den Regler `Vmax`.
    private static func aligned(_ formula: String, names: Set<String>) -> String {
        func key(_ word: String) -> String { word.lowercased().replacingOccurrences(of: "_", with: "") }
        let byKey = Dictionary(names.map { (key($0), $0) }, uniquingKeysWith: { first, _ in first })
        guard let regex = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_.])[A-Za-z_][A-Za-z0-9_]*"#) else { return formula }
        var result = formula
        for match in regex.matches(in: formula, range: NSRange(formula.startIndex..., in: formula)).reversed() {
            guard let range = Range(match.range, in: formula) else { continue }
            let word = String(formula[range])
            guard word != "x", !names.contains(word), !functions.contains(word) else { continue }
            let replacement = byKey[key(word)] ?? ["ln": "log", "sqr": "sqrt", "pi": "PI", "e": "E", "X": "x"][word]
            if let replacement { result.replaceSubrange(range, with: replacement) }
        }
        return result
    }

    var html: String {
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        /// Text als JavaScript-Zeichenkette, ohne dass darin ein Tag enden kann.
        func quoted(_ text: String) -> String {
            let data = (try? JSONSerialization.data(withJSONObject: [text])) ?? Data("[\"\"]".utf8)
            return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast()).replacingOccurrences(of: "<", with: "\\u003c")
        }
        let controls = sliders.map { slider in
            """
              <label><span>\(escaped(slider.label))</span><input type="range" id="\(slider.name)" min="\(slider.min)" max="\(slider.max)" step="\(Self.step(slider.min, slider.max))" value="\(slider.value)"><output data-unit="\(escaped(slider.unit))"></output></label>
            """
        }.joined(separator: "\n")
        let names = sliders.map(\.name).joined(separator: ", ")
        let list = curves.map { "  { label: \(quoted($0.label)), y: (x, { \(names) }) => \($0.formula) }" }.joined(separator: ",\n")
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <title>\(escaped(title))</title>
        <style>
          :root { color-scheme: light dark; --text: #1d1b26; --soft: #6b6878; --grid: #e4e2ec; --back: #ffffff; }
          @media (prefers-color-scheme: dark) { :root { --text: #f1eff8; --soft: #a5a1b5; --grid: #3a3845; --back: #1f1e26; } }
          body { font: 14px -apple-system, sans-serif; margin: 0; padding: 16px; color: var(--text); background: var(--back); }
          h1 { font-size: 16px; margin: 0 0 10px; }
          canvas { width: 100%; height: 300px; display: block; }
          .regler { display: grid; gap: 8px; margin-top: 12px; }
          label { display: grid; grid-template-columns: minmax(90px, 200px) 1fr 110px; gap: 12px; align-items: center; }
          input { accent-color: #6d4bd8; width: 100%; }
          output { text-align: right; font-variant-numeric: tabular-nums; }
        </style>
        </head>
        <body>
        <h1>\(escaped(title))</h1>
        <canvas id="bild"></canvas>
        <div class="regler">
        \(controls)
        </div>
        <script>
        // Kurven: Formel in x und den Reglern
        const curves = [
        \(list)
        ];
        const range = { from: \(xMin), to: \(xMax) };
        const axis = { x: \(quoted(xLabel)), y: \(quoted(yLabel)) };
        const colors = ['#6d4bd8', '#e0567a', '#1f9e8a'];

        const canvas = document.getElementById('bild'), inputs = [...document.querySelectorAll('input')];
        const nice = v => Math.abs(v) >= 1000 || (v !== 0 && Math.abs(v) < 0.01) ? v.toExponential(1) : String(+v.toPrecision(3));
        const values = () => Object.fromEntries(inputs.map(i => [i.id, +i.value]));
        function ticks(from, to) {
          const raw = (to - from) / 5, power = 10 ** Math.floor(Math.log10(raw));
          const step = [1, 2, 5, 10].map(f => f * power).find(s => s >= raw * 0.999), list = [];
          for (let t = Math.ceil(from / step) * step; t <= to + step * 1e-6; t += step) list.push(+t.toPrecision(10));
          return list;
        }
        function sample(p) {
          return curves.map(c => Array.from({ length: 401 }, (_, i) => {
            const x = range.from + (range.to - range.from) * i / 400;
            return [x, c.y(x, p)];
          }).filter(point => Number.isFinite(point[1])));
        }
        // Feste y-Achse über alle Reglerstellungen, damit man Veränderungen sieht
        const corners = inputs.reduce((sets, i) => sets.flatMap(s => [+i.min, +i.value, +i.max].map(v => ({ ...s, [i.id]: v }))), [{}]);
        let ys = corners.flatMap(p => sample(p).flat().map(point => point[1])).sort((a, b) => a - b);
        const now = sample(values()).flat().map(point => point[1]);
        let low = Math.min(0, ys[0]), high = ys[ys.length - 1];
        const peak = Math.max(...now.map(Math.abs)) || 1;
        if (high - low > peak * 6) { low = Math.min(0, ...now) * 1.5; high = Math.max(...now, 0) * 1.5; }
        if (!(high > low)) { high = low + 1; }
        high += (high - low) * 0.05;

        function draw() {
          const p = values(), style = getComputedStyle(document.documentElement), css = name => style.getPropertyValue(name);
          inputs.forEach(i => { const o = i.nextElementSibling; o.textContent = nice(+i.value) + ' ' + o.dataset.unit; });
          const scale = devicePixelRatio || 1, w = canvas.clientWidth, h = canvas.clientHeight;
          canvas.width = w * scale; canvas.height = h * scale;
          const g = canvas.getContext('2d');
          g.scale(scale, scale);
          g.font = '12px -apple-system, sans-serif';
          const left = 58, right = w - 12, top = 24, bottom = h - 40;
          const X = x => left + (x - range.from) / (range.to - range.from) * (right - left);
          const Y = y => bottom - (y - low) / (high - low) * (bottom - top);
          g.strokeStyle = css('--grid'); g.fillStyle = css('--soft'); g.lineWidth = 1;
          g.textAlign = 'center';
          ticks(range.from, range.to).forEach(t => { g.beginPath(); g.moveTo(X(t), top); g.lineTo(X(t), bottom); g.stroke(); g.fillText(nice(t), X(t), bottom + 16); });
          g.textAlign = 'right';
          ticks(low, high).forEach(t => { g.beginPath(); g.moveTo(left, Y(t)); g.lineTo(right, Y(t)); g.stroke(); g.fillText(nice(t), left - 6, Y(t) + 4); });
          g.fillStyle = css('--text'); g.fillText(axis.x, right, h - 6); g.textAlign = 'left'; g.fillText(axis.y, 4, 14);
          g.save(); g.beginPath(); g.rect(left, top, right - left, bottom - top); g.clip();
          sample(p).forEach((points, n) => {
            g.strokeStyle = colors[n]; g.lineWidth = 2.5; g.beginPath();
            points.forEach(([x, y], i) => i ? g.lineTo(X(x), Y(y)) : g.moveTo(X(x), Y(y)));
            g.stroke();
          });
          g.restore();
          if (curves.length > 1) curves.forEach((c, n) => { g.textAlign = 'right'; g.fillStyle = colors[n]; g.fillText(c.label, right - 4, top + 14 + n * 16); });
        }
        inputs.forEach(i => i.addEventListener('input', draw));
        addEventListener('resize', draw);
        matchMedia('(prefers-color-scheme: dark)').addEventListener('change', draw);
        draw();
        </script>
        </body>
        </html>
        """
    }
}
