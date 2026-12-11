import AppKit
import MeumCore
import SwiftUI

/// "Clone on <machine>": clones one folder of a workspace on another machine over ssh, then runs its setup command
/// there (docs/design/architecture.md, "Places"). It shows the exact commands and runs them when the person opens it;
/// a setup command from an imported file that hasn't run yet waits for the person's press. It streams their output, and records the clone's path (and that setup ran) only when they succeed. Reached
/// only from the workspace's "Where it lives…" sheet: nothing in the control API starts a clone.
@MainActor
final class CloneModel: ObservableObject, Identifiable {
    enum Phase: Equatable { case ready, cloning, settingUp, done, failed }

    let id = UUID()
    let folder: ProjectFolder
    let machine: Machine
    /// Only the setup command, in a clone that is already there.
    let setupOnly: Bool
    @Published var path: String
    @Published private(set) var output = ""
    @Published private(set) var phase: Phase = .ready
    @Published private(set) var status: String?
    /// Records what succeeded: the clone's path (nil: none new), and whether setup ran.
    private let record: (_ path: String?, _ setupRan: Bool) -> Void
    private var process: Process?
    private static let maxOutput = 200_000

    init(folder: ProjectFolder, machine: Machine, record: @escaping (String?, Bool) -> Void) {
        self.folder = folder
        self.machine = machine
        self.record = record
        let existing = folder.path(on: machine.id)
        setupOnly = existing != nil
        path = existing ?? RemotePath.defaultClone(folder)
        if waitsForPress { Log.ask("run an imported setup command for \(folder.name)") }
    }

    /// The sheet closed; an imported command that waited and never ran was declined.
    func closed() {
        if waitsForPress, phase == .ready { Log.answer("run an imported setup command for \(folder.name)", "close") }
    }

    var cloneRun: Result<RemoteRun, Error> {
        Result { try RemoteCommand.clone(host: machine.host, remote: folder.remote ?? "", path: path) }
    }

    var setupRun: Result<RemoteRun, Error>? {
        guard let s = folder.setup else { return nil }
        return Result { try RemoteCommand.setup(host: machine.host, path: path, command: s) }
    }

    /// Why Clone (or Run) can't be pressed now, in a sentence.
    var refusal: String? {
        if setupOnly {
            guard let s = setupRun else { return "This folder has no setup command." }
            if case .failure(let e) = s { return "\(e)" }
            return nil
        }
        if case .failure(let e) = cloneRun { return "\(e)" }
        if let s = setupRun, case .failure(let e) = s { return "\(e)" }
        return nil
    }

    var running: Bool { phase == .cloning || phase == .settingUp }

    /// An imported setup command that hasn't run anywhere: shown, run only on the press.
    var waitsForPress: Bool { folder.setupImported == true && folder.setup != nil }

    /// The person's press: clone (unless only setup is left), then setup when the folder has one.
    func start() {
        guard !running, refusal == nil else { return }
        if waitsForPress, phase == .ready { Log.answer("run an imported setup command for \(folder.name)", "run") }
        output = ""
        status = nil
        if setupOnly { runSetup() } else { runClone() }
    }

    func stop() { process?.terminate() }

    private func runClone() {
        guard case .success(let r) = cloneRun else { return }
        phase = .cloning
        run(r) { [weak self] code in
            guard let self else { return }
            guard code == 0 else { return self.fail("The clone failed (exit \(code)). Nothing was recorded.") }
            self.record(self.path, false)
            if self.folder.setup != nil { self.runSetup() } else { self.finish("Cloned on \(self.machine.name) at \(self.path).") }
        }
    }

    private func runSetup() {
        guard case .success(let r)? = setupRun else { return }
        phase = .settingUp
        run(r) { [weak self] code in
            guard let self else { return }
            guard code == 0 else {
                return self.fail(self.setupOnly
                    ? "The setup command failed (exit \(code)). It is not marked as run."
                    : "Cloned at \(self.path), but the setup command failed (exit \(code)). The clone is recorded; setup is not marked as run.")
            }
            self.record(self.setupOnly ? nil : self.path, true)
            self.finish(self.setupOnly ? "Setup ran on \(self.machine.name)." : "Cloned on \(self.machine.name) at \(self.path); setup ran.")
        }
    }

    private func finish(_ s: String) { phase = .done; status = s }
    private func fail(_ s: String) { phase = .failed; status = s }

    private func run(_ r: RemoteRun, done: @escaping (Int32) -> Void) {
        append("$ \(r.display)\n")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: r.executable)
        p.arguments = r.arguments
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty else { h.readabilityHandler = nil; return }
            let s = String(decoding: d, as: UTF8.self)
            DispatchQueue.main.async { self?.append(s) }
        }
        p.terminationHandler = { [weak self] p in
            // the last output may still be in the pipe: take it before saying how the run ended
            let h = pipe.fileHandleForReading
            h.readabilityHandler = nil
            let rest = h.readDataToEndOfFile()
            let code = p.terminationStatus
            DispatchQueue.main.async {
                guard let self else { return }
                if !rest.isEmpty { self.append(String(decoding: rest, as: UTF8.self)) }
                self.process = nil
                done(code)
            }
        }
        do {
            try p.run()
            process = p
        } catch {
            fail("ssh could not be started: \(error)")
        }
    }

    private func append(_ s: String) {
        output += s
        if output.count > Self.maxOutput { output = String(output.suffix(Self.maxOutput)) }
    }
}

struct CloneView: View {
    @ObservedObject var model: CloneModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.setupOnly ? "Run setup for “\(model.folder.name)” on \(model.machine.name)"
                                 : "Clone “\(model.folder.name)” on \(model.machine.name)")
                .font(.headline)
            if !model.setupOnly {
                HStack {
                    Text("Path there")
                    TextField("", text: $model.path, prompt: Text(RemotePath.defaultClone(model.folder)))
                        .textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced))
                        .disabled(model.running || model.phase == .done)
                }
            }
            Text(model.waitsForPress && model.phase == .ready
                 ? "The setup command came from an imported file. Press \(model.setupOnly ? "Run" : "Clone") to run, in this order, on \(model.machine.host):"
                 : "Runs, in this order, on \(model.machine.host):")
                .font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                if !model.setupOnly { command(model.cloneRun) }
                if let s = model.setupRun { command(s) } else if !model.setupOnly {
                    Text("No setup command for this folder.").font(.caption).foregroundStyle(.secondary)
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    Text(model.output.isEmpty ? " " : model.output)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .id("end")
                }
                .frame(minHeight: 140)
                .padding(6)
                .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
                .onChange(of: model.output) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            }
            if let s = model.status {
                Text(s).font(.caption).foregroundStyle(model.phase == .failed ? .red : .secondary)
            } else if let why = model.refusal {
                Text(why).font(.caption).foregroundStyle(.red)
            } else if model.phase == .ready {
                Text("ssh runs without a terminal here, so it can't ask for a password or a new host key: connect once in a tab on \(model.machine.name) first if it needs either.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                if model.running {
                    Button("Stop") { model.stop() }
                } else {
                    Button(model.phase == .done ? "Done" : "Close", action: close).keyboardShortcut(.cancelAction)
                    if model.phase != .done {
                        Button(model.phase == .failed ? "Try Again" : (model.setupOnly ? "Run" : "Clone")) { model.start() }
                            .keyboardShortcut(.defaultAction).disabled(model.refusal != nil)
                    }
                }
            }
        }
        .padding(16)
        .frame(minWidth: 560, minHeight: 380)
    }

    @ViewBuilder private func command(_ r: Result<RemoteRun, Error>) -> some View {
        if case .success(let run) = r {
            VStack(alignment: .leading, spacing: 1) {
                Text(run.remoteCommand ?? "").font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                Text(run.display).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
                    .textSelection(.enabled).lineLimit(2).truncationMode(.middle)
            }
        }
    }
}
