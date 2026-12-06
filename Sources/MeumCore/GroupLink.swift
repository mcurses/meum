// GroupLink: sidebar groups kept somewhere else, through two commands the person sets in Settings ▸ Groups.
//
// meum knows nothing of what is behind the commands. It passes folders and gets back, per folder, a project address
// and the group that project is in; it sends the person's own group changes back the same way.
//
//   get:  stdin {"folders": ["/abs", …]}
//         stdout {"folders": {"/abs": {"project": "…", "group": {"id", "name"} | null} | null, …},
//                 "groups": [{"id", "name"}, …]}
//         A folder mapped to null belongs to no project; one left out could not be resolved (nothing changes for it).
//   set:  stdin {"folder": "/abs", "group": {"id"} | {"name"} | null}  or  {"rename": {"id", "name"}}
//         stdout {"group": {"id", "name"} | null}
//   Exit 0 is success; anything else (or no answer in time) fails, with stderr's first line as the reason.
//
// Rules (agreed with the person):
// - Only the person's own acts in the sidebar are sent (a drag, a new group, a rename, an ungroup); the control API's
//   group methods stay local.
// - A project sits in one group: dragging one of its workspaces moves the others with it, except those the person
//   keeps apart on this Mac (`Workspace.groupApart`), whose placement is local and never sent.
// - A workspace whose folder belongs to no project stays where the person put it, as meum's own member.
// - A failed read changes nothing and drops no group. A failed write stays queued (`AppState.groupLinkQueue`), is
//   shown on the group, and is never undone locally. After the queue is sent, a read follows and its answer is taken.
import Foundation

/// Settings ▸ Groups: the two commands, run through the person's login shell. The link is on only with both: a read
/// without a way to write back would undo the person's own moves at the next read.
public struct GroupCommands: Codable, Equatable, Sendable {
    public var get: String
    public var set: String
    public init(get: String = "", set: String = "") { self.get = get; self.set = set }
    public var isOn: Bool {
        !get.trimmingCharacters(in: .whitespaces).isEmpty && !set.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

/// One change waiting to be sent: where a workspace now is (read when it is sent, so the newest placement wins), or a
/// group's new name.
public enum GroupLinkPending: Codable, Equatable, Sendable {
    case place(workspace: UUID)
    case rename(group: UUID)
}

public struct LinkedGroup: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

/// The get command's answer.
public struct GroupLinkAnswer: Equatable, Sendable {
    public struct Folder: Equatable, Sendable {
        public var project: String
        public var group: LinkedGroup?
        public init(project: String, group: LinkedGroup?) { self.project = project; self.group = group }
    }
    /// Folder -> its project and group; `.some(nil)`: no project.
    public var folders: [String: Folder?]
    /// Every group there, so a rename arrives even when no folder here is in it. nil: not sent (nothing is unlinked).
    public var groups: [LinkedGroup]?

    public init(folders: [String: Folder?], groups: [LinkedGroup]?) { self.folders = folders; self.groups = groups }

    public static let maxNameLength = 120

    /// Parses stdout; throws with a one-line reason when it isn't the expected shape.
    public static func parse(_ data: Data) throws -> GroupLinkAnswer {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fs = o["folders"] as? [String: Any] else {
            throw GroupLinkError("the get command's answer is not {\"folders\": {…}}")
        }
        var folders: [String: Folder?] = [:]
        for (path, v) in fs {
            if v is NSNull { folders[path] = .some(nil); continue }
            guard let f = v as? [String: Any], let p = f["project"] as? String, !p.isEmpty else {
                throw GroupLinkError("the get command's answer for \(path) has no project")
            }
            folders[path] = .some(Folder(project: p, group: try group(f["group"])))
        }
        var groups: [LinkedGroup]?
        if let gs = o["groups"] as? [Any] { groups = try gs.compactMap { try group($0) } }
        return GroupLinkAnswer(folders: folders, groups: groups)
    }

    /// `{"id", "name"}` or null.
    public static func group(_ v: Any?) throws -> LinkedGroup? {
        guard let v, !(v is NSNull) else { return nil }
        guard let g = v as? [String: Any], let id = g["id"] as? String, !id.isEmpty,
              let name = (g["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            throw GroupLinkError("a group in the answer has no id or name")
        }
        let line = name.split(whereSeparator: \.isNewline).first.map(String.init) ?? name
        return LinkedGroup(id: id, name: String(line.prefix(maxNameLength)))
    }
}

public struct GroupLinkError: Error, CustomStringConvertible, Equatable {
    public var description: String
    public init(_ d: String) { description = d }
}

/// What the set command gets for one pending change, and which local group takes the id it returns.
public struct GroupLinkRequest: Equatable {
    public var json: [String: Any]
    /// The local group a returned id belongs to (a new group made by this call, or the renamed one).
    public var localGroup: UUID?
    public static func == (a: Self, b: Self) -> Bool {
        a.localGroup == b.localGroup && NSDictionary(dictionary: a.json).isEqual(to: b.json)
    }
}

extension AppState {
    /// The folder a workspace is matched by: its home folder on this Mac (else its start directory), ~ expanded.
    public static func groupLinkFolder(_ ws: Workspace) -> String? {
        let p = ws.folderList.first?.paths[ProjectFolder.thisMachine] ?? ws.cwd
        guard let p, !p.isEmpty else { return nil }
        return (p as NSString).expandingTildeInPath
    }

    /// The folders a read asks about, each once.
    public var groupLinkFolders: [String] {
        var seen = Set<String>()
        return workspaces.compactMap { Self.groupLinkFolder($0) }.filter { seen.insert($0).inserted }
    }

    /// Takes a read's answer: projects learned, workspaces placed in their project's group (made here when new),
    /// groups renamed, groups gone there unlinked (kept here). Returns whether anything changed.
    @discardableResult
    public mutating func applyGroupAnswer(_ a: GroupLinkAnswer) -> Bool {
        let before = self
        // two local groups linked to one id (joined by hand on two Macs): one group
        var byLink: [String: UUID] = [:]
        for g in groups {
            guard let l = g.link else { continue }
            if let keep = byLink[l] {
                for i in workspaces.indices where workspaces[i].group == g.id { workspaces[i].group = keep }
            } else {
                byLink[l] = g.id
            }
        }
        normalizeGroups()
        if let all = a.groups {
            let there = Dictionary(all.map { ($0.id, $0.name) }, uniquingKeysWith: { x, _ in x })
            for i in groups.indices {
                guard let l = groups[i].link else { continue }
                if let n = there[l] { groups[i].name = n } else { groups[i].link = nil; byLink[l] = nil }
            }
        }
        for w in workspaces {
            guard let folder = Self.groupLinkFolder(w), let entry = a.folders[folder] else { continue }
            guard let f = entry else {
                // no project: it stays where the person put it
                if w.project != nil { updateWorkspace(w.id) { $0.project = nil } }
                continue
            }
            if w.project != f.project { updateWorkspace(w.id) { $0.project = f.project } }
            guard w.groupApart != true else { continue }
            let current = workspace(w.id)?.group.flatMap { group($0) }
            if let g = f.group {
                if let local = byLink[g.id] ?? groups.first(where: { $0.link == g.id })?.id {
                    if let i = groups.firstIndex(where: { $0.id == local }) { groups[i].name = g.name }
                    if current?.id != local { setGroup([w.id], to: local) }
                } else {
                    // a group new to this Mac: made around this workspace, where it is
                    var made = WorkspaceGroup(name: g.name)
                    made.link = g.id
                    groups.append(made)
                    byLink[g.id] = made.id
                    moveWorkspaces([w.id], before: w.id, group: made.id)
                }
            } else if current?.link != nil {
                // its project is in no group there: it leaves the linked group (meum's own groups keep it)
                setGroup([w.id], to: nil)
            }
        }
        normalizeGroups()
        return self != before
    }

    /// The person's own act turned `before` into this state: what to send, and which other workspaces of a moved
    /// project follow it here. Call `followProjects` with the result's moved workspaces, then queue the changes.
    public func groupLinkChanges(from before: AppState) -> (pending: [GroupLinkPending], moved: [UUID]) {
        var pending: [GroupLinkPending] = []
        var moved: [UUID] = []
        var projects = Set<String>()
        for w in workspaces {
            guard let old = before.workspace(w.id), w.project != nil, w.groupApart != true else { continue }
            let was = old.group.flatMap { before.group($0) }
            let now = w.group.flatMap { group($0) }
            guard was?.id != now?.id else { continue }
            // a workspace in meum's own group that is dissolved to nothing changes nothing there
            if was?.link == nil, now == nil { continue }
            guard projects.insert(w.project!).inserted else { continue }
            pending.append(.place(workspace: w.id))
            moved.append(w.id)
        }
        for g in groups where g.link != nil {
            if let old = before.group(g.id), old.name != g.name { pending.append(.rename(group: g.id)) }
        }
        return (pending, moved)
    }

    /// The other workspaces of each moved workspace's project join it, except those kept apart.
    public mutating func followProjects(_ moved: [UUID]) {
        for id in moved {
            guard let w = workspace(id), let p = w.project else { continue }
            let others = workspaces.filter { $0.id != id && $0.project == p && $0.groupApart != true && $0.group != w.group }
                .map(\.id)
            guard !others.isEmpty else { continue }
            if let g = w.group { setGroup(others, to: g) } else { setGroup(others, to: nil) }
        }
    }

    /// Adds changes to the queue; a later placement of the same workspace or rename of the same group replaces the
    /// earlier one (it is read when sent anyway), keeping the queue short.
    public mutating func queueGroupLink(_ changes: [GroupLinkPending]) {
        guard !changes.isEmpty else { return }
        var q = (groupLinkQueue ?? []).filter { !changes.contains($0) }
        q += changes
        groupLinkQueue = q
    }

    /// The set command's input for a pending change, read from the current state; nil when there is nothing to send
    /// any more (the workspace closed or now kept apart, the group gone or unlinked, no folder or project).
    public func groupLinkRequest(_ p: GroupLinkPending) -> GroupLinkRequest? {
        switch p {
        case .place(let id):
            guard let w = workspace(id), w.project != nil, w.groupApart != true,
                  let folder = Self.groupLinkFolder(w) else { return nil }
            guard let gid = w.group, let g = group(gid) else {
                return GroupLinkRequest(json: ["folder": folder, "group": NSNull()], localGroup: nil)
            }
            if let l = g.link { return GroupLinkRequest(json: ["folder": folder, "group": ["id": l]], localGroup: gid) }
            return GroupLinkRequest(json: ["folder": folder, "group": ["name": g.name]], localGroup: gid)
        case .rename(let gid):
            guard let g = group(gid), let l = g.link else { return nil }
            return GroupLinkRequest(json: ["rename": ["id": l, "name": g.name]], localGroup: gid)
        }
    }

    /// The set command answered `{"group": …}` for a change about `localGroup`: a new group gets its id.
    public mutating func takeGroupLinkReply(_ reply: LinkedGroup?, localGroup: UUID?) {
        guard let reply, let gid = localGroup, let i = groups.firstIndex(where: { $0.id == gid }) else { return }
        if groups[i].link == nil, !groups.contains(where: { $0.link == reply.id }) { groups[i].link = reply.id }
    }
}
