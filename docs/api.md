# meum control API (meum.v1)

Generated from the doc comments in `Sources/MeumControl/ControlHandler.swift` by `Tests/MeumControlTests/APIDocTests.swift`;
edit those, then run `MEUM_WRITE_API_DOC=1 swift test --filter APIDocTests`.

Newline-delimited JSON over the Unix socket in `$MEUM_SOCKET` (default `~/.local/state/meum/meum.sock`, mode 0600):
a request `{"id": 1, "method": "workspace.list", "params": {…}}` gets `{"id": 1, "result": …}` or
`{"id": 1, "error": {"code", "message"}}`. Error codes: `parse_error`, `invalid_request`, `method_not_found`,
`invalid_params`, `not_found`, `conflict`, `unavailable`, `forbidden`, `internal`. `system.ping` lists the methods
a running meum serves; a client should ask before it relies on a newer one. Changes are additions only: a new
method, a new optional parameter with a default, a new field in an answer, a new setting. Removals so far: 0.5.5
dropped `tab.sendText` (keystrokes through zmx; `tab.paste` types into a tab); 0.5.7 removed the setting
`sidebarShowMetadata` and renamed `boardOpenFolders`/`boardOpenSuffixes` to `linkOpenFolders`/`linkOpenSuffixes`;
the three old keys answered in 0.5.7 only and are gone in 0.5.8. 0.5.8 also dropped `workspace.setMeta` and
`meum workspace meta`, with nothing in their place (no tool called them); a workspace's `metadata` keeps what was
set before.

The app's bundle identifier `io.github.mcurses.meum` is part of `meum.v1`: tools find meum by it (to tell
whether it is the app in front, say), and it stays the same across any rename of the app. So is the link
`meum://focus?claude=<session id>`: it does what `tab.select {claude, activate: true}` does, and nothing else. So is
`meum://focus?tab=<tab id>`, the same for one tab whatever runs in it: every terminal tab's session gets its own
link as `$TERMINAL_FOCUS_URL`, a neutral name a program may hand on with a question it asks the person ("where
this was asked") without knowing meum. The link
`meum://open?path=<absolute path, percent-encoded>` opens that file in its default app, without bringing meum
forward, and only when the file (symlinks resolved) lies under a folder the user listed in Settings ▸ "Folders that
links may open" and has an allowed suffix (default `md`, `txt`, `pdf`); anything else is refused with one log
line. `linkOpenFolders` and `linkOpenSuffixes` can be read with `settings.get` but not set over the socket.
The link `meum://settings?pane=<pane>` opens Settings at that pane (`widgets`, `shortcuts`, `hooks`; without `pane`, at
the top) and does nothing else; an unknown pane is refused with one log line. A widget's "Update" entry opens
`meum://settings?pane=widgets`, where meum's widget library updates it.

A ⌘-click on a localhost link opens it beside the terminal in the widget `io.github.mcurses.meum.browser`, when
that is installed, enabled and loads (otherwise in the system browser): meum sends `{"navigate": URL}` to a
browser tab already open in another card of the workspace, or opens a new one with the configuration
`{"url": URL}`. A widget with that id takes both.

## Methods

### system

- `system.ping`: `{}` -> `{api, pid, seq, version, methods}`: the API version, meum's pid, the last event seq, the app version (null in a development build) and every method this meum serves. Answered by the server itself.

### model

- `tree`: `{}` -> the whole model: workspaces with their groups, cards, tabs, labels, status entries and agent states. Each workspace also carries `folders`, `livesOn` and `ownWorkingCopy`, as in `workspace.list`. A tab on another machine carries `machine` `{id, name, kind}` (`kind` `shell` or `attach`; null on this Mac): the person opens such tabs from the workspace's context menu only, and no method opens one or types into one.
- `notify`: `{tab?, title, body?}`: a macOS notification, on behalf of `tab` when given.

### workspace

- `workspace.list`: `{}` -> `[{id, name, selected, focusedTabID, focusedCardID, tabCount, cwd, cwds, branch, remotes, color, icon, pinned, group, labels, metadata, status, ports, agents}]`: every workspace in sidebar order; `selected` is the one shown, `focusedTabID` its focused tab (null without one), `labels` the workspace's own chips. Workspaces are named by id or by a unique name everywhere. Also, read-only: `folders` `[{id, name, remote, path, setup, clones}]`, the folders it works in, first the home folder (`id` is the git remote URL, or `name:<name>` without one; `path` this machine's, null when it has none; `clones` `[{machine {id, name}, path, setupRan}]` its clones on other machines); `livesOn` `{where, machine}`, `where` being `thisMachine`, `anotherMachine` or `both` and `machine` `{id, name}` (null on this machine; a machine's host is never shown); `ownWorkingCopy`, whether each session gets its own working copy. The person sets these in meum's window only (the workspace's "Where it lives…", Settings ▸ Machines): no method, CLI command or MCP tool changes machines, hosts, attach commands, setup commands, folder paths or where a workspace lives, or starts a clone.
- `workspace.new`: `{name?, cwd?, color?}` -> `{id}`: a new workspace with one terminal tab.
- `workspace.select`: `{id}`: shows the workspace.
- `workspace.rename`: `{id, name}`.
- `workspace.close`: `{id}`: closes the workspace and ends its terminals.
- `workspace.reorder`: `{id, index}`: moves the workspace to `index` in the sidebar.
- `workspace.setColor`: `{id, color}`: `#rrggbb`, or null to clear.
- `workspace.setIcon`: `{id, icon}`: an emoji or up to two characters, `sf:<symbol>`, or null / "none" to clear.
- `workspace.setLabels`: `{id, labels: [string]}`: chips on the workspace's sidebar row (at most 4, 24 characters each; empty clears).
- `workspace.setGroup`: `{id | ids: [ws…], group | null}`: into a group (at its end), or out of theirs.
- `workspace.pin`: `{id, pinned?}` (default true): a pinned workspace stays at the top of the sidebar.
- `workspace.markRead`: `{id}`: marks every Claude session in the workspace read (blue dots go grey).
- `workspace.markUnread`: `{id}`: marks the workspace's finished Claude sessions unread again.

### sidebar

- `sidebar.setCollapsed`: `{collapsed?}`: collapses or expands the sidebar (without `collapsed`: toggles). -> `{collapsed}`.

### group

- `group.list`: `{}` -> `{groups: [{id, name, collapsed, workspaces: [id…]}]}` in sidebar order.
- `group.new`: `{name, workspaces: [ws…]}` -> the group. The workspaces leave other groups; the group sits where the first is.
- `group.rename`: `{group, name}`. `group` is an id or a unique name everywhere.
- `group.setCollapsed`: `{group, collapsed?}` (without `collapsed`: toggles) -> `{collapsed}`.
- `group.ungroup`: `{group}`: dissolves the group; its workspaces stay where they are.

### tab

- `tab.new`: `{workspace?, card?, cwd?, command?, split?: "right"|"down", widget?, config?}` -> `{id, workspace, card}`: a terminal tab, in `card` (default the focused card) or in a new card split off it. Its session (and `command`) starts at once, also in a workspace that is not on screen; there, `tab.paste` answers `unavailable` until the workspace was shown.
- `tab.select`: `{tab | claude, activate?}`: shows the tab (and its workspace). `claude` names the tab by the Claude Code session running in it (its session id, or a unique prefix of 8 or more characters); `activate: true` also brings meum to the front, for a click in another app.
- `tab.close`: `{tab}`: closes the tab and ends its terminal.
- `tab.focused`: `{}` -> `{workspace, tab, widget, name, labels}`: the selected workspace's id and its focused tab (a terminal or a widget tab; `widget` is the widget id, null for a terminal); `name` is the Claude Code session's own name, null without one; `labels` the labels that session set on its tab (`tab.setLabels`, empty without).
- `tab.setLabels`: `{tab, labels: [string]}` -> `{tab, labels}`: short labels an agent attaches to its session (at most 4, each at most 24 characters), shown as chips on its tab and workspace row; an empty list clears them. They belong to the tab's Claude session and are dropped when it ends; a tab without one answers `unavailable`.
- `tab.paste`: `{tab, text, submit?}` -> `{tab, submitted}`: text pasted into a tab's terminal as a paste (bracketed when its program enabled mode 2004), wherever that tab is; no focus change, no clipboard. `submit: true` presses Return after the text on the same path, so it can't overtake it (meum before 0.5 ignores it and omits `submitted`). Errors: not_found (no such tab), unavailable (a widget tab, a tab on another machine, or a terminal not attached yet: its workspace was not shown since meum started).
- `tab.move`: `{tab, card?, index?, split?: "left"|"right"|"up"|"down"}`: without `split`, into `card` (default its own) at `index`; with `split`, into a new card on that side of `card`. An emptied card is removed; the target may be in another workspace.

### split

- `split.resize`: `{split, ratio}` -> `{split, ratio}`: the split's first share, 0.1…0.9 (clamped).

### settings

- `settings.get`: `{key?}` -> `{settings, path}` or `{key, value}`. Keys: Settings, below. The look's tuning keys (cardGap, cornerRadius, liquidStyle, focusFrameSaturation, focusFrameOpacity, glassBlur, glassTint, solidColor, background) and the sidebar's sidebarShowIcons are frozen since 0.5.5: kept, and no new tuning key is added.
- `settings.set`: `{key, value}` -> `{key, value}` (the stored value); publishes `settings.changed`. The widget trust keys are read-only here (`forbidden`).

### status

- `status.set`: `{workspace, key, value, color?, url?}`: a status entry on the workspace's sidebar row; a click on one with a `url` opens it and publishes `status.clicked`.
- `status.clear`: `{workspace, key}`: removes that status entry.

### widget

- `widget.list`: `{}` -> `{directory, apiVersion, widgets: […]}`: the installed native widgets, their state and trust.
- `widget.reload`: `{}` -> like `widget.list`, after reloading every native widget.
- `widget.enable`: `{id, enabled?}` (default true) -> like `widget.list`.
- `widget.send`: `{tab | widget, message}` -> the widget's reply (any JSON). Waits for the widget (async).
- `widget.screenshot`: `{tab | widget, path?}` -> `{png: base64}` or, with `path`, `{path}`. Asks the widget, else draws its view.
- `widget.catalog`: `{}` -> `{url, widgets: [catalog entry + installed, installedVersion, update, runs], notice}`. Fetches the catalog (async). It is read entry by entry: an entry this meum cannot read is left out and logged, and `notice` (else null) says so, or that the catalog's format is newer than this meum's.
- `widget.install`: `{id}` -> like `widget.list`. Downloads, checks the sha256, installs and pins (async).
- `widget.update`: `{id}` -> like `widget.list`. Installs the catalog's newer version (async).
- `widget.remove`: `{id, data?}` -> like `widget.list`. Removes the widget (with `data: true` also its data folder). A widget keeps its settings and state in its data folder (`host.dataDirectory`, `MEUM_WIDGET_DATA` for its helper: `<state dir>/widgets/<id>/`), never in its own `.meumwidget` folder: an install or update replaces that folder whole, and only `widget.remove` with `data: true` deletes the data folder.
- `widget.allow`: `{id}` -> always `forbidden`: trusting a widget is done in Settings ▸ Widgets only (meum opens it there).
- `widget.offer`: `{path}` -> `{state: "offered"|"installed"|"refused", id?, team?, reason?}`. Another program offers a signed `.meumwidget` folder; meum checks it and asks the person with a card under the sidebar, and installs it itself on their Install. Nothing is copied or trusted by the call. The outcome shows later in `widget.list`.

### app

- `app.update.check`: `{}` -> `{current, available, latest?, url?, page?, canUpdate, reason?}`. Asks GitHub (async).
- `app.update.install`: `{relaunch?}` -> as check, after installing; then meum restarts (unless relaunch is false). Async.

### agent

- `agent.hook`: `{tab, tty?, configDir?, projectDir?, payload}` -> `{outcome, noIcon?, noColor?, ask?}`: one Claude Code hook event, as `meum-hook` sends it; drives the agent dots. `projectDir` is the folder the session was started in, where a resume after a reboot starts it again. `tty` is the terminal the hook ran on; when it isn't the tab's own (the pty of its zmx session) the answer is `{outcome: "foreign"}` and nothing is recorded. While the tab's workspace has no icon or no colour, the answer adds `noIcon: true` and/or `noColor: true`, and `ask`, the `agentIconAsk` setting: `set` on `SessionStart` and every `UserPromptSubmit`, `suggest` on `SessionStart` only, nothing with `never`. `meum-hook` turns them into a line for the session.

### events

- `events.subscribe`: `{after?, types?}` -> `{subscribed, seq, gap, replayed}`: turns the connection into a stream of `{seq, type, data}` lines (types: docs/api.md). The answer comes first: `seq` is the last event's seq, `replayed` how many held events follow before live ones, `gap` true when `after` is older than the oldest one held (events were missed). `after` resumes from a seq while the buffer still holds it (the last 1024 events); `types` filters by pattern (`tab.*`). A reader that takes no line for 5 seconds is cut off; reconnect with `after`.

## Events

`events.subscribe` streams `{"seq": n, "type": "…", "data": {…}}` lines.

- `workspace.added`: `{workspace, index}`: a new workspace (the full workspace object, as in `tree`).
- `workspace.changed`: `{id, fields, index?, workspace?, ports?, remotes?, branch?}`: something about a workspace changed; `fields` names what (name, color, icon, metadata, pinned, cwd, index, layout, focus, places, ports, remotes, branch; `places`: its folders, where it lives or its working-copy switch). A change to the workspace itself carries its `index` and the full `workspace` object; a change of ports, remotes or branch carries only that value.
- `workspace.removed`: `{id}`.
- `workspace.selected`: `{id, previous}`: the shown workspace changed (`previous` null when none was shown).
- `tab.added`: `{tab, workspace, card}`: a new tab (the full tab object, as in `tree`).
- `tab.changed`: `{id, workspace, card, fields, tab}`: a tab changed; `fields` names what (title, cwd, command, agent, card), `tab` is the full tab object.
- `tab.removed`: `{id, workspace}`.
- `tab.selected`: `{id, workspace, previous}`: the focused tab changed (`previous` null when there was none).
- `tab.moved`: `{id, workspace, card, index, fromWorkspace, fromCard}`: a tab went to another card or position.
- `tab.labels`: `{tab, labels}`: the labels a session set on its tab.
- `split.resized`: `{id, workspace, axis, ratio, previous}`: a split was resized; `id` is the split's, `ratio` its first share, `previous` the share before.
- `settings.changed`: `{key, value}`: one setting changed (from Settings or `settings.set`).
- `status.changed`: `{workspace, key, value, color, url}`: a status entry was set or (value null) cleared.
- `status.clicked`: `{workspace, key, value, url}`: the user clicked a status entry that has a url.
- `notification`: `{title, body, tab}`: meum posted a notification (`notify`).
- `agent.changed`: `{tab, agent}`: a tab's Claude state (`agent` null when the session ended).
- `agent.hook`: `{tab, configDir, payload}`: a raw hook event, as received.
- `widget.loaded`: `{id, version}`: a native widget loaded.
- `widget.event`: `{widget, tab, data}`: a widget published an event of its own.

## Settings

The keys of `settings.get` and `settings.set` (generated from `SettingsJSON.documented`).

- `cardGap`: number 0…48, the gap between cards.
- `cornerRadius`: number 0…32, the cards' corner radius.
- `sidebarWidth`: number 160…480.
- `sidebarCollapsed`: bool, the sidebar shows as the narrow rail.
- `widgetHeight`: number 40…800 or `"auto"`, the height of the widget card under the sidebar.
- `widgetOrder`: [widget id], top to bottom within each group (workspace widgets above global ones).
- `widgetCatalogURL`: `"https://…"`, the widget library's catalog.json (null restores the default); read-only here.
- `widgetTeamIDs`: [Team ID], Developer ID teams whose signed widgets load without a pinned hash; read-only here.
- `widgetDeveloperMode`: bool, load unverified widgets too; read-only here.
- `background`: `"glass"` (also `"tint"`), `"vibrancy"`, `"liquid"` or `"solid"`.
- `wallpaper`: bool, the pinned wallpaper under the material.
- `liquidStyle`: `"regular"` or `"clear"`.
- `agentIconAsk`: `"set"`, `"suggest"` (default) or `"never"`: how meum asks the Claude session in a workspace without an icon or colour to give it one. set: at session start and with every prompt, to set them now without asking, until both are set; suggest: once at session start, that it may; never: not at all; read-only here.
- `focusFrameSaturation`: number 0…1, the focused card's frame: 1 the workspace colour, 0 grey.
- `focusFrameOpacity`: number 0…1.
- `glassBlur`: number 0…40.
- `glassTint`: number 0…1.
- `solidColor`: `"#rrggbb"`.
- `fontFamily`: string or null.
- `fontSize`: number 6…48.
- `terminalTheme`: string or null, a bundled Ghostty theme's name.
- `ghosttyConfigPath`: string or null, an extra Ghostty config file loaded after meum's own.
- `linkEditor`: string or null, the bundle id of the app ⌘-clicked files open in (null: each file's default app).
- `gapsCatchClicks`: bool, clicks in the gaps between cards stay in meum.
- `reattachSessions`: bool, reattach running terminal sessions at launch.
- `resumeClaude`: bool, resume Claude Code sessions after a reboot.
- `shortcuts`: {action id: `"cmd+shift+r"` or null}, every action's combination in effect (null: none); setting it takes an object of the actions to change. One action alone: the key `shortcut.<action id>`, set to a combination, `"none"` (no shortcut) or null (the default).
- `checkUpdates`: bool, the daily release check.
- `installUpdatesWhenIdle`: bool, a release the daily check found installs while the person is away instead of asking; read-only here.
- `showStartHint`: bool, the one-line hint at the bottom of the window, until closed.
- `statusLinkSchemes`: [scheme], link schemes besides http(s) a status entry's click opens without asking; added when the user says yes in meum; read-only here.
- `linkOpenFolders`: [absolute folder], folders a `meum://open?path=…` link may open files from (default none); read-only here, changed in Settings ▸ Folders that links may open.
- `linkOpenSuffixes`: [suffix], the suffixes such a link may open, lowercase without dot (default md, txt, pdf); read-only here like linkOpenFolders.
- `sidebarShowBranch`: bool, a sidebar row shows the git branch.
- `sidebarShowDirectory`: bool, … the directory.
- `sidebarShowStatus`: bool, … status entries.
- `sidebarShowPorts`: bool, … listening ports.
- `sidebarShowAgentDots`: bool, … the agents' dots.
- `sidebarShowShortcuts`: bool, … the ⌘1…9 shortcut.
- `sidebarShowPin`: bool, … the pin on pinned workspaces.
- `sidebarShowIcons`: bool, … the workspace's icon before its name (the rail always shows it).
