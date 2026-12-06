// The read-only view of where a workspace lives (MeumCore `Places.swift`) in `workspace.list` and `tree`:
//
//   folders         [{"id","name","remote","path","setup","clones"}]   (path: this machine's, null when it has none;
//                   clones: [{"machine":{"id","name"},"path","setupRan"}], its clones on other machines)
//   livesOn         {"where":"thisMachine"|"anotherMachine"|"both","machine":{"id","name"}|null}
//   ownWorkingCopy  bool
//
// A tab on another machine carries "machine": {"id","name","kind"} ("shell" or "attach"; null on this Mac).
//
// A machine shows as its id and name only, never its host or attach command. Nothing in the control API sets any of
// this, opens a tab on another machine or starts a clone.
import Foundation
import MeumCore

extension ModelJSON {
    /// A machine's name by id (the app sets it from Settings ▸ Machines; nil: names unknown).
    nonisolated(unsafe) public static var machineName: ((UUID) -> String?)?

    public static func folder(_ f: ProjectFolder) -> JSON {
        ["id": .string(f.id), "name": .string(f.name), "remote": str(f.remote), "path": str(f.localPath),
         "setup": str(f.setup), "clones": .array(clones(f))]
    }

    /// A folder's clones on other machines, in machine-id order.
    static func clones(_ f: ProjectFolder) -> [JSON] {
        f.paths.keys.compactMap(UUID.init(uuidString:)).sorted { $0.uuidString < $1.uuidString }.map { m in
            ["machine": machine(m), "path": str(f.path(on: m)), "setupRan": .bool(f.setupRan(on: m))]
        }
    }

    static func machine(_ id: UUID) -> JSON { ["id": .string(id.uuidString), "name": str(machineName?(id))] }

    /// A tab's `machine` field: where a tab on another machine runs; null on this Mac.
    static func tabMachine(_ t: Tab) -> JSON {
        guard let r = t.remote else { return .null }
        return ["id": .string(r.machine.uuidString), "name": str(machineName?(r.machine)), "kind": .string(r.kind.rawValue)]
    }

    public static func place(_ p: WorkspacePlace) -> JSON {
        let machine: JSON = p.machine.map(machine) ?? .null
        return ["where": .string(p.kind), "machine": machine]
    }

    /// The fields `workspaceSummary` adds for places.
    public static func places(_ ws: Workspace) -> [String: JSON] {
        ["folders": .array(ws.folderList.map(folder)), "livesOn": place(ws.place),
         "ownWorkingCopy": .bool(ws.usesOwnWorkingCopy)]
    }

    static func placesChanged(_ a: Workspace, _ b: Workspace) -> Bool {
        a.folders != b.folders || a.livesOn != b.livesOn || a.ownWorkingCopy != b.ownWorkingCopy
    }
}
