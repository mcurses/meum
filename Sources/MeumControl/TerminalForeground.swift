// Whether a process is the one reading a terminal's keyboard: it runs, has that terminal, and its process group is the
// terminal's foreground group. The reply field pastes text with Return into a tab only when Claude Code's process
// passes this: a Claude that was killed, crashed or stopped with Ctrl-Z has left the keyboard to the shell. A killed
// Claude leaves its record behind, and its pid may come round again as another program in the same tab (ssh, a REPL):
// the process must have started before the record says its session started.
import Darwin
import Foundation

public enum TerminalForeground {
    /// What the check needs from one process.
    public struct Process: Equatable, Sendable {
        public var tty: String?
        public var processGroup: pid_t
        public var foregroundGroup: pid_t
        public var stopped: Bool
        /// Seconds since 1970 the process started.
        public var started: TimeInterval
        public init(tty: String?, processGroup: pid_t, foregroundGroup: pid_t, stopped: Bool, started: TimeInterval) {
            self.tty = tty; self.processGroup = processGroup; self.foregroundGroup = foregroundGroup; self.stopped = stopped
            self.started = started
        }
    }

    /// The process as the kernel describes it, or nil when it is gone.
    public static func process(_ pid: pid_t) -> Process? {
        guard pid > 0 else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        let dev = info.kp_eproc.e_tdev
        let tty = dev == -1 ? nil : devname(dev, S_IFCHR).map { String(cString: $0) }.flatMap { $0.isEmpty || $0 == "??" ? nil : $0 }
        return Process(tty: tty, processGroup: info.kp_eproc.e_pgid, foregroundGroup: info.kp_eproc.e_tpgid,
                       stopped: info.kp_proc.p_stat == SSTOP || info.kp_proc.p_stat == SZOMB,
                       started: TimeInterval(info.kp_proc.p_un.__p_starttime.tv_sec)
                           + TimeInterval(info.kp_proc.p_un.__p_starttime.tv_usec) / 1_000_000)
    }

    /// How much later than the record's session start the process may have started (the kernel's and the record's
    /// clocks are read at different moments); a process that took the pid after the session's Claude ended started
    /// later than that.
    static let startSlack: TimeInterval = 1

    /// `p` reads the keyboard of terminal `tty` and is the process whose session started at `sessionStarted`. A
    /// terminal meum doesn't know (nil) or a session without a start never passes.
    public static func reads(_ p: Process?, tty: String?, sessionStarted: TimeInterval?) -> Bool {
        refusal(p, tty: tty, sessionStarted: sessionStarted) == nil
    }

    /// Why `p` doesn't read terminal `tty`'s keyboard, in a few words for the log; nil when it does.
    public static func refusal(_ p: Process?, tty: String?, sessionStarted: TimeInterval?) -> String? {
        guard let tty else { return "meum doesn't know the tab's terminal" }
        guard let p else { return "the process is gone" }
        guard let sessionStarted else { return "its record has no start time" }
        guard p.started <= sessionStarted + startSlack else {
            return "the process with its pid started after the session did: another program has the pid now"
        }
        guard p.tty == tty else { return "it runs on \(p.tty ?? "no terminal"), not on the tab's \(tty)" }
        guard !p.stopped else { return "it is stopped" }
        guard p.processGroup > 0, p.foregroundGroup == p.processGroup else {
            return "its group \(p.processGroup) isn't the foreground group \(p.foregroundGroup) of \(tty)"
        }
        return nil
    }
}
