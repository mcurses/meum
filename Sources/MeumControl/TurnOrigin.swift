// TurnOrigin: whether the person's own prompt started the turn that just ended, read from the session's transcript.
// A turn started only by something else (a message from another program delivered into the session, a background
// task's notice) ends without marking the tab unread: there is nothing in it the person asked for.
import Foundation

public enum TurnOrigin {
    /// The turn that ends the transcript at `path`: true when a prompt the person typed (or queued while it ran) is in
    /// it, false when every prompt in it came from elsewhere, nil when that can't be told (no transcript, no prompt
    /// found, a Claude Code that records no origin). Callers treat nil as the person's.
    public static func startedByPerson(transcript path: String, maxBytes: Int = 1 << 20) -> Bool? {
        guard let h = TranscriptFile.open(path) else { return nil }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd() else { return nil }
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        guard (try? h.seek(toOffset: start)) != nil, let data = try? h.readToEnd() else { return nil }
        var lines = data.split(separator: UInt8(ascii: "\n"))
        if start > 0, !lines.isEmpty { lines.removeFirst() }   // cut in the middle of a line
        return startedByPerson(lines: lines.reversed().lazy.compactMap {
            try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any]
        })
    }

    /// A prompt Claude Code delivered from elsewhere into the session (a channel message, a background task's notice),
    /// by the frame it arrives in.
    public static func isDelivered(prompt: String) -> Bool {
        let p = prompt.drop { $0 == " " || $0 == "\n" }
        return p.hasPrefix("<channel ") || p.hasPrefix("<task-notification>")
    }

    /// The same over the transcript's entries, newest first.
    static func startedByPerson<S: Sequence>(lines newestFirst: S) -> Bool? where S.Element == [String: Any] {
        var kinds: [String] = []
        for o in newestFirst {
            let type = o["type"] as? String
            // the previous turn's end; one written for the turn now ending (before any of its prompts) is skipped
            if type == "system", let sub = o["subtype"] as? String, sub == "turn_duration" || sub == "stop_hook_summary" {
                if kinds.isEmpty { continue }
                break
            }
            if let k = promptKind(o) { kinds.append(k) }
        }
        if kinds.isEmpty || kinds.contains("unknown") { return nil }
        return kinds.contains("human")
    }

    /// "human", another origin's kind, "unknown" (a prompt without an origin), or nil (not a prompt).
    static func promptKind(_ o: [String: Any]) -> String? {
        if o["isSidechain"] as? Bool == true { return nil }
        let origin = (o["origin"] as? [String: Any])?["kind"] as? String
        switch o["type"] as? String {
        case "user":
            guard let text = promptText(o["message"]) else { return nil }
            if let origin { return origin }
            if o["isMeta"] as? Bool == true { return nil }
            // shell commands and local commands the person ran don't start a turn
            if text.hasPrefix("<bash-") || text.hasPrefix("<local-command") { return nil }
            return "unknown"
        case "attachment":
            guard let a = o["attachment"] as? [String: Any], a["type"] as? String == "queued_command" else { return nil }
            return ((a["origin"] as? [String: Any])?["kind"] as? String) ?? "unknown"
        default:
            return nil
        }
    }

    /// A user entry's prompt text; nil for tool results.
    private static func promptText(_ message: Any?) -> String? {
        guard let m = message as? [String: Any] else { return nil }
        if let s = m["content"] as? String { return s.trimmingCharacters(in: .whitespaces) }
        guard let items = m["content"] as? [[String: Any]] else { return nil }
        if items.contains(where: { $0["type"] as? String == "tool_result" }) { return nil }
        return items.first { $0["type"] as? String == "text" }?["text"] as? String ?? ""
    }
}
