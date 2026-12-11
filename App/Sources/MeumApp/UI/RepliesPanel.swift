import AppKit
import MeumControl
import SwiftUI

/// Workspace ▸ Replies… (⇧⌘J): what each Claude session answered since the person last wrote to it, without going
/// there. Left the sessions (waiting for you first, then unread, then the rest), right the turns of the selected one.
/// ↑↓ move, Return goes to the tab, Escape or a click elsewhere closes. Reading here marks nothing read; going there does.
/// A session that asked something (a question with options, or a last answer ending in a question) gets a reply field:
/// what the person types there is pasted into that tab with Return, after checking the same question is still open
/// (`ReplyField` in MeumControl has the rules). Nothing from the session is ever put into the field.
@MainActor
final class RepliesController {
    private weak var controller: WorkspaceController?
    private var panel: SwitcherPanel?
    private let model = RepliesModel()

    init(controller: WorkspaceController) { self.controller = controller }

    var isOpen: Bool { panel?.isVisible == true }
    func toggle() { isOpen ? close() : open() }

    func open() {
        guard let c = controller else { return }
        if panel == nil { build() }
        guard let panel else { return }
        model.notes = [:]   // a note speaks of the question it was sent to; drafts stay
        model.load(from: c)
        let f = c.window.frame
        let w = min(980, f.width - 80), h = min(620, f.height - 120)
        panel.setFrame(NSRect(x: f.midX - w / 2, y: f.maxY - h - 70, width: w, height: h), display: true)
        if panel.parent == nil { c.window.addChildWindow(panel, ordered: .above) }
        if c.background { panel.orderFront(nil) } else { panel.makeKeyAndOrderFront(nil) }
    }

    func close(refocus: Bool = true) {
        guard let panel, panel.isVisible else { return }
        controller?.window.removeChildWindow(panel)
        panel.orderOut(nil)
        if refocus {
            controller?.window.makeKey()
            controller?.focusTerminal()
        }
    }

    func go(to tab: UUID) {
        close(refocus: false)
        _ = controller?.selectTab(tab)
        controller?.window.makeKey()
    }

    /// Sends what the person typed for `tab`, if the session still asks what the panel showed.
    func send(_ tab: UUID) {
        guard let c = controller, let s = model.sessions.first(where: { $0.tab == tab }), let shown = s.offer,
              let text = ReplyField.text(model.drafts[tab] ?? "") else { return }
        model.notes[tab] = nil
        let path = s.transcript, key = s.session, shownAt = s.statusAt
        let zmx = c.sessions, zmxName = c.sessions.name(for: tab)
        Task.detached(priority: .userInitiated) {
            let (log, record) = RepliesModel.read(transcript: path, session: key)
            // the tab's terminal: the pty its zmx session runs the shell and Claude on
            let tty = zmx.pids()[zmxName].flatMap(HookOrigin.ttyName(of:))
            await MainActor.run { [weak self] in
                guard let self else { return }
                let phase = c.agents.state(forTab: tab).flatMap { AgentPhase(rawValue: $0.phase.rawValue) }
                let now = phase.flatMap { p in log.flatMap { ReplyField.offer(phase: p, record: record, log: $0) } }
                // a status written since the panel showed the question (a background agent's prompt, say) is a change
                guard now == shown, let record, let shownAt, record.statusUpdatedAt == shownAt else {
                    let why = now != shown ? "it no longer asks what the panel showed"
                        : record == nil ? "Claude Code has no record of session \(key?.id ?? "unknown")"
                        : shownAt == nil || record?.statusUpdatedAt == nil ? "the record has no status time to compare"
                        : "the record's status changed since the panel showed it"
                    Log.info("reply field: tab \(tab): \(why); nothing sent")
                    self.model.notes[tab] = "The session moved on; nothing was sent."
                    self.model.load(from: c)
                    return
                }
                let t = c.store.state.workspaces.lazy.flatMap(\.allTabs).first { $0.id == tab }
                guard let t, !t.isWidget, t.remote == nil, let surface = c.surface(forTab: tab) else {
                    self.model.notes[tab] = "meum can't type into this tab; nothing was sent. Return goes there."
                    return
                }
                // checked last, right before the paste: Claude itself reads this tab's keyboard, not the shell
                let proc = record.pid.flatMap(TerminalForeground.process)
                let why = record.pid == nil
                    ? (record.kind != "interactive" ? "its record is not an interactive session's (kind \(record.kind ?? "none"))"
                        : "its record names no process of its own (no pid, or a file not named after it)")
                    : TerminalForeground.refusal(proc, tty: tty, sessionStarted: record.startedAt)
                if let why {
                    Log.info("reply field: Claude of session \(record.sessionID) (pid \(record.pid.map(String.init) ?? "none")) doesn't read tab \(tab)'s keyboard: \(why); nothing sent")
                    self.model.notes[tab] = "Claude isn't running in this tab; nothing was sent."
                    return
                }
                surface.insertPasted(text: text, submit: true)
                Log.info("reply field: sent \(text.count) characters to tab \(tab) (session \(record.sessionID), Claude pid \(record.pid.map(String.init) ?? "none") on \(tty ?? "?"))")
                self.model.drafts[tab] = nil
                self.model.notes[tab] = "Sent."
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    guard let self, self.isOpen, let c = self.controller else { return }
                    self.model.load(from: c)
                }
            }
        }
    }

    func debugSelect(_ tab: UUID) { model.selected = tab }
    func debugDraft(_ tab: UUID, _ text: String) { model.drafts[tab] = text }
    func debugShot() -> Data? {
        guard let v = panel?.contentView, isOpen, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
        v.cacheDisplay(in: v.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    var debugState: [String: Any] {
        ["open": isOpen, "selected": model.selected?.uuidString ?? "",
         "sessions": model.sessions.map { ["tab": $0.tab.uuidString, "title": $0.title, "state": $0.state,
                                           "turns": $0.log?.turns.count ?? -1, "offer": Self.offerName($0.offer)] },
         "notes": Dictionary(uniqueKeysWithValues: model.notes.map { ($0.key.uuidString, $0.value) })]
    }

    static func offerName(_ o: ReplyField.Offer?) -> String {
        switch o {
        case .menu(let q): return "menu:" + q.toolUseID
        case .prompt(let end): return "prompt:" + end
        case nil: return ""
        }
    }

    private func build() {
        let p = SwitcherPanel(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.appearance = NSAppearance(named: .darkAqua)
        p.onResign = { [weak self] in self?.close(refocus: false) }
        let fx = NSVisualEffectView()
        fx.material = .hudWindow
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 14
        fx.layer?.masksToBounds = true
        fx.layer?.borderWidth = 0.5
        fx.layer?.borderColor = NSColor(white: 1, alpha: 0.15).cgColor
        let host = NSHostingView(rootView: RepliesView(model: model, go: { [weak self] in self?.go(to: $0) },
                                                       close: { [weak self] in self?.close() },
                                                       send: { [weak self] in self?.send($0) }))
        host.frame = fx.bounds
        host.autoresizingMask = [.width, .height]
        fx.addSubview(host)
        p.contentView = fx
        panel = p
    }
}

@MainActor
final class RepliesModel: ObservableObject {
    struct Session: Identifiable {
        var tab: UUID
        var title: String
        var workspace: String
        /// "waiting", "unread", "working", "idle"
        var state: String
        var transcript: String?
        var log: ReplyLog?
        var phase: AgentPhase?
        var session: (id: String, configDir: String?)?
        /// What a reply from here would answer; nil: none (Go to Tab).
        var offer: ReplyField.Offer?
        /// While waiting: what for, in Claude Code's words.
        var waitingFor: String?
        /// When Claude Code's record got the status the offer was made on; a send needs it unchanged.
        var statusAt: TimeInterval?
        var id: UUID { tab }
    }

    @Published var sessions: [Session] = []
    @Published var selected: UUID?
    /// What the person typed per tab, kept while the panel is closed and reopened.
    @Published var drafts: [UUID: String] = [:]
    /// The outcome of the last send per tab.
    @Published var notes: [UUID: String] = [:]

    nonisolated static func read(transcript: String?, session: (id: String, configDir: String?)?) -> (ReplyLog?, ClaudeSessionRecord?) {
        let log = transcript.flatMap { ReplyLog.read(transcript: $0) }
        let record = session.flatMap { ClaudeSessionRecords.record(sessionID: $0.id, configDir: $0.configDir) }
        return (log, record)
    }

    func load(from c: WorkspaceController) {
        var out: [Session] = []
        for ws in c.store.state.workspaces {
            for t in ws.allTabs {
                guard let a = c.agents.state(forTab: t.id) else { continue }
                let state = Self.stateName(a)
                let title = t.title.flatMap { $0.isEmpty ? nil : $0 } ?? URL(fileURLWithPath: t.cwd ?? "~").lastPathComponent
                out.append(Session(tab: t.id, title: title, workspace: ws.name, state: state,
                                   transcript: c.agents.transcriptPath(forTab: t.id),
                                   phase: AgentPhase(rawValue: a.phase.rawValue),
                                   session: c.agents.claudeSession(forTab: t.id)))
            }
        }
        let rank = ["waiting": 0, "unread": 1, "working": 2, "idle": 3]
        out = out.enumerated().sorted { (rank[$0.element.state]!, $0.offset) < (rank[$1.element.state]!, $1.offset) }.map(\.element)
        sessions = out
        if selected == nil || !out.contains(where: { $0.tab == selected }) { selected = out.first?.tab }
        for s in out {
            guard s.transcript != nil else { continue }
            let path = s.transcript, key = s.session, phase = s.phase
            Task.detached(priority: .userInitiated) {
                let (log, record) = Self.read(transcript: path, session: key)
                let offer = phase.flatMap { p in log.flatMap { ReplyField.offer(phase: p, record: record, log: $0) } }
                await MainActor.run { [weak self] in
                    guard let self, let i = self.sessions.firstIndex(where: { $0.tab == s.tab }) else { return }
                    self.sessions[i].log = log ?? ReplyLog()
                    self.sessions[i].offer = offer
                    self.sessions[i].waitingFor = record?.status == .waiting ? record?.waitingFor : nil
                    self.sessions[i].statusAt = record?.statusUpdatedAt
                }
            }
        }
    }

    static func stateName(_ a: TabAgentState?) -> String {
        guard let a else { return "none" }
        return a.phase == .needsInput ? "waiting" : a.unread ? "unread" : a.phase == .running ? "working" : "idle"
    }

    func move(_ d: Int) {
        guard !sessions.isEmpty else { return }
        let i = sessions.firstIndex { $0.tab == selected } ?? 0
        selected = sessions[(i + d + sessions.count) % sessions.count].tab
    }
}

struct RepliesView: View {
    @ObservedObject var model: RepliesModel
    var go: (UUID) -> Void
    var close: () -> Void
    var send: (UUID) -> Void
    @FocusState private var focused: Bool
    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(model.sessions) { s in row(s).id(s.tab) }
                    }
                    .padding(8)
                }
                .onChange(of: model.selected) { _, v in if let v { proxy.scrollTo(v) } }
            }
            .frame(width: 280)
            Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1)
            detail
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.upArrow) { guard !fieldFocused else { return .ignored }; model.move(-1); return .handled }
        .onKeyPress(.downArrow) { guard !fieldFocused else { return .ignored }; model.move(1); return .handled }
        .onKeyPress(.return) {
            guard !fieldFocused else { return .ignored }
            if let t = model.selected { go(t) }
            return .handled
        }
        .onKeyPress(.escape) { close(); return .handled }
    }

    private func row(_ s: RepliesModel.Session) -> some View {
        let sel = s.tab == model.selected
        return HStack(spacing: 8) {
            Circle().fill(Self.color(s.state)).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(s.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(Self.line(s)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(sel ? Color.accentColor.opacity(0.35) : .clear))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { go(s.tab) }
        .onTapGesture { model.selected = s.tab }
    }

    @ViewBuilder private var detail: some View {
        if let s = model.sessions.first(where: { $0.tab == model.selected }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("\(s.workspace) ▸ \(s.title)").font(.system(size: 12)).foregroundStyle(.secondary)
                        Spacer()
                        Text("Return goes there").font(.system(size: 11)).foregroundStyle(.tertiary)
                    }
                    if let recap = s.log?.recap {
                        Text(recap).font(.system(size: 12)).italic().foregroundStyle(.secondary)
                    }
                    if let log = s.log {
                        if log.turns.isEmpty { Text("Nothing since you last wrote.").foregroundStyle(.secondary) }
                        ForEach(Array(log.turns.enumerated()), id: \.offset) { _, t in ReplyTurnView(turn: t) }
                        reply(s)
                    } else if s.transcript == nil {
                        Text("meum doesn't know this session's transcript yet.").foregroundStyle(.secondary)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
        } else {
            Text("No Claude sessions.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The reply field when the session asks something meum can answer for the person, else (while it waits) a line
    /// saying the answer is given in its tab.
    @ViewBuilder private func reply(_ s: RepliesModel.Session) -> some View {
        if let offer = s.offer {
            VStack(alignment: .leading, spacing: 8) {
                if case .menu(let q) = offer {
                    // a press on the question goes to the session that asked it
                    Button { go(s.tab) } label: {
                        (Text(q.question) + Text("  \u{2197}").foregroundColor(.secondary))
                            .font(.system(size: 13, weight: .semibold)).multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    .help("Go to the tab that asks this")
                    .onHover { $0 ? NSCursor.pointingHand.push() : NSCursor.pop() }
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(q.options.enumerated()), id: \.offset) { _, o in
                            (Text("•  ") + Text(o.label) + Text(o.detail.map { "  \($0)" } ?? "").foregroundColor(.secondary))
                                .font(.system(size: 12))
                        }
                    }
                }
                HStack(spacing: 8) {
                    TextField(offer.isMenu ? "Your answer" : "Your reply", text: Binding(
                        get: { model.drafts[s.tab] ?? "" }, set: { model.drafts[s.tab] = $0 }))
                        .textFieldStyle(.roundedBorder)
                        .focused($fieldFocused)
                        .onSubmit { send(s.tab) }
                    Button("Send") { send(s.tab) }
                        .disabled(ReplyField.text(model.drafts[s.tab] ?? "") == nil)
                }
                Text(offer.isMenu ? "sent as your answer in words" : "sent to the session as your next message")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                if let note = model.notes[s.tab] { Text(note).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.15)))
        } else if s.state == "waiting" {
            VStack(alignment: .leading, spacing: 4) {
                Button { go(s.tab) } label: {
                    Text("Waits for you in its tab" + (s.waitingFor.map { " (\($0))" } ?? "") + ".")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Go to its tab")
                Button("Go to Tab") { go(s.tab) }
                if let note = model.notes[s.tab] { Text(note).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
        } else if let note = model.notes[s.tab] {
            Text(note).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    static func who(_ t: ReplyTurn) -> String {
        switch t.startedBy {
        case "person": return "You asked"
        case "message": return "A delivered message"
        case "task": return "A background task"
        default: return "Something else"
        }
    }

    static func line(_ s: RepliesModel.Session) -> String {
        let last = s.log?.turns.last { $0.answer != nil }?.answer?.split(separator: "\n").first.map(String.init)
        switch s.state {
        case "waiting": return "waits for you" + (last.map { " · \($0)" } ?? "")
        case "working": return "working"
        default: return last ?? (s.log == nil ? "…" : "nothing new")
        }
    }

    static func color(_ state: String) -> Color {
        switch state {
        case "waiting": return Color(nsColor: .systemOrange)
        case "unread": return Color(nsColor: .systemBlue)
        case "working": return Color(nsColor: .systemGreen)
        default: return Color.white.opacity(0.45)
        }
    }

    static func time(_ iso: String?) -> String? {
        guard let iso else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let d = f.date(from: iso) else { return nil }
        let r = RelativeDateTimeFormatter()
        r.unitsStyle = .short
        return r.localizedString(for: d, relativeTo: Date())
    }
}

/// One turn: who started it and when, the person's prompt, and the answer it ended with.
struct ReplyTurnView: View {
    var turn: ReplyTurn

    var body: some View {
        let t = turn
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(RepliesView.who(t)).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                if let at = RepliesView.time(t.startedAt) { Text(at).font(.system(size: 11)).foregroundStyle(.tertiary) }
            }
            if let p = t.prompt { Text(p).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(3) }
            if let a = t.answer {
                Text(AnswerLinks.shown((try? AttributedString(markdown: a, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(a)))
                    .font(.system(size: 13))
            } else if t.endedAt == nil {
                Text("working…").font(.system(size: 12)).foregroundStyle(.tertiary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(t.startedBy == "person" ? 0.07 : 0.03)))
        .environment(\.openURL, OpenURLAction { Self.openAnswerLink($0) })
    }

    /// A link in an answer is the session's text, not the person's: only a web address opens, in its installed app.
    /// `AnswerLinks.shown` already turned every other link into text saying why; this refusal is the backstop.
    static func openAnswerLink(_ url: URL) -> OpenURLAction.Result {
        guard AnswerLinks.opens(url) else {
            Log.info("answer link not opened (only web addresses open): \(url.absoluteString.prefix(200))")
            return .discarded
        }
        InstalledAppOpen.open(url)
        return .handled
    }
}

extension ReplyField.Offer {
    var isMenu: Bool { if case .menu = self { return true } else { return false } }
}
