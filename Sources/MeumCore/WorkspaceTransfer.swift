// Export and import of workspace definitions as a JSON file: name, colour, icon, folders (name, remote, setup),
// where it lives and the working-copy switch, plus the machines it names (name and host). No layout, no tabs, no
// paths: a definition, not a snapshot of this Mac.
//
// Import is content, not consent: `ImportPlan` lists what a file would add (workspaces, the machine hosts and setup
// commands it carries) for the person to read; meum adds it only after they confirm, and runs nothing.

import Foundation

public struct WorkspaceExport: Codable, Equatable, Sendable {
    public static let formatName = "meum.workspaces"
    public static let currentVersion = 1
    /// Files larger than this are refused unread.
    public static let maxBytes = 1_000_000
    public static let maxWorkspaces = 200
    public static let maxFolders = 50

    public struct Folder: Codable, Equatable, Sendable {
        public var name: String
        public var remote: String?
        public var setup: String?
        public init(name: String, remote: String? = nil, setup: String? = nil) {
            self.name = name
            self.remote = remote
            self.setup = setup
        }
    }

    public struct Entry: Codable, Equatable, Sendable {
        public var name: String
        public var color: String?
        public var icon: String?
        public var folders: [Folder]
        public var livesOn: WorkspacePlace?
        public var ownWorkingCopy: Bool?
        public init(name: String, color: String? = nil, icon: String? = nil, folders: [Folder] = [],
                    livesOn: WorkspacePlace? = nil, ownWorkingCopy: Bool? = nil) {
            self.name = name
            self.color = color
            self.icon = icon
            self.folders = folders
            self.livesOn = livesOn
            self.ownWorkingCopy = ownWorkingCopy
        }
    }

    public var format: String
    public var version: Int
    /// The machines the workspaces name (ids local to this file).
    public var machines: [Machine]
    public var workspaces: [Entry]

    public init(machines: [Machine] = [], workspaces: [Entry]) {
        format = Self.formatName
        version = Self.currentVersion
        self.machines = machines
        self.workspaces = workspaces
    }

    /// The definitions of `workspaces`, with only the machines they name.
    public static func make(_ workspaces: [Workspace], machines: [Machine]) -> WorkspaceExport {
        let entries = workspaces.map { ws in
            Entry(name: ws.name, color: ws.color, icon: ws.icon,
                  folders: ws.folderList.map { Folder(name: $0.name, remote: $0.remote, setup: $0.setup) },
                  livesOn: ws.livesOn, ownWorkingCopy: ws.ownWorkingCopy)
        }
        let used = Set(workspaces.compactMap { $0.place.machine })
        // name and host only: a machine's attach command stays with the person who set it
        return WorkspaceExport(machines: machines.filter { used.contains($0.id) }.map { Machine(id: $0.id, name: $0.name, host: $0.host) },
                               workspaces: entries)
    }

    public func data() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(self)
    }

    /// Reads and checks a file's content; throws a sentence for anything that isn't a workspace file meum can add.
    public static func parse(_ data: Data) throws -> WorkspaceExport {
        guard data.count <= maxBytes else { throw PlaceError("The file is larger than a workspace file can be.") }
        let x: WorkspaceExport
        do { x = try JSONDecoder().decode(WorkspaceExport.self, from: data) } catch {
            throw PlaceError("This isn't a meum workspace file.")
        }
        guard x.format == formatName else { throw PlaceError("This isn't a meum workspace file.") }
        guard x.version <= currentVersion else { throw PlaceError("This file is from a newer meum.") }
        guard !x.workspaces.isEmpty else { throw PlaceError("The file has no workspaces.") }
        guard x.workspaces.count <= maxWorkspaces else { throw PlaceError("The file has too many workspaces.") }
        for m in x.machines {
            if let p = Machine.nameProblem(m.name) { throw PlaceError("A machine in the file: \(p)") }
            if let p = Machine.hostProblem(m.host) { throw PlaceError("The machine “\(m.name)”: \(p)") }
        }
        for w in x.workspaces {
            if let p = Machine.nameProblem(w.name) { throw PlaceError("A workspace in the file: \(p)") }
            guard w.folders.count <= maxFolders else { throw PlaceError("“\(w.name)” lists too many folders.") }
            for f in w.folders {
                if let p = ProjectFolder.nameProblem(f.name) { throw PlaceError("A folder of “\(w.name)”: \(p)") }
                if let r = f.remote, let p = ProjectFolder.remoteProblem(r) {
                    throw PlaceError("The folder “\(f.name)” of “\(w.name)”: \(p)")
                }
                _ = try ProjectFolder.normalizedSetup(f.setup)
            }
            if let m = w.livesOn?.machine, !x.machines.contains(where: { $0.id == m }) {
                throw PlaceError("“\(w.name)” lives on a machine the file doesn't describe.")
            }
        }
        return x
    }
}

/// What importing a file would do, for the person to read before anything is added.
public struct ImportPlan: Equatable, Sendable {
    public struct HostLine: Equatable, Sendable {
        /// The machine's id here (an existing one, or one of `newMachines`).
        public var machine: UUID
        public var name: String
        public var host: String
        /// Already in Settings ▸ Machines (same host): nothing is added for it.
        public var known: Bool
    }

    public struct SetupLine: Equatable, Sendable {
        public var workspace: String
        public var folder: String
        public var command: String
        /// The folder is already known here and keeps its own setup command; this one is not stored.
        public var ignored: Bool
    }

    /// The workspaces it adds (fresh ids, one tab each in its home folder when that is on this machine).
    public var workspaces: [Workspace]
    /// Machines added to Settings ▸ Machines.
    public var newMachines: [Machine]
    public var hosts: [HostLine]
    public var setups: [SetupLine]
    /// Anything changed on the way in, in a sentence each.
    public var notes: [String]

    /// Plans the import of `file` into `state`, given the machines in Settings. `defaultCwd`: the folder a new tab
    /// opens in when the home folder isn't on this machine.
    public init(_ file: WorkspaceExport, into state: AppState, machines: [Machine], defaultCwd: String?) {
        var machineMap: [UUID: UUID] = [:]
        var newMachines: [Machine] = [], hosts: [HostLine] = []
        for m in file.machines {
            let host = m.host.trimmingCharacters(in: .whitespaces)
            if let have = (machines + newMachines).first(where: { $0.host == host }) {
                machineMap[m.id] = have.id
                hosts.append(HostLine(machine: have.id, name: have.name, host: host, known: true))
            } else {
                let nm = Machine(name: m.name.trimmingCharacters(in: .whitespacesAndNewlines), host: host)
                newMachines.append(nm)
                machineMap[m.id] = nm.id
                hosts.append(HostLine(machine: nm.id, name: nm.name, host: host, known: false))
            }
        }
        var names = Set(state.workspaces.map(\.name))
        var out: [Workspace] = [], setups: [SetupLine] = [], notes: [String] = []
        for e in file.workspaces {
            var name = e.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if names.contains(name) {
                let base = name
                name = (2...).lazy.map { "\(base) \($0)" }.first { !names.contains($0) }!
            }
            names.insert(name)
            var folders: [ProjectFolder] = []
            for f in e.folders {
                let setup = (try? ProjectFolder.normalizedSetup(f.setup)) ?? nil
                var fresh = ProjectFolder(name: f.name.trimmingCharacters(in: .whitespacesAndNewlines), remote: f.remote, setup: setup)
                if setup != nil { fresh.setupImported = true }
                guard !folders.contains(where: { $0.id == fresh.id }) else { continue }
                let known = state.knownFolder(fresh.id) ?? out.lazy.compactMap { $0.folders?.first { $0.id == fresh.id } }.first
                if let setup {
                    setups.append(SetupLine(workspace: name, folder: fresh.name, command: setup, ignored: known != nil))
                }
                folders.append(known ?? fresh)
            }
            var place: WorkspacePlace = .thisMachine
            switch e.livesOn {
            case .anotherMachine(let m)?: place = machineMap[m].map { .anotherMachine($0) } ?? .thisMachine
            case .both(let m)?: place = machineMap[m].map { .both($0) } ?? .thisMachine
            default: break
            }
            if Workspace.placeRefusal(folders: folders, place: place) != nil {
                notes.append("“\(name)” has a folder without a git remote, so it is added on this machine only.")
                place = .thisMachine
            }
            var ws = Workspace.make(name: name, cwd: folders.first?.localPath ?? defaultCwd,
                                    color: e.color.flatMap { Self.isHexColor($0) ? $0.lowercased() : nil })
            ws.icon = e.icon.flatMap { WorkspaceIcon($0)?.raw }
            ws.folders = folders
            ws.livesOn = place == .thisMachine ? nil : place
            ws.ownWorkingCopy = e.ownWorkingCopy.flatMap { $0 == place.includesAnotherMachine ? nil : $0 }
            out.append(ws)
        }
        let used = Set(out.compactMap { $0.place.machine })
        self.workspaces = out
        self.newMachines = newMachines.filter { used.contains($0.id) }
        self.hosts = hosts.filter { used.contains($0.machine) }.reduce(into: []) { acc, h in
            if !acc.contains(where: { $0.machine == h.machine }) { acc.append(h) }
        }
        self.setups = setups
        self.notes = notes
    }

    static func isHexColor(_ s: String) -> Bool {
        s.count == 7 && s.hasPrefix("#") && s.dropFirst().allSatisfy(\.isHexDigit)
    }
}

extension AppState {
    /// Adds a confirmed import's workspaces at the end and shows the first.
    public mutating func addImported(_ plan: ImportPlan) {
        for (i, ws) in plan.workspaces.enumerated() { addWorkspace(ws, select: i == 0) }
    }
}
