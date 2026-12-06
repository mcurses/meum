// A terminal tab on another machine (docs/design/architecture.md, "Places"): a login shell in a folder's path there,
// or an attach to a session the person started there themselves in a detachable shell (`screen`, `tmux`), with the
// one attach command they set for that machine in Settings ▸ Machines. meum starts and keeps nothing there: no
// session, no agent, no daemon; the tab is `ssh -t -- <host> …` in the tab's own local session, and when ssh stops
// the tab says so and waits for Return before it connects again. Opened only from meum's window.

import Foundation

public struct RemoteTab: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// A login shell in `path` (the remote home folder without one).
        case shell
        /// The machine's attach command for the session `session`.
        case attach
    }

    /// The machine (`Machine.id`); its host is read from Settings when the tab connects, never stored here.
    public var machine: UUID
    public var kind: Kind
    /// The folder's path there; nil: the home folder.
    public var path: String?
    /// The session name an attach tab fills into `{name}`.
    public var session: String?

    public init(machine: UUID, kind: Kind, path: String? = nil, session: String? = nil) {
        self.machine = machine
        self.kind = kind
        self.path = path
        self.session = session
    }

    public static let maxSessionLength = 100

    /// The refusal for a session name, nil when it is acceptable.
    public static func sessionProblem(_ s: String) -> String? {
        if s.trimmingCharacters(in: .whitespaces).isEmpty { return "The session name is empty." }
        if s.count > maxSessionLength { return "A session name is at most \(maxSessionLength) characters." }
        // the name is filled into an attach command the person wrote; quoted, but a template may put {name} inside
        // double quotes, where `$( )` would still run: only characters with no meaning to a shell pass
        if !s.unicodeScalars.allSatisfy({ sessionCharacters.contains($0) }) {
            return "A session name may hold only letters, digits and . _ - : @ /"
        }
        // the attach program would read it as an option ("screen -dr -c/x" reads /x as its config)
        if s.hasPrefix("-") { return "A session name doesn't start with “-”." }
        return nil
    }

    // no space: an attach command that single-quotes {name} would otherwise split it into words
    static let sessionCharacters = CharacterSet.letters.union(.decimalDigits).union(CharacterSet(charactersIn: "._-:@/"))

    /// A session name to offer, made from a folder or workspace name: each character a name may not hold becomes "-".
    public static func suggestedSession(_ from: String) -> String {
        let s = String(String.UnicodeScalarView(from.trimmingCharacters(in: .whitespaces).unicodeScalars
            .map { sessionCharacters.contains($0) ? $0 : "-" })).drop { $0 == "-" }
        return s.isEmpty ? "session" : String(s.prefix(maxSessionLength))
    }
}

extension RemoteCommand {
    /// Fills the placeholders in one pass, so a filled-in value that itself holds a placeholder stays as it is.
    static func fill(_ template: String, _ values: [String: String]) -> String {
        var out = "", rest = Substring(template)
        while !rest.isEmpty {
            if let (k, v) = values.first(where: { rest.hasPrefix($0.key) }) {
                out += v; rest = rest.dropFirst(k.count)
            } else {
                out.append(rest.removeFirst())
            }
        }
        return out
    }

    /// What a remote tab runs: `ssh -t -- <host>` with a login shell in the folder, or the machine's attach command
    /// with `{name}` and `{path}` filled in quoted.
    public static func tab(_ t: RemoteTab, machine: Machine, options: [String] = tabOptions) throws -> RemoteRun {
        try check(host: machine.host)
        var cmd: String?
        switch t.kind {
        case .shell:
            if let p = t.path {
                try check(path: p)
                cmd = "cd \(RemoteQuote.path(p)) && exec \"$SHELL\" -l"
            }
        case .attach:
            let template = (machine.attach ?? "").trimmingCharacters(in: .whitespaces)
            guard !template.isEmpty else {
                throw PlaceError("“\(machine.name)” has no attach command yet: set one in Settings ▸ Machines.")
            }
            if let why = Machine.attachProblem(template) { throw PlaceError(why) }
            let name = t.session ?? ""
            if let why = RemoteTab.sessionProblem(name) { throw PlaceError(why) }
            if let p = t.path { try check(path: p) }
            cmd = Self.fill(template, [Machine.namePlaceholder: RemoteQuote.word(name),
                                       Machine.pathPlaceholder: RemoteQuote.path(t.path ?? "~")])
        }
        return RemoteRun(executable: ssh, arguments: options + ["--", machine.host] + (cmd.map { [$0] } ?? []),
                         remoteCommand: cmd)
    }

    /// How an attach tab tries again by itself after its connection dropped: pauses doubling from `first` up to `cap`
    /// seconds, giving up `giveUpAfter` seconds after the drop. A connection that lasted `connectedAfter` seconds
    /// counts as having been up, so its next drop starts the count afresh.
    public struct Retry: Sendable {
        public var first = 2, cap = 60, giveUpAfter = 900, connectedAfter = 30
        public init(first: Int = 2, cap: Int = 60, giveUpAfter: Int = 900, connectedAfter: Int = 30) {
            self.first = first; self.cap = cap; self.giveUpAfter = giveUpAfter; self.connectedAfter = connectedAfter
        }
    }

    /// What ssh prints when the other machine refused the login or its identity changed: trying again can't help
    /// and must not be done unseen.
    static let refusals = "Permission denied|Host key verification failed|IDENTIFICATION HAS CHANGED|Too many authentication failures"

    /// The local `sh` script a remote tab's session runs: ssh, then, when it stops, one line saying so.
    /// - An attach tab (`retryRun` set, the same command in batch mode, which never stops at a prompt) tries again by
    ///   itself on a dropped connection, with growing pauses, until `retry.giveUpAfter`; then, or when the login was
    ///   refused, it waits for Return. It also connects by itself when its session is started again later (after a
    ///   restart of the Mac): attaching starts nothing new there.
    /// - A shell tab (`retryRun` nil) waits for Return, because a new shell is not the old one: what ran in it is gone.
    ///   It connects at once only when the person just opened it (`connectNow`).
    /// ssh exiting 0 (the remote shell ended, or the session was detached) ends the script, so the tab closes as a
    /// local tab does after `exit`. Each event is appended to `trace` (one `<UTC time> <event>` line), from which the
    /// app shows the tab's state and counts its reconnects.
    public static func tabScript(machineName: String, run: RemoteRun, retryRun: RemoteRun? = nil, connectNow: Bool,
                                 trace: String? = nil, retry: Retry = Retry()) -> String {
        let m = RemoteQuote.word(machineName)
        let auto = retryRun != nil
        return """
        m=\(m); c=\(connectNow || auto ? 1 : 0); b=\(auto && !connectNow ? 1 : 0); t=\(RemoteQuote.word(trace ?? "/dev/null"))
        d=\(retry.first); u=""; e=$(mktemp -t meum-remote) || e=/dev/null
        ev() { printf '%s %s\\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >> "$t" 2>/dev/null; }
        [ -f "$t" ] && [ "$(wc -c < "$t")" -gt 100000 ] && tail -n 500 "$t" > "$t.x" && mv "$t.x" "$t"
        while :; do
          if [ "$c" = 1 ]; then
            ev connecting; t0=$(date +%s)
            if [ "$b" = 1 ]; then \(retryRun?.display ?? "false") 2>"$e"; else \(run.display) 2>"$e"; fi
            s=$?; cat "$e" >&2
            [ "$s" = 0 ] && { ev ended; rm -f "$e"; exit 0; }
            if [ "$s" = 255 ] && grep -qE '\(refusals)' "$e"; then
              ev refused; printf '\\n[stopped on %s: it refused the login; nothing tries again by itself]\\n' "$m"
            elif [ "$s" = 255 ] && [ \(auto ? 1 : 0) = 1 ]; then
              now=$(date +%s)
              [ $((now - t0)) -ge \(retry.connectedAfter) ] && { u=""; d=\(retry.first); }
              [ -z "$u" ] && { u=$((now + \(retry.giveUpAfter))); ev dropped; }
              if [ "$now" -lt "$u" ]; then
                printf '\\n[connection to %s closed; trying again in %ss]\\n' "$m" "$d"
                ev retry "$d"; sleep "$d"; d=$((d * 2)); [ "$d" -gt \(retry.cap) ] && d=\(retry.cap); b=1; continue
              fi
              ev gave-up; printf '\\n[stopped on %s: no connection for %s minutes; gave up trying by itself]\\n' "$m" \(retry.giveUpAfter / 60)
            elif [ "$s" = 255 ]; then ev dropped; printf '\\n[stopped on %s: connection closed]\\n' "$m"
            else ev "exit $s"; printf '\\n[stopped on %s: ended with exit %s]\\n' "$m" "$s"; fi
          else
            ev waiting; printf '[not connected to %s: this tab started again after its session was gone]\\n' "$m"
          fi
          if [ \(auto ? 1 : 0) = 1 ]; then printf 'Press Return to connect to %s again, or close the tab.\\n' "$m"
          else printf 'Press Return to open a new shell on %s (the old one, and whatever ran in it, is gone), or close the tab.\\n' "$m"; fi
          read -r _ || { rm -f "$e"; exit 0; }
          c=1; b=0; u=""; d=\(retry.first)
        done
        """
    }

    /// What a remote tab's session runs when its machine can't be reached from Settings (removed, or a bad attach
    /// command): the reason, and nothing else.
    public static func tabRefusalScript(_ reason: String) -> String {
        "printf '%s\\n' \(RemoteQuote.word("Not connected: " + reason)); printf 'Close this tab.\\n'; read -r _"
    }
}

/// A remote tab's trace, written by its script (`RemoteCommand.tabScript`): one `<UTC time> <event>` line each.
public enum RemoteTrace {
    /// The last event's name ("connecting", "dropped", "retry", "gave-up", "refused", "ended", …); nil without a trace.
    public static func lastEvent(at url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > 512 ? size - 512 : 0)
        let text = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
        return events(text).last
    }

    /// The event names in a trace's text, oldest first.
    public static func events(_ text: String) -> [String] {
        text.split(separator: "\n").compactMap { $0.split(separator: " ").dropFirst().first.map(String.init) }
    }

    /// How often the tab tried again by itself, and how often it gave up.
    public static func counts(_ text: String) -> (retries: Int, gaveUp: Int) {
        let e = events(text)
        return (e.filter { $0 == "retry" }.count, e.filter { $0 == "gave-up" }.count)
    }
}
