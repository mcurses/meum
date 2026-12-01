// The `meum` command line, as a library function so it can be tested in-process.
// Sources/meum/main.swift only forwards CommandLine.arguments here.
//
// Exit codes: 0 ok, 1 request or local failure, 2 usage error, 3 meum is not running.
import Foundation

public struct CLIEnvironment {
    public var env: [String: String]
    public var home: String
    public var stdout: (String) -> Void
    public var stderr: (String) -> Void
    public var readStdin: () -> String
    /// The running `meum` executable; `hooks install` copies the `meum-hook` next to it by default.
    public var executable: String?

    public init(env: [String: String], home: String, stdout: @escaping (String) -> Void,
                stderr: @escaping (String) -> Void, readStdin: @escaping () -> String, executable: String? = nil) {
        self.env = env
        self.home = home
        self.executable = executable
        self.stdout = stdout
        self.stderr = stderr
        self.readStdin = readStdin
    }

    public static var live: CLIEnvironment {
        CLIEnvironment(
            env: ProcessInfo.processInfo.environment, home: NSHomeDirectory(),
            stdout: { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) },
            stderr: { FileHandle.standardError.write(Data(($0 + "\n").utf8)) },
            readStdin: { String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) },
            executable: Bundle.main.executablePath)
    }
}

public enum CLI {
    public static let name = "meum"

    public static let usage = """
    usage: meum [--json] [--socket PATH] <command> [args]

    Talk to the running meum app over its control socket ($MEUM_SOCKET, else ~/.local/state/meum/meum.sock).

    commands:
      ping                                    check the server: its meum version, API version and pid
      tree                                    workspaces, cards, tabs and agent state
      workspace list
      workspace new [name] [--cwd DIR] [--color HEX]
      workspace select|close <ws>
      workspace rename <ws> <name>
      workspace color <ws> <HEX|none>
      workspace meta [list] [--workspace WS]  key/value data other tools keep on the workspace (not shown)
      workspace meta set <key> <value> [--workspace WS]   set one ("board.project acme/shop")
      workspace meta unset <key> [--workspace WS]
      workspace labels [<label>...|none] [--workspace WS]
                                              chips on the workspace's sidebar row (at most 4);
                                              without labels prints them, "none" removes them
      workspace icon <ICON|none> [--workspace WS]
                                              the icon in the collapsed sidebar: preferably an SF Symbol
                                              (sf:<name>, e.g. "sf:leaf"), else up to two characters ("vi")
      workspace pin <ws> [--off]
      workspace reorder <ws> <index>
      workspace read|unread <ws>              mark a workspace read / unread
      tab new [--workspace WS] [--card ID] [--cwd DIR] [--command CMD] [--split right|down] [--widget ID]
                                              [--config JSON]
                                              --widget: a widget tab, the widget instead of a terminal;
                                              --config: its settings (e.g. '{"url":"http://localhost:5173"}')
      tab select|close <tab>
      tab focus --claude-id ID                the tab running that Claude Code session, its workspace shown and
                                              meum in front (the whole session id or a unique prefix; `meum tree`
                                              shows the ids). Other apps: the link meum://focus?claude=ID
                                              (meum://open?path=/abs/file opens a file under a folder allowed in Settings)
      tab paste [--submit] <tab> <text|->     paste text into a tab's terminal (bracketed paste; works in
                                              hidden workspaces); --submit presses Return after it
      tab focused                             the selected workspace's focused tab
      tab labels [<label>...|none] [--tab TAB]
                                              short labels on this tab's Claude session (chips on the tab;
                                              at most 4, 24 characters each); without labels prints them,
                                              "none" removes them
      tab move <tab> [--card CARD] [--index N] [--split left|right|up|down]
                                              move a tab into a card at a position (default: its own card,
                                              at the end), or split CARD and put the tab in the new card
      split resize <split> <ratio>            set a split's ratio (share of its first child, 0.1-0.9)
      sidebar [toggle|collapse|expand]        collapse the sidebar to the icon rail, or expand it
      update [check|install]                  look for a newer meum release, or install it and restart
      group list                              sidebar groups and their workspaces
      group new <name> [<ws>...]              group workspaces (default: this one)
      group add <group> [<ws>...]             move workspaces into a group (default: this one)
      group remove [<ws>...]                  take workspaces out of their group (default: this one)
      group rename <group> <name>
      group collapse|expand|toggle <group>
      group ungroup <group>                   dissolve a group; its workspaces stay
      settings [get [key]]                    print the settings (or one)
      settings set <key> <value>              change a setting (value is JSON, else a string)
      widget [list]                           the native widgets found, top to bottom as stacked
      widget reload                           load the widget libraries again (after rebuilding one)
      widget enable|disable <id>              show or hide a widget's card
      widget order <id>...                    order the cards, top to bottom (workspace widgets stay on top)
      widget catalog                          the widget library: what can be installed, what has updates
      widget install|update <id>              install a widget from the library (or its newer version)
      widget remove <id> [--data]             remove a widget (--data: also its data folder)
      widget allow <id>                       gone: trust a widget with Allow in Settings ▸ Widgets
      widget offer <folder.meumwidget>        offer a signed widget: meum asks the person with a card under the
                                              sidebar and installs it on their Install (for tools that ship one)
      widget send <tab> <json>                send a widget tab a message and print its reply
                                              (--widget ID instead of a tab: a sidebar widget)
      widget screenshot <tab> [--out FILE]    a PNG of a widget tab (default FILE: widget-<tab>.png)
      mcp                                     run the meum MCP server on stdio (for Claude Code:
                                              claude mcp add --scope user meum -- meum mcp)
      status set <key> <value> [--workspace WS] [--color HEX] [--url URL]
                                              --url: a click on the entry opens it (any scheme)
      status clear <key> [--workspace WS]
      notify <title> [--body TEXT] [--tab TAB]
      events [--after N] [--types a,b.*] [--count N] [--timeout SEC]
                                              stream events (one line each; --json prints raw lines)
      hooks status|install|uninstall [--config-dir DIR]... [--hook-command CMD] [--script FILE] [--yes]
                                              Claude Code hook entries; install is a dry run without --yes
      resume-command <tab-json|->             print the shell command that resumes a tab's Claude session
      call <method> [params-json]             raw API call
      help | version
      (uninstall: see Help ▸ Uninstall… in the app)

    <ws>, <tab>, CARD and <split> accept a full id or a unique id prefix; workspaces also a unique name.
    Inside a meum tab $MEUM_WORKSPACE and $MEUM_TAB are the defaults where a workspace or tab is optional.
    """

    public static let version = "meum \(ControlInfo.appVersion ?? "(development build)") (api \(ControlInfo.apiVersion))"

    /// `meum version`: this CLI's meum, and the running meum's when it differs (an app updated but not restarted).
    static func versionText(_ ctx: inout Ctx) -> String {
        guard let r = try? ctx.rpc(MeumMethod.ping) else { return version }
        let running = r["version"]?.stringValue
        if running == ControlInfo.appVersion { return version }
        let line = "the running meum is " + (running ?? "older than 0.5 (it doesn't say)")
        return version + "\n" + line + (ControlInfo.appVersion == nil ? "" : "; restart it to use this one")
    }

    @discardableResult
    /// The usage lines of one command (`["tab"]`, `["tab", "new"]`) with their continuation lines; nil when none match.
    static func commandUsage(_ words: [String]) -> String? {
        let prefix = words.joined(separator: " ")
        var out: [String] = [], inBlock = false
        for line in usage.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let trimmed = line.drop { $0 == " " }
            let indent = line.count - trimmed.count
            if indent == 2 {
                // a command line: "tab new …", or one naming alternatives ("tab select|close", "hooks status|install|…")
                let head = trimmed.split(separator: " ").prefix(words.count).map(String.init)
                inBlock = head.count == words.count && zip(head, words).allSatisfy { h, w in
                    h == w || h.split(separator: "|").contains(Substring(w))
                }
                if inBlock { out.append(line) }
            } else if inBlock, indent > 2 {
                out.append(line)
            } else {
                inBlock = false
            }
        }
        guard !out.isEmpty else { return nil }
        return "usage: meum " + prefix + " …\n\n" + out.joined(separator: "\n")
            + "\n\nmeum help: every command."
    }

    public static func run(_ args: [String], environment: CLIEnvironment = .live) -> Int32 {
        do {
            try dispatch(args, Ctx(env: environment))
            return 0
        } catch let e as CLIError {
            environment.stderr("meum: \(e)")
            if case .usage = e { environment.stderr("run 'meum help' for usage") }
            return e.exitCode
        } catch {
            environment.stderr("meum: \(error)")
            return 1
        }
    }

    // MARK: context

    struct Ctx {
        var env: CLIEnvironment
        var json = false
        var socket: String?

        init(env: CLIEnvironment) { self.env = env }

        var socketPath: String { socket ?? ControlPaths.socketPath(env: env.env, home: env.home) }
        func client() -> ControlClient { ControlClient(socketPath: socketPath, timeout: 15) }
        func out(_ s: String) { env.stdout(s) }

        func rpc(_ method: String, _ params: JSON = .object([:])) throws -> JSON {
            do { return try client().call(method, params) }
            catch let e as ControlError { throw CLIError.failure("\(e.message) [\(e.code)]") }
            catch let e as ClientError {
                if case .notRunning = e { throw CLIError.unreachable("\(e)") }
                throw CLIError.failure("\(e)")
            }
        }

        /// Prints `result` as JSON with --json, otherwise `human` (or nothing when it returns nil).
        func show(_ result: JSON, human: (JSON) -> String?) {
            if json { out(result.prettyString) } else if let s = human(result) { out(s) }
        }
    }

    static func parse(_ ctx: inout Ctx, _ args: [String], values: Set<String> = [], bools: Set<String> = []) throws -> ParsedArgs {
        let p = try ParsedArgs.parse(args, valueOptions: values.union(["socket"]), boolOptions: bools.union(["json"]))
        if p.has("json") { ctx.json = true }
        if let s = p.value("socket") { ctx.socket = s }
        return p
    }

    // MARK: dispatch

    static func dispatch(_ allArgs: [String], _ base: Ctx) throws {
        var ctx = base
        // Global options may precede the command.
        var args = allArgs
        var lead: [String] = []
        while let a = args.first, a.hasPrefix("-"), a != "--help", a != "-h", a != "--version" {
            lead.append(args.removeFirst())
            if a == "--socket", !args.isEmpty { lead.append(args.removeFirst()) }
        }
        _ = try parse(&ctx, lead)
        guard let cmd = args.first else { ctx.out(usage); return }
        let rest = Array(args.dropFirst())
        // `meum tab --help`, `meum tab new -h`: that command's lines of the usage
        if cmd != "help", rest.contains(where: { $0 == "--help" || $0 == "-h" }) {
            let words = [cmd] + rest.prefix { !$0.hasPrefix("-") }.prefix(1)
            if let text = commandUsage(words) ?? commandUsage([cmd]) { ctx.out(text); return }
        }

        switch cmd {
        case "help", "--help", "-h": ctx.out(usage)
        case "version", "--version": ctx.out(versionText(&ctx))
        case "ping": try ping(&ctx, rest)
        case "tree": try tree(&ctx, rest)
        case "workspace", "ws": try workspace(&ctx, rest)
        case "tab": try tab(&ctx, rest)
        case "status": try status(&ctx, rest)
        case "split": try split(&ctx, rest)
        case "settings": try settings(&ctx, rest)
        case "sidebar": try sidebar(&ctx, rest)
        case "group", "groups": try group(&ctx, rest)
        case "update":
            let p = try parse(&ctx, rest)
            let sub = p.positionals.first ?? "check"
            guard ["check", "install"].contains(sub), p.positionals.count <= 1 else { throw CLIError.usage("usage: meum update [check|install]") }
            ctx.show(try ctx.rpc(sub == "check" ? MeumMethod.updateCheck : MeumMethod.updateInstall)) { r in
                if let v = r["installed"]?.stringValue { return "installed \(v); meum restarts" }
                if r["canUpdate"]?.boolValue == false { return r["reason"]?.stringValue ?? "cannot update" }
                if r["available"]?.boolValue == true { return "meum \(r["latest"]?.stringValue ?? "?") is available (you have \(r["current"]?.stringValue ?? "?"))" }
                return "up to date (\(r["current"]?.stringValue ?? "?"))"
            }
        case "notify": try notify(&ctx, rest)
        case "widget", "widgets": try widget(&ctx, rest)
        case "mcp":
            let p = try parse(&ctx, rest)
            try p.expectPositionals([], command: "meum mcp")
            var here = MCPServer.Here(env: ctx.env.env)
            if here.socket == nil { here.socket = ctx.socket }   // --socket: drive that meum from outside it
            MCPServer.run(socket: ctx.socketPath, here: here)
        case "events": try events(&ctx, rest)
        case "hooks": try hooks(&ctx, rest)
        case "resume-command": try resumeCommand(&ctx, rest)
        case "call": try call(&ctx, rest)
        default: throw CLIError.usage("unknown command '\(cmd)'")
        }
    }

    // MARK: simple commands

    static func ping(_ ctx: inout Ctx, _ args: [String]) throws {
        let p = try parse(&ctx, args)
        try p.expectPositionals([], command: "meum ping")
        let r = try ctx.rpc(MeumMethod.ping)
        ctx.show(r) {
            "ok meum \($0["version"]?.stringValue ?? "?") (\($0["api"]?.stringValue ?? "?")) pid \($0["pid"]?.intValue.map(String.init) ?? "?"), \($0["methods"]?.arrayValue?.count ?? 0) methods"
        }
    }

    static func tree(_ ctx: inout Ctx, _ args: [String]) throws {
        let p = try parse(&ctx, args)
        try p.expectPositionals([], command: "meum tree [--json]")
        let r = try ctx.rpc(MeumMethod.tree)
        ctx.show(r) { CLIRender.tree($0) }
    }

    static func call(_ ctx: inout Ctx, _ args: [String]) throws {
        let p = try parse(&ctx, args)
        try p.expectPositionals(["method"], optional: 1, command: "meum call")
        var params: JSON = .object([:])
        if p.positionals.count > 1 {
            let raw = p.positionals[1] == "-" ? ctx.env.readStdin() : p.positionals[1]
            do { params = try JSON.parse(raw) } catch { throw CLIError.usage("params are not valid JSON") }
        }
        let r = try ctx.rpc(p.positionals[0], params)
        ctx.out(ctx.json ? r.prettyString : r.compactString)
    }

    static func resumeCommand(_ ctx: inout Ctx, _ args: [String]) throws {
        let p = try parse(&ctx, args)
        try p.expectPositionals(["tab-json|-"], command: "meum resume-command")
        let raw = p.positionals[0] == "-" ? ctx.env.readStdin() : p.positionals[0]
        guard let j = try? JSON.parse(raw) else { throw CLIError.usage("argument is not valid JSON") }
        guard let info = ResumeInfo(json: j) else {
            throw CLIError.failure("no agent session in that JSON (needs sessionID, directly or under 'agent')")
        }
        let cmd = ResumeCommand.build(info, home: ctx.env.home)
        ctx.out(ctx.json ? JSON.object(["command": .string(cmd)]).prettyString : cmd)
    }

    // MARK: references

    static func resolveWorkspace(_ ctx: Ctx, _ ref: String) throws -> String {
        let list = CLIRender.workspaceList(try ctx.rpc(MeumMethod.workspaceList))
        let rows = list.compactMap { w -> (id: String, name: String)? in
            guard let id = w["id"]?.stringValue else { return nil }
            return (id, w["name"]?.stringValue ?? "")
        }
        if let e = rows.first(where: { $0.id.lowercased() == ref.lowercased() }) { return e.id }
        let byPrefix = rows.filter { $0.id.lowercased().hasPrefix(ref.lowercased()) }
        if byPrefix.count == 1 { return byPrefix[0].id }
        if byPrefix.count > 1 { throw CLIError.failure("'\(ref)' matches \(byPrefix.count) workspaces; use more of the id") }
        let byName = rows.filter { $0.name.lowercased() == ref.lowercased() }
        if byName.count == 1 { return byName[0].id }
        if byName.count > 1 { throw CLIError.failure("name '\(ref)' is ambiguous; use the id") }
        throw CLIError.failure("no workspace '\(ref)'")
    }

    static func resolveTab(_ ctx: Ctx, _ ref: String) throws -> String {
        let all = CLIRender.tabs(in: try ctx.rpc(MeumMethod.tree)).map(\.id)
        if let e = all.first(where: { $0.lowercased() == ref.lowercased() }) { return e }
        let m = all.filter { $0.lowercased().hasPrefix(ref.lowercased()) }
        if m.count == 1 { return m[0] }
        if m.count > 1 { throw CLIError.failure("'\(ref)' matches \(m.count) tabs; use more of the id") }
        throw CLIError.failure("no tab '\(ref)'")
    }

    static func workspaceRef(_ ctx: Ctx, _ p: ParsedArgs, flag: String = "workspace") throws -> String? {
        if let v = p.value(flag) ?? ctx.env.env["MEUM_WORKSPACE"], !v.isEmpty { return try resolveWorkspace(ctx, v) }
        return nil
    }

    static func printID(_ ctx: Ctx, _ r: JSON) {
        ctx.show(r) { r in
            if let id = r["id"]?.stringValue { return id }
            if r.isNull { return nil }
            return r.compactString
        }
    }

    // MARK: sidebar

    static func sidebar(_ ctx: inout Ctx, _ args: [String]) throws {
        let p = try parse(&ctx, args)
        var params: [String: JSON] = [:]
        switch p.positionals.first ?? "toggle" {
        case "toggle": break
        case "collapse": params["collapsed"] = .bool(true)
        case "expand": params["collapsed"] = .bool(false)
        default: throw CLIError.usage("usage: meum sidebar [toggle|collapse|expand]")
        }
        guard p.positionals.count <= 1 else { throw CLIError.usage("usage: meum sidebar [toggle|collapse|expand]") }
        ctx.show(try ctx.rpc(MeumMethod.sidebarSetCollapsed, .object(params))) { r in
            r["collapsed"]?.boolValue == true ? "collapsed" : "expanded"
        }
    }

    // MARK: group

    static func group(_ ctx: inout Ctx, _ args: [String]) throws {
        let usage = "usage: meum group list|new|add|remove|rename|collapse|expand|toggle|ungroup"
        guard let sub = args.first else { throw CLIError.usage(usage) }
        let p = try parse(&ctx, Array(args.dropFirst()))
        let pos = p.positionals
        func here() throws -> [JSON] {
            guard let w = ctx.env.env["MEUM_WORKSPACE"], !w.isEmpty else {
                throw CLIError.usage("name the workspaces (outside a meum tab there is no default)")
            }
            return [.string(w)]
        }
        func refs(_ names: ArraySlice<String>) throws -> [JSON] {
            names.isEmpty ? try here() : try names.map { .string(try resolveWorkspace(ctx, $0)) }
        }
        func groupLine(_ g: JSON) -> String {
            let n = g["workspaces"]?.arrayValue?.count ?? 0
            return "\(g["name"]?.stringValue ?? "")\t\(n) workspace\(n == 1 ? "" : "s")\((g["collapsed"]?.boolValue ?? false) ? "\tcollapsed" : "")"
        }
        switch sub {
        case "list":
            ctx.show(try ctx.rpc(MeumMethod.groupList)) { r in
                (r["groups"]?.arrayValue ?? []).map(groupLine).joined(separator: "\n")
            }
        case "new":
            guard let name = pos.first else { throw CLIError.usage("usage: meum group new <name> [<ws>...]") }
            ctx.show(try ctx.rpc(MeumMethod.groupNew, ["name": .string(name), "workspaces": .array(try refs(pos.dropFirst()))]), human: groupLine)
        case "add":
            guard let g = pos.first else { throw CLIError.usage("usage: meum group add <group> [<ws>...]") }
            printOK(ctx, try ctx.rpc(MeumMethod.workspaceSetGroup, ["ids": .array(try refs(pos.dropFirst())), "group": .string(g)]))
        case "remove":
            printOK(ctx, try ctx.rpc(MeumMethod.workspaceSetGroup, ["ids": .array(try refs(pos[...])), "group": .null]))
        case "rename":
            guard pos.count == 2 else { throw CLIError.usage("usage: meum group rename <group> <name>") }
            ctx.show(try ctx.rpc(MeumMethod.groupRename, ["group": .string(pos[0]), "name": .string(pos[1])]), human: groupLine)
        case "collapse", "expand", "toggle":
            guard pos.count == 1 else { throw CLIError.usage("usage: meum group \(sub) <group>") }
            var params: [String: JSON] = ["group": .string(pos[0])]
            if sub != "toggle" { params["collapsed"] = .bool(sub == "collapse") }
            ctx.show(try ctx.rpc(MeumMethod.groupSetCollapsed, .object(params))) { r in
                r["collapsed"]?.boolValue == true ? "collapsed" : "expanded"
            }
        case "ungroup":
            guard pos.count == 1 else { throw CLIError.usage("usage: meum group ungroup <group>") }
            printOK(ctx, try ctx.rpc(MeumMethod.groupUngroup, ["group": .string(pos[0])]))
        default:
            throw CLIError.usage(usage)
        }
    }

    // MARK: workspace

    static func workspace(_ ctx: inout Ctx, _ args: [String]) throws {
        guard let sub = args.first else { throw CLIError.usage("usage: meum workspace list|new|select|rename|close|color|icon|labels|pin|reorder|read|unread") }
        let rest = Array(args.dropFirst())
        switch sub {
        case "list", "ls":
            let p = try parse(&ctx, rest)
            try p.expectPositionals([], command: "meum workspace list")
            ctx.show(try ctx.rpc(MeumMethod.workspaceList)) { CLIRender.workspaceTable($0) }
        case "new":
            let p = try parse(&ctx, rest, values: ["cwd", "color"])
            try p.expectPositionals([], optional: 1, command: "meum workspace new [name]")
            var params: [String: JSON] = [:]
            if let n = p.positionals.first { params["name"] = .string(n) }
            if let c = p.value("cwd") { params["cwd"] = .string(c) }
            if let c = p.value("color") { params["color"] = .string(c) }
            printID(ctx, try ctx.rpc(MeumMethod.workspaceNew, .object(params)))
        case "select", "close":
            let p = try parse(&ctx, rest)
            try p.expectPositionals(["ws"], command: "meum workspace \(sub)")
            let id = try resolveWorkspace(ctx, p.positionals[0])
            let m = sub == "select" ? MeumMethod.workspaceSelect : MeumMethod.workspaceClose
            printOK(ctx, try ctx.rpc(m, ["id": .string(id)]))
        case "rename":
            let p = try parse(&ctx, rest)
            try p.expectPositionals(["ws", "name"], command: "meum workspace rename")
            let id = try resolveWorkspace(ctx, p.positionals[0])
            printOK(ctx, try ctx.rpc(MeumMethod.workspaceRename, ["id": .string(id), "name": .string(p.positionals[1])]))
        case "color":
            let p = try parse(&ctx, rest)
            try p.expectPositionals(["ws", "HEX|none"], command: "meum workspace color")
            let id = try resolveWorkspace(ctx, p.positionals[0])
            let c = p.positionals[1]
            printOK(ctx, try ctx.rpc(MeumMethod.workspaceSetColor, ["id": .string(id), "color": c == "none" ? .null : .string(c)]))
        case "labels":
            let p = try parse(&ctx, rest, values: ["workspace"])
            guard let ws = try workspaceRef(ctx, p) else { throw CLIError.usage("--workspace is required outside a meum tab") }
            // no labels: print them; "none" clears them
            var params: [String: JSON] = ["id": .string(ws)]
            if !p.positionals.isEmpty {
                params["labels"] = .array((p.positionals == ["none"] ? [] : p.positionals).map { .string($0) })
            }
            ctx.show(try ctx.rpc(MeumMethod.workspaceSetLabels, .object(params))) { r in
                let l = r["labels"]?.arrayValue?.compactMap(\.stringValue) ?? []
                return l.isEmpty ? "no labels" : l.joined(separator: " ")
            }
        case "icon":
            let p = try parse(&ctx, rest, values: ["workspace"])
            try p.expectPositionals(["ICON|none"], command: "meum workspace icon")
            guard let ws = try workspaceRef(ctx, p) else { throw CLIError.usage("--workspace is required outside a meum tab") }
            let icon = p.positionals[0]
            printOK(ctx, try ctx.rpc(MeumMethod.workspaceSetIcon, ["id": .string(ws), "icon": icon == "none" ? .null : .string(icon)]))
        case "meta":
            let sub2 = rest.first.flatMap { ["list", "set", "unset"].contains($0) ? $0 : nil } ?? "list"
            let p = try parse(&ctx, rest.first == sub2 ? Array(rest.dropFirst()) : rest, values: ["workspace"])
            guard let ws = try workspaceRef(ctx, p) else { throw CLIError.usage("--workspace is required outside a meum tab") }
            switch sub2 {
            case "set":
                try p.expectPositionals(["key", "value"], command: "meum workspace meta set")
                _ = try ctx.rpc(MeumMethod.workspaceSetMeta, ["id": .string(ws), "key": .string(p.positionals[0]), "value": .string(p.positionals[1])])
            case "unset":
                try p.expectPositionals(["key"], command: "meum workspace meta unset")
                _ = try ctx.rpc(MeumMethod.workspaceSetMeta, ["id": .string(ws), "key": .string(p.positionals[0]), "value": .null])
            default:
                try p.expectPositionals([], command: "meum workspace meta")
            }
            let all = try ctx.rpc(MeumMethod.workspaceList)
            let w = all.arrayValue?.first { $0["id"]?.stringValue?.lowercased() == ws.lowercased() }
            let meta = w?["metadata"] ?? .object([:])
            ctx.show(["metadata": meta, "remotes": w?["remotes"] ?? .array([])]) { r in
                let m = (r["metadata"]?.objectValue ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)\t\($0.value.stringValue ?? "")" }
                let rem = (r["remotes"]?.arrayValue ?? []).compactMap(\.stringValue).map { "remote\t\($0)" }
                return (m + rem).isEmpty ? "(no metadata)" : (m + rem).joined(separator: "\n")
            }
        case "pin":
            let p = try parse(&ctx, rest, bools: ["off"])
            try p.expectPositionals(["ws"], command: "meum workspace pin [--off]")
            let id = try resolveWorkspace(ctx, p.positionals[0])
            printOK(ctx, try ctx.rpc(MeumMethod.workspacePin, ["id": .string(id), "pinned": .bool(!p.has("off"))]))
        case "reorder":
            let p = try parse(&ctx, rest)
            try p.expectPositionals(["ws", "index"], command: "meum workspace reorder")
            guard let idx = Int(p.positionals[1]) else { throw CLIError.usage("index must be a number") }
            let id = try resolveWorkspace(ctx, p.positionals[0])
            printOK(ctx, try ctx.rpc(MeumMethod.workspaceReorder, ["id": .string(id), "index": .int(idx)]))
        case "read", "unread":
            let p = try parse(&ctx, rest)
            try p.expectPositionals(["ws"], command: "meum workspace \(sub)")
            let id = try resolveWorkspace(ctx, p.positionals[0])
            let m = sub == "read" ? MeumMethod.workspaceMarkRead : MeumMethod.workspaceMarkUnread
            printOK(ctx, try ctx.rpc(m, ["id": .string(id)]))
        default:
            throw CLIError.usage("unknown workspace command '\(sub)'")
        }
    }

    static func printOK(_ ctx: Ctx, _ r: JSON) {
        ctx.show(r) { $0.isNull ? "ok" : ($0["id"]?.stringValue ?? "ok") }
    }

    // MARK: tab

    static func tab(_ ctx: inout Ctx, _ args: [String]) throws {
        guard let sub = args.first else { throw CLIError.usage("usage: meum tab new|select|close|send|paste|labels|focused") }
        let rest = Array(args.dropFirst())
        switch sub {
        case "new":
            let p = try parse(&ctx, rest, values: ["workspace", "card", "cwd", "command", "split", "widget", "config"])
            try p.expectPositionals([], command: "meum tab new")
            var params: [String: JSON] = [:]
            if let w = try workspaceRef(ctx, p) { params["workspace"] = .string(w) }
            if let c = p.value("card") { params["card"] = .string((try? resolveNode(ctx, c, kind: .card)) ?? c) }
            if let c = p.value("cwd") { params["cwd"] = .string(c) }
            if let c = p.value("command") { params["command"] = .string(c) }
            if let w = p.value("widget") { params["widget"] = .string(w) }
            if let c = p.value("config") {
                guard let j = try? JSON.parse(c) else { throw CLIError.usage("--config must be JSON") }
                params["config"] = j
            }
            if let s = p.value("split") {
                guard s == "right" || s == "down" else { throw CLIError.usage("--split must be 'right' or 'down'") }
                params["split"] = .string(s)
            }
            printID(ctx, try ctx.rpc(MeumMethod.tabNew, .object(params)))
        case "focus":
            let p = try parse(&ctx, rest, values: ["claude-id"])
            try p.expectPositionals([], command: "meum tab focus --claude-id ID")
            guard let sid = p.value("claude-id"), !sid.isEmpty else { throw CLIError.usage("meum tab focus --claude-id ID") }
            printOK(ctx, try ctx.rpc(MeumMethod.tabSelect, ["claude": .string(sid), "activate": .bool(true)]))
        case "select", "close":
            let p = try parse(&ctx, rest)
            try p.expectPositionals(["tab"], command: "meum tab \(sub)")
            let id = try resolveTab(ctx, p.positionals[0])
            printOK(ctx, try ctx.rpc(sub == "select" ? MeumMethod.tabSelect : MeumMethod.tabClose, ["tab": .string(id)]))
        case "paste":
            let p = try parse(&ctx, rest, bools: ["submit"])
            try p.expectPositionals(["tab", "text"], command: "meum tab paste [--submit]")
            let id = try resolveTab(ctx, p.positionals[0])
            let text = p.positionals[1] == "-" ? ctx.env.readStdin() : p.positionals[1]
            var params: [String: JSON] = ["tab": .string(id), "text": .string(text)]
            if p.has("submit") { params["submit"] = .bool(true) }
            printOK(ctx, try ctx.rpc(MeumMethod.tabPaste, .object(params)))
        case "labels":
            // meum tab labels <label>... | none [--tab TAB]; inside a meum tab the tab defaults to $MEUM_TAB
            let p = try parse(&ctx, rest, values: ["tab"])
            guard let t = p.value("tab") ?? ctx.env.env["MEUM_TAB"], !t.isEmpty else {
                throw CLIError.usage("meum tab labels <label>...|none --tab TAB (outside a meum tab)")
            }
            let id = try resolveTab(ctx, t)
            // no labels: print them; "none" clears them
            var params: [String: JSON] = ["tab": .string(id)]
            if !p.positionals.isEmpty {
                params["labels"] = .array((p.positionals == ["none"] ? [] : p.positionals).map { .string($0) })
            }
            ctx.show(try ctx.rpc(MeumMethod.tabSetLabels, .object(params))) { r in
                let l = r["labels"]?.arrayValue?.compactMap(\.stringValue) ?? []
                return l.isEmpty ? "no labels" : l.joined(separator: " ")
            }
        case "focused":
            let p = try parse(&ctx, rest)
            try p.expectPositionals([], command: "meum tab focused")
            ctx.show(try ctx.rpc(MeumMethod.tabFocused)) { $0["tab"]?.stringValue }
        case "move":
            let p = try parse(&ctx, rest, values: ["card", "index", "split"])
            try p.expectPositionals(["tab"], command: "meum tab move")
            var params: [String: JSON] = ["tab": .string(try resolveTab(ctx, p.positionals[0]))]
            if let c = p.value("card") { params["card"] = .string(try resolveNode(ctx, c, kind: .card)) }
            if let i = try p.int("index") { params["index"] = .int(i) }
            if let s = p.value("split") {
                guard ["left", "right", "up", "down"].contains(s) else {
                    throw CLIError.usage("--split must be left, right, up or down")
                }
                params["split"] = .string(s)
            }
            printOK(ctx, try ctx.rpc(MeumMethod.tabMove, .object(params)))
        default:
            throw CLIError.usage("unknown tab command '\(sub)'")
        }
    }

    // MARK: split and settings

    static func split(_ ctx: inout Ctx, _ args: [String]) throws {
        guard args.first == "resize" else { throw CLIError.usage("usage: meum split resize <split> <ratio>") }
        let p = try parse(&ctx, Array(args.dropFirst()))
        try p.expectPositionals(["split", "ratio"], command: "meum split resize")
        guard let r = Double(p.positionals[1]) else { throw CLIError.usage("ratio must be a number") }
        let id = try resolveNode(ctx, p.positionals[0], kind: .split)
        printOK(ctx, try ctx.rpc(MeumMethod.splitResize, ["split": .string(id), "ratio": .double(r)]))
    }

    static func settings(_ ctx: inout Ctx, _ args: [String]) throws {
        let sub = args.first ?? "get"
        let rest = args.isEmpty ? [] : Array(args.dropFirst())
        switch sub {
        case "get":
            let p = try parse(&ctx, rest)
            try p.expectPositionals([], optional: 1, command: "meum settings get [key]")
            if let key = p.positionals.first {
                let r = try ctx.rpc(MeumMethod.settingsGet, ["key": .string(key)])
                ctx.show(r) { $0["value"]?.compactString }
            } else {
                let r = try ctx.rpc(MeumMethod.settingsGet)
                ctx.show(r) { r in
                    let o = r["settings"]?.objectValue ?? [:]
                    return o.keys.sorted().map { "\($0) = \(o[$0]!.compactString)" }.joined(separator: "\n")
                }
            }
        case "set":
            let p = try parse(&ctx, rest)
            try p.expectPositionals(["key", "value"], command: "meum settings set")
            let raw = p.positionals[1]
            let value = (try? JSON.parse(raw)) ?? .string(raw)
            let r = try ctx.rpc(MeumMethod.settingsSet, ["key": .string(p.positionals[0]), "value": value])
            ctx.show(r) { "\($0["key"]?.stringValue ?? "?") = \($0["value"]?.compactString ?? "?")" }
        default:
            throw CLIError.usage("unknown settings command '\(sub)'")
        }
    }

    static func widget(_ ctx: inout Ctx, _ args: [String]) throws {
        let sub = args.first ?? "list"
        let p = try parse(&ctx, args.isEmpty ? [] : Array(args.dropFirst()), values: ["widget", "out"], bools: ["data"])
        let human: (JSON) -> String? = { r in
            var lines = ["widgets: \(r["directory"]?.stringValue ?? "?") (\(r["apiVersion"]?.stringValue ?? "?"))"]
            let ws = (r["widgets"]?.arrayValue ?? []).sorted {
                ($0["position"]?.intValue ?? Int.max) < ($1["position"]?.intValue ?? Int.max)
            }
            for w in ws {
                let failed = w["error"]?.stringValue != nil || w["trust"]?.stringValue == "unverified"
                let mark = w["loaded"]?.boolValue == true ? (w["shown"]?.boolValue == true ? "*" : "~")
                    : w["disabled"]?.boolValue == true ? "-"
                    : (w["scope"]?.stringValue == "tile" && !failed) ? "+" : "!"
                let trust = w["trust"]?.stringValue.map { $0 == "unverified" ? "  UNVERIFIED" : "  (\($0))" } ?? ""
                lines.append("\(mark) \(w["id"]?.stringValue ?? "?")  \(w["displayName"]?.stringValue ?? "")  [\(w["scope"]?.stringValue ?? "global")]\(trust)  \(w["folder"]?.stringValue ?? "")")
            }
            if r["widgets"]?.arrayValue?.isEmpty ?? true { lines.append("  (none)") }
            else { lines.append("(* shown  ~ loaded, hidden  + opens as a tab  - switched off  ! failed to load)") }
            if let e = r["error"]?.stringValue { lines.append("error: \(e)") }
            return lines.joined(separator: "\n")
        }
        switch sub {
        case "list", "reload":
            try p.expectPositionals([], command: "meum widget \(sub)")
            ctx.show(try ctx.rpc(sub == "list" ? MeumMethod.widgetList : MeumMethod.widgetReload), human: human)
        case "enable", "disable":
            guard p.positionals.count == 1 else { throw CLIError.usage("meum widget \(sub) <id>") }
            ctx.show(try ctx.rpc(MeumMethod.widgetEnable, ["id": .string(p.positionals[0]), "enabled": .bool(sub == "enable")]),
                     human: human)
        case "send":
            var params: [String: JSON] = [:]
            var rest = p.positionals
            if let w = p.value("widget") { params["widget"] = .string(w) } else {
                guard !rest.isEmpty else { throw CLIError.usage("meum widget send <tab> <json> (or --widget ID <json>)") }
                params["tab"] = .string(try resolveTab(ctx, rest.removeFirst()))
            }
            guard rest.count == 1 else { throw CLIError.usage("meum widget send <tab> <json>") }
            let raw = rest[0] == "-" ? ctx.env.readStdin() : rest[0]
            params["message"] = (try? JSON.parse(raw)) ?? .string(raw)
            let r = try ctx.rpc(MeumMethod.widgetSend, .object(params))
            ctx.out(ctx.json ? r.prettyString : r.compactString)
        case "screenshot":
            var params: [String: JSON] = [:]
            if let w = p.value("widget") { params["widget"] = .string(w) } else {
                guard p.positionals.count == 1 else { throw CLIError.usage("meum widget screenshot <tab> [--out FILE]") }
                params["tab"] = .string(try resolveTab(ctx, p.positionals[0]))
            }
            let name = (params["tab"]?.stringValue ?? params["widget"]?.stringValue ?? "widget").prefix(8)
            let out = p.value("out") ?? "widget-\(name).png"
            let path = out.hasPrefix("/") ? out : FileManager.default.currentDirectoryPath + "/" + out
            params["path"] = .string(path)
            let r = try ctx.rpc(MeumMethod.widgetScreenshot, .object(params))
            ctx.show(r) { $0["path"]?.stringValue }
        case "catalog":
            try p.expectPositionals([], command: "meum widget catalog")
            ctx.show(try ctx.rpc(MeumMethod.widgetCatalog)) { r in
                var lines = ["catalog: \(r["url"]?.stringValue ?? "?")"]
                if let n = r["notice"]?.stringValue { lines.append("note: \(n) (details in meum.log)") }
                for w in r["widgets"]?.arrayValue ?? [] {
                    let state = w["runs"]?.boolValue == false ? (w["needsMeum"]?.stringValue.map { "needs meum \($0)" } ?? "not for this meum")
                        : w["update"]?.boolValue == true ? "update \(w["installedVersion"]?.stringValue ?? "?") -> \(w["version"]?.stringValue ?? "?")"
                        : w["installed"]?.boolValue == true ? "installed" : "available"
                    lines.append("\(w["id"]?.stringValue ?? "?")  \(w["displayName"]?.stringValue ?? "")  \(w["version"]?.stringValue ?? "")  [\(state)]")
                    if let d = w["description"]?.stringValue, !d.isEmpty { lines.append("    \(d)") }
                }
                if r["widgets"]?.arrayValue?.isEmpty ?? true { lines.append("  (empty)") }
                return lines.joined(separator: "\n")
            }
        case "install", "update", "allow":
            guard p.positionals.count == 1 else { throw CLIError.usage("meum widget \(sub) <id>") }
            let m = sub == "install" ? MeumMethod.widgetInstall : sub == "update" ? MeumMethod.widgetUpdate : MeumMethod.widgetAllow
            ctx.show(try ctx.rpc(m, ["id": .string(p.positionals[0])]), human: human)
        case "remove", "uninstall":
            guard p.positionals.count == 1 else { throw CLIError.usage("meum widget remove <id> [--data]") }
            ctx.show(try ctx.rpc(MeumMethod.widgetRemove, ["id": .string(p.positionals[0]), "data": .bool(p.has("data"))]),
                     human: human)
        case "offer":
            guard p.positionals.count == 1 else { throw CLIError.usage("meum widget offer <folder.meumwidget>") }
            let raw = p.positionals[0]
            let path = raw.hasPrefix("/") ? raw : FileManager.default.currentDirectoryPath + "/" + raw
            let r = try ctx.rpc(MeumMethod.widgetOffer, ["path": .string(URL(fileURLWithPath: path).standardizedFileURL.path)])
            if r["state"]?.stringValue == "refused", !ctx.json {
                throw CLIError.failure("refused: \(r["reason"]?.stringValue ?? "?")")
            }
            ctx.show(r) { r in
                r["state"]?.stringValue == "installed"
                    ? "\(r["id"]?.stringValue ?? "?") is installed already, the same build"
                    : "offered \(r["id"]?.stringValue ?? "?") (signed by \(r["team"]?.stringValue ?? "?")): meum asks the person under the sidebar"
            }
        case "order":
            _ = try ctx.rpc(MeumMethod.settingsSet, ["key": "widgetOrder", "value": .array(p.positionals.map { .string($0) })])
            ctx.show(try ctx.rpc(MeumMethod.widgetList), human: human)
        default: throw CLIError.usage("unknown widget command '\(sub)'")
        }
    }

    enum NodeKind { case card, split }

    /// Card or split ids from the tree, by full id or unique prefix.
    static func resolveNode(_ ctx: Ctx, _ ref: String, kind: NodeKind) throws -> String {
        var ids: [String] = []
        func walk(_ n: JSON) {
            guard case .object(let o) = n else { return }
            if let id = o["id"]?.stringValue, (o["tabs"] != nil) == (kind == .card) { ids.append(id) }
            if let f = o["first"] { walk(f) }
            if let s = o["second"] { walk(s) }
        }
        for ws in CLIRender.workspaceList(try ctx.rpc(MeumMethod.tree)) { walk(ws["root"] ?? .null) }
        let what = kind == .card ? "card" : "split"
        if let e = ids.first(where: { $0.lowercased() == ref.lowercased() }) { return e }
        let m = ids.filter { $0.lowercased().hasPrefix(ref.lowercased()) }
        if m.count == 1 { return m[0] }
        if m.count > 1 { throw CLIError.failure("'\(ref)' matches \(m.count) \(what)s; use more of the id") }
        throw CLIError.failure("no \(what) '\(ref)'")
    }

    // MARK: status and notify

    static func status(_ ctx: inout Ctx, _ args: [String]) throws {
        guard let sub = args.first else { throw CLIError.usage("usage: meum status set|clear") }
        let rest = Array(args.dropFirst())
        switch sub {
        case "set":
            let p = try parse(&ctx, rest, values: ["workspace", "color", "url"])
            try p.expectPositionals(["key", "value"], command: "meum status set")
            guard let ws = try workspaceRef(ctx, p) else { throw CLIError.usage("--workspace is required outside a meum tab") }
            var params: [String: JSON] = ["workspace": .string(ws), "key": .string(p.positionals[0]), "value": .string(p.positionals[1])]
            if let c = p.value("color") { params["color"] = .string(c) }
            if let u = p.value("url") { params["url"] = .string(u) }
            printOK(ctx, try ctx.rpc(MeumMethod.statusSet, .object(params)))
        case "clear":
            let p = try parse(&ctx, rest, values: ["workspace"])
            try p.expectPositionals(["key"], command: "meum status clear")
            guard let ws = try workspaceRef(ctx, p) else { throw CLIError.usage("--workspace is required outside a meum tab") }
            printOK(ctx, try ctx.rpc(MeumMethod.statusClear, ["workspace": .string(ws), "key": .string(p.positionals[0])]))
        default:
            throw CLIError.usage("unknown status command '\(sub)'")
        }
    }

    static func notify(_ ctx: inout Ctx, _ args: [String]) throws {
        let p = try parse(&ctx, args, values: ["body", "tab"])
        try p.expectPositionals(["title"], command: "meum notify")
        var params: [String: JSON] = ["title": .string(p.positionals[0])]
        if let b = p.value("body") { params["body"] = .string(b) }
        if let t = p.value("tab") ?? ctx.env.env["MEUM_TAB"], !t.isEmpty {
            params["tab"] = .string(p.value("tab") != nil ? try resolveTab(ctx, t) : t)
        }
        printOK(ctx, try ctx.rpc(MeumMethod.notify, .object(params)))
    }

    // MARK: events

    static func events(_ ctx: inout Ctx, _ args: [String]) throws {
        let p = try parse(&ctx, args, values: ["after", "types", "count", "timeout"])
        try p.expectPositionals([], command: "meum events")
        let after = try p.int("after")
        let count = try p.int("count")
        let types = p.value("types")?.split(separator: ",").map(String.init) ?? []
        var timeout: TimeInterval?
        if let t = try p.int("timeout") { timeout = TimeInterval(t) }
        let stream: EventStream
        do { stream = try ctx.client().subscribe(after: after, types: types, timeout: timeout) }
        catch let e as ControlError { throw CLIError.failure("\(e.message) [\(e.code)]") }
        catch let e as ClientError {
            if case .notRunning = e { throw CLIError.unreachable("\(e)") }
            throw CLIError.failure("\(e)")
        }
        if stream.info["gap"]?.boolValue == true {
            ctx.env.stderr("meum: some events were missed (the history does not reach back to --after)")
        }
        var n = 0
        while count == nil || n < count! {
            do {
                guard let raw = try stream.nextRaw() else { break }
                if ctx.json { ctx.out(String(decoding: raw, as: UTF8.self)) }
                else if let j = try? JSON.parse(raw), let e = Event.decode(j) { ctx.out(CLIRender.event(e)) }
                else { continue }
                n += 1
            } catch ClientError.timeout {
                break
            }
        }
        stream.close()
    }

    // MARK: hooks

    static func hooks(_ ctx: inout Ctx, _ args: [String]) throws {
        guard let sub = args.first, ["status", "install", "uninstall"].contains(sub) else {
            throw CLIError.usage("usage: meum hooks status|install|uninstall [--config-dir DIR]...")
        }
        let p = try parse(&ctx, Array(args.dropFirst()), values: ["config-dir", "hook-command", "script"], bools: ["yes"])
        try p.expectPositionals([], command: "meum hooks \(sub)")
        var installer = HookInstaller(home: ctx.env.home)
        if let c = p.value("hook-command") { installer.hookCommand = c }
        let dirs = p.all("config-dir").isEmpty ? HookInstaller.discoverConfigDirs(home: ctx.env.home) : p.all("config-dir")
        if dirs.isEmpty { throw CLIError.failure("no Claude config directories found (looked for ~/.claude*); pass --config-dir") }
        let targets = installer.targets(for: dirs)

        if sub == "status" {
            let sts = targets.map { installer.status(of: $0) }
            let own = p.value("script") ?? HookInstaller.bundledScript(nextTo: ctx.env.executable)
            let script = installer.scriptState(comparedTo: own)
            if ctx.json {
                ctx.out(JSON.array(sts.map { s in
                    guard case .object(var o) = statusJSON(s) else { return statusJSON(s) }
                    o["script"] = .string(script.rawValue)
                    return .object(o)
                }).prettyString)
            } else {
                for s in sts { ctx.out(statusLine(s)) }
                // the script only matters where hooks call it
                if sts.contains(where: { !$0.installedEvents.isEmpty }),
                   let line = scriptLine(script, path: installer.scriptDestination) { ctx.out(line) }
            }
            return
        }

        let action: HookInstaller.Action = sub == "install" ? .install : .uninstall
        let plans = targets.map { installer.plan(action, target: $0) }
        let yes = p.has("yes")
        var results: [JSON] = []
        var failed = false

        for plan in plans {
            let path = plan.target.settingsPath
            var entry: [String: JSON] = ["configDir": .string(plan.target.configDir), "settings": .string(path),
                                         "sharedWith": .array(plan.target.sharedWith.map { .string($0) }),
                                         "changed": .bool(plan.changed), "applied": false]
            if let e = plan.error {
                failed = true
                entry["error"] = .string(e)
                if !ctx.json { ctx.out("\(path): ERROR \(e)") }
            } else if !plan.changed {
                if !ctx.json { ctx.out("\(path): nothing to do (\(action == .install ? "already installed" : "not installed"))") }
            } else {
                if !ctx.json {
                    ctx.out("\(path)" + (plan.target.sharedWith.isEmpty ? "" : " (shared with \(plan.target.sharedWith.joined(separator: ", ")))"))
                    for n in plan.notes { ctx.out("note: \(n)") }
                    if !yes { ctx.out(plan.diff.trimmingCharacters(in: .newlines)) }
                }
                if yes {
                    do {
                        let r = try installer.apply(plan)
                        entry["applied"] = true
                        if let b = r.backupPath { entry["backup"] = .string(b) }
                        if !ctx.json { ctx.out("  \(action == .install ? "installed" : "removed")" + (r.backupPath.map { "; backup \($0)" } ?? "")) }
                    } catch {
                        failed = true
                        entry["error"] = .string("\(error)")
                        if !ctx.json { ctx.out("  ERROR \(error)") }
                    }
                } else {
                    entry["diff"] = .string(plan.diff)
                }
            }
            results.append(.object(entry))
        }

        // the script the hooks call: --script, else the one shipped next to this meum
        let script = p.value("script") ?? HookInstaller.bundledScript(nextTo: ctx.env.executable)
        if action == .install, script == nil, let dest = installer.scriptDestination,
           !FileManager.default.fileExists(atPath: dest) {
            ctx.env.stderr("meum: no meum-hook next to this meum to copy to \(dest); pass --script PATH")
        }
        if action == .install, let script {
            if let dest = installer.scriptDestination {
                if yes {
                    do { _ = try installer.installScript(from: script); if !ctx.json { ctx.out("script: copied to \(dest)") } }
                    catch { failed = true; ctx.env.stderr("meum: \(error)") }
                } else if !ctx.json {
                    ctx.out("script: would copy \(script) to \(dest)")
                }
            } else {
                failed = true
                ctx.env.stderr("meum: hook command '\(installer.hookCommand)' is not a plain path; cannot place the script")
            }
        }

        if ctx.json { ctx.out(JSON.array(results).prettyString) }
        else if !yes, plans.contains(where: \.changed) { ctx.out("dry run: nothing written. Re-run with --yes to apply.") }
        if failed { throw CLIError.failure("some targets failed") }
    }

    static func statusJSON(_ s: HookInstaller.Status) -> JSON {
        var o: [String: JSON] = [
            "configDir": .string(s.target.configDir), "settings": .string(s.target.settingsPath),
            "settingsExists": .bool(s.target.settingsExists), "symlink": .bool(s.target.viaSymlink),
            "sharedWith": .array(s.target.sharedWith.map { .string($0) }),
            "installed": .bool(s.isInstalled),
            "installedEvents": .array(s.installedEvents.map { .string($0) }),
            "missingEvents": .array(s.missingEvents.map { .string($0) }),
            "outdatedEvents": .array(s.outdatedEvents.map { .string($0) }),
            "foreignHooks": .int(s.foreignHooks),
        ]
        if let e = s.error { o["error"] = .string(e) }
        return .object(o)
    }

    static func scriptLine(_ s: HookInstaller.ScriptState, path: String?) -> String? {
        guard let path else { return nil }
        switch s {
        case .current: return "script \(path): current"
        case .differs: return "script \(path): differs from this meum's copy; `meum hooks install --yes` replaces it"
        case .missing: return "script \(path): MISSING, so the hooks run nothing and meum hears nothing; `meum hooks install --yes`"
        case .notExecutable: return "script \(path): not executable; `meum hooks install --yes`"
        case .unchecked: return "script \(path): present (no copy of meum's to compare with)"
        }
    }

    public static func statusLine(_ s: HookInstaller.Status) -> String {
        let shared = s.target.sharedWith.isEmpty ? "" : " (also \(s.target.sharedWith.joined(separator: ", ")))"
        let link = s.target.viaSymlink ? " -> \(s.target.settingsPath)" : ""
        var state: String
        if let e = s.error { state = "ERROR \(e)" }
        else if !s.target.settingsExists { state = "no settings.json (install would create it)" }
        else if s.isInstalled { state = "installed" + (s.outdatedEvents.isEmpty ? "" : " (command differs for \(s.outdatedEvents.joined(separator: ", ")))") }
        else if s.installedEvents.isEmpty { state = "not installed" }
        else { state = "partly installed (missing \(s.missingEvents.joined(separator: ", ")))" }
        return "\(s.target.configDir)\(link)\(shared): \(state)" + (s.foreignHooks > 0 ? "; \(s.foreignHooks) other hook(s) untouched" : "")
    }
}
