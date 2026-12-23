import XCTest
@testable import Verso

final class ToolCodePreviewTests: XCTestCase {
    @MainActor
    func testDisplayTextRoundTripsAndDoesNotChangeModelContent() throws {
        var msg = ChatMessage(role: "user", content: "Recherchiere ausführlich zu X …")
        msg.displayText = "/search X"
        let data = try JSONEncoder().encode(msg)
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: data)
        XCTAssertEqual(decoded.displayText, "/search X")
        XCTAssertEqual(decoded.content, "Recherchiere ausführlich zu X …")
    }

    @MainActor
    func testOldMessagesWithoutDisplayTextStillDecode() throws {
        let json = #"{"id":"\#(UUID().uuidString)","role":"user","content":"Hallo"}"#
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: Data(json.utf8))
        XCTAssertNil(decoded.displayText)
    }
}
