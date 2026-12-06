import Foundation

/// What the app implements. The server decodes the wire, answers `system.ping` and `events.subscribe`
/// itself, and hands every other method here. Throw `ControlError` for coded errors (`not_found`,
/// `invalid_params`, ...); any other thrown error becomes `{"code":"internal"}`.
///
/// Method names and params are the contract in docs/api.md (generated from `MeumMethod`, `MeumEvent` and `SettingsJSON`).
public protocol ControlHandler: Sendable {
    func handle(method: String, params: JSON) async throws -> JSON
}

/// Closure-backed handler, handy for tests and small tools.
public struct ClosureHandler: ControlHandler {
    private let body: @Sendable (String, JSON) async throws -> JSON
    public init(_ body: @escaping @Sendable (String, JSON) async throws -> JSON) { self.body = body }
    public func handle(method: String, params: JSON) async throws -> JSON { try await body(method, params) }
}

/// Method names of the v1 API, so the CLI, the app and widgets never retype strings.
public enum MeumMethod {
    /// `{}` -> `{api, pid, seq, version, methods}`: the API version, meum's pid, the last event seq, the app version (null in a development build) and every method this meum serves. Answered by the server itself.
    public static let ping = "system.ping"
    /// `{}` -> the whole model: workspaces with their groups, cards, tabs, labels, status entries and agent states. Each workspace also carries `folders`, `livesOn` and `ownWorkingCopy`, as in `workspace.list`. A tab on another machine carries `machine` `{id, name, kind}` (`kind` `shell` or `attach`; null on this Mac): the person opens such tabs from the workspace's context menu only, and no method opens one or types into one.
    public static let tree = "tree"
    /// `{}` -> `[{id, name, selected, focusedTabID, focusedCardID, tabCount, cwd, cwds, branch, remotes, color, icon, pinned, group, labels, metadata, status, ports, agents}]`: every workspace in sidebar order; `selected` is the one shown, `focusedTabID` its focused tab (null without one), `labels` the workspace's own chips. Workspaces are named by id or by a unique name everywhere. Also, read-only: `folders` `[{id, name, remote, path, setup, clones}]`, the folders it works in, first the home folder (`id` is the git remote URL, or `name:<name>` without one; `path` this machine's, null when it has none; `clones` `[{machine {id, name}, path, setupRan}]` its clones on other machines); `livesOn` `{where, machine}`, `where` being `thisMachine`, `anotherMachine` or `both` and `machine` `{id, name}` (null on this machine; a machine's host is never shown); `ownWorkingCopy`, whether each session gets its own working copy. The person sets these in meum's window only (the workspace's "Where it lives…", Settings ▸ Machines): no method, CLI command or MCP tool changes machines, hosts, attach commands, setup commands, folder paths or where a workspace lives, or starts a clone.
    public static let workspaceList = "workspace.list"
    /// `{name?, cwd?, color?}` -> `{id}`: a new workspace with one terminal tab.
    public static let workspaceNew = "workspace.new"
    /// `{id}`: shows the workspace.
    public static let workspaceSelect = "workspace.select"
    /// `{id, name}`.
    public static let workspaceRename = "workspace.rename"
    /// `{id}`: closes the workspace and ends its terminals.
    public static let workspaceClose = "workspace.close"
    /// `{id, index}`: moves the workspace to `index` in the sidebar.
    public static let workspaceReorder = "workspace.reorder"
    /// `{id, color}`: `#rrggbb`, or null to clear.
    public static let workspaceSetColor = "workspace.setColor"
    /// `{id, icon}`: an emoji or up to two characters, `sf:<symbol>`, or null / "none" to clear.
    public static let workspaceSetIcon = "workspace.setIcon"
    /// `{id, labels: [string]}`: chips on the workspace's sidebar row (at most 4, 24 characters each; empty clears).
    public static let workspaceSetLabels = "workspace.setLabels"
    /// `{collapsed?}`: collapses or expands the sidebar (without `collapsed`: toggles). -> `{collapsed}`.
    public static let sidebarSetCollapsed = "sidebar.setCollapsed"
    /// `{}` -> `{groups: [{id, name, collapsed, workspaces: [id…]}]}` in sidebar order.
    public static let groupList = "group.list"
    /// `{name, workspaces: [ws…]}` -> the group. The workspaces leave other groups; the group sits where the first is.
    public static let groupNew = "group.new"
    /// `{group, name}`. `group` is an id or a unique name everywhere.
    public static let groupRename = "group.rename"
    /// `{group, collapsed?}` (without `collapsed`: toggles) -> `{collapsed}`.
    public static let groupSetCollapsed = "group.setCollapsed"
    /// `{group}`: dissolves the group; its workspaces stay where they are.
    public static let groupUngroup = "group.ungroup"
    /// `{id | ids: [ws…], group | null}`: into a group (at its end), or out of theirs.
    public static let workspaceSetGroup = "workspace.setGroup"
    /// `{id, pinned?}` (default true): a pinned workspace stays at the top of the sidebar.
    public static let workspacePin = "workspace.pin"
    /// `{id}`: marks every Claude session in the workspace read (blue dots go grey).
    public static let workspaceMarkRead = "workspace.markRead"
    /// `{id}`: marks the workspace's finished Claude sessions unread again.
    public static let workspaceMarkUnread = "workspace.markUnread"
    /// `{workspace?, card?, cwd?, command?, split?: "right"|"down", widget?, config?}` -> `{id, workspace, card}`: a terminal tab, in `card` (default the focused card) or in a new card split off it. Its session (and `command`) starts at once, also in a workspace that is not on screen; there, `tab.paste` answers `unavailable` until the workspace was shown.
    public static let tabNew = "tab.new"
    /// `{tab | claude, activate?}`: shows the tab (and its workspace). `claude` names the tab by the Claude Code session
    /// running in it (its session id, or a unique prefix of 8 or more characters); `activate: true` also brings meum to
    /// the front, for a click in another app.
    public static let tabSelect = "tab.select"
    /// `{tab}`: closes the tab and ends its terminal.
    public static let tabClose = "tab.close"
    /// `{}` -> `{workspace, tab, widget, name, labels}`: the selected workspace's id and its focused tab (a terminal or a
    /// widget tab; `widget` is the widget id, null for a terminal); `name` is the Claude Code session's own name, null
    /// without one; `labels` the labels that session set on its tab (`tab.setLabels`, empty without).
    public static let tabFocused = "tab.focused"
    /// `{tab, labels: [string]}` -> `{tab, labels}`: short labels an agent attaches to its session (at most 4, each at
    /// most 24 characters), shown as chips on its tab and workspace row; an empty list clears them. They belong to the
    /// tab's Claude session and are dropped when it ends; a tab without one answers `unavailable`.
    public static let tabSetLabels = "tab.setLabels"
    /// `{tab, text, submit?}` -> `{tab, submitted}`: text pasted into a tab's terminal as a paste (bracketed when its
    /// program enabled mode 2004), wherever that tab is; no focus change, no clipboard. `submit: true` presses Return
    /// after the text on the same path, so it can't overtake it (meum before 0.5 ignores it and omits `submitted`).
    /// Errors: not_found (no such tab), unavailable (a widget tab, a tab on another machine, or a terminal not attached
    /// yet: its workspace was not shown since meum started).
    public static let tabPaste = "tab.paste"
    /// `{tab, card?, index?, split?: "left"|"right"|"up"|"down"}`: without `split`, into `card` (default its own) at `index`; with `split`, into a new card on that side of `card`. An emptied card is removed; the target may be in another workspace.
    public static let tabMove = "tab.move"
    /// `{split, ratio}` -> `{split, ratio}`: the split's first share, 0.1…0.9 (clamped).
    public static let splitResize = "split.resize"
    /// `{key?}` -> `{settings, path}` or `{key, value}`. Keys: Settings, below. The look's tuning keys (cardGap, cornerRadius, liquidStyle, focusFrameSaturation, focusFrameOpacity, glassBlur, glassTint, solidColor, background) and the sidebar's sidebarShowIcons are frozen since 0.5.5: kept, and no new tuning key is added.
    public static let settingsGet = "settings.get"
    /// `{key, value}` -> `{key, value}` (the stored value); publishes `settings.changed`. The widget trust keys are read-only here (`forbidden`).
    public static let settingsSet = "settings.set"
    /// `{workspace, key, value, color?, url?}`: a status entry on the workspace's sidebar row; a click on one with a `url` opens it and publishes `status.clicked`.
    public static let statusSet = "status.set"
    /// `{workspace, key}`: removes that status entry.
    public static let statusClear = "status.clear"
    /// `{tab?, title, body?}`: a macOS notification, on behalf of `tab` when given.
    public static let notify = "notify"
    /// `{}` -> `{directory, apiVersion, widgets: […]}`: the installed native widgets, their state and trust.
    public static let widgetList = "widget.list"
    /// `{}` -> like `widget.list`, after reloading every native widget.
    public static let widgetReload = "widget.reload"
    /// `{id, enabled?}` (default true) -> like `widget.list`.
    public static let widgetEnable = "widget.enable"
    /// `{tab | widget, message}` -> the widget's reply (any JSON). Waits for the widget (async).
    public static let widgetSend = "widget.send"
    /// `{tab | widget, path?}` -> `{png: base64}` or, with `path`, `{path}`. Asks the widget, else draws its view.
    public static let widgetScreenshot = "widget.screenshot"
    /// `{}` -> `{url, widgets: [catalog entry + installed, installedVersion, update, runs], notice}`. Fetches the catalog
    /// (async). It is read entry by entry: an entry this meum cannot read is left out and logged, and `notice` (else
    /// null) says so, or that the catalog's format is newer than this meum's.
    public static let widgetCatalog = "widget.catalog"
    /// `{id}` -> like `widget.list`. Downloads, checks the sha256, installs and pins (async).
    public static let widgetInstall = "widget.install"
    /// `{id}` -> like `widget.list`. Installs the catalog's newer version (async).
    public static let widgetUpdate = "widget.update"
    /// `{id, data?}` -> like `widget.list`. Removes the widget (with `data: true` also its data folder). A widget keeps
    /// its settings and state in its data folder (`host.dataDirectory`, `MEUM_WIDGET_DATA` for its helper:
    /// `<state dir>/widgets/<id>/`), never in its own `.meumwidget` folder: an install or update replaces that folder
    /// whole, and only `widget.remove` with `data: true` deletes the data folder.
    public static let widgetRemove = "widget.remove"
    /// `{id}` -> always `forbidden`: trusting a widget is done in Settings ▸ Widgets only (meum opens it there).
    public static let widgetAllow = "widget.allow"
    /// `{path}` -> `{state: "offered"|"installed"|"refused", id?, team?, reason?}`. Another program offers a signed
    /// `.meumwidget` folder; meum checks it and asks the person with a card under the sidebar, and installs it itself
    /// on their Install. Nothing is copied or trusted by the call. The outcome shows later in `widget.list`.
    public static let widgetOffer = "widget.offer"
    /// Methods that wait for the network: answered off the request queue.
    public static let widgetAsync: Set<String> = [widgetCatalog, widgetInstall, widgetUpdate]
    /// `{}` -> `{current, available, latest?, url?, page?, canUpdate, reason?}`. Asks GitHub (async).
    public static let updateCheck = "app.update.check"
    /// `{relaunch?}` -> as check, after installing; then meum restarts (unless relaunch is false). Async.
    public static let updateInstall = "app.update.install"
    /// `{tab, tty?, configDir?, projectDir?, payload}` -> `{outcome, noIcon?, noColor?, ask?}`: one Claude Code hook event, as `meum-hook` sends it; drives the agent dots. `projectDir` is the folder the session was started in, where a resume after a reboot starts it again. `tty` is the terminal the hook ran on; when it isn't the tab's own (the pty of its zmx session) the answer is `{outcome: "foreign"}` and nothing is recorded. While the tab's workspace has no icon or no colour, the answer adds `noIcon: true` and/or `noColor: true`, and `ask`, the `agentIconAsk` setting: `set` on `SessionStart` and every `UserPromptSubmit`, `suggest` on `SessionStart` only, nothing with `never`. `meum-hook` turns them into a line for the session.
    public static let agentHook = "agent.hook"
    /// `{after?, types?}` -> `{subscribed, seq, gap, replayed}`: turns the connection into a stream of `{seq, type, data}` lines (types: docs/api.md). The answer comes first: `seq` is the last event's seq, `replayed` how many held events follow before live ones, `gap` true when `after` is older than the oldest one held (events were missed). `after` resumes from a seq while the buffer still holds it (the last 1024 events); `types` filters by pattern (`tab.*`). A reader that takes no line for 5 seconds is cut off; reconnect with `after`.
    public static let eventsSubscribe = "events.subscribe"

    /// Everything the server itself answers (the handler never sees these).
    public static let serverOwned: Set<String> = [ping, eventsSubscribe]

    /// Everything the app's handler must implement.
    public static let handlerOwned: [String] = [
        tree, workspaceList, workspaceNew, workspaceSelect, workspaceRename, workspaceClose, workspaceReorder,
        workspaceSetColor, workspaceSetIcon, workspaceSetLabels, workspacePin, workspaceSetGroup,
        groupList, groupNew, groupRename, groupSetCollapsed, groupUngroup, workspaceMarkRead, workspaceMarkUnread, sidebarSetCollapsed,
        tabNew, tabSelect, tabClose, tabFocused, tabSetLabels, tabPaste, tabMove, splitResize, settingsGet, settingsSet, statusSet, statusClear, notify, agentHook,
        widgetList, widgetReload, widgetEnable, widgetSend, widgetScreenshot,
        widgetCatalog, widgetInstall, widgetUpdate, widgetRemove, widgetAllow, widgetOffer, updateCheck, updateInstall,
    ]
}

/// Event types on an `events.subscribe` stream (`{seq, type, data}`). docs/api.md is generated from these comments.
public enum MeumEvent {
    /// `{workspace, index}`: a new workspace (the full workspace object, as in `tree`).
    public static let workspaceAdded = "workspace.added"
    /// `{id, fields, index?, workspace?, ports?, remotes?, branch?}`: something about a workspace changed; `fields` names what (name, color, icon, metadata, pinned, cwd, index, layout, focus, places, ports, remotes, branch; `places`: its folders, where it lives or its working-copy switch). A change to the workspace itself carries its `index` and the full `workspace` object; a change of ports, remotes or branch carries only that value.
    public static let workspaceChanged = "workspace.changed"
    /// `{id}`.
    public static let workspaceRemoved = "workspace.removed"
    /// `{id, previous}`: the shown workspace changed (`previous` null when none was shown).
    public static let workspaceSelected = "workspace.selected"
    /// `{tab, workspace, card}`: a new tab (the full tab object, as in `tree`).
    public static let tabAdded = "tab.added"
    /// `{id, workspace, card, fields, tab}`: a tab changed; `fields` names what (title, cwd, command, agent, card), `tab` is the full tab object.
    public static let tabChanged = "tab.changed"
    /// `{id, workspace}`.
    public static let tabRemoved = "tab.removed"
    /// `{id, workspace, previous}`: the focused tab changed (`previous` null when there was none).
    public static let tabSelected = "tab.selected"
    /// `{id, workspace, card, index, fromWorkspace, fromCard}`: a tab went to another card or position.
    public static let tabMoved = "tab.moved"
    /// `{tab, labels}`: the labels a session set on its tab.
    public static let tabLabels = "tab.labels"
    /// `{id, workspace, axis, ratio, previous}`: a split was resized; `id` is the split's, `ratio` its first share, `previous` the share before.
    public static let splitResized = "split.resized"
    /// `{key, value}`: one setting changed (from Settings or `settings.set`).
    public static let settingsChanged = "settings.changed"
    /// `{workspace, key, value, color, url}`: a status entry was set or (value null) cleared.
    public static let statusChanged = "status.changed"
    /// `{workspace, key, value, url}`: the user clicked a status entry that has a url.
    public static let statusClicked = "status.clicked"
    /// `{title, body, tab}`: meum posted a notification (`notify`).
    public static let notification = "notification"
    /// `{tab, agent}`: a tab's Claude state (`agent` null when the session ended).
    public static let agentChanged = "agent.changed"
    /// `{tab, configDir, payload}`: a raw hook event, as received.
    public static let agentHook = "agent.hook"
    /// `{id, version}`: a native widget loaded.
    public static let widgetLoaded = "widget.loaded"
    /// `{widget, tab, data}`: a widget published an event of its own.
    public static let widgetEvent = "widget.event"
}
