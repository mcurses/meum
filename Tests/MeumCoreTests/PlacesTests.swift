import Foundation
@testable import MeumCore
import XCTest

final class PlacesTests: XCTestCase {
    let remote = "https://example.com/team/repo-one.git"

    func testOldStateDecodesUnchangedAndFolderListStartsFromCwd() throws {
        let old = """
        {"version":1,"selectedWorkspaceID":null,"workspaces":[{"id":"11111111-1111-1111-1111-111111111111","name":"a",
         "pinned":false,"cwd":"/tmp/repo-one"}]}
        """
        let s = try JSONDecoder().decode(AppState.self, from: Data(old.utf8))
        let ws = s.workspaces[0]
        XCTAssertNil(ws.folders)
        XCTAssertNil(ws.livesOn)
        XCTAssertNil(ws.ownWorkingCopy)
        XCTAssertEqual(ws.folderList.map(\.name), ["repo-one"])
        XCTAssertEqual(ws.folderList.first?.localPath, "/tmp/repo-one")
        XCTAssertEqual(ws.place, .thisMachine)
        XCTAssertFalse(ws.usesOwnWorkingCopy)
        // and encodes without the new keys
        let text = String(decoding: try JSONEncoder().encode(ws), as: UTF8.self)
        XCTAssertFalse(text.contains("folders"))
        XCTAssertFalse(text.contains("livesOn"))
    }

    func testMaterializeFoldersUsesRemoteAndSkipsHome() {
        var s = AppState(workspaces: [Workspace(name: "a", cwd: "/w/repo-one"), Workspace(name: "b", cwd: "/home/p"),
                                      Workspace(name: "c", cwd: "/w/other/repo-one")])
        s.materializeFolders(home: "/home/p") { $0.hasSuffix("repo-one") ? self.remote : nil }
        XCTAssertEqual(s.workspaces[0].folders?.map(\.id), [remote])
        XCTAssertNil(s.workspaces[1].folders)   // nothing to go on yet
        // the same remote is the same folder: c gets a's record, with c's own local path
        XCTAssertEqual(s.workspaces[2].folders?.first?.id, remote)
        XCTAssertEqual(s.workspaces[2].folders?.first?.localPath, "/w/other/repo-one")
        // a second run changes nothing
        let before = s
        s.materializeFolders(home: "/home/p") { _ in nil }
        XCTAssertEqual(s, before)
    }

    func testMaterializeFoldersFromTabsWhenTheWorkspaceSitsInHome() {
        // a workspace that kept the home folder, with tabs in a repository, a subfolder of it, another folder and home
        var ws = Workspace.make(name: "a", cwd: "/home/p")
        func card(_ p: String) -> LayoutNode { .card(Card(tab: Tab(cwd: p))) }
        ws.root = .split(Split(axis: .horizontal,
                               first: .split(Split(axis: .vertical, first: card("/w/repo-one/src"), second: card("/w/repo-one"))),
                               second: .split(Split(axis: .vertical, first: card("/w/notes"), second: card("/home/p")))))
        var s = AppState(workspaces: [ws])
        s.materializeFolders(home: "/home/p", root: { $0.hasPrefix("/w/repo-one") ? "/w/repo-one" : $0 }) {
            $0 == "/w/repo-one" ? self.remote : nil
        }
        XCTAssertEqual(s.workspaces[0].folders?.map(\.id), [remote, ProjectFolder.local(path: "/w/notes", remote: nil).id])
        XCTAssertEqual(s.workspaces[0].folders?.first?.localPath, "/w/repo-one")
    }

    func testPlaceRoundTripsAndDefaultWorkingCopy() throws {
        let m = UUID()
        for p in [WorkspacePlace.thisMachine, .anotherMachine(m), .both(m)] {
            XCTAssertEqual(try JSONDecoder().decode(WorkspacePlace.self, from: JSONEncoder().encode(p)), p)
        }
        var ws = Workspace(name: "a")
        ws.livesOn = .anotherMachine(m)
        XCTAssertTrue(ws.usesOwnWorkingCopy)
        ws.ownWorkingCopy = false
        XCTAssertFalse(ws.usesOwnWorkingCopy)
    }

    func testAnotherMachineIsRefusedForAFolderWithoutRemote() {
        let machine = Machine(name: "server-a", host: "server-a")
        let ws = Workspace(name: "a")
        var s = AppState(workspaces: [ws])
        let bare = ProjectFolder.local(path: "/w/notes", remote: nil)
        XCTAssertThrowsError(try s.setPlaces(ws.id, folders: [bare], livesOn: .both(machine.id), ownWorkingCopy: true,
                                             machines: [machine])) { e in
            XCTAssertTrue("\(e)".contains("“notes” has no git remote"), "\(e)")
        }
        XCTAssertNil(s.workspaces[0].folders)
        // unknown machine
        XCTAssertThrowsError(try s.setPlaces(ws.id, folders: [], livesOn: .anotherMachine(UUID()), ownWorkingCopy: true,
                                             machines: [machine]))
        // with a remote it is fine, and this machine is always fine
        XCTAssertNoThrow(try s.setPlaces(ws.id, folders: [.local(path: "/w/repo-one", remote: remote)],
                                         livesOn: .anotherMachine(machine.id), ownWorkingCopy: true, machines: [machine]))
        XCTAssertEqual(s.workspaces[0].livesOn, .anotherMachine(machine.id))
        XCTAssertNil(s.workspaces[0].ownWorkingCopy, "the default is stored as nil")
        XCTAssertEqual(s.workspaces[0].cwd, "/w/repo-one", "cwd follows the home folder")
        XCTAssertNoThrow(try s.setPlaces(ws.id, folders: [bare], livesOn: .thisMachine, ownWorkingCopy: true, machines: []))
        XCTAssertEqual(s.workspaces[0].ownWorkingCopy, true)
        XCTAssertNil(s.workspaces[0].livesOn)
    }

    func testSameFolderIsOneRecordAcrossWorkspaces() throws {
        let a = Workspace(name: "a"), b = Workspace(name: "b")
        var s = AppState(workspaces: [a, b])
        try s.setPlaces(a.id, folders: [.local(path: "/w/repo-one", remote: remote)], livesOn: .thisMachine,
                        ownWorkingCopy: false, machines: [])
        try s.setPlaces(b.id, folders: [s.knownFolder(remote)!, .remoteOnly("https://example.com/team/repo-two")],
                        livesOn: .thisMachine, ownWorkingCopy: false, machines: [])
        var f = s.workspaces[1].folders![0]
        f.setup = "make setup"
        try s.setPlaces(b.id, folders: [f], livesOn: .thisMachine, ownWorkingCopy: false, machines: [])
        XCTAssertEqual(s.workspaces[0].folders?.first?.setup, "make setup")
        // each workspace keeps its own path on this machine
        var g = f
        g.paths = ["this": "/w/elsewhere/repo-one"]
        g.setup = "  make setup  "
        try s.setPlaces(b.id, folders: [g], livesOn: .thisMachine, ownWorkingCopy: false, machines: [])
        XCTAssertEqual(s.workspaces[0].folders?.first?.localPath, "/w/repo-one")
        XCTAssertEqual(s.workspaces[1].folders?.first?.setup, "make setup", "trimmed on save")
        g.setup = "a\nb"
        XCTAssertThrowsError(try s.setPlaces(b.id, folders: [g], livesOn: .thisMachine, ownWorkingCopy: false, machines: []))
        XCTAssertEqual(ProjectFolder.remoteOnly("git@example.com:team/repo-two.git").name, "repo-two")
    }

    func testHostAndSetupChecks() throws {
        XCTAssertNil(Machine.hostProblem("user@server-a"))
        XCTAssertNil(Machine.hostProblem("10.0.0.2"))
        XCTAssertNotNil(Machine.hostProblem("-oProxyCommand=x"))
        XCTAssertNotNil(Machine.hostProblem("a b"))
        XCTAssertNotNil(Machine.hostProblem("a;b"))
        XCTAssertNotNil(Machine.hostProblem(""))
        XCTAssertNil(try ProjectFolder.normalizedSetup("  "))
        XCTAssertThrowsError(try ProjectFolder.normalizedSetup("a\nb"))
    }

    func testExportImportShowsHostsAndSetupAndAddsNothingByItself() throws {
        let machine = Machine(name: "server-a", host: "user@server-a")
        var ws = Workspace(name: "repo-one", color: "#336699", icon: "🚀", cwd: "/w/repo-one")
        ws.folders = [ProjectFolder(name: "repo-one", remote: remote, paths: ["this": "/w/repo-one"], setup: "make setup")]
        ws.livesOn = .both(machine.id)
        let data = try WorkspaceExport.make([ws], machines: [machine, Machine(name: "unused", host: "unused")]).data()
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("/w/repo-one"), "no paths in an export")
        XCTAssertFalse(text.contains("unused"), "only the machines the workspaces name")

        let file = try WorkspaceExport.parse(data)
        let state = AppState(workspaces: [Workspace(name: "repo-one")])
        let plan = ImportPlan(file, into: state, machines: [], defaultCwd: "/home/p")
        XCTAssertEqual(plan.hosts.map(\.host), ["user@server-a"])
        XCTAssertEqual(plan.hosts.map(\.known), [false])
        XCTAssertEqual(plan.setups.map(\.command), ["make setup"])
        XCTAssertEqual(plan.newMachines.count, 1)
        XCTAssertEqual(plan.workspaces[0].name, "repo-one 2")
        XCTAssertEqual(plan.workspaces[0].livesOn, .both(plan.newMachines[0].id))
        XCTAssertEqual(plan.workspaces[0].icon, "🚀")
        XCTAssertEqual(plan.workspaces[0].cwd, "/home/p")
        // a known host is reused, not added
        let again = ImportPlan(file, into: state, machines: [Machine(name: "mine", host: "user@server-a")], defaultCwd: nil)
        XCTAssertEqual(again.newMachines, [])
        XCTAssertEqual(again.hosts.map(\.known), [true])
        // planning changed nothing; adding does
        var s = state
        s.addImported(plan)
        XCTAssertEqual(s.workspaces.count, 2)
    }

    func testImportRefusesBadFilesAndKeepsAFolderWithoutRemoteHere() throws {
        XCTAssertThrowsError(try WorkspaceExport.parse(Data("{}".utf8)))
        let m = Machine(name: "server-a", host: "-oProxyCommand=x")
        let bad = try WorkspaceExport(machines: [m], workspaces: [.init(name: "a", livesOn: .anotherMachine(m.id))]).data()
        XCTAssertThrowsError(try WorkspaceExport.parse(bad))
        let ok = Machine(name: "server-a", host: "server-a")
        let bare = try WorkspaceExport(machines: [ok], workspaces: [
            .init(name: "notes", folders: [.init(name: "notes")], livesOn: .anotherMachine(ok.id)),
        ]).data()
        let plan = ImportPlan(try WorkspaceExport.parse(bare), into: AppState(), machines: [], defaultCwd: nil)
        XCTAssertNil(plan.workspaces[0].livesOn)
        XCTAssertEqual(plan.notes.count, 1)
        XCTAssertEqual(plan.newMachines, [], "a machine no imported workspace lives on is not added")
    }

    func testImportRefusesAFolderNameThatIsAPathAndABadRemote() throws {
        func file(_ f: WorkspaceExport.Folder) throws -> Data {
            try WorkspaceExport(machines: [], workspaces: [.init(name: "a", folders: [f])]).data()
        }
        for name in ["../x", "a/b", "..", "."] {
            XCTAssertThrowsError(try WorkspaceExport.parse(try file(.init(name: name, remote: "git@host.example:o/r.git"))), name)
        }
        for remote in ["-uhttps://x", "https://x/a b", "https://x/a\nb", String(repeating: "x", count: 501)] {
            XCTAssertThrowsError(try WorkspaceExport.parse(try file(.init(name: "r", remote: remote))), remote)
        }
        XCTAssertNoThrow(try WorkspaceExport.parse(try file(.init(name: "r.v2", remote: "https://host.example/o/r.git"))))
        XCTAssertNoThrow(try WorkspaceExport.parse(try file(.init(name: "r", remote: "https://u:p@host.example/o/r"))),
                         "credentials it can strip are stripped, not refused")
        for remote in ["https://host.example/o/r?token=x", "https://u:p#w@host.example/o/r", "https://u:a/b@host.example/r"] {
            XCTAssertEqual(ProjectFolder.remoteProblem(remote), "A git remote can't carry a password, token or query: leave them out.", remote)
        }
        XCTAssertNil(ProjectFolder.remoteProblem("git@host.example:o/r.git"))
        XCTAssertNil(ProjectFolder.remoteProblem("ssh://git@host.example/o/r.git"))
        XCTAssertNil(ProjectFolder.remoteProblem("https://host.example:8443/o/@r.git"), "an @ in the path is no password")
        XCTAssertNil(ProjectFolder.remoteProblem("ssh://git@host.example:2222/o/r.git"))
        XCTAssertNil(ProjectFolder.remoteProblem("https://[::1]:8443/o/r.git"))
        XCTAssertNotNil(ProjectFolder.remoteProblem("https://u:a/b@host.example/r"), "a password split by a /")
        XCTAssertEqual(ProjectFolder.name(fromRemote: "https://host.example/.."), "repository")
    }

    func testAFolderNeverKeepsCredentialsInItsRemote() throws {
        let f = ProjectFolder(name: "r", remote: " https://user:secret@host.example/o/r.git ")
        XCTAssertEqual(f.remote, "https://host.example/o/r.git")
        XCTAssertEqual(f.id, "https://host.example/o/r.git")
        XCTAssertEqual(ProjectFolder.remoteOnly("https://token@host.example/o/r").remote, "https://host.example/o/r")
        XCTAssertEqual(ProjectFolder(name: "r", remote: "git@host.example:o/r.git").remote, "git@host.example:o/r.git")
        let data = try WorkspaceExport(machines: [], workspaces: [
            .init(name: "a", folders: [.init(name: "r", remote: "https://user:secret@host.example/o/r.git")]),
        ]).data()
        let plan = ImportPlan(try WorkspaceExport.parse(data), into: AppState(), machines: [], defaultCwd: nil)
        XCTAssertEqual(plan.workspaces[0].folderList.first?.remote, "https://host.example/o/r.git")
    }

    func testSettingsKeepMachinesAndOldSettingsLoad() throws {
        var s = Settings()
        s.machines = [Machine(name: "server-a", host: "server-a")]
        let back = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.machines, s.machines)
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: Data("{}".utf8)).machines, [])
    }
}
