import Foundation
import XCTest
@testable import MeumCore

final class GroupLinkTests: XCTestCase {
    /// Workspaces named by their folder: "a" lives in /w/a.
    private func state(_ names: String...) -> AppState {
        AppState(workspaces: names.map { Workspace(name: $0, cwd: "/w/\($0)") })
    }
    private func order(_ s: AppState) -> String {
        s.workspaces.map { ws in ws.group.flatMap { g in s.group(g)?.name }.map { "\($0):\(ws.name)" } ?? ws.name }
            .joined(separator: " ")
    }
    private func id(_ s: AppState, _ name: String) -> UUID { s.workspaces.first { $0.name == name }!.id }
    private func answer(_ json: String) throws -> GroupLinkAnswer { try GroupLinkAnswer.parse(Data(json.utf8)) }

    func testParseReadsProjectsGroupsAndNoProject() throws {
        let a = try answer("""
        {"folders": {"/w/a": {"project": "o/p", "group": {"id": "G1", "name": "Work\\nsecond line"}},
                     "/w/b": {"project": "o/q", "group": null}, "/w/c": null},
         "groups": [{"id": "G1", "name": "Work"}]}
        """)
        XCTAssertEqual(a.folders["/w/a"], .some(.init(project: "o/p", group: LinkedGroup(id: "G1", name: "Work"))))
        XCTAssertEqual(a.folders["/w/b"], .some(.init(project: "o/q", group: nil)))
        XCTAssertEqual(a.folders["/w/c"], .some(nil))
        XCTAssertNil(a.folders["/w/d"], "a folder left out is unknown")
        XCTAssertEqual(a.groups, [LinkedGroup(id: "G1", name: "Work")])
        XCTAssertThrowsError(try answer("[]"))
        XCTAssertThrowsError(try answer(#"{"folders": {"/w/a": {"group": null}}}"#))
    }

    func testAnswerMakesGroupsAndPlacesWorkspacesAndLeavesTheRest() throws {
        var s = state("a", "b", "c", "d")
        _ = s.createGroup(name: "Mine", workspaces: [id(s, "d")])
        s.applyGroupAnswer(try answer("""
        {"folders": {"/w/a": {"project": "o/p", "group": {"id": "G1", "name": "Work"}},
                     "/w/c": {"project": "o/r", "group": {"id": "G1", "name": "Work"}},
                     "/w/b": null, "/w/d": {"project": "o/s", "group": null}},
         "groups": [{"id": "G1", "name": "Work"}]}
        """))
        XCTAssertEqual(order(s), "Work:a Work:c b Mine:d", "meum's own group keeps a project that is in no group there")
        XCTAssertEqual(s.workspace(id(s, "a"))?.project, "o/p")
        XCTAssertNil(s.workspace(id(s, "b"))?.project)
        XCTAssertEqual(s.groups.first { $0.name == "Work" }?.link, "G1")
    }

    func testAnswerRenamesUnlinksGoneGroupsAndSkipsUnknownAndApart() throws {
        var s = state("a", "b", "c")
        s.applyGroupAnswer(try answer("""
        {"folders": {"/w/a": {"project": "o/p", "group": {"id": "G1", "name": "Work"}},
                     "/w/b": {"project": "o/p", "group": {"id": "G1", "name": "Work"}}},
         "groups": [{"id": "G1", "name": "Work"}]}
        """))
        XCTAssertEqual(order(s), "Work:a Work:b c")
        s.updateWorkspace(id(s, "b")) { $0.groupApart = true }
        s.setGroup([id(s, "b")], to: nil)
        // a read where a is unknown (resolving failed), b moved there, and the group renamed
        s.applyGroupAnswer(try answer("""
        {"folders": {"/w/b": {"project": "o/p", "group": {"id": "G2", "name": "Other"}}},
         "groups": [{"id": "G1", "name": "Renamed"}, {"id": "G2", "name": "Other"}]}
        """))
        XCTAssertEqual(order(s), "Renamed:a b c", "an unknown folder and one kept apart stay put")
        // the group is gone there: unlinked, kept here
        s.applyGroupAnswer(try answer(#"{"folders": {}, "groups": []}"#))
        XCTAssertEqual(order(s), "Renamed:a b c")
        XCTAssertNil(s.groups.first?.link)
        // without "groups" nothing is unlinked
        var t = state("a")
        t.applyGroupAnswer(try answer(#"{"folders": {"/w/a": {"project": "o/p", "group": {"id": "G1", "name": "W"}}}}"#))
        t.applyGroupAnswer(try answer(#"{"folders": {}}"#))
        XCTAssertEqual(t.groups.first?.link, "G1")
    }

    func testAnswerLeavesLinkedGroupWhenProjectHasNoGroupAndJoinsDuplicateLinks() throws {
        var s = state("a", "b", "c")
        let g1 = s.createGroup(name: "X", workspaces: [id(s, "a")])!
        let g2 = s.createGroup(name: "X", workspaces: [id(s, "c")])!
        for g in [g1, g2] { s.groups[s.groups.firstIndex { $0.id == g }!].link = "G1" }
        s.applyGroupAnswer(try answer("""
        {"folders": {"/w/a": {"project": "o/p", "group": {"id": "G1", "name": "X"}},
                     "/w/c": {"project": "o/q", "group": {"id": "G1", "name": "X"}}},
         "groups": [{"id": "G1", "name": "X"}]}
        """))
        XCTAssertEqual(s.groups.count, 1, "two local groups with one link become one")
        XCTAssertEqual(order(s), "X:a X:c b")
        s.applyGroupAnswer(try answer("""
        {"folders": {"/w/a": {"project": "o/p", "group": null}}, "groups": [{"id": "G1", "name": "X"}]}
        """))
        XCTAssertEqual(order(s), "X:c a b")
    }

    func testAPersonsDragSendsOncePerProjectAndTheProjectFollows() {
        var s = state("a", "b", "c", "d")
        for (n, p) in [("a", "o/p"), ("b", "o/p"), ("c", "o/p")] { s.updateWorkspace(id(s, n)) { $0.project = p } }
        s.updateWorkspace(id(s, "c")) { $0.groupApart = true }
        let before = s
        _ = s.createGroup(name: "New", workspaces: [id(s, "a"), id(s, "d")])
        let (pending, moved) = s.groupLinkChanges(from: before)
        XCTAssertEqual(pending, [.place(workspace: id(s, "a"))], "d has no project; c is kept apart")
        s.followProjects(moved)
        XCTAssertEqual(order(s), "New:a New:d New:b c", "b follows its project, c stays apart")
        // a new group goes by name; once the set command answers, by its id
        let r = s.groupLinkRequest(.place(workspace: id(s, "a")))!
        XCTAssertEqual(r.json["folder"] as? String, "/w/a")
        XCTAssertEqual(r.json["group"] as? [String: String], ["name": "New"])
        s.takeGroupLinkReply(LinkedGroup(id: "G9", name: "New"), localGroup: r.localGroup)
        XCTAssertEqual(s.groupLinkRequest(.place(workspace: id(s, "a")))?.json["group"] as? [String: String], ["id": "G9"])
        // renaming a linked group sends a rename; out of it sends null
        let b2 = s
        s.renameGroup(s.groups[0].id, to: "Better")
        XCTAssertEqual(s.groupLinkChanges(from: b2).pending, [.rename(group: s.groups[0].id)])
        XCTAssertEqual(s.groupLinkRequest(.rename(group: s.groups[0].id))?.json["rename"] as? [String: String],
                       ["id": "G9", "name": "Better"])
        let b3 = s
        s.setGroup([id(s, "a")], to: nil)
        XCTAssertEqual(s.groupLinkChanges(from: b3).pending, [.place(workspace: id(s, "a"))])
        XCTAssertTrue(s.groupLinkRequest(.place(workspace: id(s, "a")))?.json["group"] is NSNull)
        // nothing to send for one kept apart or closed
        XCTAssertNil(s.groupLinkRequest(.place(workspace: id(s, "c"))))
        XCTAssertNil(s.groupLinkRequest(.place(workspace: UUID())))
    }

    func testDissolvingMeumsOwnGroupSendsNothing() {
        var s = state("a")
        s.updateWorkspace(id(s, "a")) { $0.project = "o/p" }
        let g = s.createGroup(name: "Mine", workspaces: [id(s, "a")])!
        let before = s
        s.ungroup(g)
        XCTAssertTrue(s.groupLinkChanges(from: before).pending.isEmpty)
    }

    func testQueueKeepsOneEntryPerChangeNewestLastAndRoundTrips() throws {
        var s = state("a")
        let a = id(s, "a"), g = UUID()
        s.queueGroupLink([.place(workspace: a), .rename(group: g)])
        s.queueGroupLink([.place(workspace: a)])
        XCTAssertEqual(s.groupLinkQueue, [.rename(group: g), .place(workspace: a)])
        s.workspaces[0].project = "o/p"
        s.workspaces[0].groupApart = true
        let back = try JSONDecoder().decode(AppState.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.groupLinkQueue, s.groupLinkQueue)
        XCTAssertEqual(back.workspaces[0].project, "o/p")
        XCTAssertEqual(back.workspaces[0].groupApart, true)
        let plain = String(decoding: try JSONEncoder().encode(state("b")), as: UTF8.self)
        XCTAssertFalse(plain.contains("groupLinkQueue") || plain.contains("project") || plain.contains("link"))
    }

    func testFolderIsTheHomeFolderOnThisMac() {
        var w = Workspace(name: "x", cwd: "~/x")
        XCTAssertEqual(AppState.groupLinkFolder(w), NSString(string: "~/x").expandingTildeInPath)
        w.folders = [ProjectFolder(name: "h", remote: nil, paths: ["other": "/elsewhere", "this": "/here"])]
        XCTAssertEqual(AppState.groupLinkFolder(w), "/here")
    }
}
