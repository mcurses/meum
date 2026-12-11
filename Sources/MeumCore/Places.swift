// Where a workspace's work lives: the other machines the person added (Settings), the folders a workspace lists,
// and which machine (or both) a workspace lives on. Only the model: nothing here clones, connects or runs anything
// (the commands are built in `RemoteCommands.swift`, and run by the app on the person's press).
//
// Security condition (docs/design/architecture.md, "Places"): machines, their hosts, setup commands, the folders'
// per-machine paths and where a workspace lives are the person's own acts in meum's window. No socket method, CLI
// command or MCP tool sets them; the control API only reads them (and never shows a machine's host).

import Foundation

/// Another machine the person added in Settings ▸ Machines. "This machine" is implicit and never listed.
public struct Machine: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    /// What meum calls it ("server-a").
    public var name: String
    /// What `ssh` is given to reach it: a host, `user@host` or a name from the ssh config.
    public var host: String
    /// How a tab attaches to a session the person started there in a detachable shell: one command, run as
    /// `ssh -t -- <host> <command>`, with `{name}` (the session name asked for when the tab opens) and `{path}` (the
    /// folder's path there) filled in quoted. E.g. `screen -dr {name}` or `tmux attach -t {name}`. nil: none set.
    /// Set only in Settings ▸ Machines; not exported.
    public var attach: String?

    public init(id: UUID = UUID(), name: String, host: String, attach: String? = nil) {
        self.id = id
        self.name = name
        self.host = host
        self.attach = attach
    }

    public static let namePlaceholder = "{name}"
    public static let pathPlaceholder = "{path}"
    public static let maxAttachLength = 500

    /// The refusal for an attach command, nil when it is acceptable (or empty: none).
    public static func attachProblem(_ s: String?) -> String? {
        let a = (s ?? "").trimmingCharacters(in: .whitespaces)
        if a.isEmpty { return nil }
        if a.count > maxAttachLength { return "An attach command is at most \(maxAttachLength) characters." }
        if a.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return "An attach command is one line." }
        return nil
    }

    public static let maxNameLength = 64

    /// The refusal for a host string, nil when it is acceptable. A host never starts with `-` (ssh would read it as
    /// an option) and holds no spaces, quotes or control characters.
    public static func hostProblem(_ host: String) -> String? {
        let h = host.trimmingCharacters(in: .whitespaces)
        if h.isEmpty { return "The host is empty." }
        if h.hasPrefix("-") { return "A host can't start with “-”." }
        if h.count > 255 { return "The host is too long." }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_@:[]%")
        if h.unicodeScalars.contains(where: { !allowed.contains($0) }) {
            return "A host is a name, user@name or an address: letters, digits and . - _ @ : [ ] only."
        }
        return nil
    }

    /// The refusal for a name, nil when it is acceptable.
    public static func nameProblem(_ name: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { return "The name is empty." }
        if n.count > maxNameLength { return "A name is at most \(maxNameLength) characters." }
        if n.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return "The name has control characters." }
        return nil
    }
}

/// A folder a workspace works in. Its identity (`id`) is its git remote URL when it has one, else its name, so two
/// workspaces that list the same repository refer to the same folder. It knows a path per machine.
public struct ProjectFolder: Codable, Equatable, Sendable, Identifiable {
    /// The `paths` key of this machine; other machines use their `Machine.id`.
    public static let thisMachine = "this"
    public static let maxSetupLength = 1000

    /// The remote URL, or `name:<name>` for a folder without a remote.
    public var id: String
    public var name: String
    /// The git remote it is cloned from (credentials stripped); nil: none, so it can't be cloned elsewhere.
    public var remote: String?
    /// Machine key (`thisMachine` or a machine id) -> the folder's path there.
    public var paths: [String: String]
    /// A command to run once after cloning on another machine. Typed in the workspace sheet, or read from an imported
    /// file (then `setupImported`).
    public var setup: String?
    /// The setup command came from an imported file and has neither run anywhere nor been edited in the workspace
    /// sheet: the clone sheet shows it and waits for the person's press. A command the person typed runs as soon as
    /// they open the clone.
    public var setupImported: Bool?
    /// The machine keys (`Machine.id`) whose clone the setup command ran in; nil: none. Recorded only by the clone
    /// sheet.
    public var setupDone: [String]?

    public init(name: String, remote: String? = nil, paths: [String: String] = [:], setup: String? = nil) {
        let r = remote.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : Self.stripCredentials($0.trimmingCharacters(in: .whitespaces)) }
        self.id = Self.identity(remote: r, name: name)
        self.name = name
        self.remote = r
        self.paths = paths
        self.setup = setup
    }

    public static func identity(remote: String?, name: String) -> String {
        if let remote, !remote.isEmpty { return remote }
        return "name:" + name
    }

    /// A folder on this machine at `path`, with the remote its repository has (if any).
    public static func local(path: String, remote: String?) -> ProjectFolder {
        let name = URL(fileURLWithPath: path).lastPathComponent
        return ProjectFolder(name: name.isEmpty ? path : name, remote: remote, paths: [thisMachine: path])
    }

    /// A folder known only by its remote URL ("https://example.com/team/repo-one.git" -> "repo-one").
    public static func remoteOnly(_ url: String) -> ProjectFolder {
        ProjectFolder(name: name(fromRemote: url), remote: url)
    }

    public static func name(fromRemote url: String) -> String {
        var s = url.trimmingCharacters(in: .whitespaces)
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix(".git") { s.removeLast(4) }
        let last = s.split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? s
        return last.isEmpty || last == "." || last == ".." || last.contains("/") ? "repository" : last
    }

    public static let maxRemoteLength = 500

    /// The refusal for a git remote URL, nil when it is acceptable. The one check for a remote typed in the window,
    /// read from an imported file, or handed to `git clone` on another machine.
    public static func remoteProblem(_ remote: String) -> String? {
        let r = remote.trimmingCharacters(in: .whitespaces)
        if r.isEmpty { return "The git remote is empty." }
        if r.count > maxRemoteLength { return "A git remote is at most \(maxRemoteLength) characters." }
        if r.hasPrefix("-") || r.contains(where: { $0.isWhitespace })
            || r.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return "That isn't a git remote URL."
        }
        // what stripCredentials could not take out (a password with an unencoded # / ?, a token in a query) is
        // refused: it would be stored and shown
        let stripped = stripCredentials(r)
        if let scheme = stripped.range(of: "://") {
            // the authority ends at the first "/"; an "@" further on is part of the path
            let authority = stripped[scheme.upperBound...].prefix { $0 != "/" }
            let host = authority.split(separator: "@", omittingEmptySubsequences: false).last ?? authority
            // a ":" in the host part starts a port, which is digits; anything else is a password split by a "/"
            let afterIPv6 = host.hasPrefix("[") ? host.drop { $0 != "]" }.dropFirst() : host
            let port = afterIPv6.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).dropFirst().first
            if authority.contains("@") && authority.split(separator: "@").first?.contains(":") == true
                || port.map({ !$0.allSatisfy(\.isASCII) || !$0.allSatisfy(\.isNumber) }) == true
                || stripped[scheme.upperBound...].contains("?") {
                return "A git remote can't carry a password, token or query: leave them out."
            }
        }
        return nil
    }

    /// The refusal for a folder's name, nil when it is acceptable: a name is also the last part of the path a clone
    /// gets on another machine, so it holds no "/" and is not "." or "..".
    public static func nameProblem(_ name: String) -> String? {
        if let p = Machine.nameProblem(name) { return p }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.contains("/") || n == "." || n == ".." { return "A folder name holds no “/” and is not “.” or “..”." }
        return nil
    }

    /// `https://user:token@host/x` -> `https://host/x`. scp-like `git@host:x` keeps its user (no secret there).
    public static func stripCredentials(_ url: String) -> String {
        guard url.contains("://"), var c = URLComponents(string: url), c.user != nil || c.password != nil else { return url }
        c.user = nil
        c.password = nil
        return c.string ?? url
    }

    public var localPath: String? { paths[Self.thisMachine] }

    /// A setup command as stored: trimmed, one line, nil when empty. Throws a sentence for one that is too long.
    public static func normalizedSetup(_ raw: String?) throws -> String? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if s.count > maxSetupLength { throw PlaceError("A setup command is at most \(maxSetupLength) characters.") }
        if s.contains(where: { $0.isNewline }) { throw PlaceError("A setup command is one line.") }
        return s
    }
}

/// Where a workspace lives.
public enum WorkspacePlace: Codable, Equatable, Sendable {
    case thisMachine
    case anotherMachine(UUID)
    case both(UUID)

    /// The other machine it involves, if any.
    public var machine: UUID? {
        switch self {
        case .thisMachine: return nil
        case .anotherMachine(let m), .both(let m): return m
        }
    }

    public var includesAnotherMachine: Bool { machine != nil }

    /// The wire and file name of the case: `thisMachine`, `anotherMachine`, `both`.
    public var kind: String {
        switch self {
        case .thisMachine: return "thisMachine"
        case .anotherMachine: return "anotherMachine"
        case .both: return "both"
        }
    }

    enum CodingKeys: String, CodingKey { case `where`, machine }

    public init(kind: String, machine: UUID?) throws {
        switch (kind, machine) {
        case ("thisMachine", _): self = .thisMachine
        case ("anotherMachine", let m?): self = .anotherMachine(m)
        case ("both", let m?): self = .both(m)
        default: throw PlaceError("unknown place '\(kind)'")
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(String.self, forKey: .where)
        let m = try c.decodeIfPresent(UUID.self, forKey: .machine)
        do { try self.init(kind: kind, machine: m) } catch {
            throw DecodingError.dataCorruptedError(forKey: .where, in: c, debugDescription: "\(error)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .where)
        try c.encodeIfPresent(machine, forKey: .machine)
    }
}

/// A sentence saying why a change to where a workspace lives was refused.
public struct PlaceError: Error, Equatable, CustomStringConvertible {
    public let description: String
    public init(_ d: String) { description = d }
}

extension Workspace {
    /// The folders, first = home. A workspace saved before folders existed starts from its `cwd` (`materializeFolders`
    /// writes that down on load).
    public var folderList: [ProjectFolder] {
        if let folders { return folders }
        guard let cwd, !cwd.isEmpty else { return [] }
        return [.local(path: cwd, remote: nil)]
    }

    /// Where it lives; this machine unless the person chose otherwise.
    public var place: WorkspacePlace { livesOn ?? .thisMachine }

    /// Whether each session gets its own working copy. Default: off on this machine only, on when another machine
    /// is involved.
    public var usesOwnWorkingCopy: Bool { ownWorkingCopy ?? place.includesAnotherMachine }

    /// Why `folders` can't live at `place`, nil when they can: a folder without a git remote can't be cloned on
    /// another machine.
    public static func placeRefusal(folders: [ProjectFolder], place: WorkspacePlace) -> String? {
        guard place.includesAnotherMachine else { return nil }
        let bare = folders.filter { $0.remote == nil }.map { "“\($0.name)”" }
        guard !bare.isEmpty else { return nil }
        let which = bare.count == 1 ? "\(bare[0]) has no git remote" : "\(bare.joined(separator: ", ")) have no git remote"
        return "\(which), so it can't be cloned on another machine. Keep this workspace on this machine, or remove "
            + (bare.count == 1 ? "that folder." : "those folders.")
    }
}

extension AppState {
    /// Gives every workspace without a folder list one: its `cwd`, or when that is the home folder, its tabs' folders
    /// in layout order. Each folder is taken at `root(path)` (the repository it sits in) with the remote `remote(path)`
    /// reads; folders of the same identity are one. A workspace with nothing to go on keeps no list yet, so a later run
    /// can still find its tabs' folders. Workspaces that have a list keep it.
    public mutating func materializeFolders(home: String, root: (String) -> String = { $0 },
                                            remote: (String) -> String?) {
        let homePath = URL(fileURLWithPath: home).standardizedFileURL.path
        func isHome(_ p: String) -> Bool { URL(fileURLWithPath: p).standardizedFileURL.path == homePath }
        for i in workspaces.indices where workspaces[i].folders == nil {
            let ws = workspaces[i]
            var paths: [String] = []
            if let cwd = ws.cwd, !cwd.isEmpty, !isHome(cwd) { paths = [cwd] }
            else { paths = ws.allTabs.compactMap(\.cwd).filter { !$0.isEmpty && !isHome($0) } }
            var list: [ProjectFolder] = []
            for p in paths {
                let r = root(p)
                guard !isHome(r) else { continue }
                var f = ProjectFolder.local(path: r, remote: remote(r))
                guard !list.contains(where: { $0.id == f.id }) else { continue }
                if let known = knownFolder(f.id) { f = known.merging(localPathOf: f) }
                list.append(f)
            }
            if !list.isEmpty { workspaces[i].folders = list }
        }
    }

    /// The record another workspace already keeps for this folder identity.
    public func knownFolder(_ id: String, except ws: UUID? = nil) -> ProjectFolder? {
        for w in workspaces where w.id != ws { if let f = w.folders?.first(where: { $0.id == id }) { return f } }
        return nil
    }

    /// Sets a workspace's folders, where it lives and the working-copy switch, after checking them: refused (with a
    /// sentence) when a folder without a remote would have to go to another machine, or the machine is unknown.
    /// Every other workspace listing one of these folders gets the same record (paths, setup), so a folder is one
    /// thing wherever it is listed. The workspace's `cwd` follows the home folder's local path.
    public mutating func setPlaces(_ id: UUID, folders: [ProjectFolder], livesOn: WorkspacePlace, ownWorkingCopy: Bool,
                                   machines: [Machine]) throws {
        guard workspace(id) != nil else { throw PlaceError("That workspace is gone.") }
        if let m = livesOn.machine, !machines.contains(where: { $0.id == m }) {
            throw PlaceError("That machine is no longer in Settings ▸ Machines.")
        }
        var seen: Set<String> = []
        var list = folders.filter { seen.insert($0.id).inserted }
        for i in list.indices { list[i].setup = try ProjectFolder.normalizedSetup(list[i].setup) }
        if let why = Workspace.placeRefusal(folders: list, place: livesOn) { throw PlaceError(why) }
        updateWorkspace(id) { ws in
            ws.folders = list
            ws.livesOn = livesOn == .thisMachine ? nil : livesOn
            ws.ownWorkingCopy = ownWorkingCopy == livesOn.includesAnotherMachine ? nil : ownWorkingCopy
            if let home = list.first?.localPath { ws.cwd = home }
        }
        let byID = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in workspaces.indices where workspaces[i].id != id {
            guard var fs = workspaces[i].folders else { continue }
            // the same record, with the other workspace's own path on this machine
            for j in fs.indices { if let f = byID[fs[j].id] { fs[j] = f.merging(localPathOf: fs[j]) } }
            workspaces[i].folders = fs
        }
    }

    /// Workspaces that live (also) on a machine.
    public func workspaces(on machine: UUID) -> [Workspace] {
        workspaces.filter { $0.place.machine == machine }
    }
}

extension ProjectFolder {
    /// This record with `other`'s local path added (when it has one).
    public func merging(localPathOf other: ProjectFolder) -> ProjectFolder {
        var f = self
        if let p = other.localPath { f.paths[Self.thisMachine] = p }
        return f
    }
}
