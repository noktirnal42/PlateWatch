import AccountabilityKit
import PlateKit
import XCTest

@MainActor
final class InboxWorkspaceTests: XCTestCase {
    func testDecisionsPersistAndUndoRestoresLedgerAndWatch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("inbox-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ws = RecordsWorkspace(directory: dir)
        let cite = SourceCitation(sourceType: .courtDocket, url: URL(string: "https://courts.example.gov/d/1"), excerptHashSHA256: "h")
        ws.ledger.add([RecordCandidate(kind: .lawsuit, reference: "1:26-cv-1", releasedBy: "Court", excerpt: "x", citation: cite)])
        XCTAssertEqual(ws.inbox.total, 1)
        XCTAssertNil(ws.undoLabel)

        try ws.decide(.accept, on: ws.inbox.items[0])
        XCTAssertEqual(ws.inbox.total, 0); XCTAssertEqual(ws.ledger.incidents.count, 1)
        XCTAssertEqual(RecordsWorkspace(directory: dir).ledger.incidents.count, 1, "the decision was saved")

        ws.undoLast()
        XCTAssertEqual(ws.inbox.total, 1); XCTAssertTrue(ws.ledger.incidents.isEmpty)
        XCTAssertNil(ws.undoLabel, "one level of undo, consumed")
        XCTAssertEqual(RecordsWorkspace(directory: dir).inbox.total, 1, "the undo was saved")
    }
}
