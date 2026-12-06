import MeumCore
import SwiftUI

/// Settings ▸ Machines: the other machines a workspace can live on, by a name, an ssh host and the one command that
/// attaches a tab to a session there. This machine is implicit. Only this section (and a confirmed import) writes them; the control API has no key for them and never
/// shows a host.
struct MachinesSection: View {
    @ObservedObject var model: AppSettings
    /// The names of the workspaces that live on a machine (a machine in use can't be removed).
    let workspacesOn: (UUID) -> [String]
    @State private var editing: UUID?
    @State private var name = ""
    @State private var host = ""
    @State private var attach = ""
    @State private var problem: String?

    var body: some View {
        Section {
            Text("This machine").foregroundStyle(.secondary)
            ForEach(model.value.machines) { m in
                if editing == m.id {
                    editor
                } else {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m.name)
                            Text(m.host).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                            if let a = m.attach, !a.isEmpty {
                                Text("attach: " + a).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Edit") { begin(m) }
                        Button("Remove") { remove(m) }
                    }
                }
            }
            if editing == Self.new {
                editor
            } else {
                HStack {
                    Button("Add machine…") { begin(nil) }
                    Spacer()
                }
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
            Text("Another machine is reached with ssh by its host (as in `ssh <host>`, e.g. user@server-a). A workspace's \"Where it lives…\" picks one and clones its folders there; its context menu opens tabs there (New Tab on…, Attach to Session on…). meum connects only when you open such a tab or press Clone, starts nothing there by itself (no session, no agent), and never forwards its own control socket.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Attach command: how a tab joins a session you started there in screen or tmux, run as `ssh -t -- <host> <command>`. {name} is the session name you give when the tab opens, {path} the workspace's folder there (the home folder without one); both are filled in quoted. E.g. `screen -dr {name}` or `tmux attach -t {name}`.")
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            Text("Machines")
        }
    }

    private static let new = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    private var editor: some View {
        VStack(alignment: .leading) {
            TextField("Name", text: $name, prompt: Text("server-a"))
            TextField("ssh host", text: $host, prompt: Text("user@server-a"))
                .font(.system(.body, design: .monospaced))
            TextField("Attach command", text: $attach, prompt: Text("screen -dr {name}"))
                .font(.system(.body, design: .monospaced))
            HStack {
                Spacer()
                Button("Cancel") { editing = nil; problem = nil }
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func begin(_ m: Machine?) {
        editing = m?.id ?? Self.new
        name = m?.name ?? ""
        host = m?.host ?? ""
        attach = m?.attach ?? ""
        problem = nil
    }

    private func save() {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let h = host.trimmingCharacters(in: .whitespaces)
        let a = attach.trimmingCharacters(in: .whitespaces)
        if let p = Machine.nameProblem(n) ?? Machine.hostProblem(h) ?? Machine.attachProblem(a) { problem = p; return }
        var list = model.value.machines
        if list.contains(where: { $0.id != editing && ($0.name == n || $0.host == h) }) {
            problem = "Another machine already has this name or host."
            return
        }
        if let i = list.firstIndex(where: { $0.id == editing }) {
            list[i].name = n
            list[i].host = h
            list[i].attach = a.isEmpty ? nil : a
        } else {
            list.append(Machine(name: n, host: h, attach: a.isEmpty ? nil : a))
        }
        model.setMachines(list)
        editing = nil
        problem = nil
    }

    private func remove(_ m: Machine) {
        let users = workspacesOn(m.id)
        guard users.isEmpty else {
            let names = users.map { "“\($0)”" }.joined(separator: ", ")
            problem = "“\(m.name)” can't be removed while \(names) \(users.count == 1 ? "lives" : "live") there. Change that in the workspace's Where it lives… first."
            return
        }
        model.setMachines(model.value.machines.filter { $0.id != m.id })
        problem = nil
    }
}
