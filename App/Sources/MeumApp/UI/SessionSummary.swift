import AppKit
import MeumControl
import MeumCore
import SwiftUI

/// A Claude tab shown as its session's summary instead of its terminal (⌥⌘J, the tab's own switch; the terminal runs
/// on underneath). At the top its state and one line, what it last answered; below, when the card has room, its
/// replies since the person last wrote. A small card shows only the top: that is the collapsed widget.
@MainActor
final class SessionSummaryModel: ObservableObject {
    let tab: UUID
    @Published var title = ""
    /// "waiting", "unread", "working", "idle", or "none" (no Claude session known in this tab)
    @Published var state = "none"
    @Published var log: ReplyLog?
    /// Set while the tab is asleep: when it went to sleep.
    @Published var asleepSince: String?
    private var transcript: String?
    private var loadedFor: String?

    init(tab: UUID) { self.tab = tab }

    /// Called whenever the tab's chrome refreshes; reads the transcript again only when the state or file changed.
    func update(title: String, agent: TabAgentState?, transcript: String?, asleep: TabSleep? = nil) {
        if self.title != title { self.title = title }
        if asleepSince != asleep?.since { asleepSince = asleep?.since }
        let s = asleep.map { $0.unread == true ? "unread" : "asleep" } ?? RepliesModel.stateName(agent)
        if state != s { state = s }
        self.transcript = transcript
        let key = "\(s)|\(transcript ?? "")"
        guard key != loadedFor else { return }
        loadedFor = key
        guard let path = transcript else { log = nil; return }
        Task.detached(priority: .utility) {
            let l = ReplyLog.read(transcript: path) ?? ReplyLog()
            await MainActor.run { [weak self] in
                guard let self, self.loadedFor == key else { return }
                self.log = l
            }
        }
    }

    /// The one line: what the session last answered (first line), or what it is doing.
    var line: String {
        let last = log?.turns.last { $0.answer != nil }
        let text = last?.answer?.split(separator: "\n").first.map(String.init)
        switch state {
        case "none": return "No Claude session in this tab yet."
        case "asleep" where text == nil: return "asleep; Wake resumes the session"
        case "working": return text.map { "working · last: \($0)" } ?? "working"
        default: return text ?? (log == nil ? "…" : "nothing since you last wrote")
        }
    }

    var lastAt: String? { RepliesView.time(log?.turns.last { $0.endedAt != nil }?.endedAt) }
}

struct SessionSummaryView: View {
    @ObservedObject var model: SessionSummaryModel
    var showTerminal: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().opacity(0.4)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let recap = model.log?.recap {
                        Text(recap).font(.system(size: 12)).italic().foregroundStyle(.secondary)
                    }
                    ForEach(Array((model.log?.turns ?? []).enumerated()), id: \.offset) { _, t in ReplyTurnView(turn: t) }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.black.opacity(0.15))
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.return) { showTerminal(); return .handled }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(RepliesView.color(model.state)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(model.asleepSince != nil ? (model.state == "unread" ? "Asleep, not read yet" : "Asleep")
                         : Self.stateWord(model.state)).font(.system(size: 12, weight: .semibold))
                    if let since = model.asleepSince, let at = RepliesView.time(since) {
                        Text("since \(at)").font(.system(size: 11)).foregroundStyle(.tertiary)
                    }
                    if let at = model.lastAt { Text(at).font(.system(size: 11)).foregroundStyle(.tertiary) }
                }
                Text(model.line).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if model.asleepSince != nil {
                Button("Wake", action: showTerminal).controlSize(.small)
                    .help("Resume the session in this tab's terminal (Return)")
            } else {
                Button("Terminal", action: showTerminal).controlSize(.small)
                    .help("Show the terminal again (⌥⌘J or Return)")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    static func host(model: SessionSummaryModel, showTerminal: @escaping () -> Void) -> NSView {
        NSHostingView(rootView: SessionSummaryView(model: model, showTerminal: showTerminal))
    }

    static func stateWord(_ s: String) -> String {
        switch s {
        case "waiting": return "Waits for you"
        case "unread": return "Done, not read yet"
        case "working": return "Working"
        case "idle": return "Done"
        default: return "No session"
        }
    }
}
