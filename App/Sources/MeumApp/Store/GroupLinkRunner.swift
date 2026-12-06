import Foundation
import MeumCore

/// Runs the group commands (Settings ▸ Groups; `GroupLink.swift` in MeumCore has the contract and the rules), one
/// call at a time and never on the main thread: first the person's queued changes, in order, then a read whose answer
/// is taken only if nothing new was queued meanwhile. Runs at launch, after the person's own group changes, when the
/// workspaces' folders change, when the commands change, and every five minutes.
@MainActor
final class GroupLinkRunner: ObservableObject {
    static let interval: TimeInterval = 300
    nonisolated static let timeout: TimeInterval = 20

    private let store: WorkspaceStore
    private let commands: () -> GroupCommands?
    /// The sidebar shows a group's problem on its header.
    var onProblemsChanged: (() -> Void)?

    /// Local group (or, for a workspace taken out of its group, the workspace) -> the first line of why its last
    /// change couldn't be saved; shown on the group's header or the workspace's row.
    @Published private(set) var problems: [UUID: String] = [:]
    /// A change about nothing the sidebar shows (a rename of a group gone meanwhile); nil once one succeeds.
    @Published private(set) var writeProblem: String?
    /// Why the last read failed; nil once one succeeds.
    @Published private(set) var readProblem: String?
    @Published private(set) var lastRead: Date?

    private var running = false
    private var again = false
    private var timer: Timer?
    private var lastFolders: [String] = []

    init(store: WorkspaceStore, commands: @escaping () -> GroupCommands?) {
        self.store = store
        self.commands = commands
    }

    var isOn: Bool { commands()?.isOn == true }
    var pending: Int { store.state.groupLinkQueue?.count ?? 0 }

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.kick() }
        }
        kick()
    }

    /// The model changed: a read when the folders asked about are different.
    func modelChanged() {
        guard isOn else { return }
        let f = store.state.groupLinkFolders.sorted()
        guard f != lastFolders else { return }
        lastFolders = f
        kick()
    }

    func commandsChanged() {
        problems = [:]; writeProblem = nil; readProblem = nil
        onProblemsChanged?()
        kick()
    }

    func kick() {
        guard isOn else { return }
        if running { again = true; return }
        running = true
        Task { await cycle() }
    }

    private func cycle() async {
        defer {
            running = false
            if again { again = false; kick() }
        }
        guard let cmds = commands(), cmds.isOn else { return }
        // the queue, oldest first; a failure stops here and keeps the rest
        while let next = store.state.groupLinkQueue?.first {
            guard let req = store.state.groupLinkRequest(next) else { dequeue(next); continue }
            var key = req.localGroup
            if case .place(let w) = next {
                // an older problem of this workspace's change is replaced by this one's outcome
                problems[w] = nil
                if key == nil { key = w }
            }
            let input = (try? JSONSerialization.data(withJSONObject: req.json, options: [.sortedKeys])) ?? Data()
            let r = await Self.run(cmds.set, input: input)
            switch r {
            case .failure(let e):
                Log.info("group link: set failed: \(e.description)")
                setProblem(key, e.description)
                return
            case .success(let out):
                let reply: LinkedGroup?
                do {
                    guard let o = try JSONSerialization.jsonObject(with: out) as? [String: Any], o.keys.contains("group") else {
                        throw GroupLinkError("the set command's answer is not {\"group\": …}")
                    }
                    reply = try GroupLinkAnswer.group(o["group"])
                } catch {
                    let msg = (error as? GroupLinkError)?.description ?? "the set command's answer is not JSON"
                    Log.info("group link: \(msg)")
                    setProblem(key, msg)
                    return
                }
                store.mutate(.cosmetic) { s in
                    s.takeGroupLinkReply(reply, localGroup: req.localGroup)
                    if s.groupLinkQueue?.first == next { s.groupLinkQueue?.removeFirst() }
                    if s.groupLinkQueue?.isEmpty == true { s.groupLinkQueue = nil }
                }
                setProblem(key, nil)
            }
        }
        // then a read
        let folders = store.state.groupLinkFolders
        lastFolders = folders.sorted()
        let input = (try? JSONSerialization.data(withJSONObject: ["folders": folders], options: [.sortedKeys])) ?? Data()
        let r = await Self.run(cmds.get, input: input)
        switch r {
        case .failure(let e):
            Log.info("group link: get failed: \(e.description)")
            readProblem = e.description
        case .success(let out):
            do {
                let a = try GroupLinkAnswer.parse(out)
                readProblem = nil
                lastRead = Date()
                // something queued while the read ran: its answer may predate it; the next cycle reads again
                guard (store.state.groupLinkQueue ?? []).isEmpty, !again else { return }
                var probe = store.state
                if probe.applyGroupAnswer(a) { store.mutate(.cosmetic) { $0.applyGroupAnswer(a) } }
                let s = store.state
                problems = problems.filter { id, _ in s.group(id) != nil || s.workspace(id) != nil }
                onProblemsChanged?()
            } catch {
                readProblem = (error as? GroupLinkError)?.description ?? "the get command's answer is unreadable"
            }
        }
    }

    var debugState: [String: Any] {
        ["on": isOn, "pending": pending, "readProblem": readProblem ?? "", "writeProblem": writeProblem ?? "",
         "problems": Dictionary(uniqueKeysWithValues: problems.map { ($0.key.uuidString, $0.value) }),
         "read": lastRead != nil]
    }

    private func dequeue(_ p: GroupLinkPending) {
        store.mutate(.cosmetic) { s in
            if s.groupLinkQueue?.first == p { s.groupLinkQueue?.removeFirst() }
            if s.groupLinkQueue?.isEmpty == true { s.groupLinkQueue = nil }
        }
    }

    private func setProblem(_ group: UUID?, _ msg: String?) {
        if let group { problems[group] = msg } else { writeProblem = msg }
        onProblemsChanged?()
    }

    // MARK: Running a command

    /// `$SHELL -l -c <command>` in the home folder, `input` on stdin; stdout on exit 0, else the first line of stderr
    /// (or the exit status). Killed after `timeout`.
    nonisolated static func run(_ command: String, input: Data) async -> Result<Data, GroupLinkError> {
        await withCheckedContinuation { cont in
            let call = Call(cont)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ProcessEnvironment.shell)
            p.arguments = ["-l", "-c", command]
            p.currentDirectoryURL = URL(fileURLWithPath: ProcessEnvironment.home)
            let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
            p.standardInput = inPipe
            p.standardOutput = outPipe
            p.standardError = errPipe
            outPipe.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil; call.outClosed() } else { call.out(d) }
            }
            errPipe.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil; call.errClosed() } else { call.err(d) }
            }
            p.terminationHandler = { p in call.exited(p.terminationStatus) }
            do {
                try p.run()
            } catch {
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                call.finish(.failure(GroupLinkError("the command could not be started: \(error.localizedDescription)")))
                return
            }
            let pid = p.processIdentifier
            DispatchQueue.global(qos: .utility).async {
                let w = inPipe.fileHandleForWriting
                // a command that doesn't read stdin closes the pipe: the write then fails (no SIGPIPE), which is fine
                _ = fcntl(w.fileDescriptor, F_SETNOSIGPIPE, 1)
                try? w.write(contentsOf: input)
                try? w.close()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard call.finish(.failure(GroupLinkError("no answer within \(Int(timeout)) seconds"))) else { return }
                if p.isRunning, p.processIdentifier == pid { p.terminate() }
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
            }
        }
    }

    /// One command's output, finished once: when it has exited and both pipes are closed, or at the timeout.
    private final class Call: @unchecked Sendable {
        static let maxOutput = 4 << 20
        private let lock = NSLock()
        private var cont: CheckedContinuation<Result<Data, GroupLinkError>, Never>?
        private var stdout = Data(), stderr = Data()
        private var status: Int32?
        private var openPipes = 2

        init(_ c: CheckedContinuation<Result<Data, GroupLinkError>, Never>) { cont = c }

        func out(_ d: Data) { lock.withLock { if stdout.count < Self.maxOutput { stdout.append(d) } } }
        func err(_ d: Data) { lock.withLock { if stderr.count < 64 << 10 { stderr.append(d) } } }
        func outClosed() { closed() }
        func errClosed() { closed() }
        func exited(_ s: Int32) { lock.withLock { status = s }; check() }
        private func closed() { lock.withLock { openPipes -= 1 }; check() }

        private func check() {
            let r: Result<Data, GroupLinkError>? = lock.withLock {
                guard let status, openPipes <= 0 else { return nil }
                if status == 0 { return .success(stdout) }
                let line = String(decoding: stderr, as: UTF8.self).split(whereSeparator: \.isNewline)
                    .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(String.init)
                return .failure(GroupLinkError(String((line ?? "the command ended with status \(status)").prefix(200))))
            }
            if let r { finish(r) }
        }

        /// Hands the result over once; false when it was already handed over.
        @discardableResult
        func finish(_ r: Result<Data, GroupLinkError>) -> Bool {
            let c: CheckedContinuation<Result<Data, GroupLinkError>, Never>? = lock.withLock {
                defer { cont = nil }
                return cont
            }
            c?.resume(returning: r)
            return c != nil
        }
    }
}
