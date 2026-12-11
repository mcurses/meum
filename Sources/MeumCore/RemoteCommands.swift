// The commands meum runs on another machine, built here so tests can read every byte: cloning a folder there, the
// folder's setup command, and a terminal tab over ssh (`RemoteTab.swift`).
// Only builders: the app runs them, and only on the person's press in meum's window (docs/design/architecture.md,
// "Places").
//
// - The host is one argv element after `--`, so ssh never reads it as an option (`Machine.hostProblem` also refuses
//   a leading `-`). The clone and setup runs pass their argv to `Process` directly, without a local shell.
// - The command ssh hands the remote shell is one string; every value meum puts in it (remote URL, path, session
//   name) is quoted for a POSIX shell. A setup command is the person's own text and goes in as written.
// - No port, socket or agent forwarding: the argv holds no -R, -L, -D, -W or -A, and meum's control socket stays
//   on this Mac.

import Foundation

/// Quoting for the command line the other machine's shell reads.
public enum RemoteQuote {
    private static let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./,:@%+=")

    /// One word: as is when it holds only plain characters, else in single quotes (a `'` inside as `'\''`).
    public static func word(_ s: String) -> String {
        if !s.isEmpty, s.unicodeScalars.allSatisfy({ safe.contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// A path there: a leading `~/` stays the home folder (`~/code/x` as is, or `"$HOME"/'…'` when the rest needs
    /// quotes); anything else is one quoted word.
    public static func path(_ p: String) -> String {
        if p == "~" { return "~" }
        guard p.hasPrefix("~/") else { return word(p) }
        let rest = String(p.dropFirst(2))
        if rest.isEmpty { return "~/" }
        let q = word(rest)
        return q == rest ? "~/" + rest : "\"$HOME\"/" + q
    }

    /// An argv as one line a person can read (and paste into a shell).
    public static func line(_ argv: [String]) -> String { argv.map(word).joined(separator: " ") }
}

/// One ssh run: what `Process` gets, the command the other machine's shell runs, and the line shown to the person.
public struct RemoteRun: Equatable, Sendable {
    /// The ssh binary.
    public var executable: String
    /// Everything after it: options, `--`, the host, and the remote command (when there is one).
    public var arguments: [String]
    /// What the other machine's shell runs; nil: a login shell.
    public var remoteCommand: String?

    /// The whole command, as a shell line.
    public var display: String { RemoteQuote.line([executable] + arguments) }
}

public enum RemoteCommand {
    public static let ssh = "/usr/bin/ssh"
    /// Clone and setup run without a terminal: no password or host-key questions (they would wait unseen), no tty.
    public static let batchOptions = ["-o", "BatchMode=yes", "-T"]
    /// A tab is a terminal: ssh gets one (`-t`), and asks there what it needs to ask.
    /// A tab's connection: a terminal, and keepalives so a dead connection is noticed within a minute (then an attach
    /// tab's retries start) instead of hanging until TCP gives up.
    public static let tabOptions = ["-t", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3"]

    /// `git clone -- <remote> <path>` on the machine behind `host`.
    public static func clone(host: String, remote: String, path: String, options: [String] = batchOptions) throws -> RemoteRun {
        try check(host: host)
        try check(path: path)
        let r = remote.trimmingCharacters(in: .whitespaces)
        if let why = ProjectFolder.remoteProblem(r) { throw PlaceError(why) }
        let cmd = "git clone -- \(RemoteQuote.word(r)) \(RemoteQuote.path(path))"
        return RemoteRun(executable: ssh, arguments: options + ["--", host, cmd], remoteCommand: cmd)
    }

    /// The folder's setup command, run in the clone at `path` (`cd <path> && <setup>`).
    public static func setup(host: String, path: String, command: String, options: [String] = batchOptions) throws -> RemoteRun {
        try check(host: host)
        try check(path: path)
        guard let setup = try ProjectFolder.normalizedSetup(command) else { throw PlaceError("The setup command is empty.") }
        let cmd = "cd \(RemoteQuote.path(path)) && \(setup)"
        return RemoteRun(executable: ssh, arguments: options + ["--", host, cmd], remoteCommand: cmd)
    }

    static func check(host: String) throws {
        if let p = Machine.hostProblem(host) { throw PlaceError(p) }
    }

    static func check(path: String) throws {
        if let p = RemotePath.problem(path) { throw PlaceError(p) }
    }
}

public enum RemotePath {
    public static let maxLength = 1024

    /// Where a folder is cloned on another machine unless the person types another path.
    public static func defaultClone(_ f: ProjectFolder) -> String { "~/code/" + f.name }

    /// The refusal for a path there, nil when it is acceptable: not empty, one line, no leading `-`.
    public static func problem(_ p: String) -> String? {
        if p.trimmingCharacters(in: .whitespaces).isEmpty { return "The path is empty." }
        if p.count > maxLength { return "The path is too long." }
        if p.hasPrefix("-") { return "A path can't start with “-”." }
        if p.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return "A path is one line." }
        return nil
    }
}

extension ProjectFolder {
    /// The folder's path on another machine, once a clone there was recorded.
    public func path(on machine: UUID) -> String? { paths[machine.uuidString] }

    /// Whether the folder's setup command ran in that clone.
    public func setupRan(on machine: UUID) -> Bool { setupDone?.contains(machine.uuidString) ?? false }

    /// A clone on `machine` at `path`; setup has not run in it yet.
    public mutating func recordClone(on machine: UUID, path: String) {
        let key = machine.uuidString
        paths[key] = path
        setupDone = setupDone.map { $0.filter { $0 != key } }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The setup command ran in the clone on `machine`.
    public mutating func recordSetup(on machine: UUID) {
        let key = machine.uuidString
        if !(setupDone ?? []).contains(key) { setupDone = (setupDone ?? []) + [key] }
        setupImported = nil
    }
}

extension AppState {
    /// Records a finished clone: the folder's path on `machine`, in every workspace that lists the folder (a folder
    /// is one record). Setup has not run in this clone yet. Called only from the window's clone sheet.
    public mutating func recordClone(folder id: String, machine: UUID, path: String) {
        updateFolders(id) { $0.recordClone(on: machine, path: path) }
    }

    /// Records that the setup command ran in the clone on `machine`. Called only from the window's clone sheet.
    public mutating func recordSetup(folder id: String, machine: UUID) {
        updateFolders(id) { $0.recordSetup(on: machine) }
    }

    private mutating func updateFolders(_ id: String, _ change: (inout ProjectFolder) -> Void) {
        for i in workspaces.indices {
            guard var fs = workspaces[i].folders, fs.contains(where: { $0.id == id }) else { continue }
            for j in fs.indices where fs[j].id == id { change(&fs[j]) }
            workspaces[i].folders = fs
        }
    }
}
