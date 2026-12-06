import XCTest
@testable import MeumControl

final class TurnOriginTests: XCTestCase {
    func prompt(_ kind: String?, _ text: String = "hello", meta: Bool = false) -> [String: Any] {
        var o: [String: Any] = ["type": "user", "message": ["role": "user", "content": text]]
        if let kind { o["origin"] = ["kind": kind] }
        if meta { o["isMeta"] = true }
        return o
    }
    let toolResult: [String: Any] = ["type": "user", "message": ["content": [["type": "tool_result", "content": "ok"]]]]
    let assistant: [String: Any] = ["type": "assistant", "message": ["content": [["type": "text", "text": "done"]]]]
    let turnEnd: [String: Any] = ["type": "system", "subtype": "turn_duration"]
    func queued(_ kind: String) -> [String: Any] {
        ["type": "attachment", "attachment": ["type": "queued_command", "prompt": "x", "origin": ["kind": kind]]]
    }

    /// oldest first, as in the file
    func origin(_ entries: [[String: Any]]) -> Bool? { TurnOrigin.startedByPerson(lines: entries.reversed()) }

    func testThePersonsPrompt() {
        XCTAssertEqual(origin([prompt("other"), assistant, turnEnd, prompt("human"), toolResult, assistant]), true)
    }

    func testATurnOnlyAMessageStarted() {
        XCTAssertEqual(origin([prompt("human"), assistant, turnEnd, prompt("channel", "<channel source=\"x\">", meta: true),
                               toolResult, assistant]), false)
        XCTAssertEqual(origin([turnEnd, prompt("task-notification", "<task-notification>"), assistant]), false)
    }

    func testThePersonTypingDuringAnotherTurnCounts() {
        XCTAssertEqual(origin([turnEnd, prompt("channel", meta: true), toolResult, queued("human"), assistant]), true)
    }

    func testTheEndingTurnsOwnSummaryIsSkipped() {
        XCTAssertEqual(origin([turnEnd, prompt("channel"), assistant, ["type": "system", "subtype": "stop_hook_summary"]]), false)
    }

    func testUnknownMeansNil() {
        XCTAssertNil(origin([turnEnd, prompt(nil), assistant]), "a Claude Code that records no origin")
        XCTAssertNil(origin([turnEnd, assistant]))
        XCTAssertNil(origin([prompt(nil, "<bash-input>ls</bash-input>"), prompt(nil, "caveat", meta: true)]),
                     "shell commands and meta lines are not prompts")
        XCTAssertNil(TurnOrigin.startedByPerson(transcript: "/nonexistent/x.jsonl"))
    }

    func testDeliveredPrompts() {
        XCTAssertTrue(TurnOrigin.isDelivered(prompt: "<channel source=\"x\">\nhi\n</channel>"))
        XCTAssertTrue(TurnOrigin.isDelivered(prompt: "\n<task-notification>\n<task-id>a</task-id>"))
        XCTAssertFalse(TurnOrigin.isDelivered(prompt: "please look at <channel x>"))
        XCTAssertFalse(TurnOrigin.isDelivered(prompt: "hello"))
    }

    func testReadsTheTailOfAFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("s.jsonl")
        var text = String(repeating: "{\"type\":\"assistant\",\"pad\":\"\(String(repeating: "x", count: 200))\"}\n", count: 50)
        for e in [prompt("human"), assistant, turnEnd, prompt("channel", meta: true), assistant] {
            text += String(data: try JSONSerialization.data(withJSONObject: e), encoding: .utf8)! + "\n"
        }
        try text.write(to: f, atomically: true, encoding: .utf8)
        XCTAssertEqual(TurnOrigin.startedByPerson(transcript: f.path, maxBytes: 1000), false, "a cut first line is skipped")
        XCTAssertEqual(TurnOrigin.startedByPerson(transcript: f.path), false)
    }
}
