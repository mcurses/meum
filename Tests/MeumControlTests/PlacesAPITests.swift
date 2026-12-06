import Foundation
@testable import MeumControl
import MeumCore
import XCTest

/// Where a workspace lives is read-only over the control API, and the API never shows a machine's host.
final class PlacesAPITests: XCTestCase {
    let machine = Machine(name: "server-a", host: "user@host-only-in-settings")

    override func tearDown() { ModelJSON.machineName = nil }

    func testWorkspaceJSONShowsPlacesWithoutHosts() throws {
        ModelJSON.machineName = { [machine] id in id == machine.id ? machine.name : nil }
        var ws = Workspace(name: "a", cwd: "/w/repo-one")
        var folder = ProjectFolder(name: "repo-one", remote: "https://example.com/team/repo-one.git",
                                   paths: ["this": "/w/repo-one"], setup: "make setup")
        folder.recordClone(on: machine.id, path: "~/code/repo-one")
        folder.recordSetup(on: machine.id)
        ws.folders = [folder]
        ws.livesOn = .both(machine.id)
        let o = ModelJSON.workspaceSummary(ws, selected: true, extras: nil)
        XCTAssertEqual(o["livesOn"]?["where"], "both")
        XCTAssertEqual(o["livesOn"]?["machine"]?["name"], "server-a")
        XCTAssertEqual(o["ownWorkingCopy"], .bool(true))
        XCTAssertEqual(o["folders"]?[0]?["path"], "/w/repo-one")
        XCTAssertEqual(o["folders"]?[0]?["setup"], "make setup")
        XCTAssertEqual(o["folders"]?[0]?["clones"],
                       [["machine": ["id": .string(machine.id.uuidString), "name": "server-a"], "path": "~/code/repo-one",
                         "setupRan": true]])
        let text = String(decoding: JSON.object(ModelJSON.places(ws)).compactData(), as: UTF8.self)
        XCTAssertFalse(text.contains("host-only-in-settings"), text)

        // a workspace from before folders: its cwd, on this machine
        let old = ModelJSON.workspaceSummary(Workspace(name: "b", cwd: "/w/repo-two"), selected: false, extras: nil)
        XCTAssertEqual(old["folders"]?[0]?["name"], "repo-two")
        XCTAssertEqual(old["livesOn"], ["where": "thisMachine", "machine": .null])
        XCTAssertEqual(old["ownWorkingCopy"], .bool(false))
        XCTAssertEqual(old["folders"]?[0]?["clones"], .array([]))
    }

    func testTabJSONNamesTheMachineButNotItsHostOrAttachCommand() throws {
        let m = Machine(name: "server-a", host: "user@host-only-in-settings", attach: "screen -dr {name}")
        ModelJSON.machineName = { id in id == m.id ? m.name : nil }
        let t = Tab(title: "s", remote: RemoteTab(machine: m.id, kind: .attach, path: "~/code/repo-one", session: "s"))
        let o = ModelJSON.tab(t)
        XCTAssertEqual(o["machine"], ["id": .string(m.id.uuidString), "name": "server-a", "kind": "attach"])
        XCTAssertEqual(ModelJSON.tab(Tab())["machine"], .null)
        let text = String(decoding: o.compactData(), as: UTF8.self)
        XCTAssertFalse(text.contains("host-only-in-settings") || text.contains("screen"), text)
    }

    func testAChangeOfPlacesIsAnEvent() {
        let ws = Workspace(name: "a")
        var b = ws
        b.ownWorkingCopy = true
        let ev = ModelJSON.diff(old: AppState(workspaces: [ws]), new: AppState(workspaces: [b]))
        XCTAssertEqual(ev.first { $0.type == "workspace.changed" }?.data["fields"], .array(["places"]))
    }

    /// The security condition: machines, hosts, setup commands, the folders' paths and where a workspace lives are
    /// the person's own acts in meum's window. No socket method, settings key, MCP tool or CLI path sets them.
    func testNoControlPathSetsPlaces() throws {
        // in any name; method names also may not hold the broader words (a settings key like linkOpenFolders or an
        // MCP parameter like placement is something else)
        let words = ["machine", "host", "setup", "liveson", "workingcopy", "attach", "clone", "ssh"]
        func bad(_ s: String) -> Bool {
            // reattachSessions is about this Mac's own zmx sessions after a restart
            let l = s.lowercased().replacingOccurrences(of: "ghostty", with: "").replacingOccurrences(of: "reattachsessions", with: "")
            return words.contains { l.contains($0) } || ["folders", "place", "places", "paths"].contains(l)
        }
        func badMethod(_ s: String) -> Bool {
            let l = s.lowercased()
            return bad(l) || ["folder", "place", "import", "remote"].contains { l.contains($0) }
        }

        let text = try String(contentsOf: APIDocTests.root.appendingPathComponent("Sources/MeumControl/ControlHandler.swift"),
                              encoding: .utf8)
        let methods = APIDocTests.entries(of: "MeumMethod", in: text)
        XCTAssertGreaterThan(methods.count, 30)
        for m in methods { XCTAssertFalse(badMethod(m.name), "a method that could set places: \(m.name)") }

        XCTAssertFalse(SettingsJSON.keys.contains { bad($0) }, "a settings key for places")
        var s = Settings()
        XCTAssertThrowsError(try SettingsJSON.set(&s, key: "machines", value: .array([["name": "x", "host": "y"]])))
        XCTAssertEqual(s.machines, [])

        for tool in MCPServer.tools {
            let name = tool["name"]?.stringValue ?? ""
            XCTAssertFalse(badMethod(name), "an MCP tool that could set places: \(name)")
            for key in tool["inputSchema"]?["properties"]?.objectValue?.keys ?? [:].keys {
                XCTAssertFalse(bad(key), "\(name) takes '\(key)'")
            }
        }

        // the code behind the socket, the CLI and the MCP server never calls the setters or reads such a parameter
        // (and nothing there clones, sets an attach command, opens a tab on another machine or builds an ssh command)
        let setters = ["setPlaces(", "addImported(", "machines =", "machines.append", "setMachines(", ".livesOn =",
                       ".folders =", ".ownWorkingCopy =", ".setup =", "materializeFolders(", "recordClone(", "recordSetup(",
                       ".attach =", ".remote =", "RemoteTab(", "RemoteCommand.", "openRemoteTab(", "CloneModel("]
        let params = try NSRegularExpression(
            pattern: #"p\["(folders|livesOn|machines?|host|setup|ownWorkingCopy|paths|attach|clone|remote|ssh)\w*"\]"#)
        var files: [URL] = []
        for dir in ["Sources/MeumControl", "Sources/meum", "App/Sources/MeumApp/Control"] {
            let base = APIDocTests.root.appendingPathComponent(dir)
            files += (FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }) ?? []
        }
        XCTAssertGreaterThan(files.count, 10)
        for f in files {
            let src = try String(contentsOf: f, encoding: .utf8)
            for w in setters { XCTAssertFalse(src.contains(w), "\(f.lastPathComponent) calls \(w)") }
            XCTAssertNil(params.firstMatch(in: src, range: NSRange(location: 0, length: (src as NSString).length)),
                         "\(f.lastPathComponent) reads a places parameter")
        }
    }
}
