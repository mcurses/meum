import XCTest
@testable import MeumControl

final class ReplyFieldTests: XCTestCase {
    func ask(_ input: [String: Any], id: String = "tu1", message: String = "m1") -> [String: Any] {
        ["type": "assistant", "timestamp": "t1",
         "message": ["id": message, "stop_reason": "tool_use",
                     "content": [["type": "tool_use", "id": id, "name": "AskUserQuestion", "input": input]]]]
    }
    func question(_ q: [String: Any]) -> [String: Any] { ["questions": [q]] }
    let colour: [String: Any] = ["question": "Which colour?", "header": "Colour", "multiSelect": false,
                                 "options": [["label": "Red", "description": "You prefer red."], ["label": "Blue"]]]
    let person: [String: Any] = ["type": "user", "timestamp": "t0", "message": ["content": "ask me"], "origin": ["kind": "human"]]

    func testAnOpenQuestionIsReadFully() {
        let log = ReplyLog.parse([person, ask(question(colour))])
        XCTAssertEqual(log.openQuestion, OpenQuestion(toolUseID: "tu1", question: "Which colour?", options: [
            .init(label: "Red", detail: "You prefer red."), .init(label: "Blue")]))
    }

    func testAnyShapeMeumDoesntKnowGivesNoQuestion() {
        var multi = colour; multi["multiSelect"] = true
        var noMulti = colour; noMulti["multiSelect"] = nil
        var numberMulti = colour; numberMulti["multiSelect"] = 0
        var unknownKey = colour; unknownKey["preview"] = "x"
        var optionKey = colour; optionKey["options"] = [["label": "Red", "preview": "<b>"]]
        var noOptions = colour; noOptions["options"] = []
        var blankLabel = colour; blankLabel["options"] = [["label": "  "]]
        var badDetail = colour; badDetail["options"] = [["label": "Red", "description": 3]]
        var noText = colour; noText["question"] = nil
        let inputs: [[String: Any]] = [
            question(multi), question(noMulti), question(numberMulti), question(unknownKey), question(optionKey),
            question(noOptions), question(blankLabel), question(badDetail), question(noText),
            ["questions": [colour, colour]], ["questions": []], ["questions": [colour], "answers": [:]],
        ]
        for i in inputs { XCTAssertNil(ReplyLog.parse([person, ask(i)]).openQuestion, "\(i)") }
    }

    func testAQuestionAnsweredOrFollowedOrSharingItsMessageIsNotOpen() {
        let answered: [String: Any] = ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "tu1", "content": "Red"]]]]
        XCTAssertNil(ReplyLog.parse([person, ask(question(colour)), answered]).openQuestion)
        let other: [String: Any] = ["type": "assistant", "message": ["id": "m1", "content": [["type": "tool_use", "id": "tu2", "name": "Bash", "input": [:]]]]]
        XCTAssertNil(ReplyLog.parse([person, ask(question(colour)), other]).openQuestion)
        XCTAssertNil(ReplyLog.parse([person, other, ask(question(colour))]).openQuestion)
        // a hook's note or a sidechain after it changes nothing
        let note: [String: Any] = ["type": "attachment", "attachment": ["type": "hook_success"]]
        let side: [String: Any] = ["type": "assistant", "isSidechain": true, "message": ["id": "m9", "content": []]]
        XCTAssertNotNil(ReplyLog.parse([person, ask(question(colour)), note, side]).openQuestion)
    }

    func testShownTextIsOneCleanLine() {
        var q = colour
        q["question"] = "Which\ncolour\u{202E}?\u{0007}"
        q["options"] = [["label": String(repeating: "r", count: 300)]]
        let o = ReplyLog.parse([person, ask(question(q))]).openQuestion
        XCTAssertEqual(o?.question, "Which colour?")
        XCTAssertEqual(o?.options.first?.label.count, 121)
    }

    func testTheMenuOfferNeedsTheRecordToSayInputNeeded() {
        let log = ReplyLog.parse([person, ask(question(colour))])
        let waiting = ClaudeSessionRecord(sessionID: "s", status: .waiting, waitingFor: "input needed", statusUpdatedAt: 5)
        XCTAssertEqual(ReplyField.offer(phase: .needsInput, record: waiting, log: log), .menu(log.openQuestion!))
        let permission = ClaudeSessionRecord(sessionID: "s", status: .waiting, waitingFor: "permission prompt", statusUpdatedAt: 5)
        XCTAssertNil(ReplyField.offer(phase: .needsInput, record: permission, log: log))
        XCTAssertNil(ReplyField.offer(phase: .needsInput, record: ClaudeSessionRecord(sessionID: "s", status: .waiting), log: log))
        XCTAssertNil(ReplyField.offer(phase: .needsInput, record: nil, log: log))
        var noTime = waiting; noTime.statusUpdatedAt = nil
        XCTAssertNil(ReplyField.offer(phase: .needsInput, record: noTime, log: log), "no status time")
        XCTAssertNil(ReplyField.offer(phase: .needsInput, record: waiting, log: ReplyLog.parse([person])))
        XCTAssertNil(ReplyField.offer(phase: .running, record: waiting, log: log))
    }

    func testThePromptOfferNeedsAnIdleSessionWhoseLastAnswerAsks() {
        func log(_ a: String) -> ReplyLog {
            ReplyLog.parse([person, ["type": "assistant", "timestamp": "t2",
                                     "message": ["content": [["type": "text", "text": a]], "stop_reason": "end_turn"]]])
        }
        let idle = ClaudeSessionRecord(sessionID: "s", status: .idle, statusUpdatedAt: 5)
        XCTAssertEqual(ReplyField.offer(phase: .idle, record: idle, log: log("Shall I go on?")), .prompt(endedAt: "t2"))
        XCTAssertEqual(ReplyField.offer(phase: .idle, record: idle, log: log("Which one do you mean?**\n")), .prompt(endedAt: "t2"))
        XCTAssertNil(ReplyField.offer(phase: .idle, record: nil, log: log("Go on?")), "no record, no field")
        XCTAssertNil(ReplyField.offer(phase: .idle, record: idle, log: log("Done.")))
        XCTAssertNil(ReplyField.offer(phase: .idle, record: ClaudeSessionRecord(sessionID: "s", status: .idle), log: log("Go on?")),
                     "no status time: a change before the paste couldn't be seen")
        XCTAssertNil(ReplyField.offer(phase: .idle, record: ClaudeSessionRecord(sessionID: "s"), log: log("Go on?")))
        XCTAssertNil(ReplyField.offer(phase: .idle, record: ClaudeSessionRecord(sessionID: "s", status: .busy), log: log("Go on?")))
        XCTAssertNil(ReplyField.offer(phase: .needsInput, record: nil, log: log("Go on?")))
        XCTAssertNil(ReplyField.offer(phase: .running, record: nil, log: log("Go on?")))
    }

    func testTheSentTextIsOneLine() {
        XCTAssertEqual(ReplyField.text("  green\nplease\u{1B}[2J "), "green please[2J")
        XCTAssertNil(ReplyField.text(" \n "))
        XCTAssertEqual(ReplyField.text("2"), "2")
    }

    func testOnlyAProcessInTheForegroundOfTheTabsTerminalReadsIt() {
        let fg = TerminalForeground.Process(tty: "ttys004", processGroup: 50, foregroundGroup: 50, stopped: false, started: 100)
        func reads(_ p: TerminalForeground.Process?, _ tty: String?, _ since: TimeInterval? = 102) -> Bool {
            TerminalForeground.reads(p, tty: tty, sessionStarted: since)
        }
        func refusal(_ p: TerminalForeground.Process?, _ tty: String?, _ since: TimeInterval? = 102) -> String? {
            TerminalForeground.refusal(p, tty: tty, sessionStarted: since)
        }
        XCTAssertTrue(reads(fg, "ttys004"))
        XCTAssertTrue(reads(fg, "ttys004", 5000), "a session started later in the same process (/clear, resume)")
        XCTAssertTrue(reads(fg, "ttys004", 99.5), "the two clocks read a moment apart")
        XCTAssertFalse(reads(fg, "ttys005"), "another terminal")
        XCTAssertFalse(reads(fg, nil), "a terminal meum doesn't know")
        XCTAssertFalse(reads(nil, "ttys004"), "gone")
        XCTAssertFalse(reads(fg, "ttys004", 90), "the pid came round again after the session's Claude ended")
        XCTAssertFalse(reads(fg, "ttys004", nil), "no start time")
        var bg = fg; bg.foregroundGroup = 40
        XCTAssertFalse(reads(bg, "ttys004"), "the shell has the keyboard")
        var stopped = fg; stopped.stopped = true
        XCTAssertFalse(reads(stopped, "ttys004"), "Ctrl-Z")
        XCTAssertEqual(refusal(stopped, "ttys004"), "it is stopped")
        XCTAssertEqual(refusal(bg, "ttys004"), "its group 50 isn't the foreground group 40 of ttys004")
        XCTAssertEqual(refusal(fg, "ttys005"), "it runs on ttys004, not on the tab's ttys005")
        XCTAssertEqual(refusal(nil, "ttys004"), "the process is gone")
        XCTAssertEqual(refusal(fg, nil), "meum doesn't know the tab's terminal")
        XCTAssertEqual(refusal(fg, "ttys004", nil), "its record has no start time")
        XCTAssertEqual(refusal(fg, "ttys004", 90), "the process with its pid started after the session did: another program has the pid now")
        XCTAssertNil(refusal(fg, "ttys004"))
        // this test's own process: alive, started before now
        let me = TerminalForeground.process(getpid())
        XCTAssertNotNil(me)
        XCTAssertLessThan(me?.started ?? .infinity, Date().timeIntervalSince1970)
        XCTAssertGreaterThan(me?.started ?? 0, Date().timeIntervalSince1970 - 86400)
        XCTAssertNil(TerminalForeground.process(0))
    }

    func testARecordKeepsItsPidOnlyWhenItsFileIsNamedAfterIt() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = home.appendingPathComponent(".claude/sessions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data(#"{"pid":4242,"sessionId":"a","status":"idle","kind":"interactive","startedAt":1700000000500}"#.utf8).write(to: dir.appendingPathComponent("4242.json"))
        try Data(#"{"pid":4243,"sessionId":"b","status":"idle","kind":"interactive"}"#.utf8).write(to: dir.appendingPathComponent("9999.json"))
        try Data(#"{"pid":true,"sessionId":"c","status":"idle","kind":"interactive"}"#.utf8).write(to: dir.appendingPathComponent("1.json"))
        try Data(#"{"pid":4244,"sessionId":"d","status":"idle","kind":"bg"}"#.utf8).write(to: dir.appendingPathComponent("4244.json"))
        XCTAssertEqual(ClaudeSessionRecords.record(sessionID: "d", configDir: nil, home: home.path)?.kind, "bg")
        XCTAssertEqual(ClaudeSessionRecords.record(sessionID: "a", configDir: nil, home: home.path)?.pid, 4242)
        XCTAssertEqual(ClaudeSessionRecords.record(sessionID: "a", configDir: nil, home: home.path)?.startedAt, 1_700_000_000.5)
        XCTAssertNil(ClaudeSessionRecords.record(sessionID: "b", configDir: nil, home: home.path)?.startedAt)
        XCTAssertNil(ClaudeSessionRecords.record(sessionID: "b", configDir: nil, home: home.path)?.pid)
        XCTAssertNil(ClaudeSessionRecords.record(sessionID: "c", configDir: nil, home: home.path)?.pid)
        XCTAssertNil(ClaudeSessionRecords.record(sessionID: "d", configDir: nil, home: home.path)?.pid, "not interactive")
    }
}
