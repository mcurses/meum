import Foundation
import MeumCore

/// Builds the shell command that resumes an agent session after its zmx session is gone (after a reboot).
/// The integration step plugs in MeumControl's resume builder; v1 core ships a stub that resumes nothing.
protocol ResumeProvider: AnyObject {
    /// What to run in the tab's new session, or nil for a plain shell.
    func resumeCommand(for snapshot: AgentSnapshot, tab: Tab) -> ResumeStart?
}

/// A command line for a tab's new session. `startsAgent` is false when it only says why nothing was resumed.
struct ResumeStart {
    var command: String
    var startsAgent = true
}

final class NoResumeProvider: ResumeProvider {
    func resumeCommand(for snapshot: AgentSnapshot, tab: Tab) -> ResumeStart? { nil }
}

/// Debug stand-in (`MEUM_DEBUG_RESUME=1`): prints what would be resumed, so the seam can be checked end to end
/// before the integration step plugs in the real builder.
final class EchoResumeProvider: ResumeProvider {
    func resumeCommand(for snapshot: AgentSnapshot, tab: Tab) -> ResumeStart? {
        ResumeStart(command: "echo " + ZmxSessions.quote("meum-resume: session=\(snapshot.sessionID) cwd=\(snapshot.cwd ?? "-")"),
                    startsAgent: false)
    }
}

/// The bundled zmx: session names, listing, killing, and the surface command for a tab.
final class ZmxSessions {
    let binary: String
    let prefix: String
    /// Builds resume commands for tabs whose session is gone. The integration step replaces the stub.
    var resume: ResumeProvider
    /// The local script a remote tab's new session runs (`RemoteCommand.tabScript`): ssh to its machine, and an offer
    /// to connect again when it stops. Set by the window controller, which knows the machines and which tabs the
    /// person just opened.
    var remoteScript: ((Tab) -> String)?

    init(binary: String, prefix: String, resume: ResumeProvider = NoResumeProvider()) {
        self.binary = binary
        self.prefix = prefix
        self.resume = resume
    }

    /// The bundled binary (`Contents/Resources/bin/zmx`), else `MEUM_ZMX` / PATH as a development fallback.
    static func locate(bundle: Bundle = .main) -> String {
        if let r = bundle.resourceURL?.appendingPathComponent("bin/zmx").path,
           FileManager.default.isExecutableFile(atPath: r) { return r }
        if let e = ProcessInfo.processInfo.environment["MEUM_ZMX"], FileManager.default.isExecutableFile(atPath: e) {
            return e
        }
        return "zmx"
    }

    func name(for tabID: UUID) -> String { ZmxNaming.sessionName(for: tabID, prefix: prefix) }

    /// Names of the live sessions (all prefixes). Empty on error.
    func list() -> Set<String> {
        guard let out = run(["list", "--short"]) else { return [] }
        return Set(out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.contains(" ") }) // drops "no sessions found in ..."
    }

    /// Live sessions and the pid of each one's process (`zmx list`: "name=… pid=…"). Empty on error.
    func pids() -> [String: pid_t] {
        guard let out = run(["list"]) else { return [:] }
        var found: [String: pid_t] = [:]
        for line in out.split(separator: "\n") {
            var name: String?, pid: pid_t?
            for field in line.split(whereSeparator: { $0 == "\t" || $0 == " " }) {
                if field.hasPrefix("name=") { name = String(field.dropFirst(5)) }
                if field.hasPrefix("pid=") { pid = pid_t(field.dropFirst(4)) }
            }
            if let name, let pid { found[name] = pid }
        }
        return found
    }

    /// Kills the sessions of these tabs, off the main thread. Only names with our prefix are ever killed.
    func kill(tabs: [UUID]) {
        let names = tabs.map(name(for:)).filter { $0.hasPrefix(prefix) }
        guard !names.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async { [binary] in
            _ = Self.run(binary: binary, ["kill"] + names)
        }
    }

    /// Kills the live sessions of these tabs and waits for zmx (launch with `reattachSessions` off, before any
    /// surface attaches). Only names with our prefix. Returns how many were killed.
    @discardableResult
    func killNow(tabs: [UUID]) -> Int {
        let live = list()
        let names = tabs.map(name(for:)).filter { $0.hasPrefix(prefix) && live.contains($0) }
        guard !names.isEmpty else { return 0 }
        _ = run(["kill"] + names)
        return names.count
    }

    /// What a tab's surface runs.
    ///
    /// - The session exists: plain `zmx attach <name>` (zmx ignores a command for an existing session).
    /// - It is gone and the tab carries an agent snapshot: create it running the resume command, then a shell.
    /// - Otherwise: create it with the tab's command if it has one, else the login shell.
    func command(for tab: Tab, live: Set<String>) -> (command: String, resumed: Bool) {
        let (cmd, resumed) = attachCommand(for: tab, live: live)
        return (Self.afterFirstResize(cmd), resumed)
    }

    /// libghostty starts a surface's pty at a default 800×600 px and applies the view's real size only after its
    /// 25 ms resize coalescing. A `zmx attach` that starts inside that window sends the default size to the
    /// session first, and a TUI there (Claude Code) can keep drawing at it after the real size follows. Starting
    /// the client a moment later gives the session one size: the real one. (Through `env`: libghostty runs the
    /// command with `exec -l`, which would make a bare `sh` a login shell that reads the profile files.)
    static func afterFirstResize(_ command: String) -> String {
        "/usr/bin/env sh -c \(quote("sleep 0.15; exec " + command))"
    }

    private func attachCommand(for tab: Tab, live: Set<String>) -> (command: String, resumed: Bool) {
        let n = name(for: tab.id)
        let attach = "\(Self.quote(binary)) attach \(Self.quote(n))"
        if live.contains(n) { return (attach, false) }
        var startup: String?
        var resumed = false
        if let remote = remoteStartup(for: tab) {
            startup = remote
        } else if let agent = tab.agent, let start = resume.resumeCommand(for: agent, tab: tab) {
            startup = start.command
            resumed = start.startsAgent
        } else if let cmd = tab.command, !cmd.isEmpty {
            startup = cmd
        }
        guard let startup else { return (attach, false) }
        // An interactive login shell runs the startup command, so the user's PATH, functions and aliases from
        // the rc files apply (`claude` is often on a PATH set in .zshrc, or wrapped in a shell function).
        let shell = ProcessEnvironment.shell
        let script = "\(startup); exec \(Self.quote(shell)) -l"
        return ("\(attach) \(Self.quote(shell)) -ilc \(Self.quote(script))", resumed)
    }

    /// A remote tab's startup: its script in `sh`, run from the interactive login shell so the rc files' environment
    /// (an ssh agent socket, PATH) applies. `exec` means the tab ends when the script does.
    private func remoteStartup(for tab: Tab) -> String? {
        guard tab.remote != nil else { return nil }
        let script = remoteScript?(tab) ?? RemoteCommand.tabRefusalScript("meum could not build this tab's connection.")
        return "exec /bin/sh -c \(Self.quote(script))"
    }

    /// `zmx run` arguments that start a tab's saved Claude session in a new detached zmx session, the way the tab
    /// itself would start it (an interactive login shell, then a plain shell). nil when there is nothing to resume.
    /// `exec` replaces the bash that `zmx run` types into, so its completion marker never runs.
    func backgroundStart(for tab: Tab) -> [String]? {
        guard let agent = tab.agent, let start = resume.resumeCommand(for: agent, tab: tab), start.startsAgent else { return nil }
        let shell = ProcessEnvironment.shell
        return ["run", name(for: tab.id), "-d", "exec", shell, "-ilc", "\(start.command); exec \(Self.quote(shell)) -l"]
    }

    /// `zmx run` arguments that start a new terminal tab's session detached, as its surface would (its command in an
    /// interactive login shell, then a plain shell; without one, a login shell): for a tab opened in a workspace
    /// that is not on screen, which gets no surface until it is shown.
    func detachedStart(for tab: Tab) -> [String] {
        let shell = ProcessEnvironment.shell
        if let remote = remoteStartup(for: tab) { return ["run", name(for: tab.id), "-d", "exec", shell, "-ilc", remote] }
        guard let cmd = tab.command, !cmd.isEmpty else { return ["run", name(for: tab.id), "-d", "exec", shell, "-l"] }
        return ["run", name(for: tab.id), "-d", "exec", shell, "-ilc", "\(cmd); exec \(Self.quote(shell)) -l"]
    }

    /// Runs zmx with extra environment and a working directory, waiting for it (`zmx run -d` returns at once).
    /// False (and one log line) when zmx could not be started or exited with a failure.
    @discardableResult
    func run(_ args: [String], env: [String: String], cwd: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary.contains("/") ? binary : "/usr/bin/env")
        p.arguments = binary.contains("/") ? args : [binary] + args
        p.environment = ProcessInfo.processInfo.environment.merging(env) { _, new in new }
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { Log.error("zmx \(args.prefix(2).joined(separator: " ")): \(error)"); return false }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            Log.error("zmx \(args.prefix(2).joined(separator: " ")): exited with \(p.terminationStatus)")
            return false
        }
        return true
    }

    static func quote(_ s: String) -> String { GhosttyCallbacks.shellEscape(s) }

    private func run(_ args: [String]) -> String? { Self.run(binary: binary, args) }

    static func run(binary: String, _ args: [String]) -> String? {
        let p = Process()
        if binary.contains("/") {
            p.executableURL = URL(fileURLWithPath: binary)
            p.arguments = args
        } else {
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = [binary] + args
        }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }
}
