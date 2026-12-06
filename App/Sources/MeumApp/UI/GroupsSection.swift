import MeumCore
import SwiftUI

/// Settings ▸ Groups: two commands that keep the sidebar's groups somewhere else, so they are the same on every Mac
/// and in whatever else reads them there. Only this section writes them; the control API has no key for them and an
/// import never carries them.
struct GroupsSection: View {
    @ObservedObject var model: AppSettings
    @ObservedObject var runner: GroupLinkRunner
    @State private var get = ""
    @State private var set = ""
    @State private var loaded = false

    var body: some View {
        Section {
            TextField("Read groups", text: $get, prompt: Text("a command"))
                .font(.system(.body, design: .monospaced))
            TextField("Save a change", text: $set, prompt: Text("a command"))
                .font(.system(.body, design: .monospaced))
            HStack {
                status
                Spacer()
                if model.value.groupCommands?.isOn == true {
                    Button("Read Now") { runner.kick() }
                }
                Button("Save") { save() }.disabled(!changed)
            }
            Text("With both set, a workspace whose folder belongs to a project sits in that project's group, on every Mac that uses the same commands. Moving one of its workspaces to another group, a new group, a rename or taking it out of a group is saved through the second command; its project's other workspaces follow. \"Keep Apart from Its Project's Group\" in a workspace's menu keeps one where you put it, on this Mac only. A workspace with no project stays where you put it.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Both run in your login shell from your home folder, JSON in on stdin and out on stdout, and must answer within 20 seconds. Reading asks about every workspace's folder (at launch, when folders change, every 5 minutes). A change that can't be saved stays queued and shows on its group or row as “!”; nothing is undone here, and a failed read changes nothing. The format is in Help ▸ Groups Kept Elsewhere. Empty both to turn this off; your groups stay as they are.")
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            Text("Groups")
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            get = model.value.groupCommands?.get ?? ""
            set = model.value.groupCommands?.set ?? ""
        }
    }

    private var changed: Bool {
        let c = model.value.groupCommands
        return trimmed(get) != (c?.get ?? "") || trimmed(set) != (c?.set ?? "")
    }

    private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        let g = trimmed(get), s = trimmed(set)
        model.setGroupCommands(g.isEmpty && s.isEmpty ? nil : GroupCommands(get: g, set: s))
    }

    @ViewBuilder private var status: some View {
        let c = model.value.groupCommands
        if c == nil {
            Text("Off").font(.caption).foregroundStyle(.secondary)
        } else if c?.isOn != true {
            Text("Off until both are set").font(.caption).foregroundStyle(.orange)
        } else if let p = runner.readProblem {
            Text("Last read failed: \(p)").font(.caption).foregroundStyle(.orange).lineLimit(2)
        } else if let p = runner.writeProblem ?? runner.problems.values.first {
            Text("\(runner.pending) not saved: \(p)").font(.caption).foregroundStyle(.orange).lineLimit(2)
        } else if let at = runner.lastRead {
            Text("Read \(at.formatted(date: .omitted, time: .shortened))" + (runner.pending > 0 ? ", \(runner.pending) to save" : ""))
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text("Not read yet").font(.caption).foregroundStyle(.secondary)
        }
    }
}
