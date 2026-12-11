# meum architecture

How meum is put together: its parts, paths, model, control channel and app. The name appears in exactly one place
per layer:
- `Product.name` in MeumCore
- the bundle id `io.github.mcurses.meum`
- the CLI target name
- the env prefix `MEUM_`

Read first: `docs/design/sidebar-widgets-extensibility.md` (principles, layers) and the spike results in
`docs/research/2026-11-02-cmux-fork-or-replace.md` and `docs/research/spike-*.md`.

## Parts

| Part | Where | Depends on |
|---|---|---|
| Model, layout tree, persistence (host-free) | `Sources/MeumCore` | Foundation only |
| Control channel: wire protocol, socket server/client, event bus, agent tracker, resume builder, hook installer (host-free) | `Sources/MeumControl` | MeumCore (only `Product`, ids) |
| `meum` CLI | `Sources/meum` | MeumControl |
| `meum-hook` (POSIX sh); on SessionStart, once meum took the event, it prints two lines, which Claude Code adds to the session's context: that the session runs in a meum tab, and what it can label. While meum's answer has `noIcon` or `noColor` set (the workspace has no icon or colour yet), it adds a line worded by the `agentIconAsk` setting: `set` asks the session to set them now, on SessionStart and every UserPromptSubmit; `suggest` (the default) tells it once, at SessionStart, that it may | `Resources/bin/meum-hook` | `nc` |
| The app: AppKit/SwiftUI, libghostty bridge, container window, cards, tabs, sidebar, widgets, zmx sessions, the app's `ControlHandler` | `App/` | MeumCore, MeumControl, MeumKit, GhosttyKit, zmx |
| Widget API (what a native widget links against) | `Sources/MeumKit` | AppKit |
| Build scripts | `scripts/setup.sh` (vendor Ghostty + zmx), `scripts/build-app.sh` (assemble `build/meum.app`) | |

## Paths and environment

- **State dir:** `~/.local/state/meum/`, mode 0700. Inside it:
  - `meum.sock`: unix socket, mode 0600
  - `layout.json`: persisted model
  - `settings.json`: the settings (keys: docs/api.md, Settings)
  - `meum.log`
  - `ghostty.generated.conf`, `ghostty.settings.conf`: the Ghostty config meum writes from its settings
  - `widgets/<id>/`: each widget's data folder; `widget-pins.json`: trusted widget hashes (mode 0600)
  - `helpers/`: the logs of widgets' background programs
- **Widgets dir:** `~/.local/share/meum/widgets/`, one folder per installed widget.
- **Env set in every tab's shell:**
  - `MEUM_SOCKET`
  - `MEUM_WORKSPACE`: workspace UUID
  - `MEUM_TAB`: tab UUID
  - `TERMINAL_FOCUS_URL`: `meum://focus?tab=<tab UUID>`, a link any program may hand on to bring the person to this tab
  - `MEUM_CLI`: the `meum` command of the app that runs the tab (the Claude Code plugin's MCP server uses it)
  - `PATH` with the bundle's `bin/` (`meum`, `meum-hook`) in front
  - `TERM=xterm-ghostty`, `COLORTERM=truecolor`
  - `GHOSTTY_RESOURCES_DIR` from the bundle
- **Env of a widget's background program:** meum's own plus `MEUM_SOCKET`, `MEUM_WIDGET_ID`, `MEUM_WIDGET_DIR`,
  `MEUM_WIDGET_DATA` (WidgetHelpers.swift).
- **Env and flags the app reads at launch** (tests and test copies; AppOptions.swift lists them): `MEUM_STATE_DIR`,
  `MEUM_WIDGETS_DIR`, `MEUM_ZMX_PREFIX`, `MEUM_ZMX`, `MEUM_FRAME`, `MEUM_AUTOQUIT`, `MEUM_BACKGROUND`,
  `MEUM_DEBUG_DIR`, `MEUM_DEBUG_RESUME`, `MEUM_UPDATE_FEED`.
- **Env removed from every tab** (`ProcessEnvironment.scrub`, before libghostty starts): every inherited
  `CLAUDE*` variable (a meum started from inside Claude Code must not make a `claude` in a tab think it is nested
  or bind it to another profile), `CMUX_*`, `GHOSTTY_*` (re-set from the bundle), `MEUM_*`, `TERMINFO`,
  `ZMX_SESSION`, `TERM_PROGRAM*`, `TMUX*`, `ITERM_SESSION_ID`, `TERM_SESSION_ID`.
- **zmx session name per tab:** `meum-<first 12 hex chars of tab UUID>`. The bundled zmx is used.

## Model (MeumCore)

```
AppState      { version, workspaces: [Workspace], groups: [WorkspaceGroup], selectedWorkspaceID: UUID? }
Workspace     { id, name, color: String? (hex), icon: String?, pinned: Bool, metadata: [String: String]?, cwd: String?,
                root: LayoutNode?, focusedCardID: UUID?, group: UUID?, labels: [String]?,
                folders: [ProjectFolder]?, livesOn: WorkspacePlace?, ownWorkingCopy: Bool? }   // nil: the defaults
ProjectFolder { id (its git remote URL, else "name:<name>"), name, remote: String?, paths: [machine: path], setup: String? }
WorkspacePlace = .thisMachine | .anotherMachine(UUID) | .both(UUID)
Machine       { id, name, host }                                // in Settings.machines; "this machine" is implicit
WorkspaceGroup { id, name, collapsed: Bool }                    // a collapsible group of rows in the sidebar
LayoutNode    = .split(Split) | .card(Card)
Split         { id, axis: .horizontal | .vertical, ratio: Double (0.1…0.9), first: LayoutNode, second: LayoutNode }
Card          { id, tabs: [Tab], selectedTabID: UUID }          // a tiled "window" with a tab strip
Tab           { id, title: String?, cwd: String?, command: String?, agent: AgentSnapshot?,
                widget: String?, widgetConfig: String? }   // widget: a widget tab instead of a terminal
AgentSnapshot { sessionID: String, configDir: String?, transcriptPath: String?, cwd: String?, projectDir: String?,
                name: String?, labels: [String]? }   // for reboot resume; projectDir: where it was started
```

- Value types, `Codable`, `Equatable`, `Sendable`.
- The layout is a binary split tree (BSP) of cards. Splitting a card replaces it with a split holding the old card
  and a new one.
- Closing the last tab of a card removes the card and collapses its parent split.
- Pure functions, unit-tested:
  - geometry: `frames(in: CGRect, gap:) -> [UUID: CGRect]`
  - mutations: split, close, move focus by direction, resize a split, reorder workspaces
- Persistence: JSON at `layout.json`, atomic write, saved on every structural mutation. The model carries a
  `version` field.

### Places: where a workspace lives (`Places.swift`, `WorkspaceTransfer.swift`)

- A workspace lists its folders in order; the first is its home (`cwd` follows it). A folder's identity is its git
  remote URL, else its name, so two workspaces listing the same remote share one record (setup command); each keeps
  its own path on this machine. A workspace saved before folders gets its list from `cwd` at load (none when `cwd` is
  the home folder); old files decode unchanged.
- It lives on this machine (default), another machine, or both. Another machine is refused, with a sentence why,
  while any folder has no git remote. "Own working copy per session" defaults to off on this machine only, on
  otherwise.
- Export writes definitions (name, colour, icon, folders with remote and setup, place, the machines named, no paths).
  Import is content, not consent: `ImportPlan` lists the workspaces, the machine hosts and the setup commands a file
  carries; the app adds them only after the person confirms in a sheet, and runs nothing.
- A machine (Settings ▸ Machines) is a name, an ssh host and, optionally, one attach command (`screen -dr {name}`,
  `tmux attach -t {name}`; `{name}` and `{path}` are filled in POSIX-quoted). The attach command is not exported.
- Clone on <machine> (`RemoteCommands.swift`, `CloneSheet.swift`, from "Where it lives…"): the sheet shows the two
  commands and runs them as soon as the person opens it, at the default path `~/code/<repo>`; a setup command read
  from an imported file (`setupImported`, cleared when it runs once or is edited in the workspace sheet) waits instead,
  with the path editable, for the person's press. Each runs as
  `/usr/bin/ssh -o BatchMode=yes -T -- <host> '<command>'` through `Process` (no local shell; the host is one argv
  element after `--`; no forwarding options), streaming the output into the sheet:
  `git clone -- '<remote>' <path>`, then `cd <path> && <setup>`. A clone that exits 0 records its path on that
  machine in the folder record (`paths[<machine id>]`); a setup that exits 0 records that it ran there
  (`setupDone`). A failed clone records nothing; a failed setup leaves it unmarked ("Run Setup on <machine>…" retries).
- Tabs on another machine (`RemoteTab.swift`, from a workspace's context menu): "New Tab on <machine>" (a login shell
  in a folder cloned there, or the home folder) and "Attach to Session on <machine>…" (asks for the session name).
  The tab stores the machine's id, never its host. Its zmx session runs a local `sh` script around
  `ssh -t -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -- <host> [<command>]`, so a dead link is noticed within
  about 45 s. When ssh stops, the tab says "[stopped on <machine>: connection closed]" (exit 255)
  or names the exit code. ssh exiting 0 (the remote shell ended, or the session was detached) closes the tab.
  - An attach tab tries again by itself on a dropped connection (the lid closed, the network changed): the same
    command with `BatchMode=yes`, so an unseen try never stops at a password or host-key prompt; pauses of 2, 4, 8 …
    up to 60 s; it gives up 15 minutes after the drop and then waits for Return. When ssh says the login was refused
    or the host key changed, it stops at once and says so. After the Mac restarted it connects by itself the same way:
    attaching starts nothing new there.
  - A shell tab waits for Return, and says why: a new shell is not the old one, so what ran in it is gone. Only a
    shell tab the person just opened connects at once.
  - Each tab appends its events (connecting, dropped, retry, gave-up, refused, ended) to
    `<state>/remote/<tab>.log`, which counts its reconnects and give-ups. The tab strip shows a chip "on <machine>",
    with "reconnecting", "gave up" or "login refused" while it is down; a remote tab keeps no cwd here.
- What the other machine gets, and what it doesn't: it is passive. meum runs there only the clone, the setup command
  and the tab commands above, each on the person's action in the window. It starts no session, no agent and no daemon there,
  never logs in to Claude or any agent there, and forwards nothing (no `-R`, `-L`, `-W`, no agent or X11 forwarding
  beyond the person's own ssh config): meum's control socket never reaches the other machine, so programs there can't
  drive meum, and meum hears no agent state from there. Passwords and new host keys are answered in a tab (the clone
  sheet's ssh runs without a terminal and says so).
- **Security condition:** no CLI command, MCP tool or socket method sets or changes machines, hosts, attach
  commands, setup commands, folder paths, clone records or where a workspace lives, starts a clone, or opens a tab on
  another machine. These are the person's own acts in meum's window ("Where it lives…", Settings ▸ Machines,
  Import…, the workspace's context menu). `machines` is not a `settings.set` key, and `tab.paste` refuses a tab on
  another machine (no typing into it, no Return to reconnect). The API shows folders, clones and places read-only,
  machines by id and name, never a host or attach command. `PlacesAPITests.testNoControlPathSetsPlaces` holds this.

### Groups kept elsewhere (`GroupLink.swift`, `GroupLinkRunner.swift`)

- Settings ▸ Groups holds two commands (get, set); the link is on only with both. meum knows nothing of what is behind
  them: it passes a workspace's home folder on this Mac and gets back a project address and that project's group.
  The contract is in `GroupLink.swift`'s header and in Help ▸ Groups Kept Elsewhere.
- The runner calls them one at a time, off the main thread, as `$SHELL -l -c` in the home folder with JSON on stdin,
  20 s timeout, stdout capped at 4 MB: first the queue, oldest first, then a read whose answer is applied only when
  nothing was queued meanwhile. It runs at launch, after the person's group acts, when the folders change, when the
  commands change, and every 5 minutes.
- Only the person's acts in the sidebar are sent (`WorkspaceController.personGroups`): a project's other workspaces
  follow a moved one, except those kept apart on this Mac (`Workspace.groupApart`), whose placement is never sent.
  A workspace with no project stays where it was put. Dissolving one of meum's own (unlinked) groups sends nothing.
- A failed write stays in `AppState.groupLinkQueue` (saved, so it survives a restart), is shown as "!" on the group's
  header or, for a workspace taken out of a group, on its row, and is never undone here. A failed read changes
  nothing; a folder left out of an answer is unknown, not "no project"; a group gone there is unlinked and kept.
- **Security condition:** the commands are set only in Settings (`AppSettings.setGroupCommands`); `groupCommands` is
  not a `settings.set` key, and the control API's group methods stay local (nothing they do is sent).

## Control channel (MeumControl)

- **Transport:** unix socket `MEUM_SOCKET`, newline-delimited JSON, one request per line.
  - Request: `{"id": 1, "method": "workspace.list", "params": {…}}`
  - Response: `{"id": 1, "result": …}` or `{"id": 1, "error": {"code": "not_found", "message": "…"}}`
  - The API version is `meum.v1`, returned by `system.ping`.
- **Methods and events v1:** [docs/api.md](../api.md), generated from the doc comments in
  `Sources/MeumControl/ControlHandler.swift` (`MeumMethod`, `MeumEvent`); a test fails when a method or event has
  no comment, or the file is stale. `system.ping` lists the methods a running meum serves.
- **Server:** MeumControl owns the socket and dispatch. The app supplies a
  `ControlHandler` (`func handle(method:params:) async throws -> JSON`). The server knows nothing about AppKit.
- **AgentTracker:** a pure state machine.
  - Input: hook events keyed by tab.
  - Per tab: `{sessionID, configDir, transcriptPath, cwd, phase: running | idle | needsInput, unread: Bool, updatedAt}`.
  - Transitions:
    - `SessionStart` → idle; record the session id, overwriting the old one (fork gives a new id). Source `compact`
      with the same id keeps the phase: an auto-compaction happens mid-turn.
    - `UserPromptSubmit` → running.
    - `Stop` → idle, unread = true unless that tab is focused, and only when the person's own prompt started the turn
      (TurnOrigin reads the transcript's prompt origins since the previous turn's end); a turn only a delivered message
      or a background task's notice started leaves the read state as it was. A `UserPromptSubmit` with such a prompt
      doesn't clear an unread mark either.
    - `Notification(permission_prompt | elicitation_dialog)` → needsInput, unread. `idle_prompt` is ignored: Claude Code
      sends it 60 s after every finished turn, which `Stop` already covers.
    - `PostToolUse` of the main session (no `agent_id`) while needsInput → running: answering a question or a
      permission sends no `UserPromptSubmit`. Ignored in any other phase.
    - `SessionEnd` → remove.
  - Dedupe identical events.
  - Workspace summary: live session count, any unread, any needsInput, and how many sessions need input or are unread
    (the sidebar draws one dot per session).
  - Replies (⇧⌘J, RepliesPanel): ReplyLog reads a session's transcript tail and lists its turns from the person's last
    prompt on (who started each, the answer it ended with) plus Claude Code's own latest recap. Read-only; opening it
    marks nothing read.
  - Session summary (⌥⌘J, `Tab.summary`, SessionSummary.swift): a Claude tab shows its state, its last line and its
    ReplyLog over its terminal, which keeps running hidden. In a small card only the top line shows: the collapsed
    widget of an on-call session.
  - Sleeping tabs (Terminal ▸ Put Tab to Sleep, the sidebar's Put Claude Tabs to Sleep; `Tab.asleep`, a `TabSleep`
    with the time and whether its last answer was unread): the tab's zmx session is killed and the tab gets no
    surface; it shows the session summary instead, read from its stored transcript path. The signal ends the session
    as "other", so the agent snapshot stays. Only a Claude tab on this Mac that is neither working nor waiting for the
    person can sleep. Waking (the summary's Wake button or Return, the menu) clears `asleep`; the next reconcile makes
    a surface whose start command resumes the stored session, as after a restart; a hidden workspace's tab is started
    in the background. Neither the startup resume nor `startIfHidden` starts an asleep tab.
  - `markRead(tab | workspace)`.
- **Resume builder:** `AgentSnapshot` → the shell command to resume:
  `cd <dir> && CLAUDE_CONFIG_DIR=<config dir> claude --resume <id>`, `<dir>` being the folder the session was started
  in (`projectDir`), or its last `cwd` when that is unknown. The `CLAUDE_CONFIG_DIR=` part is left out when the
  dir is `~/.claude`, because setting it explicitly broke login in the spike.
- **Hook installer:** `meum hooks status | install | uninstall [--config-dir DIR …]`.
  - Default target: every `~/.claude*` directory that has a `settings.json` or credentials.
  - It writes one `meum-hook` entry for SessionStart, UserPromptSubmit, Stop, Notification, PostToolUse and SessionEnd.
  - It merges and never clobbers other hooks, it is idempotent, and it backs up `settings.json.bak-<timestamp>`
    before writing.
  - `install` without `--yes` only prints the planned diff.
  - On launch, the installed meum completes its entries in every `~/.claude*` folder that already has some of them,
    so a version that hooks a new event needs no second Install. It only adds events, and it backs up first. It
    leaves the file alone, and says why in the log, when meum's entries there run another command or the file
    would have to be laid out anew. The first install into a folder stays the person's step.
  - Tests run it against temporary folders, never a real `~/.claude*`.
- **First launch and offers** (`ClaudeSetup`, `SetupSheet`, `widget.offer`): no other program writes meum's state
  or folders; meum does its own wiring, asks first where something is written or trusted, and says what it wrote.
  The first start (setting `setupOffered` absent) shows a sheet once with the rows that have something to do: the
  hooks (the code of `meum hooks install`), the MCP entry per Claude config folder (`claude mcp add --scope user`,
  `CLAUDE_CONFIG_DIR` set for every folder but `~/.claude`) and a `~/.local/bin/meum` link when that folder is on the
  login shell's PATH; the last two only from a meum in /Applications or ~/Applications. Not Now and Set Up both end
  the offer; Help ▸ Set Up for Claude Code… reopens it. A tool that arrives later announces itself over the socket:
  `widget.offer {path}` checks the signed bundle where it is and shows a card under the sidebar naming the signing
  team; Install checks a private copy again (same id, library hash and team) and installs it unpinned, so trust is
  still given only in Settings ▸ Widgets. Offers live in memory. Typing into a tab (`tab.paste`) has no gate beyond
  the socket's same-user rule: over a Unix socket meum cannot name the program reliably.

## App (App/)

- **Window: approach A from the floating spike.** One borderless, non-opaque, screen-sized container window per
  display it is on (v1: main screen's `visibleFrame`, following screen changes). It holds:
  - a fixed-width **sidebar card** (built-in sidebar);
  - under it, attached, the **sidebar widget cards** (native widgets, `docs/design/sidebar-widgets-extensibility.md`);
  - the **terminal cards** of the selected workspace, tiled from the BSP with even gaps.

  All cards are rounded and shadowed (use `NSShadow`, not `layer.shadow*`), with the glass background
  (defaults blur 4, tint 0.35). Clicks in gaps pass through (setting
  `gapsCatchClicks`, default false).
- **Card:** a slim tab strip (title, agent dot per tab, close, +) over one libghostty surface (the selected tab).
  Relayout animates the cards in one Core Animation transaction. Terminal surfaces get their final size once, at
  the end.
- **Terminals:**
  - The libghostty bridge is adapted from agterm (github.com/umputun/agterm, MIT; its bridge is itself adapted
    from macterm, MIT): GhosttyApp, callbacks, resources, the surface view with full `NSTextInputClient` input.
    Keep their attribution comments and add ours.
  - Every tab's surface runs `<bundled zmx> attach <zmx-name>`, with the shell as the session command.
- **Sessions survive the app:**
  - On launch, restore `layout.json` and reattach every visible tab.
  - Tabs of hidden workspaces have no surface. Their surface is created when the workspace is shown and freed
    when it is hidden (cheap: about 2 ms create, about 15 ms free, measured in the spike). zmx keeps the
    processes.
  - If a tab's zmx session is gone (after a reboot) and the tab has an `AgentSnapshot`, start the resume command
    in the new session. Otherwise start a plain shell in the tab's cwd.
- **Default keys:**
  - ⌘N new workspace; ⌘1…9 select workspace; ⌘⇧[ / ⌘⇧] previous/next workspace; ⌘J the newest waiting (then unread) session, again for the next older
  - the full, current list: Help ▸ Keyboard Shortcuts (`Sources/MeumCore/Shortcuts.swift`)
  - ⌘T new tab in the focused card; ⌘D split right; ⌘⇧D split down
  - ⌘W close tab; ⌘⌥←↑→↓ focus card; ⌃⌘←↑→↓ resize split; ⌘[ / ⌘] previous/next tab in card
- **Updates** (`Updater.swift`): a daily check against the latest GitHub release. A release the check finds is offered
  as a note under the sidebar (Install, Later, Release Notes), never as a dialog: a note takes no keys, so a Return
  meant for a terminal installs nothing. The menu's "Check for Updates…" answers with a dialog, since the person just
  asked. Installing while the person is away (`installUpdatesWhenIdle`, off on a new install) is their consent, given
  only in meum: the button "Install, and always while away" on the note (or "…from now on while I'm away" in the
  dialog) or Settings ▸ Updates. A program in a tab can read the setting but not change it
  (`socketReadOnly`, like `agentIconAsk`, which decides whether a session may set a workspace's icon unasked). An
  install while away happens only when no key or click came for a while, and a note under the sidebar says so after.
- **Sidebar v1** (built-in, its data access kept behind a small protocol so it can later become a real extension):
  - workspace rows: colour stripe, name, agent dots (live count, unread, needs input), selected highlight;
  - click to select; drag to reorder; right-click to rename, colour, pin or close; a "+" to add;
  - since then: icons, labels, collapsible groups and the collapsed rail. `Sources/MeumCore/Model.swift` is the
    reference for the model's fields.

## Verification

- Host-free logic gets unit tests (`swift test`).
- The app gets a scripted check, driven through the CLI or a debug flag:
  - launch the app;
  - create workspaces and tabs;
  - type into a tab;
  - kill the app by its captured pid and relaunch;
  - verify the screen came back, by screenshot and by reading the surface text.
- Look at the screenshots.
- Checks run an isolated test instance (`scripts/run-test-app.sh`: its own state, widgets and zmx namespace), never
  the user's own meum, and end only the processes they started.

## What meum reads of Claude Code

Everything meum takes from Claude Code, in one place: none of it is a published interface of Claude Code, so each
row is something a Claude Code release can change. The last column says what a user would notice.

| What | Where meum reads it | What meum does with it | When it changes |
|---|---|---|---|
| Hook events `SessionStart`, `UserPromptSubmit`, `Stop`, `Notification`, `PostToolUse`, `SessionEnd` | `meum-hook`, entered in each config folder's `settings.json` (`HookInstaller.events`) | the tab's phase (running, idle, waiting), unread, the resume snapshot | the dots stop changing; tabs no longer resume |
| Hook payload: `hook_event_name`, `session_id`, `transcript_path`, `cwd`; `notification_type` `permission_prompt` and `elicitation_dialog` (`idle_prompt` ignored); `SessionEnd` `reason` (`other` keeps the snapshot) | `AgentTracker.apply`, stdin JSON | as above; which session a tab holds | as above |
| Hook environment: `CLAUDE_CONFIG_DIR`, `CLAUDE_PROJECT_DIR` | `meum-hook` | the profile a session belongs to; the folder it is resumed in | a session resumes in the wrong profile or folder |
| A hook's stdout on `SessionStart` and `UserPromptSubmit` goes into the session's context | `meum-hook` prints it | tells the session it runs in a meum tab, and about the workspace's missing icon or colour (`agentIconAsk`) | sessions stop labelling tabs and setting icons |
| Transcript path `<config dir>/projects/<slug>/<session>.jsonl` | `AgentTracker.configDir(fromTranscript:)` | the config dir when the hook environment has none; a transcript that is gone means nothing to resume | resume uses the default profile; a dead session is resumed |
| The first `"cwd"` among a transcript's first 200 lines | `ResumeCommand.transcriptCwd` | the resume folder for snapshots saved before meum kept `projectDir` | such a tab resumes in its last folder |
| `<config dir>/sessions/<pid>.json`: `sessionId`, `name` | `ClaudeSessionRecords.name` | the session's name on its tab and in Go to Workspace | names vanish |
| Config folders `~/.claude` and `~/.claude-*` holding `settings.json` or `.credentials.json`; `settings.json` `hooks` and `enabledPlugins` (`meum@…`); `mcpServers.meum` in `.claude.json` (`~/.claude.json` for `~/.claude`) | `HookInstaller`, `ClaudeSetup` | which folders get the hook and the MCP entry; what the setup sheet still offers | the setup sheet offers what is done, or misses a profile |
| The `claude` command: `claude --resume <id>`, `claude mcp add --scope user`; `CLAUDE_CONFIG_DIR` left unset for `~/.claude` (setting it broke login) | `ResumeCommand.build`, `ClaudeSetup`, run in a login shell | resuming a tab; adding meum's MCP server | tabs don't resume; setup fails |
| Paste: an image path typed into the prompt is attached | `pasteboardText(imagesAsFiles:)` | a screenshot on the clipboard is saved as a PNG and its path pasted | a pasted screenshot arrives as a bare path |
| Mouse reporting: Claude Code takes the mouse | `meumFindsLinks` | meum, not ghostty, finds the link under ⌘ | ⌘-click on a link does nothing in a Claude tab |
| How Claude Code breaks a long path across rows (below) | `TerminalLinks.continuation` | a path over several rows opens whole | a broken path opens as its first row, or not at all |

**How Claude Code breaks a long path.** Claude Code lays out its own text, so a word too long for a row is not
wrapped by the terminal: Claude Code ends the row with a real line break and goes on in the next row, indented
(two cells in its replies, more inside a list). The row it breaks is full to the last column, or ends one or two
cells before it; a word that fits on a row is moved to the next row whole, never cut. Ghostty sees each row on its
own, so meum joins a break when the row ends inside a word at most two cells before the edge, the next row's first
word after its indent continues it, the two could not have fit on one row, and the joined text resolves to a file,
folder or URL. A full row that does not join that way is taken as the terminal's own wrap. A change in this layout
(a different indent, a hyphen at the break, breaking earlier in the row) shows up as links that stop at the row's end.

## Integration notes (as built)

- **Tree encoding** (`ModelJSON` in MeumControl): flat nodes, `{"type":"card","id","selectedTabID","tabs"}` and
  `{"type":"split","id","axis","ratio","first","second"}`. Workspaces in `tree` and `workspace.list` also carry
  `selected`, `focusedTabID`, `branch` (from `.git/HEAD` of the focused tab's cwd), `cwds` and `status`.
- **Model events** come from one place: every store mutation is diffed (`ModelJSON.diff`) into
  `workspace.*` / `tab.*` events, so UI, keys and API cause the same events. Extra types: `status.changed`,
  `notification`, and `workspace.changed {fields:["branch"]}`.
- **Unread**: the tracker's focused tab is the UI's focused tab while the app is active, none while it is not.
- **Snapshot** (`Tab.agent`) is written from every hook that carries a new session id and cleared on
  `SessionEnd` with an explicit reason (`prompt_input_exit`, `logout`, `clear`). `SessionEnd` with reason `other`
  keeps it: Claude Code reports `other` both for a finished `claude -p` and for a session killed by a signal
  (reboot), and the second case is what resume is for.
- **Startup commands** (resume, `tab.new --command`) run as `$SHELL -ilc '<cmd>; exec $SHELL -l'`, so rc-file
  PATH entries and shell functions (e.g. a `claude` wrapper) apply.
- **Moving tabs** (`tab.move`, dragging a tab): reconcile detaches the surfaces of tabs that left their card into a
  pool and re-adds them to the new card, so the libghostty surface and its zmx client stay the same (no reattach,
  scrollback kept). A tab moved into a hidden workspace loses its surface; the zmx session lives on and is
  reattached when that workspace is shown. Events: `tab.moved {id, workspace, card, index, fromWorkspace,
  fromCard}` (plus `tab.changed {fields:["card"]}` and `workspace.changed {fields:["layout"]}`).
- **Drag and drop:** a tab dragged from a strip drops into another strip at the caret, onto a card body (into that
  card), or onto the outer 28% of a card body (split that card on that edge, highlighted half). Dropping outside
  any card cancels.
- **Split gaps:** one `DividerView` per split over its gap strip (at least 8 pt to grab). It paints a 1% fill, so
  the window server sends it the mouse while the rest of the gaps stay click-through. During a drag the layout uses
  live ratios (no store mutation); surfaces are resized at most every 100 ms and once at the end (layout plus
  `ghostty_surface_set_size` measured under 1 ms per step; the throttle spares the program in the pty a SIGWINCH
  per frame). Mouse-up commits one `split.resize`-equivalent mutation, so one `split.resized {id, workspace, axis,
  ratio, previous}` event. Double-click resets to 0.5. Cards stay at least 140 pt.
- **Settings:** `<state dir>/settings.json` (`Settings` in MeumCore, tolerant of missing and unknown keys). The
  settings window (⌘,) writes through the same `AppSettings.set(key, value)` as `settings.set`; every change is
  applied live and published as `settings.changed {key, value}`. Ghostty config load order: meum defaults,
  `<state dir>/ghostty.conf`, the extra config file, then the font settings (`ghostty.settings.conf`); applied to
  running surfaces with `ghostty_app_update_config`. `reattachSessions` off ends the restored tabs' sessions at
  launch, so they start fresh shells.
