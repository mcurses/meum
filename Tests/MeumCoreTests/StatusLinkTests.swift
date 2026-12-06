import XCTest
@testable import MeumCore

final class StatusLinkTests: XCTestCase {
    func testWebLinksOpenOtherSchemesAskUntilAllowed() {
        XCTAssertEqual(StatusLink.decide(URL(string: "https://example.com")!, allowed: []), .open)
        XCTAssertEqual(StatusLink.decide(URL(string: "HTTP://example.com")!, allowed: []), .open)
        XCTAssertEqual(StatusLink.decide(URL(string: "file:///Applications/Calculator.app")!, allowed: []), .ask("file"))
        XCTAssertEqual(StatusLink.decide(URL(string: "shortcuts://run-shortcut?name=x")!, allowed: []), .ask("shortcuts"))
        XCTAssertEqual(StatusLink.decide(URL(string: "myboard://card/1")!, allowed: ["myboard"]), .open)
        XCTAssertEqual(StatusLink.decide(URL(string: "relative/path")!, allowed: []), .refuse)
        // schemes that can run things are asked about every time, even if a list names them
        XCTAssertEqual(StatusLink.decide(URL(string: "file:///tmp/x.command")!, allowed: ["file"]), .ask("file"))
        XCTAssertEqual(StatusLink.decide(URL(string: "shortcuts://run-shortcut?name=x")!, allowed: ["shortcuts"]), .ask("shortcuts"))
        XCTAssertFalse(StatusLink.mayRemember("FILE"))
        XCTAssertTrue(StatusLink.mayRemember("myboard"))
    }
}

final class ClaudeSessionLookupTests: XCTestCase {
    func testFindsTheTabByWholeIdOrUniquePrefix() {
        var a = Tab(cwd: "/tmp"); a.agent = AgentSnapshot(sessionID: "e6893ae3-43f6-425b-bc3e-e1a618fdfb37")
        var b = Tab(cwd: "/tmp"); b.agent = AgentSnapshot(sessionID: "e6893ae9-0000-0000-0000-000000000000")
        var s = AppState()
        var ws = Workspace.make(name: "w", cwd: "/tmp")
        ws.split(placement: .right, tab: a)
        ws.split(placement: .right, tab: b)
        s.addWorkspace(ws)
        XCTAssertEqual(s.tab(claudeSession: "E6893AE3-43F6-425B-BC3E-E1A618FDFB37"), .found(a.id))
        XCTAssertEqual(s.tab(claudeSession: "e6893ae3-43"), .found(a.id))
        XCTAssertEqual(s.tab(claudeSession: "e6893ae"), .none)          // under 8 characters: whole ids only
        XCTAssertEqual(s.tab(claudeSession: "e6893ae"+"3"), .found(a.id))
        XCTAssertEqual(s.tab(claudeSession: "e6893a"+"e"+"x"), .none)
        if case .ambiguous(2) = s.tab(claudeSession: "e6893ae") { XCTFail("short prefixes never match") }
        XCTAssertEqual(s.tab(claudeSession: "nothing-like-it"), .none)
    }
}

final class NextWaitingTests: XCTestCase {
    let t = (0..<6).map { _ in UUID() }
    func e(_ i: Int, waiting: Bool = true, _ since: TimeInterval?) -> NextWaiting.Entry {
        .init(id: t[i], waiting: waiting, since: since, order: i)
    }

    func testTheNewestWaitFirstThenBackInTime() {
        let entries = [e(0, waiting: false, 50), e(1, 10), e(2, 30), e(3, 30), e(4, nil)]
        // waiting before unread even when newer; newest first; a tie goes by sidebar order; unknown time is oldest
        var current = t[5], last: NextWaiting.Entry? = nil
        var walk: [UUID] = []
        for _ in 0..<6 {
            let next = NextWaiting.pick(entries: entries, current: current, last: last)!
            walk.append(next); current = next; last = entries.first { $0.id == next }
        }
        XCTAssertEqual(walk, [t[2], t[3], t[1], t[4], t[0], t[2]], "wraps to the newest at the end")
    }

    func testOnATabItDidntGoToItStartsAtTheNewestAgain() {
        let entries = [e(1, 10), e(2, 30)]
        XCTAssertEqual(NextWaiting.pick(entries: entries, current: t[1], last: nil), t[2])
        XCTAssertEqual(NextWaiting.pick(entries: entries, current: t[1], last: e(2, 30)), t[2], "went elsewhere since")
        // the newest is the current tab: the next one
        XCTAssertEqual(NextWaiting.pick(entries: entries, current: t[2], last: nil), t[1])
        // only the current one waits: it is the answer
        XCTAssertEqual(NextWaiting.pick(entries: [e(2, 30)], current: t[2], last: e(2, 30)), t[2])
        XCTAssertNil(NextWaiting.pick(entries: [], current: t[0], last: nil))
    }

    func testAnUnreadTabItWentToAndReadGoesOnFromItsOldPlace() {
        // t[0] was unread at 40 and has been read since: it is no longer an entry
        let entries = [e(1, waiting: false, 50), e(2, waiting: false, 20), e(3, waiting: false, 30)]
        XCTAssertEqual(NextWaiting.pick(entries: entries, current: t[0], last: e(0, waiting: false, 40)), t[3])
        XCTAssertEqual(NextWaiting.pick(entries: entries, current: t[0], last: e(0, waiting: false, 5)), t[1], "past the oldest: wraps")
    }
}
