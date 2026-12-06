import Foundation
@testable import MeumCore
import XCTest

final class RemoteCommandsTests: XCTestCase {
    let remote = "https://example.com/example/repo-one.git"

    func testQuoting() {
        XCTAssertEqual(RemoteQuote.word("plain-1.0"), "plain-1.0")
        XCTAssertEqual(RemoteQuote.word("a b"), "'a b'")
        XCTAssertEqual(RemoteQuote.word("it's"), "'it'\\''s'")
        XCTAssertEqual(RemoteQuote.word(""), "''")
        XCTAssertEqual(RemoteQuote.word("$(touch x)"), "'$(touch x)'")
        XCTAssertEqual(RemoteQuote.path("~/code/repo-one"), "~/code/repo-one")
        XCTAssertEqual(RemoteQuote.path("~/my code/x"), "\"$HOME\"/'my code/x'")
        XCTAssertEqual(RemoteQuote.path("~/a;rm -rf b"), "\"$HOME\"/'a;rm -rf b'")
        XCTAssertEqual(RemoteQuote.path("/srv/repo one"), "'/srv/repo one'")
        XCTAssertEqual(RemoteQuote.path("~"), "~")
        XCTAssertEqual(RemoteQuote.path("~other/x"), "'~other/x'")
    }

    func testCloneCommand() throws {
        let r = try RemoteCommand.clone(host: "box.example", remote: remote, path: "~/code/repo-one")
        XCTAssertEqual(r.executable, "/usr/bin/ssh")
        XCTAssertEqual(r.arguments, ["-o", "BatchMode=yes", "-T", "--", "box.example",
                                     "git clone -- https://example.com/example/repo-one.git ~/code/repo-one"])
        XCTAssertEqual(r.display, "/usr/bin/ssh -o BatchMode=yes -T -- box.example "
                       + "'git clone -- https://example.com/example/repo-one.git ~/code/repo-one'")
        // the host is the element right after "--", never an option
        XCTAssertEqual(r.arguments[r.arguments.firstIndex(of: "--")! + 1], "box.example")

        let odd = try RemoteCommand.clone(host: "user@box.example", remote: "git@example.com:example/repo-one.git",
                                          path: "~/my code/it's")
        XCTAssertEqual(odd.remoteCommand, "git clone -- git@example.com:example/repo-one.git \"$HOME\"/'my code/it'\\''s'")

        XCTAssertThrowsError(try RemoteCommand.clone(host: "-oProxyCommand=x", remote: remote, path: "~/x"))
        XCTAssertThrowsError(try RemoteCommand.clone(host: "box example", remote: remote, path: "~/x"))
        XCTAssertThrowsError(try RemoteCommand.clone(host: "box.example", remote: "--upload-pack=x", path: "~/x"))
        XCTAssertThrowsError(try RemoteCommand.clone(host: "box.example", remote: remote, path: "-x"))
        XCTAssertThrowsError(try RemoteCommand.clone(host: "box.example", remote: remote, path: "~/a\nb"))
        XCTAssertThrowsError(try RemoteCommand.clone(host: "box.example", remote: remote, path: " "))
    }

    func testSetupCommand() throws {
        let r = try RemoteCommand.setup(host: "box.example", path: "~/code/repo-one", command: "  make setup ")
        XCTAssertEqual(r.remoteCommand, "cd ~/code/repo-one && make setup")
        XCTAssertEqual(Array(r.arguments.suffix(3)), ["--", "box.example", "cd ~/code/repo-one && make setup"])
        XCTAssertThrowsError(try RemoteCommand.setup(host: "box.example", path: "~/x", command: "a\nb"))
        XCTAssertThrowsError(try RemoteCommand.setup(host: "box.example", path: "~/x", command: " "))
    }

    func testNoForwardingOptions() throws {
        let runs = [try RemoteCommand.clone(host: "box.example", remote: remote, path: "~/x"),
                    try RemoteCommand.setup(host: "box.example", path: "~/x", command: "make")]
        for r in runs {
            let opts = r.arguments.prefix { $0 != "--" }
            for f in ["-R", "-L", "-D", "-W", "-A", "-M", "-S"] { XCTAssertFalse(opts.contains(f), "\(f) in \(r.display)") }
            XCTAssertFalse(opts.contains { $0.contains("Forward") || $0.contains("ControlPath") })
        }
    }

    func testRecordCloneAndSetupInEveryWorkspaceListingTheFolder() {
        let m = UUID()
        let f = ProjectFolder(name: "repo-one", remote: remote, setup: "make setup")
        var a = Workspace(name: "a"), b = Workspace(name: "b"), c = Workspace(name: "c")
        a.folders = [f.merging(localPathOf: .local(path: "/w/a/repo-one", remote: remote))]
        b.folders = [f]
        c.folders = [ProjectFolder(name: "other")]
        var s = AppState(workspaces: [a, b, c])
        s.recordClone(folder: f.id, machine: m, path: "~/code/repo-one")
        for i in 0..<2 {
            XCTAssertEqual(s.workspaces[i].folders?[0].path(on: m), "~/code/repo-one")
            XCTAssertFalse(s.workspaces[i].folders![0].setupRan(on: m))
        }
        XCTAssertEqual(s.workspaces[0].folders?[0].localPath, "/w/a/repo-one")   // each keeps its own local path
        XCTAssertEqual(s.workspaces[2].folders?[0].paths, [:])
        s.recordSetup(folder: f.id, machine: m)
        s.recordSetup(folder: f.id, machine: m)
        XCTAssertEqual(s.workspaces[1].folders?[0].setupDone, [m.uuidString])
        // a new clone there is a new clone: its setup has not run
        s.recordClone(folder: f.id, machine: m, path: "~/elsewhere/repo-one")
        XCTAssertNil(s.workspaces[1].folders?[0].setupDone)
        // old records decode without the new key, and a folder without it encodes without it
        let text = String(decoding: try! JSONEncoder().encode(ProjectFolder(name: "x")), as: UTF8.self)
        XCTAssertFalse(text.contains("setupDone"))
    }

    func testDefaultClonePath() {
        XCTAssertEqual(RemotePath.defaultClone(.remoteOnly(remote)), "~/code/repo-one")
    }

    /// A live clone over ssh, run only when `MEUM_LIVE_SSH_CONFIG` names a scratch ssh config for a reachable host
    /// (`MEUM_LIVE_SSH_HOST`, default localhost), with `MEUM_LIVE_REPO` a local repository and `MEUM_LIVE_DIR` a scratch
    /// folder on that host. Builds the commands exactly as the app does, adding only `-F <config>`.
    func testLiveCloneOverSSH() throws {
        let env = ProcessInfo.processInfo.environment
        guard let config = env["MEUM_LIVE_SSH_CONFIG"], let repo = env["MEUM_LIVE_REPO"], let dir = env["MEUM_LIVE_DIR"] else {
            throw XCTSkip("set MEUM_LIVE_SSH_CONFIG, MEUM_LIVE_REPO and MEUM_LIVE_DIR for a live ssh test")
        }
        let host = env["MEUM_LIVE_SSH_HOST"] ?? "localhost"
        let opts = ["-F", config] + RemoteCommand.batchOptions
        let path = dir + "/clone one"
        let clone = try RemoteCommand.clone(host: host, remote: repo, path: path, options: opts)
        let (status, out) = run(clone)
        XCTAssertEqual(status, 0, out)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path + "/.git"), out)
        let setup = try RemoteCommand.setup(host: host, path: path, command: "touch setup-ran && pwd", options: opts)
        let (s2, out2) = run(setup)
        XCTAssertEqual(s2, 0, out2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path + "/setup-ran"))
        // a second clone into the same path fails, with git's sentence in the output
        let (s3, out3) = run(clone)
        XCTAssertNotEqual(s3, 0)
        XCTAssertTrue(out3.contains("already exists"), out3)
    }

    private func run(_ r: RemoteRun) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: r.executable)
        p.arguments = r.arguments
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        try? p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
