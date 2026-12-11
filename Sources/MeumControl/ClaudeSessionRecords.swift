// Claude Code keeps one record per running session in `<configDir>/sessions/<pid>.json` (pid, sessionId, name,
// status, kind, …). meum reads the name, to show which session a tab holds, and the status (working, idle, waiting
// for the person), which corrects the tab's state when a hook was missed. The file is Claude Code's internal: every
// field is optional, nothing in it reaches a shell or names a path meum opens, and a record is found by the session
// id meum already knows.
import Foundation

/// What meum takes from one session record.
public struct ClaudeSessionRecord: Equatable, Sendable {
    public enum Status: String, Sendable { case busy, idle, waiting }
    public var sessionID: String
    public var name: String?
    /// nil: absent or a value meum doesn't know (e.g. `shell`).
    public var status: Status?
    /// What a waiting session waits for, as Claude Code words it ("permission prompt"); one line, at most 80 chars.
    public var waitingFor: String?
    /// Seconds since 1970 the status was written.
    public var statusUpdatedAt: TimeInterval?
    /// The session's process: the record's `pid`, kept only for an interactive session (`kind`) whose record's file is
    /// named after it.
    public var pid: pid_t?
    /// The record's `kind` ("interactive"), one line; only for the log.
    public var kind: String?
    /// Seconds since 1970 the session started in its process (`startedAt`; later than the process's own start after
    /// a /clear or a resume, never earlier). Ties the record's pid to the process that wrote it.
    public var startedAt: TimeInterval?

    public init(sessionID: String, name: String? = nil, status: Status? = nil, waitingFor: String? = nil,
                statusUpdatedAt: TimeInterval? = nil, pid: pid_t? = nil, startedAt: TimeInterval? = nil) {
        self.sessionID = sessionID
        self.name = name
        self.status = status
        self.waitingFor = waitingFor
        self.statusUpdatedAt = statusUpdatedAt
        self.pid = pid
        self.startedAt = startedAt
    }

    /// nil when the object has no session id.
    public init?(_ obj: [String: Any]) {
        guard let sid = obj["sessionId"] as? String, !sid.isEmpty else { return nil }
        sessionID = sid
        name = Self.line(obj["name"], max: 120)
        status = (obj["status"] as? String).flatMap(Status.init(rawValue:))
        waitingFor = status == .waiting ? Self.line(obj["waitingFor"], max: 80) : nil
        let ms = (obj["statusUpdatedAt"] as? NSNumber)?.doubleValue ?? (obj["updatedAt"] as? NSNumber)?.doubleValue
        statusUpdatedAt = ms.flatMap { $0 > 0 ? $0 / 1000 : nil }
        kind = Self.line(obj["kind"], max: 40)
        startedAt = (obj["startedAt"] as? NSNumber).flatMap { CFGetTypeID($0) != CFBooleanGetTypeID() && $0.doubleValue > 0 ? $0.doubleValue / 1000 : nil }
        pid = obj["kind"] as? String != "interactive" ? nil : (obj["pid"] as? NSNumber).flatMap { n in
            CFGetTypeID(n) != CFBooleanGetTypeID() && n.doubleValue == Double(n.int32Value) && n.int32Value > 0 ? n.int32Value : nil
        }
    }

    private static func line(_ v: Any?, max: Int) -> String? {
        guard let s = v as? String else { return nil }
        let l = s.split(whereSeparator: \.isNewline).first.map(String.init)?
            .filter { !$0.isASCII || ($0.asciiValue! >= 0x20 && $0.asciiValue! != 0x7f) }
            .trimmingCharacters(in: .whitespaces) ?? ""
        return l.isEmpty ? nil : String(l.prefix(max))
    }
}

public enum ClaudeSessionRecords {
    /// `<configDir>/sessions`; nil or "" means the default `~/.claude`.
    static func folder(configDir: String?, home: String) -> String {
        let dir = configDir.flatMap { $0.isEmpty ? nil : $0 } ?? (home as NSString).appendingPathComponent(".claude")
        return (dir as NSString).appendingPathComponent("sessions")
    }

    /// Every readable record in one config dir, by session id (a record's file is a few hundred bytes; the matching
    /// `.key` files and anything large are skipped).
    public static func all(configDir: String?, home: String = NSHomeDirectory()) -> [String: ClaudeSessionRecord] {
        read(configDir: configDir, home: home, needle: nil)
    }

    /// The record of session `sessionID`, or nil.
    public static func record(sessionID: String, configDir: String?, home: String = NSHomeDirectory()) -> ClaudeSessionRecord? {
        guard !sessionID.isEmpty else { return nil }
        return read(configDir: configDir, home: home, needle: sessionID)[sessionID]
    }

    /// The name Claude Code gives the session `sessionID` (e.g. `app-05`), or nil when no record for it exists or the
    /// record has no name.
    public static func name(sessionID: String, configDir: String?, home: String = NSHomeDirectory()) -> String? {
        record(sessionID: sessionID, configDir: configDir, home: home)?.name
    }

    private static func read(configDir: String?, home: String, needle: String?) -> [String: ClaudeSessionRecord] {
        let sessions = folder(configDir: configDir, home: home)
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: sessions) else { return [:] }
        let bytes = needle.map { Data($0.utf8) }
        var out: [String: ClaudeSessionRecord] = [:]
        for f in files where f.hasSuffix(".json") {
            let path = (sessions as NSString).appendingPathComponent(f)
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let size = attrs[.size] as? Int, size < 64 * 1024,
                  let data = FileManager.default.contents(atPath: path) else { continue }
            if let bytes, data.range(of: bytes) == nil { continue }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  var r = ClaudeSessionRecord(obj) else { continue }
            if let p = r.pid, (f as NSString).deletingPathExtension != String(p) { r.pid = nil }
            if let needle, r.sessionID != needle { continue }
            // two records for one session (a stale file left behind): the newer status wins
            if let o = out[r.sessionID], (o.statusUpdatedAt ?? 0) >= (r.statusUpdatedAt ?? 0) { continue }
            out[r.sessionID] = r
        }
        return out
    }
}
