import Foundation
import AppKit
import ImageIO
import PDFKit
import Vision
import os

/// Texterkennung auf dem Gerät (Vision): Rückfall für Modelle ohne Bildeingabe und für gescannte
/// PDF-Seiten ohne Textebene (Scan vom iPhone, eingescannte Skripte).
nonisolated enum TextRecognizer {
    /// Sprachen der App plus IT/ES/FR (wie beim Vorlesen).
    static let languages = ["de-DE", "en-US", "fr-FR", "it-IT", "es-ES"]

    /// Erkannter Text eines Bildes, Zeile für Zeile in Lesereihenfolge; leer, wenn nichts erkannt wurde.
    static func recognize(_ image: CGImage) async -> String {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        request.recognitionLanguages = languages.map { Locale.Language(identifier: $0) }
        do {
            let observations = try await request.perform(on: image)
            return lines(from: observations.compactMap { observation in
                observation.topCandidates(1).first.map { (text: $0.string, box: observation.boundingBox.cgRect) }
            })
        } catch {
            AppLog.ui.error("Texterkennung fehlgeschlagen: \(error.localizedDescription)")
            return ""
        }
    }

    /// Bild als Base64 (PNG/JPEG), wie es an Nachrichten hängt.
    static func recognize(base64: String) async -> String {
        guard let data = Data(base64Encoded: base64), let image = cgImage(from: data) else { return "" }
        return await recognize(image)
    }

    static func cgImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Eine PDF-Seite als Bild (lange Kante höchstens 2400 px) für die Texterkennung.
    static func render(_ page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let scale = min(3, 2400 / max(bounds.width, bounds.height))
        let image = page.thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox)
        var rect = CGRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    /// Seiten ohne nennenswerte Textebene (Scans) brauchen die Texterkennung.
    static func needsRecognition(pageText: String?) -> Bool {
        (pageText ?? "").filter { $0.isLetter || $0.isNumber }.count < 16
    }

    /// Ordnet erkannte Zeilen von oben nach unten, innerhalb einer Zeile von links nach rechts.
    /// `box` in Vision-Koordinaten (0…1, Ursprung unten links).
    static func lines(from items: [(text: String, box: CGRect)]) -> String {
        let sorted = items.sorted { a, b in
            let sameLine = abs(a.box.midY - b.box.midY) < min(a.box.height, b.box.height) * 0.5
            return sameLine ? a.box.minX < b.box.minX : a.box.midY > b.box.midY
        }
        var result: [String] = []
        var lastBox: CGRect?
        var current = ""
        for item in sorted {
            let text = item.text.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            if let previous = lastBox, abs(previous.midY - item.box.midY) < min(previous.height, item.box.height) * 0.5 {
                current += " " + text
            } else {
                if !current.isEmpty { result.append(current) }
                current = text
            }
            lastBox = item.box
        }
        if !current.isEmpty { result.append(current) }
        return result.joined(separator: "\n")
    }
}
