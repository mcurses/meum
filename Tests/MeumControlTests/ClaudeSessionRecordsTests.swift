import XCTest
@testable import MeumControl

final class ClaudeSessionRecordsTests: XCTestCase {
    private var dir: String!

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "csr-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir + "/sessions", withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: dir) }

    private func write(_ file: String, _ obj: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: obj).write(to: URL(fileURLWithPath: dir + "/sessions/" + file))
    }

    func testFindsTheNameOfTheMatchingSession() throws {
        try write("100.json", ["pid": 100, "sessionId": "aaa", "name": "other-1a", "kind": "interactive"])
        try write("200.json", ["pid": 200, "sessionId": "bbb", "name": "meum-05", "kind": "interactive"])
        try "bbb".write(toFile: dir + "/sessions/200.abc.key", atomically: true, encoding: .utf8)
        XCTAssertEqual(ClaudeSessionRecords.name(sessionID: "bbb", configDir: dir), "meum-05")
    }

    func testNilWithoutARecordOrName() throws {
        try write("100.json", ["pid": 100, "sessionId": "aaa", "name": "  "])
        try write("300.json", ["pid": 300, "sessionId": "ccc"])
        XCTAssertNil(ClaudeSessionRecords.name(sessionID: "aaa", configDir: dir))
        XCTAssertNil(ClaudeSessionRecords.name(sessionID: "ccc", configDir: dir))
        XCTAssertNil(ClaudeSessionRecords.name(sessionID: "zzz", configDir: dir))
        XCTAssertNil(ClaudeSessionRecords.name(sessionID: "", configDir: dir))
    }

    func testDefaultConfigDirIsDotClaudeUnderHome() throws {
        let home = dir + "/home"
        try FileManager.default.createDirectory(atPath: home + "/.claude/sessions", withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["sessionId": "ddd", "name": "x-2b"])
            .write(to: URL(fileURLWithPath: home + "/.claude/sessions/1.json"))
        XCTAssertEqual(ClaudeSessionRecords.name(sessionID: "ddd", configDir: nil, home: home), "x-2b")
        XCTAssertEqual(ClaudeSessionRecords.name(sessionID: "ddd", configDir: "", home: home), "x-2b")
    }

    func testReadsStatusWithEveryFieldOptional() throws {
        try write("1.json", ["sessionId": "w", "status": "waiting", "waitingFor": "permission prompt\nrm -rf /",
                             "statusUpdatedAt": 1_800_000_000_000])
        try write("2.json", ["sessionId": "b", "status": "busy"])
        try write("3.json", ["sessionId": "s", "status": "shell", "waitingFor": "x", "updatedAt": 5000])
        try write("4.json", ["status": "idle"])
        try "{not json".write(toFile: dir + "/sessions/5.json", atomically: true, encoding: .utf8)
        let all = ClaudeSessionRecords.all(configDir: dir)
        XCTAssertEqual(Set(all.keys), ["w", "b", "s"])
        XCTAssertEqual(all["w"], ClaudeSessionRecord(sessionID: "w", status: .waiting, waitingFor: "permission prompt",
                                                     statusUpdatedAt: 1_800_000_000))
        XCTAssertEqual(all["b"]?.status, .busy)
        XCTAssertNil(all["b"]?.statusUpdatedAt)
        XCTAssertNil(all["s"]?.status, "an unknown status is no status")
        XCTAssertNil(all["s"]?.waitingFor, "waitingFor only while waiting")
        XCTAssertEqual(all["s"]?.statusUpdatedAt, 5)
        XCTAssertEqual(ClaudeSessionRecords.record(sessionID: "b", configDir: dir)?.status, .busy)
    }

    func testTheNewerOfTwoRecordsForOneSessionWins() throws {
        try write("1.json", ["sessionId": "a", "status": "busy", "statusUpdatedAt": 2000])
        try write("2.json", ["sessionId": "a", "status": "idle", "statusUpdatedAt": 3000])
        XCTAssertEqual(ClaudeSessionRecords.all(configDir: dir)["a"]?.status, .idle)
    }
}
