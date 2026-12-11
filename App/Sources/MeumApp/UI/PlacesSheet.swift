import AppKit
import MeumControl
import MeumCore
import SwiftUI

/// The workspace's "Where it lives…" sheet, its Export… and Import… (docs/design/architecture.md, "Places"). These
/// are the only places that change a workspace's folders, setup commands and where it lives: the person's own acts in
/// meum's window, never the control API's.
@MainActor
final class PlacesController: NSObject {
    let store: WorkspaceStore
    let settings: AppSettings
    /// The window the sheets attach to.
    var window: () -> NSWindow?
    /// Opens Settings at a section ("machines").
    var openSettings: ((String) -> Void)?
    private var sheet: NSWindow?

    init(store: WorkspaceStore, settings: AppSettings, window: @escaping () -> NSWindow?) {
        self.store = store
        self.settings = settings
        self.window = window
    }

    // MARK: Where it lives

    func showPlaces(_ id: UUID) {
        guard sheet == nil, let ws = store.state.workspace(id) else { return }
        let model = PlacesModel(workspace: ws, state: store.state, machines: settings.value.machines)
        // a clone or setup that succeeded is recorded at once (in every workspace listing the folder), Save or not
        model.onRecord = { [weak self] folder, machine, path, setupRan in
            self?.store.mutate(.cosmetic) { s in
                if let path { s.recordClone(folder: folder, machine: machine, path: path) }
                if setupRan { s.recordSetup(folder: folder, machine: machine) }
            }
        }
        let view = PlacesView(model: model, cancel: { [weak self] in self?.close() },
                              save: { [weak self, weak model] in
                                  guard let self, let model else { return }
                                  if self.save(model) { self.close() }
                              },
                              openMachines: { [weak self] in self?.close(); self?.openSettings?("machines") })
        present(view)
    }

    private func save(_ m: PlacesModel) -> Bool {
        var failure: Error?
        let machines = settings.value.machines
        store.mutate(.cosmetic) { s in
            do {
                try s.setPlaces(m.workspaceID, folders: m.folders, livesOn: m.place, ownWorkingCopy: m.ownWorkingCopy,
                                machines: machines)
            } catch { failure = error }
        }
        m.error = failure.map { "\($0)" }
        return failure == nil
    }

    // MARK: Export and import

    func export(_ id: UUID) {
        guard let ws = store.state.workspace(id) else { return }
        let p = NSSavePanel()
        p.nameFieldStringValue = "\(ws.name).meum-workspace.json"
        p.allowedContentTypes = [.json]
        p.message = "The workspace's name, colour, icon, folders (git remote, setup command) and where it lives. No paths, tabs or layout."
        guard p.runModal() == .OK, let url = p.url else { return }
        do {
            try WorkspaceExport.make([ws], machines: settings.value.machines).data().write(to: url, options: [.atomic])
        } catch {
            alert("The workspace could not be exported", "\(error)")
        }
    }

    func importWorkspaces() {
        guard sheet == nil else { return }
        let p = NSOpenPanel()
        p.allowedContentTypes = [.json]
        p.allowsMultipleSelection = false
        p.message = "Choose a meum workspace file. Nothing is added until you confirm."
        guard p.runModal() == .OK, let url = p.url else { return }
        let plan: ImportPlan
        do {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            guard size <= WorkspaceExport.maxBytes else { throw PlaceError("The file is larger than a workspace file can be.") }
            let file = try WorkspaceExport.parse(Data(contentsOf: url))
            plan = ImportPlan(file, into: store.state, machines: settings.value.machines, defaultCwd: NSHomeDirectory())
        } catch {
            alert("This file can't be imported", "\(error)")
            return
        }
        let view = ImportView(plan: plan, file: url.lastPathComponent, cancel: { [weak self] in self?.close() },
                              add: { [weak self] in self?.add(plan); self?.close() })
        present(view)
    }

    private func add(_ plan: ImportPlan) {
        if !plan.newMachines.isEmpty { settings.setMachines(settings.value.machines + plan.newMachines) }
        store.mutate { $0.addImported(plan) }
    }

    // MARK: sheet plumbing

    private func present<V: View>(_ view: V) {
        guard let parent = window() else { return }
        NSApp.activate(ignoringOtherApps: true)
        let w = NSWindow(contentViewController: NSHostingController(rootView: view))
        w.styleMask = [.titled, .resizable]
        sheet = w
        parent.beginSheet(w)
    }

    private func close() {
        guard let s = sheet else { return }
        s.sheetParent?.endSheet(s)
        sheet = nil
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        if let w = window() { a.beginSheetModal(for: w) } else { a.runModal() }
    }

    var isShown: Bool { sheet != nil }
}

/// The sheet's draft: nothing is stored until Save.
@MainActor
final class PlacesModel: ObservableObject {
    enum Where: String, CaseIterable { case thisMachine, anotherMachine, both }

    let workspaceID: UUID
    let workspaceName: String
    let machines: [Machine]
    /// What the other workspaces already know about folders (same identity, same record).
    private let state: AppState
    @Published var folders: [ProjectFolder]
    @Published var whereTo: Where { didSet { if !workingCopyTouched { ownWorkingCopyDraft = whereTo != .thisMachine } } }
    @Published var machine: UUID?
    @Published private var ownWorkingCopyDraft: Bool
    private var workingCopyTouched = false
    @Published var newRemote = ""
    @Published var error: String?
    /// The open "Clone on <machine>" sheet.
    @Published var clone: CloneModel?
    /// Stores a clone's path (nil: none new) and that setup ran, for a folder id on a machine.
    var onRecord: ((String, UUID, String?, Bool) -> Void)?

    init(workspace ws: Workspace, state: AppState, machines: [Machine]) {
        workspaceID = ws.id
        workspaceName = ws.name
        self.machines = machines
        self.state = state
        folders = ws.folderList
        switch ws.place {
        case .thisMachine: whereTo = .thisMachine
        case .anotherMachine: whereTo = .anotherMachine
        case .both: whereTo = .both
        }
        machine = ws.place.machine.flatMap { m in machines.contains { $0.id == m } ? m : nil } ?? machines.first?.id
        ownWorkingCopyDraft = ws.usesOwnWorkingCopy
    }

    var ownWorkingCopy: Bool {
        get { ownWorkingCopyDraft }
        set { workingCopyTouched = true; ownWorkingCopyDraft = newValue }
    }

    var place: WorkspacePlace {
        switch (whereTo, machine) {
        case (.anotherMachine, let m?): return .anotherMachine(m)
        case (.both, let m?): return .both(m)
        default: return .thisMachine
        }
    }

    /// Why the current choice can't be saved, in a sentence.
    var refusal: String? {
        if whereTo != .thisMachine && machine == nil { return "Add another machine in Settings ▸ Machines first." }
        return Workspace.placeRefusal(folders: folders, place: place)
    }

    var otherMachine: Machine? {
        guard whereTo != .thisMachine, let m = machine else { return nil }
        return machines.first { $0.id == m }
    }

    /// Opens "Clone on <machine>" for a folder (or "Run setup" when it is cloned there and setup hasn't run) and runs
    /// it at once, at the default path, unless its setup command was imported and hasn't run yet: then nothing runs
    /// until the person presses Clone there.
    func openClone(_ i: Int) {
        guard let f = folders[safe: i], f.remote != nil, let m = otherMachine else { return }
        let id = f.id
        clone = CloneModel(folder: f, machine: m) { [weak self] path, setupRan in
            guard let self else { return }
            for j in self.folders.indices where self.folders[j].id == id {
                if let path { self.folders[j].recordClone(on: m.id, path: path) }
                if setupRan { self.folders[j].recordSetup(on: m.id) }
            }
            self.onRecord?(id, m.id, path, setupRan)
        }
        // only an imported command not yet run waits for the press; the person's own open is the go otherwise
        if clone?.waitsForPress == false { clone?.start() }
    }

    func addLocal() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.message = "Choose a folder this workspace works in"
        guard p.runModal() == .OK, let url = p.url else { return }
        add(.local(path: url.path, remote: GitRemote.origin(at: url.path)))
    }

    func addRemote() {
        let r = newRemote.trimmingCharacters(in: .whitespaces)
        guard !r.isEmpty else { return }
        if let why = ProjectFolder.remoteProblem(r) { error = why; return }
        add(.remoteOnly(r))
        newRemote = ""
    }

    private func add(_ f: ProjectFolder) {
        guard !folders.contains(where: { $0.id == f.id }) else { error = "“\(f.name)” is already in the list."; return }
        error = nil
        folders.append(state.knownFolder(f.id, except: workspaceID).map { $0.merging(localPathOf: f) } ?? f)
    }

    func move(_ i: Int, by d: Int) {
        let j = i + d
        guard folders.indices.contains(i), folders.indices.contains(j) else { return }
        folders.swapAt(i, j)
    }

    func remove(_ i: Int) { if folders.indices.contains(i) { folders.remove(at: i) } }

    func setupBinding(_ i: Int) -> Binding<String> {
        Binding(get: { [weak self] in self?.folders[safe: i]?.setup ?? "" },
                set: { [weak self] v in
                    guard let self, self.folders.indices.contains(i) else { return }
                    // stored as typed; Save trims it and refuses more than one line
                    self.folders[i].setup = v.isEmpty ? nil : v
                    self.folders[i].setupImported = nil   // what stands there now, the person typed or kept
                    do { _ = try ProjectFolder.normalizedSetup(v); self.error = nil } catch { self.error = "\(error)" }
                })
    }

    /// "cloned" when the folder is on this machine at its path.
    func thisMachineStatus(_ f: ProjectFolder) -> String {
        var dir: ObjCBool = false
        guard let p = f.localPath, FileManager.default.fileExists(atPath: p, isDirectory: &dir), dir.boolValue else {
            return "not cloned"
        }
        return "cloned"
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

struct PlacesView: View {
    @ObservedObject var model: PlacesModel
    let cancel: () -> Void
    let save: () -> Void
    let openMachines: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Where “\(model.workspaceName)” lives").font(.headline).padding([.horizontal, .top], 16)
            Form {
                Section {
                    if model.folders.isEmpty {
                        Text("No folders yet.").foregroundStyle(.secondary)
                    }
                    ForEach(Array(model.folders.enumerated()), id: \.element.id) { i, f in
                        folderRow(i, f)
                    }
                    HStack {
                        Button("Add Folder…") { model.addLocal() }
                        TextField("", text: $model.newRemote, prompt: Text("or a git remote URL"))
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { model.addRemote() }
                        Button("Add") { model.addRemote() }.disabled(model.newRemote.isEmpty)
                    }
                } header: {
                    Text("Folders")
                } footer: {
                    Text("The first folder is the workspace's home: new tabs open there. A folder with a git remote is the same folder in every workspace that lists it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Lives on") {
                    Picker("", selection: $model.whereTo) {
                        Text("This machine").tag(PlacesModel.Where.thisMachine)
                        Text("Another machine").tag(PlacesModel.Where.anotherMachine)
                        Text("Both").tag(PlacesModel.Where.both)
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    .disabled(model.machines.isEmpty && model.whereTo == .thisMachine)
                    if model.machines.isEmpty {
                        HStack {
                            Text("No other machines yet.").font(.caption).foregroundStyle(.secondary)
                            Button("Settings ▸ Machines…") { openMachines() }.controlSize(.small)
                        }
                    } else if model.whereTo != .thisMachine {
                        Picker("Machine", selection: $model.machine) {
                            ForEach(model.machines) { Text($0.name).tag(Optional($0.id)) }
                        }
                    }
                    if let why = model.refusal {
                        Text(why).font(.caption).foregroundStyle(.red)
                    }
                }
                Section {
                    Toggle("Own working copy per session", isOn: Binding(get: { model.ownWorkingCopy },
                                                                          set: { model.ownWorkingCopy = $0 }))
                    Text("Each session works in its own checkout of the folders, so sessions don't step on each other. The cost: a second install where the project needs one. Stored only for now; nothing acts on it yet.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let e = model.error {
                    Text(e).font(.caption).foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(model.refusal != nil)
            }
            .padding([.horizontal, .bottom], 16)
        }
        .frame(minWidth: 540, minHeight: 460)
        .sheet(item: $model.clone) { c in CloneView(model: c, close: { c.closed(); model.clone = nil }) }
    }

    @ViewBuilder private func otherMachineStatus(_ i: Int, _ f: ProjectFolder, _ m: Machine) -> some View {
        if let p = f.path(on: m.id) {
            Text("\(m.name): cloned at \(p)" + (f.setup == nil ? "" : f.setupRan(on: m.id) ? ", setup ran" : ", setup not run"))
                .lineLimit(1).truncationMode(.middle)
            if f.setup != nil, !f.setupRan(on: m.id) {
                Button("Run Setup on \(m.name)…") { model.openClone(i) }.controlSize(.small)
            }
        } else if f.remote != nil {
            Text("\(m.name): not cloned")
            Button("Clone on \(m.name)…") { model.openClone(i) }.controlSize(.small)
        }
    }

    private func folderRow(_ i: Int, _ f: ProjectFolder) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(f.name).fontWeight(i == 0 ? .semibold : .regular)
                if i == 0 { Text("home").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button { model.move(i, by: -1) } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(.borderless).disabled(i == 0)
                Button { model.move(i, by: 1) } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.borderless).disabled(i == model.folders.count - 1)
                Button { model.remove(i) } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).help("Remove from this workspace")
            }
            Text(f.remote ?? "no git remote: stays on this machine")
                .font(.caption).foregroundStyle(f.remote == nil ? .orange : .secondary)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            HStack(spacing: 12) {
                Text("This machine: \(model.thisMachineStatus(f))")
                if let m = model.otherMachine { otherMachineStatus(i, f, m) }
            }
            .font(.caption).foregroundStyle(.secondary)
            TextField("", text: model.setupBinding(i), prompt: Text("Setup command, run once after cloning on another machine (optional)"))
                .textFieldStyle(.roundedBorder).font(.system(.caption, design: .monospaced))
        }
        .padding(.vertical, 2)
    }
}

/// The import confirmation: what the file would add, its machine hosts and setup commands, and that nothing runs.
struct ImportView: View {
    let plan: ImportPlan
    let file: String
    let cancel: () -> Void
    let add: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    ForEach(plan.workspaces) { ws in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ws.name)
                            if ws.folderList.isEmpty {
                                Text("no folders").font(.caption).foregroundStyle(.secondary)
                            }
                            ForEach(ws.folderList) { f in
                                // the remote is what a clone on another machine fetches: shown in full
                                Text("\(f.name): \(f.remote ?? "no git remote")")
                                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                    }
                } header: {
                    Text("“\(file)” adds \(plan.workspaces.count == 1 ? "1 workspace" : "\(plan.workspaces.count) workspaces")")
                }
                if !plan.hosts.isEmpty {
                    Section("Machines it names") {
                        ForEach(plan.hosts, id: \.machine) { h in
                            HStack {
                                Text(h.name)
                                Spacer()
                                Text(h.host).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                                Text(h.known ? "already yours" : "added to Settings ▸ Machines")
                                    .font(.caption).foregroundStyle(h.known ? Color.secondary : Color.orange)
                            }
                        }
                    }
                }
                if !plan.setups.isEmpty {
                    Section("Setup commands it carries") {
                        ForEach(Array(plan.setups.enumerated()), id: \.offset) { _, s in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(s.workspace) ▸ \(s.folder)\(s.ignored ? " (you have this folder: yours is kept)" : "")")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(s.command).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                            }
                        }
                    }
                }
                Section {
                    ForEach(plan.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
                    Text("Nothing in this file runs. meum adds the workspaces and the machines above only when you press Add; a setup command is stored, not run.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Add", action: add).keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 16)
        }
        .frame(minWidth: 540, minHeight: 360)
    }
}
