// AgentTracker: pure state machine from Claude Code hook events to per-tab agent state.
// No I/O, no clock of its own (callers pass `at:`), value type: wrap it in a lock or an actor to share it.
import Foundation

public enum AgentPhase: String, Codable, Equatable, Sendable {
    case running
    case idle
    case needsInput
}

public struct AgentState: Codable, Equatable, Sendable {
    public var sessionID: String
    /// Always the effective config dir (derived from the transcript path when the hook env had none).
    public var configDir: String?
    public var transcriptPath: String?
    public var cwd: String?
    /// `$CLAUDE_PROJECT_DIR` of the session's hooks: the folder it was started in.
    public var projectDir: String?
    public var phase: AgentPhase
    public var unread: Bool
    /// While waiting: what for, as Claude Code's session record words it ("permission prompt"); nil when not known.
    public var waitingFor: String?
    /// Seconds since 1970 of the last event applied (including duplicates-free refreshes).
    public var updatedAt: TimeInterval
    /// Seconds since 1970 the session got its phase, or turned unread: when it started waiting or finished a turn the
    /// person hasn't seen. Reading the tab leaves it alone. nil: not known (a state restored after a restart).
    public var since: TimeInterval?

    public init(sessionID: String, configDir: String? = nil, transcriptPath: String? = nil, cwd: String? = nil,
                phase: AgentPhase = .idle, unread: Bool = false, updatedAt: TimeInterval = 0, projectDir: String? = nil) {
        self.sessionID = sessionID
        self.configDir = configDir
        self.transcriptPath = transcriptPath
        self.cwd = cwd
        self.projectDir = projectDir
        self.phase = phase
        self.unread = unread
        self.updatedAt = updatedAt
    }

    /// Equality ignoring `updatedAt`: what "changed" means for events.
    func sameContent(as o: AgentState) -> Bool {
        var a = self, b = o
        a.updatedAt = 0; b.updatedAt = 0
        return a == b
    }

    public var json: JSON { (try? JSON.from(self)) ?? .null }
}

public struct WorkspaceSummary: Codable, Equatable, Sendable {
    /// Tabs with a live agent session.
    public var live: Int
    public var running: Int
    public var anyUnread: Bool
    public var anyNeedsInput: Bool
    /// Sessions waiting on the user (permission prompt or question).
    public var needsInput: Int
    /// Sessions with an unread finished turn that are not waiting on the user.
    public var unread: Int

    public init(live: Int = 0, running: Int = 0, anyUnread: Bool = false, anyNeedsInput: Bool = false,
                needsInput: Int = 0, unread: Int = 0) {
        self.live = live
        self.running = running
        self.anyUnread = anyUnread
        self.anyNeedsInput = anyNeedsInput
        self.needsInput = needsInput
        self.unread = unread
    }

    public var json: JSON { (try? JSON.from(self)) ?? .null }
}

public enum AgentOutcome: Equatable, Sendable {
    /// Not an event we track (unknown hook name, irrelevant notification type, malformed payload).
    case ignored
    /// Same event seen again within the dedupe window (e.g. a settings.json shared between config dirs).
    case duplicate
    /// Recognised, state content unchanged (only the timestamp moved).
    case unchanged
    case changed(old: AgentState?, new: AgentState)
    case removed(old: AgentState)
}

public struct AgentTracker: Equatable, Sendable {
    /// Notifications meaning "Claude is blocked on you": a permission prompt or a question. Not `idle_prompt`: Claude
    /// Code sends that 60 s after any finished turn, so it would turn every read, finished session into "needs input"
    /// (`Stop` already marks a finished turn unread).
    public static let notificationTypesNeedingInput: Set<String> = ["permission_prompt", "elicitation_dialog",
                                                                    "agent_needs_input"]

    public private(set) var agents: [String: AgentState] = [:]
    public private(set) var focusedTab: String?
    public var dedupeWindow: TimeInterval

    private struct Seen: Equatable, Sendable { var tab: String; var payload: JSON; var at: TimeInterval }
    private var recent: [Seen] = []

    public init(dedupeWindow: TimeInterval = 5) { self.dedupeWindow = dedupeWindow }

    public func state(of tab: String) -> AgentState? { agents[tab] }

    // MARK: hooks

    /// Applies one hook event for a tab. `configDir` is `$CLAUDE_CONFIG_DIR` from the hook environment
    /// (nil or "" for the default `~/.claude`). `payload` is the hook JSON from stdin. `personsTurn` (for
    /// `UserPromptSubmit` and `Stop`): whether the prompt, or the turn, is the person's own; one that isn't leaves the
    /// read state as it was.
    @discardableResult
    public mutating func apply(tab: String, configDir: String?, projectDir: String? = nil, payload: JSON, at now: Date,
                               personsTurn: Bool = true) -> AgentOutcome {
        let t = now.timeIntervalSince1970
        guard case .object = payload, let event = payload["hook_event_name"]?.stringValue else { return .ignored }

        recent.removeAll { t - $0.at > dedupeWindow || t < $0.at }
        if recent.contains(where: { $0.tab == tab && $0.payload == payload }) { return .duplicate }
        recent.append(Seen(tab: tab, payload: payload, at: t))
        if recent.count > 64 { recent.removeFirst(recent.count - 64) }

        let sid = payload["session_id"]?.stringValue
        let old = agents[tab]

        switch event {
        case "SessionStart":
            guard let sid, !sid.isEmpty else { return .ignored }
            // A compaction starts the session anew in the middle of a turn: it keeps working (or waiting) as before.
            if payload["source"]?.stringValue == "compact", let old, old.sessionID == sid {
                var s = old
                s.updatedAt = t
                fill(&s, payload: payload, envConfigDir: configDir, projectDir: projectDir)
                return commit(tab, old: old, new: s)
            }
            // Overwrite: resume keeps the id, fork/clear give a new one.
            var s = AgentState(sessionID: sid, phase: .idle, unread: false, updatedAt: t)
            fill(&s, payload: payload, envConfigDir: configDir, projectDir: projectDir)
            return commit(tab, old: old, new: s)

        case "UserPromptSubmit", "Stop":
            guard let sid, !sid.isEmpty else { return .ignored }
            var s = upsert(old, sid: sid, payload: payload, envConfigDir: configDir, projectDir: projectDir, at: t)
            if event == "UserPromptSubmit" {
                s.phase = .running
                if personsTurn { s.unread = false }
            } else {
                s.phase = .idle
                s.unread = (tab != focusedTab) && (personsTurn || (old?.sessionID == sid && old?.unread == true))
            }
            return commit(tab, old: old, new: s)

        case "Notification":
            guard let kind = payload["notification_type"]?.stringValue,
                  Self.notificationTypesNeedingInput.contains(kind),
                  let sid, !sid.isEmpty else { return .ignored }
            var s = upsert(old, sid: sid, payload: payload, envConfigDir: configDir, projectDir: projectDir, at: t)
            s.phase = .needsInput
            s.unread = true
            return commit(tab, old: old, new: s)

        case "PostToolUse":
            // A tool ran after Claude waited for an answer or a permission (neither sends UserPromptSubmit): it works
            // again. Only that change: a subagent's tool (agent_id set) may run while the session waits or is done.
            guard let old, old.phase == .needsInput, let sid, sid == old.sessionID,
                  payload["agent_id"] == nil else { return .ignored }
            var s = old
            s.phase = .running
            s.unread = false
            s.updatedAt = t
            return commit(tab, old: old, new: s)

        case "SessionEnd":
            guard let old else { return .ignored }
            // An old session ending after its replacement started (/clear ordering) must not drop the new one.
            if let sid, !sid.isEmpty, sid != old.sessionID { return .ignored }
            agents[tab] = nil
            return .removed(old: old)

        default:
            return .ignored
        }
    }

    private func upsert(_ old: AgentState?, sid: String, payload: JSON, envConfigDir: String?, projectDir: String?, at t: TimeInterval) -> AgentState {
        var s = old ?? AgentState(sessionID: sid)
        if old?.sessionID != sid { s = AgentState(sessionID: sid); s.configDir = old?.configDir }
        s.updatedAt = t
        fill(&s, payload: payload, envConfigDir: envConfigDir, projectDir: projectDir)
        return s
    }

    private func fill(_ s: inout AgentState, payload: JSON, envConfigDir: String?, projectDir: String?) {
        if let p = payload["transcript_path"]?.stringValue, !p.isEmpty { s.transcriptPath = p }
        if let c = payload["cwd"]?.stringValue, !c.isEmpty { s.cwd = c }
        if let d = projectDir, !d.isEmpty { s.projectDir = d }
        if let e = envConfigDir, !e.isEmpty {
            s.configDir = e
        } else if let p = s.transcriptPath, let d = Self.configDir(fromTranscript: p) {
            s.configDir = d
        }
    }

    /// `new.since`: kept from `old` while the same session stays in its phase and doesn't turn unread, else `t`.
    private static func stamp(_ new: inout AgentState, old: AgentState?, at t: TimeInterval) {
        if let old, old.sessionID == new.sessionID, old.phase == new.phase, !(new.unread && !old.unread) {
            new.since = old.since
        } else {
            new.since = t
        }
    }

    private mutating func commit(_ tab: String, old: AgentState?, new: AgentState) -> AgentOutcome {
        var new = new
        Self.stamp(&new, old: old, at: new.updatedAt)
        if new.phase != .needsInput { new.waitingFor = nil }
        agents[tab] = new
        if let old, old.sameContent(as: new) { return .unchanged }
        return .changed(old: old, new: new)
    }

    /// `<dir>/projects/<slug>/<session>.jsonl` -> `<dir>`.
    public static func configDir(fromTranscript path: String) -> String? {
        guard let r = path.range(of: "/projects/", options: .backwards) else { return nil }
        let d = String(path[path.startIndex..<r.lowerBound])
        return d.isEmpty ? nil : d
    }

    // MARK: session records

    /// Applies Claude Code's own record of the tab's session (`ClaudeSessionRecords`): it corrects the state when a
    /// hook was missed (a turn stopped with Esc sends no `Stop`; a prompt may be answered with nothing but a keypress).
    /// Only a record of the session the tab holds, with a status written after the last event the tracker took, counts;
    /// hooks stay the fast path. Returns the new state when it changed.
    @discardableResult
    public mutating func applyRecord(tab: String, _ r: ClaudeSessionRecord) -> AgentState? {
        guard let old = agents[tab], old.sessionID == r.sessionID, let status = r.status,
              let at = r.statusUpdatedAt, at > old.updatedAt else { return nil }
        var s = old
        s.updatedAt = at
        switch status {
        case .waiting:
            if old.phase != .needsInput { s.unread = (tab != focusedTab) }
            s.phase = .needsInput
            s.waitingFor = r.waitingFor
        case .busy:
            if old.phase == .needsInput { s.unread = false }
            s.phase = .running
        case .idle:
            // a finished turn the person hasn't seen; a prompt dismissed at the tab leaves the read state alone
            if old.phase == .running { s.unread = (tab != focusedTab) }
            s.phase = .idle
        }
        if s.phase != .needsInput { s.waitingFor = nil }
        Self.stamp(&s, old: old, at: at)
        agents[tab] = s
        return s.sameContent(as: old) ? nil : s
    }

    // MARK: focus and read state

    /// Records which tab has keyboard focus (nil: none). Focusing a tab marks its agent read.
    /// Returns the new state when that cleared an unread flag.
    @discardableResult
    public mutating func setFocusedTab(_ tab: String?, at now: Date = Date()) -> AgentState? {
        focusedTab = tab
        guard let tab else { return nil }
        return markRead(tab: tab, at: now)
    }

    @discardableResult
    public mutating func markRead(tab: String, at now: Date = Date()) -> AgentState? {
        guard var s = agents[tab], s.unread else { return nil }
        s.unread = false
        s.updatedAt = now.timeIntervalSince1970
        agents[tab] = s
        return s
    }

    /// Marks every listed tab read (a workspace passes its tab ids). Returns the tabs that changed.
    @discardableResult
    public mutating func markRead(tabs: [String], at now: Date = Date()) -> [String] {
        tabs.filter { markRead(tab: $0, at: now) != nil }
    }

    @discardableResult
    public mutating func markUnread(tab: String, at now: Date = Date()) -> AgentState? {
        guard var s = agents[tab], !s.unread else { return nil }
        s.unread = true
        s.updatedAt = now.timeIntervalSince1970
        s.since = s.updatedAt
        agents[tab] = s
        return s
    }

    /// Drops a tab's agent (the tab was closed).
    @discardableResult
    /// After meum restarts, a tab whose Claude session still runs gets an idle state until its next hook says
    /// more. Returns the state set; nil when the tab already has one (a hook came first).
    public mutating func restore(tab: String, state: AgentState) -> AgentState? {
        guard agents[tab] == nil else { return nil }
        agents[tab] = state
        return state
    }

    /// A resumed session that has sent no hook for a while is most likely stopped at a question Claude Code asks
    /// before it starts (hooks run only after it): the tab shows "waiting for you". Its next hook replaces this.
    @discardableResult
    public mutating func markWaiting(tab: String, sessionID: String, at now: Date = Date()) -> AgentState? {
        var s = agents[tab] ?? AgentState(sessionID: sessionID)
        guard s.phase != .needsInput else { return nil }
        s.phase = .needsInput
        s.unread = (tab != focusedTab)
        s.updatedAt = now.timeIntervalSince1970
        s.since = s.updatedAt
        agents[tab] = s
        return s
    }

    public mutating func forget(tab: String) -> AgentState? {
        if focusedTab == tab { focusedTab = nil }
        return agents.removeValue(forKey: tab)
    }

    // MARK: summaries

    public func summary(tabs: [String]) -> WorkspaceSummary {
        var s = WorkspaceSummary()
        for t in tabs {
            guard let a = agents[t] else { continue }
            s.live += 1
            if a.phase == .running { s.running += 1 }
            if a.unread { s.anyUnread = true }
            if a.phase == .needsInput { s.anyNeedsInput = true; s.needsInput += 1 } else if a.unread { s.unread += 1 }
        }
        return s
    }
}
