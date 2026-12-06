import XCTest
@testable import MeumControl

final class ReplyLogTests: XCTestCase {
    func prompt(_ kind: String?, _ text: String, at ts: String) -> [String: Any] {
        var o: [String: Any] = ["type": "user", "timestamp": ts, "message": ["role": "user", "content": text]]
        if let kind { o["origin"] = ["kind": kind] }
        return o
    }
    func answer(_ text: String?, end: Bool = true, at ts: String) -> [String: Any] {
        let content: [[String: Any]] = text.map { [["type": "text", "text": $0]] } ?? [["type": "thinking", "thinking": "…"]]
        return ["type": "assistant", "timestamp": ts, "message": ["content": content, "stop_reason": end ? "end_turn" : "tool_use"]]
    }
    let tool: [String: Any] = ["type": "user", "message": ["content": [["type": "tool_result", "content": "ok"]]]]

    func testFromThePersonsLastPromptOn() {
        let log = ReplyLog.parse([
            prompt("human", "old question", at: "t0"), answer("old answer", at: "t1"),
            prompt("human", "  fix the parser  ", at: "t2"), answer("looking", end: false, at: "t3"), tool,
            answer(nil, at: "t4"), answer("fixed, tests green", at: "t4"),
            prompt("channel", "<channel source=\"x\">secret body</channel>", at: "t5"), answer("noted the message", at: "t6"),
            prompt("task-notification", "<task-notification>", at: "t7"),
            ["type": "system", "subtype": "away_summary", "content": "Fixed the parser."],
        ])
        XCTAssertEqual(log.turns, [
            ReplyTurn(startedBy: "person", prompt: "fix the parser", startedAt: "t2", endedAt: "t4", answer: "fixed, tests green"),
            ReplyTurn(startedBy: "message", startedAt: "t5", endedAt: "t6", answer: "noted the message"),
            ReplyTurn(startedBy: "task", startedAt: "t7"),
        ])
        XCTAssertEqual(log.recap, "Fixed the parser.")
    }

    func testAQueuedPromptOfThePersonMakesTheTurnTheirs() {
        let log = ReplyLog.parse([
            prompt("channel", "<channel>", at: "t0"),
            ["type": "attachment", "attachment": ["type": "queued_command", "prompt": "and also this", "origin": ["kind": "human"]]],
            answer("done both", at: "t1"),
        ])
        XCTAssertEqual(log.turns, [ReplyTurn(startedBy: "person", prompt: "and also this", startedAt: "t0", endedAt: "t1", answer: "done both")])
    }

    func testNoPersonsPromptInReachKeepsAll() {
        let log = ReplyLog.parse([prompt("channel", "<channel>", at: "t0"), answer("a", at: "t1")])
        XCTAssertEqual(log.turns.map(\.startedBy), ["message"])
    }

    func testOnlyWebAddressesInAnAnswerOpen() {
        for ok in ["https://example.com/x", "HTTP://example.com"] { XCTAssertTrue(AnswerLinks.opens(URL(string: ok)!), ok) }
        for no in ["file:///Applications/Calculator.app", "file:///tmp/run.command", "ssh://host", "smb://host/share",
                   "someapp://do?x=1", "javascript:alert(1)", "/tmp/a"] {
            XCTAssertFalse(AnswerLinks.opens(URL(string: no)!), no)
        }
    }

    func testALinkKeepsItsTextOnlyWhenTheTextCantPassForAnotherAddress() throws {
        func shown(_ md: String) throws -> (text: String, links: [String]) {
            let a = AnswerLinks.shown(try AttributedString(markdown: md, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            return (String(a.characters), a.runs.compactMap { $0.link?.absoluteString })
        }
        var r = try shown("see [the docs](https://example.com/docs) and <https://example.com/a>")
        XCTAssertEqual(r.text, "see the docs and https://example.com/a")
        XCTAssertEqual(r.links, ["https://example.com/docs", "https://example.com/a"])
        // text that can pass for an address: the real target follows it, and only the target is a link
        for text in ["Sign in at https://bank.example/login", "сбербанк.рф", "bank.example,", "bank\u{2024}example",
                     "10.0.0.1", "https://other.example:8443/x", "http://other.example/x", "v1.2 notes"] {
            r = try shown("go [\(text)](https://other.example/x) now")
            XCTAssertEqual(r.text, "go \(text) (https://other.example/x) now", text)
            XCTAssertEqual(r.links, ["https://other.example/x"], text)
        }
        // a link over several styles is one link
        r = try shown("[**v1.2** notes](https://x.example/n)")
        XCTAssertEqual(r.text, "v1.2 notes (https://x.example/n)")
        r = try shown("[run](file:///tmp/run.command)")
        XCTAssertEqual(r.links, [])
        XCTAssertEqual(r.text, "run (not opened: only web addresses open from an answer)")
        // a joining character right after a link doesn't move the note into the word
        r = try shown("[a.b](https://x.example/1)\u{200D}\u{FE0F}e\u{0301} [c](someapp://y)")
        XCTAssertEqual(r.text, "a.b (https://x.example/1)\u{200D}\u{FE0F}e\u{0301} c (not opened: only web addresses open from an answer)")
        XCTAssertEqual(r.links, ["https://x.example/1"])
    }

    func testPlainWordsAreDefinedByWhatTheyAreAndDirectionControlsAreDropped() throws {
        func shown(_ md: String) throws -> (text: String, links: [String]) {
            let a = AnswerLinks.shown(try AttributedString(markdown: md, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            return (String(a.characters), a.runs.compactMap { $0.link?.absoluteString })
        }
        // plain words stay the link: letters with case, digits, spaces, the short list of marks, composed accents
        for text in ["the docs", "Don\u{2019}t miss it!", "caf\u{00E9}", "cafe\u{0301}", "Step 2 (setup)", "\u{0394}\u{03B5}\u{03BB}\u{03C4}\u{03B1}"] {
            let r = try shown("[\(text)](https://x.example/p)")
            XCTAssertEqual(r.links, ["https://x.example/p"], text)
            XCTAssertEqual(r.text, text, text)
        }
        // anything else shows the target after it: every dot, colon or slash look-alike, letters without case,
        // modifier letters, marks that don't compose, an empty text
        for text in ["a\u{0589}b", "a\u{06D4}b", "a\u{0701}b", "a\u{1427}b", "a\u{2219}b", "a\u{22C5}b", "a\u{2E31}b",
                     "a\u{2E33}b", "a\u{30FB}b", "a\u{A4F8}b", "a\u{A78F}b", "a\u{FE12}b", "a\u{0323}\u{0323}b",
                     "a\u{A789}b", "a\u{FF1A}b", "a\u{2571}b", "\u{6587}\u{66F8}", "a\u{02D0}b"] {
            let r = try shown("[\(text)](https://x.example/p)")
            XCTAssertEqual(r.text, "\(text) (https://x.example/p)", text)
            XCTAssertEqual(r.links, ["https://x.example/p"], text)
        }
        XCTAssertFalse(AnswerLinks.plainWords(""))
        XCTAssertFalse(AnswerLinks.plainWords("   "))
        // a right-to-left override can't turn the shown target around: it is dropped from the text
        var r = try shown("[v1.2\u{202E}](https://evil.example/moc.buhtig//:sptth)")
        XCTAssertEqual(r.text, "v1.2 (https://evil.example/moc.buhtig//:sptth)")
        r = try shown("[\u{2067}docs\u{2069}](https://x.example/p)")
        XCTAssertEqual(r.text, "docs")
        XCTAssertEqual(r.links, ["https://x.example/p"])
        // the target leads with scheme and host, never a user part, and only the rest is cut
        let long = "https://github.com-" + String(repeating: "a", count: 400) + "@evil.example/p"
        r = try shown("[x.y](\(long))")
        XCTAssertEqual(r.text, "x.y (https://evil.example/p)")
        XCTAssertEqual(r.links, [long])
        let deep = "https://evil.example:8443/" + String(repeating: "b", count: 400)
        let t = AnswerLinks.target(URL(string: deep)!)
        XCTAssertTrue(t.hasPrefix("https://evil.example:8443/b"))
        XCTAssertTrue(t.hasSuffix("\u{2026}"))
        XCTAssertLessThanOrEqual(t.count, AnswerLinks.maxTarget + 1)
        // L with a middle dot is not plain
        XCTAssertFalse(AnswerLinks.plainWords("github\u{0140}com"))
        XCTAssertFalse(AnswerLinks.plainWords("GITHUB\u{013F}COM"))
    }

    func testAnAddressWithoutAHostDoesntOpenAndOneWrittenAsItsOwnTextShowsItsHostFirst() throws {
        func shown(_ md: String) throws -> (text: String, links: [String]) {
            let a = AnswerLinks.shown(try AttributedString(markdown: md, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            return (String(a.characters), a.runs.compactMap { $0.link?.absoluteString })
        }
        // no "//": no host for meum, though a browser would repair it and go to the host after the user part
        let noSlashes = "https:github.com-" + String(repeating: "a", count: 220) + "@evil.example/p"
        XCTAssertFalse(AnswerLinks.opens(URL(string: noSlashes)!))
        XCTAssertFalse(AnswerLinks.opens(URL(string: "https://")!))
        XCTAssertFalse(AnswerLinks.opens(URL(string: "https:///etc/passwd")!))
        var r = try shown("[release notes](\(noSlashes))")
        XCTAssertEqual(r.text, "release notes (not opened: only web addresses open from an answer)")
        XCTAssertEqual(r.links, [])
        // an address as its own text: host first, without its user part, and still the link
        r = try shown("see <https://github.com@evil.example/p>")
        XCTAssertEqual(r.text, "see https://evil.example/p")
        XCTAssertEqual(r.links, ["https://github.com@evil.example/p"])
        // a host written with percent-escapes doesn't open (nor an IPv6 zone); a plain IPv6 address does
        XCTAssertFalse(AnswerLinks.opens(URL(string: "https://%65%76%69%6c.example/p")!))
        XCTAssertFalse(AnswerLinks.opens(URL(string: "https://github.com%E3%80%82evil.example/p")!))
        r = try shown("[notes](https://%65%76%69%6c.example/p)")
        XCTAssertEqual(r.text, "notes (not opened: only web addresses open from an answer)")
        XCTAssertFalse(AnswerLinks.opens(URL(string: "https://[fe80::1%25en0]:8443/p")!))
        XCTAssertTrue(AnswerLinks.opens(URL(string: "https://[::1]:8443/p")!))
        // an international host shows in its xn-- form
        XCTAssertEqual(AnswerLinks.target(URL(string: "https://b\u{00FC}cher.example/x")!), "https://xn--bcher-kva.example/x")
    }

    func testATranscriptThatIsNoRegularFileIsNotRead() throws {
        let dir = NSTemporaryDirectory() + "rl-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let fifo = dir + "/t.jsonl"
        XCTAssertEqual(mkfifo(fifo, 0o600), 0)
        XCTAssertNil(ReplyLog.read(transcript: fifo), "a named pipe would block the read")
        XCTAssertNil(TurnOrigin.startedByPerson(transcript: fifo))
        XCTAssertNil(ReplyLog.read(transcript: "/dev/zero"))
        XCTAssertNil(ReplyLog.read(transcript: dir))
        // a regular file is read, also below a folder that is itself a symlink (a home or profile folder often is)
        let real = dir + "/real", linked = dir + "/linked"
        try FileManager.default.createDirectory(atPath: real, withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: URL(fileURLWithPath: real + "/t.jsonl"))
        try FileManager.default.createSymbolicLink(atPath: linked, withDestinationPath: real)
        XCTAssertNotNil(TranscriptFile.open(real + "/t.jsonl"))
        XCTAssertNotNil(TranscriptFile.open(linked + "/t.jsonl"), "a symlinked folder above the file keeps working")
        // the file itself a symlink: not followed (it could point at a device or a pipe)
        try FileManager.default.createSymbolicLink(atPath: dir + "/l.jsonl", withDestinationPath: real + "/t.jsonl")
        XCTAssertNil(TranscriptFile.open(dir + "/l.jsonl"))
        try FileManager.default.createSymbolicLink(atPath: dir + "/z.jsonl", withDestinationPath: "/dev/zero")
        XCTAssertNil(TranscriptFile.open(dir + "/z.jsonl"))
    }
}
