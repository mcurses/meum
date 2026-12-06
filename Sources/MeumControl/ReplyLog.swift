// ReplyLog: what a Claude session answered since the person last wrote to it, read from its transcript.
// One entry per turn from the person's last prompt on: who started it, when, and the answer it ended with.
// Pure reading; the app shows it, nothing is changed.
import Foundation

public struct ReplyTurn: Codable, Equatable, Sendable {
    /// "person", "message" (delivered from elsewhere), "task" (a background task's notice), or "other".
    public var startedBy: String
    /// The person's prompt, first 200 characters; nil for a turn something else started (its content is not theirs).
    public var prompt: String?
    public var startedAt: String?
    public var endedAt: String?
    /// The text the turn ended with; nil while it runs or when it ended without text.
    public var answer: String?

    public init(startedBy: String, prompt: String? = nil, startedAt: String? = nil, endedAt: String? = nil, answer: String? = nil) {
        self.startedBy = startedBy; self.prompt = prompt; self.startedAt = startedAt; self.endedAt = endedAt; self.answer = answer
    }
}

public struct ReplyLog: Codable, Equatable, Sendable {
    public var turns: [ReplyTurn]
    /// Claude Code's own latest recap of the session (written when the person was away), if any.
    public var recap: String?
    /// The question with options the session waits on, when its transcript ends with one read fully.
    public var openQuestion: OpenQuestion?

    public init(turns: [ReplyTurn] = [], recap: String? = nil, openQuestion: OpenQuestion? = nil) {
        self.turns = turns; self.recap = recap; self.openQuestion = openQuestion
    }

    /// Reads the last `maxBytes` of the transcript at `path`. nil when it can't be read.
    public static func read(transcript path: String, maxBytes: Int = 4 << 20) -> ReplyLog? {
        guard let h = TranscriptFile.open(path) else { return nil }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd() else { return nil }
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        guard (try? h.seek(toOffset: start)) != nil, let data = try? h.readToEnd() else { return nil }
        var lines = data.split(separator: UInt8(ascii: "\n"))
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        return parse(lines.compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] })
    }

    /// The entries oldest first.
    static func parse(_ entries: [[String: Any]]) -> ReplyLog {
        var turns: [ReplyTurn] = []
        var recap: String?
        for o in entries {
            if o["isSidechain"] as? Bool == true { continue }
            let type = o["type"] as? String
            if type == "system", o["subtype"] as? String == "away_summary", let c = o["content"] as? String, !c.isEmpty {
                recap = c
                continue
            }
            if let kind = TurnOrigin.promptKind(o) {
                let by = startedBy(kind)
                let ts = o["timestamp"] as? String
                // a prompt queued while a turn ran joins that turn; the person's makes it theirs
                if type == "attachment", var last = turns.last, last.endedAt == nil {
                    if by == "person", last.startedBy != "person" {
                        last.startedBy = "person"
                        last.prompt = queuedText(o).map(preview)
                        turns[turns.count - 1] = last
                    }
                    continue
                }
                turns.append(ReplyTurn(startedBy: by, prompt: by == "person" ? promptText(o).map(preview) : nil, startedAt: ts))
                continue
            }
            guard type == "assistant", !turns.isEmpty, let m = o["message"] as? [String: Any] else { continue }
            let text = ((m["content"] as? [[String: Any]]) ?? [])
                .filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if m["stop_reason"] as? String == "end_turn" {
                var last = turns[turns.count - 1]
                if !text.isEmpty { last.answer = last.endedAt == nil ? text : (last.answer.map { $0 + "\n\n" } ?? "") + text }
                last.endedAt = o["timestamp"] as? String
                turns[turns.count - 1] = last
            }
        }
        // from the person's last prompt on; all of it when none is in reach
        if let i = turns.lastIndex(where: { $0.startedBy == "person" }) { turns = Array(turns[i...]) }
        return ReplyLog(turns: turns, recap: recap, openQuestion: OpenQuestion.open(in: entries))
    }

    static func startedBy(_ kind: String) -> String {
        switch kind {
        case "human", "unknown": return "person"
        case "channel": return "message"
        case "task-notification": return "task"
        default: return "other"
        }
    }

    private static func preview(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > 200 ? String(t.prefix(200)) + "…" : t
    }

    private static func promptText(_ o: [String: Any]) -> String? {
        guard let m = o["message"] as? [String: Any] else { return nil }
        if let s = m["content"] as? String { return s }
        return (m["content"] as? [[String: Any]])?.first { $0["type"] as? String == "text" }?["text"] as? String
    }

    private static func queuedText(_ o: [String: Any]) -> String? {
        (o["attachment"] as? [String: Any])?["prompt"] as? String
    }
}

/// Links inside a session's answer are the session's text, not the person's: only a web address may open.
public enum AnswerLinks {
    /// A web address with a host written plainly: `https:host` without the slashes has none (though a browser would
    /// repair it), and a host with percent-escapes would show as written while the browser goes to what they spell
    /// (an IPv6 address with a zone, which needs one, doesn't open from an answer either).
    public static func opens(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host(percentEncoded: true), !host.isEmpty else { return false }
        return !host.contains("%")
    }

    /// An answer as shown. Direction controls are dropped from a link's text first. A link to a web address stays a
    /// link only when its text is plain words (`plainWords`) or is exactly its target; any other is shown as its text
    /// followed by its real target, host first (`target`), which is the link. A link to anything else becomes text
    /// followed by why it doesn't open. So no text can pretend to be another address, and no click silently does
    /// nothing.
    public static func shown(_ answer: AttributedString) -> AttributedString {
        var out = AttributedString()
        // one piece per stretch with the same link, however many styles it spans
        for (link, range) in answer.runs[\.link] {
            var piece = AttributedString(answer[range])
            guard let url = link else { out += piece; continue }
            dropDirectionControls(&piece)
            let text = String(piece.characters)
            piece.link = nil
            if !opens(url) {
                out += piece
                out += note(" (not opened: only web addresses open from an answer)")
            } else if plainWords(text) {
                piece.link = url
                out += piece
            } else if text == url.absoluteString {
                // the address as its own text: shown host first, like any target
                var shown = AttributedString(target(url))
                shown.link = url
                out += shown
            } else {
                out += piece
                out += AttributedString(" (")
                var shown = AttributedString(target(url))
                shown.link = url
                out += shown
                out += AttributedString(")")
            }
        }
        return out
    }

    /// Removes each direction control, looking again from the start after a removal (an index doesn't survive one).
    private static func dropDirectionControls(_ a: inout AttributedString) {
        while let i = a.characters.indices.first(where: {
            a.characters[$0].unicodeScalars.contains { directionControls.contains($0) }
        }) {
            a.removeSubrange(i..<a.characters.index(after: i))
        }
    }

    /// Characters that reorder the text around them (embeddings, overrides, isolates and the marks).
    static let directionControls = CharacterSet(charactersIn: "\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}\u{200E}\u{200F}\u{061C}")

    /// Cased letters that carry a dot where a dot separates an address (L with a middle dot).
    static let lettersWithADot = CharacterSet(charactersIn: "\u{013F}\u{0140}")

    /// The marks plain words may hold besides letters, digits and spaces.
    static let plainMarks: Set<Character> = [" ", "-", "_", "'", "\u{2019}", "\u{2013}", "(", ")", ",", "!", "?", "&"]

    /// Text that can't be read as an address, by what it is: only cased letters (Latin, Greek, Cyrillic and the like,
    /// an accent composed into its letter), decimal digits, spaces and `plainMarks`. Anything else (a dot, a slash, a
    /// colon, any of their look-alikes, a letter without case, a modifier letter, a mark that doesn't compose) shows
    /// the target after the text, so nothing readable is lost.
    static func plainWords(_ text: String) -> Bool {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        return text.allSatisfy { c in
            if plainMarks.contains(c) { return true }
            let scalars = Array(String(c).precomposedStringWithCanonicalMapping.unicodeScalars)
            guard scalars.count == 1, !lettersWithADot.contains(scalars[0]) else { return false }
            switch scalars[0].properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .decimalNumber: return true
            default: return false
            }
        }
    }

    /// A web link's target as shown: scheme and host (with its port) first, never a user part, then the rest cut to
    /// length, so a long address can't push its real host out of sight. An international host shows in its
    /// xn-- form. Only for an address that `opens` (it has a host).
    static func target(_ url: URL) -> String {
        let c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let host = c?.encodedHost ?? url.host(percentEncoded: true) ?? ""
        let head = (url.scheme ?? "") + "://" + host + (c?.port.map { ":\($0)" } ?? "")
        var rest = c?.percentEncodedPath ?? ""
        if let q = c?.percentEncodedQuery { rest += "?" + q }
        if let f = c?.percentEncodedFragment { rest += "#" + f }
        let room = max(0, maxTarget - head.count)
        return head + (rest.count > room ? String(rest.prefix(room)) + "…" : rest)
    }

    static let maxTarget = 200

    private static func note(_ s: String) -> AttributedString {
        var a = AttributedString(s)
        a.inlinePresentationIntent = .emphasized
        return a
    }

}
