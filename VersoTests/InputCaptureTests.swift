import XCTest
import AppKit
import PDFKit
@testable import Verso

/// Texterkennung (Modelle ohne Bildeingabe, gescannte PDFs) und Import vom iPhone.
@MainActor
final class InputCaptureTests: XCTestCase {
    /// Rendert Text als Bild (wie ein Screenshot oder Foto einer Seite).
    static func textImage(_ lines: [String], width: Int = 1400, lineHeight: Int = 90) -> CGImage {
        let height = lineHeight * (lines.count + 1)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor.black]
        for (index, line) in lines.enumerated() {
            NSAttributedString(string: line, attributes: attributes)
                .draw(at: NSPoint(x: 40, y: height - lineHeight * (index + 1) - 20))
        }
        NSGraphicsContext.current = previous
        return context.makeImage()!
    }

    func testRecognizesTextInImage() async {
        let image = Self.textImage(["Die Glykolyse liefert zwei ATP.", "Pyruvat entsteht im Zytosol."])
        let text = await TextRecognizer.recognize(image)
        XCTAssertTrue(text.contains("Glykolyse"), text)
        XCTAssertTrue(text.contains("Pyruvat"), text)
        let lines = text.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 2, "zwei Zeilen in Lesereihenfolge: \(text)")
        XCTAssertTrue(lines[0].contains("Glykolyse"))
    }

    func testRecognizesBase64Image() async throws {
        let image = Self.textImage(["Michaelis-Menten-Konstante"])
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        let text = await TextRecognizer.recognize(base64: png.base64EncodedString())
        XCTAssertTrue(text.contains("Michaelis"), text)
        let nothing = await TextRecognizer.recognize(base64: "kein bild")
        XCTAssertEqual(nothing, "")
    }

    func testLineOrderTopToBottomLeftToRight() {
        let items: [(text: String, box: CGRect)] = [
            ("unten", CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.05)),
            ("rechts", CGRect(x: 0.6, y: 0.8, width: 0.2, height: 0.05)),
            ("links", CGRect(x: 0.1, y: 0.81, width: 0.2, height: 0.05)),
        ]
        XCTAssertEqual(TextRecognizer.lines(from: items), "links rechts\nunten")
    }

    func testNeedsRecognitionOnlyWithoutTextLayer() {
        XCTAssertTrue(TextRecognizer.needsRecognition(pageText: nil))
        XCTAssertTrue(TextRecognizer.needsRecognition(pageText: " \n 3 "))
        XCTAssertFalse(TextRecognizer.needsRecognition(pageText: "Dies ist eine Seite mit echtem Text."))
    }

    /// PDF mit einer Seite, die nur aus einem Bild besteht (wie ein Scan vom iPhone).
    static func scannedPDF(_ lines: [String]) -> Data {
        let image = textImage(lines)
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let consumer = CGDataConsumer(data: data as CFMutableData)!
        let pdf = CGContext(consumer: consumer, mediaBox: &box, nil)!
        pdf.beginPDFPage(nil)
        pdf.draw(image, in: CGRect(x: 20, y: 600, width: 555, height: 555 * CGFloat(image.height) / CGFloat(image.width)))
        pdf.endPDFPage()
        pdf.closePDF()
        return data as Data
    }

    func testScannedPDFGoesThroughTextRecognition() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("verso-scan-\(UUID().uuidString).pdf")
        try Self.scannedPDF(["Zitratzyklus im Mitochondrium", "liefert NADH und FADH2"]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(TextRecognizer.needsRecognition(pageText: PDFDocument(url: url)?.page(at: 0)?.string))

        let vm = ChatViewModel()
        vm.extractImagesFromPDF = false
        if vm.activeSession == nil { vm.createNewChat() }
        vm.addDocument(url: url)
        let deadline = Date().addingTimeInterval(30)
        var attachment: DocumentAttachment?
        repeat {
            try await Task.sleep(nanoseconds: 200_000_000)
            attachment = vm.activeSession?.messages.last(where: { $0.role == "document" })?.documentAttachment
        } while attachment?.status != .completed && attachment?.status != .failed && Date() < deadline
        let text = attachment?.extractedText ?? ""
        XCTAssertEqual(attachment?.status, .completed)
        XCTAssertTrue(text.contains("Texterkennung"), text)
        XCTAssertTrue(text.contains("Zitratzyklus"), text)
    }

    func testTextOnlyModelGetsRecognizedTextAndDescription() {
        var message = ChatMessage(role: "user", content: "Was bedeutet das?", imageBase64: "x", imageID: UUID())
        XCTAssertTrue(ChatViewModel.textOnlyImageContent(for: message, tag: "[Screenshot #1]").contains("kein Text erkannt"))
        message.recognizedText = "Km = 2 mM"
        var content = ChatViewModel.textOnlyImageContent(for: message, tag: "[Screenshot #1]")
        XCTAssertTrue(content.hasPrefix("Was bedeutet das?\n\n[Screenshot #1] Erkannter Text"), content)
        XCTAssertTrue(content.contains("Km = 2 mM"))
        message.imageDescription = "Ein Diagramm."
        content = ChatViewModel.textOnlyImageContent(for: message, tag: "[Screenshot #1]")
        XCTAssertTrue(content.hasSuffix("[Screenshot #1] Beschreibung: Ein Diagramm."), content)

        // Das Feld übersteht Speichern und Laden.
        let decoded = try? JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(message))
        XCTAssertEqual(decoded?.recognizedText, "Km = 2 mM")
    }

    // MARK: Continuity Camera

    func testDeviceImportReadsScanAndPhoto() throws {
        let board = NSPasteboard(name: NSPasteboard.Name("verso-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setData(Self.scannedPDF(["Scan"]), forType: .pdf)
        guard case .scan(let pdf)? = ContinuityImport.read(from: board) else { return XCTFail("Scan erwartet") }
        XCTAssertNotNil(PDFDocument(data: pdf))

        board.clearContents()
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: Self.textImage(["Foto"])).representation(using: .png, properties: [:]))
        board.setData(png, forType: .png)
        guard case .image(let image)? = ContinuityImport.read(from: board) else { return XCTFail("Bild erwartet") }
        XCTAssertGreaterThan(image.size.width, 100)

        board.clearContents()
        board.setString("nur Text", forType: .string)
        XCTAssertNil(ContinuityImport.read(from: board))
        XCTAssertTrue(ContinuityImport.scanFileName().hasSuffix(".pdf"))
    }

    func testAnchorViewAcceptsImagesAndOffersDeviceMenu() {
        let view = ContinuityCameraView()
        XCTAssertTrue(view.validRequestor(forSendType: nil, returnType: .png) as? ContinuityCameraView === view)
        XCTAssertTrue(view.validRequestor(forSendType: nil, returnType: .pdf) as? ContinuityCameraView === view)
        XCTAssertNil(view.validRequestor(forSendType: nil, returnType: .string) as? ContinuityCameraView)
        XCTAssertNil(view.validRequestor(forSendType: .string, returnType: .png) as? ContinuityCameraView)

        var imported: ContinuityImport?
        view.onImport = { imported = $0 }
        let board = NSPasteboard(name: NSPasteboard.Name("verso-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setData(Self.scannedPDF(["Scan"]), forType: .pdf)
        XCTAssertTrue(view.readSelection(from: board))
        if case .scan? = imported {} else { XCTFail("Scan nicht weitergegeben") }

        let menu = view.makeMenu()
        XCTAssertEqual(menu.items.first?.title, L("Datei auswählen …"))
        XCTAssertEqual(menu.items.last?.identifier, NSMenuItem.importFromDeviceIdentifier)
    }
}
