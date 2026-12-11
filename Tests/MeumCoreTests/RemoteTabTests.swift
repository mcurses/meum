import Foundation
@testable import MeumCore
import XCTest

final class RemoteTabTests: XCTestCase {
    let machine = Machine(name: "box-a", host: "user@box.example", attach: "screen -dr {name}")

    func testShellTab() throws {
        let home = try RemoteCommand.tab(RemoteTab(machine: machine.id, kind: .shell), machine: machine)
        XCTAssertEqual(home.arguments, ["-t", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3", "--", "user@box.example"])
        XCTAssertNil(home.remoteCommand)
        let inFolder = try RemoteCommand.tab(RemoteTab(machine: machine.id, kind: .shell, path: "~/code/repo one"), machine: machine)
        XCTAssertEqual(inFolder.arguments, ["-t", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3", "--", "user@box.example", "cd \"$HOME\"/'code/repo one' && exec \"$SHELL\" -l"])
        XCTAssertEqual(inFolder.display, "/usr/bin/ssh -t -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -- user@box.example 'cd \"$HOME\"/'\\''code/repo one'\\'' && exec \"$SHELL\" -l'")
    }

    func testAttachTab() throws {
        let t = RemoteTab(machine: machine.id, kind: .attach, path: "~/code/repo-one", session: "repo-one")
        XCTAssertEqual(try RemoteCommand.tab(t, machine: machine).arguments, ["-t", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3", "--", "user@box.example", "screen -dr repo-one"])
        var odd = t
        odd.session = "a b"
        XCTAssertThrowsError(try RemoteCommand.tab(odd, machine: machine), "a space would split a single-quoted {name}")
        odd.session = "a b; touch x"
        XCTAssertThrowsError(try RemoteCommand.tab(odd, machine: machine))
        var m = machine
        m.attach = "cd {path} && tmux attach -t {name}"
        XCTAssertEqual(try RemoteCommand.tab(t, machine: m).remoteCommand, "cd ~/code/repo-one && tmux attach -t repo-one")
        m.attach = "cd {path} && screen -dr {name}"
        let spaced = RemoteTab(machine: machine.id, kind: .attach, path: "~/code/repo one", session: "x.y")
        XCTAssertEqual(try RemoteCommand.tab(spaced, machine: m).remoteCommand,
                       "cd \"$HOME\"/'code/repo one' && screen -dr x.y")
        XCTAssertThrowsError(try RemoteCommand.tab(RemoteTab(machine: machine.id, kind: .attach, session: "x {path}"), machine: m))
        // {name} inside double quotes: the single quotes meum adds are plain there, so the name itself must be harmless
        m.attach = "tmux attach -t \"{name}\""
        XCTAssertThrowsError(try RemoteCommand.tab(RemoteTab(machine: machine.id, kind: .attach, session: "$(touch x)"), machine: m))
        m.attach = nil
        XCTAssertThrowsError(try RemoteCommand.tab(t, machine: m))
        m.attach = "screen -dr {name}\nrm -rf x"
        XCTAssertThrowsError(try RemoteCommand.tab(t, machine: m))
        odd.session = " "
        XCTAssertThrowsError(try RemoteCommand.tab(odd, machine: machine))
        XCTAssertThrowsError(try RemoteCommand.tab(t, machine: Machine(name: "x", host: "-oProxyCommand=y", attach: "screen")))
    }

    func testTabNeverForwards() throws {
        for kind in [RemoteTab.Kind.shell, .attach] {
            let r = try RemoteCommand.tab(RemoteTab(machine: machine.id, kind: kind, path: "~/x", session: "s"), machine: machine)
            let opts = r.arguments.prefix { $0 != "--" }
            XCTAssertEqual(Array(opts), ["-t", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3"])
            XCTAssertFalse(opts.contains { ["-A", "-L", "-R", "-D", "-W", "-X", "-Y"].contains($0) || $0.contains("Forward") })
        }
    }

    func testOldTabsDecodeAndRemoteRoundTrips() throws {
        let old = #"{"id":"11111111-1111-1111-1111-111111111111","title":"t","cwd":"/w"}"#
        XCTAssertNil(try JSONDecoder().decode(Tab.self, from: Data(old.utf8)).remote)
        let t = Tab(remote: RemoteTab(machine: machine.id, kind: .attach, session: "s"))
        XCTAssertEqual(try JSONDecoder().decode(Tab.self, from: JSONEncoder().encode(t)), t)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(Tab()), as: UTF8.self).contains("remote"))
    }

    func testExportLeavesTheAttachCommandOut() throws {
        var ws = Workspace(name: "a")
        ws.folders = [.remoteOnly("https://example.com/example/repo-one.git")]
        ws.livesOn = .anotherMachine(machine.id)
        let x = WorkspaceExport.make([ws], machines: [machine])
        XCTAssertEqual(x.machines.map(\.host), ["user@box.example"])
        XCTAssertNil(x.machines[0].attach)
        XCTAssertFalse(String(decoding: try x.data(), as: UTF8.self).contains("screen"))
    }

    // MARK: the local script around ssh, run with a stand-in for ssh

    /// Runs the tab script with `fake` (a shell snippet) in place of ssh and `input` on stdin.
    private func script(_ fake: String, input: String, connectNow: Bool, marker: URL, attach: Bool = false,
                        trace: URL? = nil) throws -> String {
        let run = RemoteRun(executable: "/bin/sh", arguments: ["-c", "echo ran >> \(marker.path); \(fake)"], remoteCommand: nil)
        var batch = run
        batch.arguments[1] = "echo batch >> \(marker.path); \(fake)"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", RemoteCommand.tabScript(machineName: "box a", run: run, retryRun: attach ? batch : nil,
                                                     connectNow: connectNow, trace: trace?.path,
                                                     retry: .init(first: 1, cap: 1, giveUpAfter: 2, connectedAfter: 30))]
        p.standardError = FileHandle.nullDevice
        let inPipe = Pipe(), out = Pipe()
        p.standardInput = inPipe
        p.standardOutput = out
        try p.run()
        inPipe.fileHandleForWriting.write(Data(input.utf8))
        try inPipe.fileHandleForWriting.close()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private func runs(_ marker: URL) -> Int {
        ((try? String(contentsOf: marker, encoding: .utf8)) ?? "").split(separator: "\n").count
    }

    func testDroppedConnectionSaysSoAndWaitsForReturn() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // dropped (ssh's 255), no Return: one run, the sentence, the offer, and no retry
        let m1 = dir.appendingPathComponent("1")
        let out = try script("exit 255", input: "", connectNow: true, marker: m1)
        XCTAssertEqual(runs(m1), 1)
        XCTAssertTrue(out.contains("[stopped on box a: connection closed]"), out)
        XCTAssertTrue(out.contains("Press Return to open a new shell on box a (the old one, and whatever ran in it, is gone)"), out)

        // one Return: exactly one more run
        let m2 = dir.appendingPathComponent("2")
        _ = try script("exit 255", input: "\n", connectNow: true, marker: m2)
        XCTAssertEqual(runs(m2), 2)

        // another failure names its exit code
        let m3 = dir.appendingPathComponent("3")
        XCTAssertTrue(try script("exit 3", input: "", connectNow: true, marker: m3).contains("ended with exit 3"))

        // the remote shell ended normally: the script ends (the tab closes), no offer
        let m4 = dir.appendingPathComponent("4")
        XCTAssertFalse(try script("exit 0", input: "\n\n", connectNow: true, marker: m4).contains("Press Return"))
        XCTAssertEqual(runs(m4), 1)

        // started again later (not by the person's press): nothing runs until Return
        let m5 = dir.appendingPathComponent("5")
        let later = try script("exit 255", input: "", connectNow: false, marker: m5)
        XCTAssertEqual(runs(m5), 0)
        XCTAssertTrue(later.contains("not connected to box a"), later)
    }

    func testAttachTabTriesAgainByItselfThenGivesUp() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // dropped: tries again in batch mode with no Return, then gives up and waits; the trace counts it
        let m1 = dir.appendingPathComponent("1"), t1 = dir.appendingPathComponent("t1")
        let out = try script("exit 255", input: "", connectNow: true, marker: m1, attach: true, trace: t1)
        let lines = try String(contentsOf: m1, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.first, "ran")
        XCTAssertGreaterThanOrEqual(lines.dropFirst().filter { $0 == "batch" }.count, 1, out)
        XCTAssertTrue(out.contains("trying again in 1s"), out)
        XCTAssertTrue(out.contains("gave up trying by itself"), out)
        XCTAssertTrue(out.contains("Press Return to connect to box a again"), out)
        let trace = try String(contentsOf: t1, encoding: .utf8)
        XCTAssertTrue(trace.contains(" dropped\n") && trace.contains(" retry 1\n") && trace.contains(" gave-up\n"), trace)
        XCTAssertEqual(RemoteTrace.lastEvent(at: t1), "gave-up")
        XCTAssertEqual(RemoteTrace.counts(trace).gaveUp, 1)
        XCTAssertGreaterThanOrEqual(RemoteTrace.counts(trace).retries, 1)

        // the login was refused: no retry at all
        let m2 = dir.appendingPathComponent("2")
        let refused = try script("echo 'Permission denied (publickey).' >&2; exit 255", input: "", connectNow: true,
                                 marker: m2, attach: true)
        XCTAssertEqual(runs(m2), 1)
        XCTAssertTrue(refused.contains("refused the login"), refused)

        // started again after a restart: connects by itself, in batch mode
        let m3 = dir.appendingPathComponent("3")
        _ = try script("exit 0", input: "", connectNow: false, marker: m3, attach: true)
        XCTAssertEqual(try String(contentsOf: m3, encoding: .utf8), "batch\n")
    }

    func testSessionNamesHoldOnlyCharactersWithNoMeaningToAShell() {
        for ok in ["app-05", "work-2", "a.b_c:d@e/f", "Ärger"] { XCTAssertNil(RemoteTab.sessionProblem(ok), ok) }
        for no in ["x$(id)", "a`b`", "a\"b", "a'b", "a;b", "a|b", "a\nb", "a\\b", "a&b", "a>b", "~x", "a*", "a -o x"] {
            XCTAssertEqual(RemoteTab.sessionProblem(no), "A session name may hold only letters, digits and . _ - : @ /", no)
        }
        XCTAssertEqual(RemoteTab.suggestedSession(" my $(app) 'x' "), "my---app---x-")
        XCTAssertNil(RemoteTab.sessionProblem(RemoteTab.suggestedSession("a;b|c")))
        XCTAssertEqual(RemoteTab.sessionProblem("-c/tmp/x"), "A session name doesn't start with “-”.")
        XCTAssertEqual(RemoteTab.suggestedSession("-c/tmp/x"), "c/tmp/x")
        XCTAssertEqual(RemoteTab.suggestedSession(" ;-$ "), "session")
        XCTAssertNil(RemoteTab.sessionProblem("a-b"))
    }
}
