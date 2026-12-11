import AppKit
import MeumCore
import SwiftUI

/// Help ▸ …: one small window with the things meum's surface doesn't say on its own (gestures, what the dots mean,
/// the command line tool and who may use it, how to uninstall). Each Help menu item opens it at its topic.
@MainActor
final class HelpWindowController: NSObject {
    enum Topic: String, CaseIterable { case start, dots, groups, cli, uninstall }

    let nav = ScrollTarget()
    private let socket: String
    private var window: NSWindow?

    init(socket: String) { self.socket = socket }

    /// The bundled CLI, the path other shells and Claude Code need.
    static var cliPath: String {
        Bundle.main.resourceURL?.appendingPathComponent("bin/meum").path
            ?? "/Applications/\(Product.name).app/Contents/Resources/bin/meum"
    }

    static var mcpCommand: String { "claude mcp add --scope user meum -- \(cliPath) mcp" }

    func show(_ topic: Topic) {
        if window == nil {
            let host = NSHostingController(rootView: HelpView(nav: nav, socket: socket))
            let w = NSWindow(contentViewController: host)
            w.title = "\(Product.name) Help"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.setContentSize(NSSize(width: 520, height: 600))
            w.isReleasedWhenClosed = false
            w.center()
            w.setFrameAutosaveName("HelpWindow")
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        nav.target = topic.rawValue
    }

    var isVisible: Bool { window?.isVisible ?? false }
    var windowNumber: Int? { window?.windowNumber }
}

/// Where a scrolling form or page should go next (a section id); the view scrolls there and clears it.
final class ScrollTarget: ObservableObject {
    @Published var target: String?
}

struct HelpView: View {
    @ObservedObject var nav: ScrollTarget
    let socket: String
    @State private var copied: String?

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                Section("Getting started") {
                    bullet("A workspace is one project: its cards sit side by side, and each card holds tabs (terminals, or widgets such as a browser).")
                    bullet("New tabs, splits and widgets are in the Terminal menu; every shortcut is next to its menu item and can be changed in Settings ▸ Shortcuts.")
                    bullet("Terminal ▸ Zoom Card (⇧⌘↩) lets the focused card fill the workspace; press it again, or move to another card, to bring the others back.")
                    bullet("Drag a tab onto another card to move it, or onto a card's edge to split it. Double-click the gap between two cards to make them the same size.")
                    bullet("Workspace ▸ Go to Workspace… (⌘P) finds a workspace or a tab as you type: part of its name, folder, group, labels or Claude session name. Return goes there; with nothing typed, Return goes back to the workspace you were in before.")
                    bullet("In the sidebar, ⌘-click and ⇧-click select several workspaces; right-click for groups, colour and pin. Workspace ▸ New Workspace (or +) adds one.")
                    bullet("Your terminals keep running when meum quits, and come back when it starts again.")
                    bullet("⌘, opens Settings.")
                }
                .id(HelpWindowController.Topic.start.rawValue)

                Section("Links in terminals") {
                    bullet("Hold ⌘ over a web address, a file path (with :line:column) or a folder: it is underlined, and a line at the bottom says what a click does.")
                    bullet("⌘-click opens it: a web page in your browser (a local one, such as localhost, in a browser tab beside the terminal), a file in its app or editor at the line, a folder in Finder. A click never runs a script or an app; those open as text or show in Finder.")
                    bullet("⇧⌘-click does the other thing: a web page beside the terminal (or a local one in your browser), a file shown in Finder, a new terminal tab in a folder.")
                    bullet("Right-click a link for both, plus Copy. Terminal ▸ Open Link… (⇧⌘O) puts a letter on every link on screen: type it to open the link, ⇧ and the letter for the other action, Esc to cancel.")
                    bullet("Relative paths are looked up from the terminal's folder, then from Claude's. Settings ▸ Terminal ▸ Open files in picks the editor for text files.")
                }

                Section("What the dots and labels mean") {
                    bullet("The dots need meum's Claude hooks (Settings ▸ Claude hooks ▸ Install).")
                    legend(.systemOrange, "Claude is waiting for you: a permission or a question")
                    legend(.systemGreen, "Claude is working (on a tab)")
                    legend(.systemBlue, "Claude finished a turn you started and you haven't looked yet (a turn only a delivered message or a background task started stays grey)")
                    legend(NSColor(white: 0.6, alpha: 1), "Claude is idle")
                    HStack(spacing: 8) {
                        Circle().stroke(Color(nsColor: NSColor(white: 0.6, alpha: 1)), lineWidth: 1.2).frame(width: 7, height: 7)
                        Text("A ring on a tab: Claude runs there, but meum hears nothing from it (no hooks in that profile, or it started before they were installed). For a config folder other than ~/.claude*: meum hooks install --config-dir <folder>")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    bullet("In the sidebar each Claude session in a workspace is one dot, coloured as on its tab: orange, blue, green or grey. A folded group shows its most urgent one. Workspace ▸ Go to Next Waiting Session (⌘J) shows the next tab where Claude waits for you, then the next finished one you haven't read. Workspace ▸ Replies… (⇧⌘J) shows what each session answered since you last wrote to it, without going there. Terminal ▸ Show Session Summary (⌥⌘J) turns one Claude tab into its summary: its state and last line at the top, its replies below when the card has room; the terminal runs on underneath, and Return or the Terminal button brings it back.")
                    bullet("Terminal ▸ Put Tab to Sleep stops a Claude tab's session when it is neither working nor waiting for you; right-click a workspace to put all its Claude tabs to sleep. A sleeping tab keeps its place and shows its summary, and uses no memory or processor. Wake, Return or the same menu resumes the session where it stopped.")
                    bullet("Chips on a tab are labels the Claude session in it set on itself; chips on a sidebar row are the workspace's own labels. meum doesn't check who set them.")
                }
                .id(HelpWindowController.Topic.dots.rawValue)

                Section("Groups kept elsewhere") {
                    bullet("Settings ▸ Groups takes two commands: one that reads which project each folder belongs to and which group that project is in, and one that saves a change you make. With both set, the sidebar's groups follow your projects on every Mac that uses the same commands.")
                    bullet("Both run as `$SHELL -l -c '<command>'` in your home folder, get JSON on stdin and answer JSON on stdout. Exit status 0 is success; anything else, or no answer within 20 seconds, fails, and the first line of stderr is shown as the reason.")
                    bullet("Read, stdin: `{\"folders\": [\"/abs/path\", …]}`. Answer: `{\"folders\": {\"/abs/path\": {\"project\": \"…\", \"group\": {\"id\": \"…\", \"name\": \"…\"} or null} or null}, \"groups\": [{\"id\", \"name\"}, …]}`. A folder mapped to null belongs to no project; a folder left out couldn't be looked up, and nothing changes for it. A linked group whose id is missing from `groups` is unlinked and kept here.")
                    bullet("Save, stdin, one change per call: `{\"folder\": \"/abs/path\", \"group\": {\"id\": \"…\"}}` (into an existing group), `{\"folder\": …, \"group\": {\"name\": \"…\"}}` (into a new group), `{\"folder\": …, \"group\": null}` (out of its group), or `{\"rename\": {\"id\": \"…\", \"name\": \"…\"}}`. Answer: `{\"group\": {\"id\", \"name\"} or null}`.")
                    bullet("Only what you do in the sidebar is saved: a drag, a new group, a rename, taking a workspace out. A change that can't be saved waits in a queue (it survives a restart), shows “!” on its group or row with the reason, and is sent again at the next read; nothing is undone here. A read is taken only when nothing is waiting.")
                    bullet("A workspace's folder is its home folder on this Mac. Right-click ▸ Keep Apart from Its Project's Group keeps one where you put it, on this Mac only (⊘ on its row); nothing about it is saved.")
                }
                .id(HelpWindowController.Topic.groups.rawValue)

                Section("Command line tool, Claude Code and control socket") {
                    bullet("In every meum tab the `meum` command is on the PATH: type `meum help` for everything it can do.")
                    LabeledContent("Elsewhere") {
                        HStack {
                            Text(HelpWindowController.cliPath).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            Button("Copy") { copy(HelpWindowController.cliPath, as: "path") }
                        }
                    }
                    bullet("To let every Claude Code session use meum (its own labels, the workspace's name and icon, widgets), add meum's MCP server once:")
                    HStack {
                        Text(HelpWindowController.mcpCommand).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        Button("Copy") { copy(HelpWindowController.mcpCommand, as: "command") }
                    }
                    bullet("Any program running as you can use meum through its control socket: open tabs, type or paste into terminals, set labels and status. The socket is only open to your user:")
                    Text(socket).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    bullet("Another app can bring a Claude session's tab to the front with the link meum://focus?claude=ID, or with `meum tab focus --claude-id ID`. `meum tree` shows each session's id. Every tab's programs also get $TERMINAL_FOCUS_URL, a link to that very tab, to hand on with a question they ask you.")
                    bullet("Any app can open a file in its default app with the link meum://open?path=/absolute/path (a button on a web page that opens a local brief in your Markdown reader, say), but only when the file lies in a folder listed under Settings ▸ Folders that links may open and has one of the allowed suffixes (md, txt, pdf unless you change them).")
                    bullet("The link meum://settings?pane=widgets opens Settings at Widgets (also shortcuts, hooks); a widget's Update entry can use it.")
                    if let copied { Text("Copied the \(copied) to the clipboard.").font(.caption).foregroundStyle(.secondary) }
                }
                .id(HelpWindowController.Topic.cli.rawValue)

                Section("Uninstall") {
                    bullet("1. Remove the Claude hooks: `meum hooks uninstall --yes` in a meum tab (each settings.json keeps a backup).")
                    bullet("2. End the terminals: close their tabs, or turn off Settings ▸ Behaviour ▸ Reattach running sessions on launch and start meum once more.")
                    bullet("3. Quit meum and move meum.app to the Trash.")
                    bullet("4. Delete ~/.local/state/meum, ~/.local/share/meum and ~/.local/bin/meum-hook.")
                    bullet("If you added the MCP server (Help ▸ Set Up for Claude Code… does): `claude mcp remove --scope user meum`, once per Claude profile.")
                    bullet("If meum linked its command into your shells: delete ~/.local/bin/meum.")
                }
                .id(HelpWindowController.Topic.uninstall.rawValue)
            }
            .formStyle(.grouped)
            .frame(minWidth: 440, minHeight: 360)
            .onAppear { scroll(proxy) }
            .onChange(of: nav.target) { _ in scroll(proxy) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let t = nav.target else { return }
        DispatchQueue.main.async {
            withAnimation { proxy.scrollTo(t, anchor: .top) }
            nav.target = nil
        }
    }

    private func copy(_ s: String, as what: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        copied = what
    }

    private func bullet(_ s: String) -> some View {
        Text(.init(s)).fixedSize(horizontal: false, vertical: true)
    }

    private func legend(_ c: NSColor, _ s: String) -> some View {
        HStack(spacing: 8) {
            Circle().fill(Color(nsColor: c)).frame(width: 8, height: 8)
            Text(s)
        }
    }
}
