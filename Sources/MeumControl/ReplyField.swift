// ReplyField: when the Replies panel may offer a field to answer a session without going to its tab, and what the
// answer goes into. The text is pasted into the tab and Return pressed, nothing else: a paste never moves a menu's
// selection, so in Claude Code's question menu it always becomes the typed answer ("2" is the word "2", not option 2).
//
// Two cases, both read only from what meum already reads (the hook phase, Claude Code's session record, the transcript):
// - menu: the session waits on a question with options (an open AskUserQuestion). Only one question, not multiSelect,
//   every part of it read fully; the record says waiting for "input needed".
// - prompt: the session is idle and its last turn ended with a question; the text is the person's next message.
// The session record and the transcript are Claude Code's internals: any shape meum doesn't know means no field, and
// the panel offers Go to Tab instead. Permission prompts never get a field (a wrong key there turns a no into a yes).
// No record (or one without a status time), no field. Right before the paste the app checks again: the same offer, a record whose status time hasn't
// changed since the panel showed it, and Claude's process reading the tab's keyboard (`TerminalForeground`); a Claude
// that was killed or stopped would leave the text and its Return to the shell.
import Foundation

/// A question with options a session is waiting on, as shown in the panel (plain text, options without numbers).
public struct OpenQuestion: Codable, Equatable, Sendable {
    public struct Option: Codable, Equatable, Sendable {
        public var label: String
        public var detail: String?
        public init(label: String, detail: String? = nil) { self.label = label; self.detail = detail }
    }
    /// The tool call's id: the answer goes in only while this very call is still open.
    public var toolUseID: String
    public var question: String
    public var options: [Option]

    public init(toolUseID: String, question: String, options: [Option]) {
        self.toolUseID = toolUseID; self.question = question; self.options = options
    }

    static let maxOptions = 12
    private static let topKeys: Set<String> = ["questions", "metadata"]
    private static let questionKeys: Set<String> = ["question", "header", "multiSelect", "options"]
    private static let optionKeys: Set<String> = ["label", "description"]

    /// An AskUserQuestion call's input read fully, or nil: more than one question, multiSelect, a missing or
    /// unknown field, or a value of the wrong kind.
    public init?(toolUseID: String, input: Any?) {
        guard !toolUseID.isEmpty, let top = input as? [String: Any], Set(top.keys).isSubset(of: Self.topKeys),
              let qs = top["questions"] as? [Any], qs.count == 1,
              let q = qs[0] as? [String: Any], Set(q.keys).isSubset(of: Self.questionKeys),
              let text = Self.text(q["question"], max: 500),
              let multi = q["multiSelect"] as? NSNumber, CFGetTypeID(multi) == CFBooleanGetTypeID(), !multi.boolValue,
              q["header"] == nil || q["header"] is String,
              let raw = q["options"] as? [Any], (1...Self.maxOptions).contains(raw.count) else { return nil }
        var options: [Option] = []
        for r in raw {
            guard let o = r as? [String: Any], Set(o.keys).isSubset(of: Self.optionKeys),
                  let label = Self.text(o["label"], max: 120) else { return nil }
            var detail: String?
            if let d = o["description"] {
                guard d is String else { return nil }
                detail = Self.text(d, max: 200)
            }
            options.append(Option(label: label, detail: detail))
        }
        self.init(toolUseID: toolUseID, question: text, options: options)
    }

    /// One line of plain text: control characters dropped, lines joined, cut to `max`; nil when blank or not a string.
    static func text(_ v: Any?, max: Int) -> String? {
        guard let s = v as? String else { return nil }
        let joined = s.split(whereSeparator: \.isNewline).joined(separator: " ")
        let clean = String(String.UnicodeScalarView(joined.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !ReplyField.directionControls.contains($0)
        })).trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { return nil }
        return clean.count > max ? String(clean.prefix(max)) + "…" : clean
    }

    /// The question open at the end of `entries` (oldest first): the last AskUserQuestion call, when it was the only
    /// tool call of its message and no user or assistant entry followed it (no answer, nothing after it).
    static func open(in entries: [[String: Any]]) -> OpenQuestion? {
        var candidate: (id: String, message: String?, input: Any?)?
        var toolCalls: [String: Int] = [:]
        for o in entries {
            // a background agent's entries don't answer the question; its prompts show in the record's status time
            if o["isSidechain"] as? Bool == true { continue }
            let type = o["type"] as? String
            guard type == "user" || type == "assistant" else { continue }
            candidate = nil
            guard type == "assistant", let m = o["message"] as? [String: Any] else { continue }
            let mid = m["id"] as? String
            let calls = ((m["content"] as? [Any]) ?? []).compactMap { $0 as? [String: Any] }
                .filter { $0["type"] as? String == "tool_use" }
            if let mid { toolCalls[mid, default: 0] += calls.count }
            guard calls.count == 1, calls[0]["name"] as? String == "AskUserQuestion",
                  let id = calls[0]["id"] as? String else { continue }
            candidate = (id, mid, calls[0]["input"])
        }
        guard let c = candidate else { return nil }
        if let mid = c.message, toolCalls[mid] != 1 { return nil }
        return OpenQuestion(toolUseID: c.id, input: c.input)
    }
}

public enum ReplyField {
    /// What a reply from the panel would answer.
    public enum Offer: Equatable, Sendable {
        /// The open question with options; the text becomes its typed answer.
        case menu(OpenQuestion)
        /// The turn that ended (at that time) with a question; the text is the person's next message.
        case prompt(endedAt: String)
    }

    /// The words Claude Code's session record uses for a question with options (Claude Code 2.1.337); any other
    /// wording, "permission prompt" included, gets no field.
    public static let questionWaitingFor = "input needed"

    static let directionControls = CharacterSet(charactersIn: "\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}\u{200E}\u{200F}\u{061C}")

    /// The offer for a session, or nil (the panel then offers Go to Tab). `record` is Claude Code's session record.
    public static func offer(phase: AgentPhase, record: ClaudeSessionRecord?, log: ReplyLog) -> Offer? {
        // the status time is what the paste compares against: without it a change can't be seen
        guard record?.statusUpdatedAt != nil else { return nil }
        switch phase {
        case .needsInput:
            guard let r = record, r.status == .waiting, r.waitingFor == questionWaitingFor,
                  let q = log.openQuestion else { return nil }
            return .menu(q)
        case .idle:
            guard let r = record, r.status == .idle else { return nil }
            guard log.openQuestion == nil, let last = log.turns.last, let end = last.endedAt,
                  let a = last.answer, endsWithQuestion(a) else { return nil }
            return .prompt(endedAt: end)
        case .running:
            return nil
        }
    }

    /// The answer's last visible character is a question mark (closing emphasis or brackets after it don't count).
    static func endsWithQuestion(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "*_`)\"'”’")))
        return t.hasSuffix("?") || t.hasSuffix("？")
    }

    /// What the person typed, as it is sent: nil when blank. Line breaks become spaces (a paste of several lines
    /// would answer only up to the first Return in some prompts), control characters are dropped.
    public static func text(_ typed: String) -> String? {
        let one = typed.split(whereSeparator: \.isNewline).joined(separator: " ")
        let clean = String(String.UnicodeScalarView(one.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
            .trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? nil : clean
    }
}
