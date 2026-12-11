// The settings as the control API shows them: one flat object of keys, validated on write.
//
//   settings.get {key?}         -> {"settings": {key: value…}, "path"} or {"key", "value"}
//   settings.set {key, value}   -> {"key", "value"} (the stored, normalised value); event settings.changed {key, value}
//
// Every key, its values and ranges: `documented` below, which docs/api.md's Settings section is generated from (so the
// release check holds the key names like method names). Ranges are enforced; out-of-range numbers are an error.
import Foundation
import MeumCore

public enum SettingsJSON {
    /// Widget trust: what decides which native code loads into meum. Readable over the socket, changed only in
    /// Settings ▸ Widgets, so no program in a tab (a session, a script, a postinstall) can lower it for itself.
    /// The bundled theme names, for checking `terminalTheme` (the app sets it; nil accepts any plain name).
    nonisolated(unsafe) public static var themeNames: (() -> [String])?

    public static let socketReadOnly: Set<String> = ["widgetDeveloperMode", "widgetTeamIDs", "widgetCatalogURL",
                                                     "statusLinkSchemes", "linkOpenFolders", "linkOpenSuffixes",
                                                     "installUpdatesWhenIdle", "agentIconAsk"]

    /// The refusal a socket client gets for a read-only key.
    public static func socketRefusal(_ key: String) -> String {
        if key.hasPrefix("linkOpen") {
            return "'\(key)' can't be changed from a program: which folders and file types a meum://open link may "
                + "open is the user's decision, made only in meum's Settings ▸ Folders that links may open"
        }
        if key == "installUpdatesWhenIdle" {
            return "'installUpdatesWhenIdle' can't be changed from a program: installing updates while the user is away "
                + "is their consent, given only in meum (the update note, or Settings ▸ Updates)"
        }
        if key == "agentIconAsk" {
            return "'agentIconAsk' can't be changed from a program: whether a session may set a workspace's icon and "
                + "colour without asking is the user's choice, made only in meum's Settings"
        }
        return key == "statusLinkSchemes"
            ? "'statusLinkSchemes' can't be changed from a program: meum asks the user on the first click on a link of "
                + "a new kind, so nothing running in a tab can allow one for itself"
            : trustRefusal("'\(key)'")
    }

    /// The refusal a socket client gets for a trust change (`what`: the setting or the command it tried).
    public static func trustRefusal(_ what: String) -> String {
        "\(what) can't be changed from a program: widget trust is set only in meum's Settings ▸ Widgets, where nothing "
            + "running in a tab can do it for you (`meum widget allow` is gone too; use the Allow button there)"
    }

    /// Every key `settings.get` lists, with what it holds; docs/api.md's Settings section is generated from this.
    public static let documented: [(key: String, doc: String)] = [
        ("cardGap", "number 0…48, the gap between cards"),
        ("cornerRadius", "number 0…32, the cards' corner radius"),
        ("sidebarWidth", "number 160…480"),
        ("sidebarCollapsed", "bool, the sidebar shows as the narrow rail"),
        ("widgetHeight", "number 40…800 or `\"auto\"`, the height of the widget card under the sidebar"),
        ("widgetOrder", "[widget id], top to bottom within each group (workspace widgets above global ones)"),
        ("widgetCatalogURL", "`\"https://…\"`, the widget library's catalog.json (null restores the default); read-only here"),
        ("widgetTeamIDs", "[Team ID], Developer ID teams whose signed widgets load without a pinned hash; read-only here"),
        ("widgetDeveloperMode", "bool, load unverified widgets too; read-only here"),
        ("background", "`\"glass\"` (also `\"tint\"`), `\"vibrancy\"`, `\"liquid\"` or `\"solid\"`"),
        ("wallpaper", "bool, the pinned wallpaper under the material"),
        ("liquidStyle", "`\"regular\"` or `\"clear\"`"),
        ("agentIconAsk", "`\"set\"`, `\"suggest\"` (default) or `\"never\"`: how meum asks the Claude session in a workspace without an icon or colour to give it one. set: at session start and with every prompt, to set them now without asking, until both are set; suggest: once at session start, that it may; never: not at all; read-only here"),
        ("focusFrameSaturation", "number 0…1, the focused card's frame: 1 the workspace colour, 0 grey"),
        ("focusFrameOpacity", "number 0…1"),
        ("glassBlur", "number 0…40"),
        ("glassTint", "number 0…1"),
        ("solidColor", "`\"#rrggbb\"`"),
        ("fontFamily", "string or null"),
        ("fontSize", "number 6…48"),
        ("terminalTheme", "string or null, a bundled Ghostty theme's name"),
        ("ghosttyConfigPath", "string or null, an extra Ghostty config file loaded after meum's own"),
        ("linkEditor", "string or null, the bundle id of the app ⌘-clicked files open in (null: each file's default app)"),
        ("gapsCatchClicks", "bool, clicks in the gaps between cards stay in meum"),
        ("reattachSessions", "bool, reattach running terminal sessions at launch"),
        ("resumeClaude", "bool, resume Claude Code sessions after a reboot"),
        ("shortcuts", "{action id: `\"cmd+shift+r\"` or null}, every action's combination in effect (null: none); setting it takes an object of the actions to change. One action alone: the key `shortcut.<action id>`, set to a combination, `\"none\"` (no shortcut) or null (the default)"),
        ("checkUpdates", "bool, the daily release check"),
        ("installUpdatesWhenIdle", "bool, a release the daily check found installs while the person is away instead of asking; read-only here"),
        ("showStartHint", "bool, the one-line hint at the bottom of the window, until closed"),
        ("statusLinkSchemes", "[scheme], link schemes besides http(s) a status entry's click opens without asking; added when the user says yes in meum; read-only here"),
        ("linkOpenFolders", "[absolute folder], folders a `meum://open?path=…` link may open files from (default none); read-only here, changed in Settings ▸ Folders that links may open"),
        ("linkOpenSuffixes", "[suffix], the suffixes such a link may open, lowercase without dot (default md, txt, pdf); read-only here like linkOpenFolders"),
        ("sidebarShowBranch", "bool, a sidebar row shows the git branch"),
        ("sidebarShowDirectory", "bool, … the directory"),
        ("sidebarShowStatus", "bool, … status entries"),
        ("sidebarShowPorts", "bool, … listening ports"),
        ("sidebarShowAgentDots", "bool, … the agents' dots"),
        ("sidebarShowShortcuts", "bool, … the ⌘1…9 shortcut"),
        ("sidebarShowPin", "bool, … the pin on pinned workspaces"),
        ("sidebarShowIcons", "bool, … the workspace's icon before its name (the rail always shows it)"),
    ]

    public static let keys: [String] = documented.map(\.key)

    /// Keys still answered for one release after they went away, so a reader can move on: what they read now.
    /// None now: `sidebarShowMetadata`, `boardOpenFolders` and `boardOpenSuffixes` were answered in 0.5.7 only.
    public static let retired: [(key: String, doc: String)] = []

    /// The sidebar row's show/hide switches.
    public static let sidebarShowKeys: [String] = keys.filter { $0.hasPrefix("sidebarShow") }

    static let ranges: [String: ClosedRange<Double>] = [
        "cardGap": 0...48, "cornerRadius": 0...32, "sidebarWidth": 160...480, "widgetHeight": 40...800,
        "glassBlur": 0...40, "glassTint": 0...1, "focusFrameSaturation": 0...1, "focusFrameOpacity": 0...1, "fontSize": 6...48,
    ]

    static func num(_ d: Double) -> JSON { d == d.rounded() && abs(d) < 1e9 ? .int(Int(d)) : .double(d) }
    static func str(_ s: String?) -> JSON { s.map { .string($0) } ?? .null }

    public static func value(_ s: Settings, _ key: String) -> JSON? {
        switch key {
        case "cardGap": return num(s.cardGap)
        case "cornerRadius": return num(s.cornerRadius)
        case "sidebarWidth": return num(s.sidebarWidth)
        case "sidebarCollapsed": return .bool(s.sidebarCollapsed)
        case "widgetHeight": return s.widgetHeightAuto ? "auto" : num(s.widgetHeight)
        case "widgetOrder": return .array(s.widgetOrder.map { .string($0) })
        case "widgetCatalogURL": return .string(s.widgetCatalogURL)
        case "widgetTeamIDs": return .array(s.widgetTeamIDs.map { .string($0) })
        case "widgetDeveloperMode": return .bool(s.widgetDeveloperMode)
        case "background": return .string(s.background.rawValue)
        case "wallpaper": return .bool(s.wallpaper)
        case "focusFrameSaturation": return num(s.focusFrameSaturation)
        case "focusFrameOpacity": return num(s.focusFrameOpacity)
        case "liquidStyle": return .string(s.liquidStyle.rawValue)
        case "agentIconAsk": return .string(s.agentIconAsk.rawValue)
        case "glassBlur": return num(s.glassBlur)
        case "glassTint": return num(s.glassTint)
        case "solidColor": return .string(s.solidColor)
        case "fontFamily": return str(s.fontFamily)
        case "fontSize": return num(s.fontSize)
        case "terminalTheme": return str(s.terminalTheme)
        case "ghosttyConfigPath": return str(s.ghosttyConfigPath)
        case "linkEditor": return str(s.linkEditor)
        case "gapsCatchClicks": return .bool(s.gapsCatchClicks)
        case "reattachSessions": return .bool(s.reattachSessions)
        case "resumeClaude": return .bool(s.resumeClaude)
        case "checkUpdates": return .bool(s.checkUpdates)
        case "installUpdatesWhenIdle": return .bool(s.installUpdatesWhenIdle)
        case "showStartHint": return .bool(s.showStartHint)
        case "sidebarShowBranch": return .bool(s.sidebarShowBranch)
        case "sidebarShowDirectory": return .bool(s.sidebarShowDirectory)
        case "sidebarShowStatus": return .bool(s.sidebarShowStatus)
        case "sidebarShowPorts": return .bool(s.sidebarShowPorts)
        case "sidebarShowAgentDots": return .bool(s.sidebarShowAgentDots)
        case "sidebarShowShortcuts": return .bool(s.sidebarShowShortcuts)
        case "sidebarShowPin": return .bool(s.sidebarShowPin)
        case "sidebarShowIcons": return .bool(s.sidebarShowIcons)
        case "statusLinkSchemes": return .array(s.statusLinkSchemes.map { .string($0) })
        case "linkOpenFolders": return .array(s.linkOpenFolders.map { .string($0) })
        case "linkOpenSuffixes": return .array(s.linkOpenSuffixes.map { .string($0) })
        case "shortcuts":
            return .object(Dictionary(uniqueKeysWithValues: Shortcuts.actions.map { a in
                (a.id, Shortcuts.combo(a.id, in: s).map { .string($0.text) } ?? .null)
            }))
        default:
            if key.hasPrefix("shortcut."), Shortcuts.ids.contains(String(key.dropFirst(9))) {
                return Shortcuts.combo(String(key.dropFirst(9)), in: s).map { .string($0.text) } ?? .null
            }
            return nil
        }
    }

    public static func object(_ s: Settings) -> JSON {
        .object(Dictionary(uniqueKeysWithValues: (keys + retired.map(\.key)).map { ($0, value(s, $0)!) }))
    }

    /// Applies one key. Throws `invalid_params` for an unknown key or a bad value.
    public static func set(_ s: inout Settings, key: String, value v: JSON) throws {
        func number() throws -> Double {
            guard let d = v.doubleValue ?? v.stringValue.flatMap(Double.init), d.isFinite else {
                throw ControlError.invalidParams("'\(key)' needs a number")
            }
            if let r = ranges[key], !r.contains(d) {
                throw ControlError.invalidParams("'\(key)' must be within \(num(r.lowerBound).compactString)…\(num(r.upperBound).compactString)")
            }
            return d
        }
        func bool() throws -> Bool {
            if let b = v.boolValue { return b }
            if let t = v.stringValue?.lowercased(), ["true", "false", "on", "off", "1", "0", "yes", "no"].contains(t) {
                return ["true", "on", "1", "yes"].contains(t)
            }
            throw ControlError.invalidParams("'\(key)' needs true or false")
        }
        func optionalString() throws -> String? {
            if v.isNull { return nil }
            guard let t = v.stringValue else { throw ControlError.invalidParams("'\(key)' needs a string or null") }
            let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        switch key {
        case "cardGap": s.cardGap = try number()
        case "cornerRadius": s.cornerRadius = try number()
        case "sidebarWidth": s.sidebarWidth = try number()
        case "widgetHeight":
            if v.stringValue?.lowercased() == "auto" { s.widgetHeightAuto = true } else {
                s.widgetHeight = try number()
                s.widgetHeightAuto = false
            }
        case "widgetOrder":
            let items = v.arrayValue ?? v.stringValue.map { $0.split(whereSeparator: { $0 == "," || $0 == " " }).map { JSON.string(String($0)) } }
            guard let items, items.allSatisfy({ $0.stringValue != nil }) else {
                throw ControlError.invalidParams("'widgetOrder' needs a list of widget ids")
            }
            s.widgetOrder = items.compactMap(\.stringValue).filter { !$0.isEmpty }
        case "widgetCatalogURL":
            if v.isNull { s.widgetCatalogURL = Settings.defaultWidgetCatalogURL; break }
            guard let u = v.stringValue, let url = URL(string: u), ["https", "file"].contains(url.scheme ?? "") else {
                throw ControlError.invalidParams("'widgetCatalogURL' must be an https:// (or file://) URL")
            }
            s.widgetCatalogURL = u
        case "widgetTeamIDs":
            let items = v.arrayValue ?? v.stringValue.map { $0.split(whereSeparator: { $0 == "," || $0 == " " }).map { JSON.string(String($0)) } }
            let ids = items?.compactMap(\.stringValue).map { $0.uppercased() } ?? []
            guard items != nil, ids.allSatisfy({ $0.count == 10 && $0.allSatisfy { $0.isLetter || $0.isNumber } }) else {
                throw ControlError.invalidParams("'widgetTeamIDs' needs a list of 10-character Team IDs")
            }
            s.widgetTeamIDs = ids
        case "widgetDeveloperMode": s.widgetDeveloperMode = try bool()
        case "background":
            let raw = v.stringValue?.lowercased() == "tint" ? "glass" : v.stringValue?.lowercased()
            guard let b = raw.flatMap({ Settings.Background(rawValue: $0) }) else {
                throw ControlError.invalidParams("'background' must be one of glass (tint), vibrancy, liquid, solid")
            }
            s.background = b
        case "wallpaper": s.wallpaper = try bool()
        case "focusFrameSaturation": s.focusFrameSaturation = try number()
        case "focusFrameOpacity": s.focusFrameOpacity = try number()
        case "liquidStyle":
            guard let st = v.stringValue.flatMap({ Settings.LiquidStyle(rawValue: $0.lowercased()) }) else {
                throw ControlError.invalidParams("'liquidStyle' must be regular or clear")
            }
            s.liquidStyle = st
        case "agentIconAsk":
            guard let a = v.stringValue.flatMap({ Settings.AgentIconAsk(rawValue: $0.lowercased()) }) else {
                throw ControlError.invalidParams("'agentIconAsk' must be set, suggest or never")
            }
            s.agentIconAsk = a
        case "glassBlur": s.glassBlur = try number()
        case "glassTint": s.glassTint = try number()
        case "solidColor":
            var h = (v.stringValue ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            if !h.hasPrefix("#") { h = "#" + h }
            guard h.count == 7, UInt32(h.dropFirst(), radix: 16) != nil else {
                throw ControlError.invalidParams("'solidColor' must be #rrggbb")
            }
            s.solidColor = h
        case "fontFamily": s.fontFamily = try optionalString().map(Settings.configSafe)
        case "terminalTheme":
            let name = try optionalString()
            if let name, !name.isEmpty {
                guard Settings.isThemeName(name), themeNames?().contains(name) ?? true else {
                    throw ControlError.invalidParams("'terminalTheme' must be the name of a bundled theme (Settings ▸ Terminal lists them)")
                }
            }
            s.terminalTheme = name
        case "fontSize": s.fontSize = try number()
        case "ghosttyConfigPath": s.ghosttyConfigPath = try optionalString().map { ($0 as NSString).expandingTildeInPath }
        case "linkEditor":
            let id = try optionalString().flatMap { $0.isEmpty ? nil : $0 }
            if let id, !id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) {
                throw ControlError.invalidParams("'linkEditor' must be an app's bundle id (com.example.Editor) or null")
            }
            if let id, TerminalLinks.terminalApps.contains(id) {
                throw ControlError.invalidParams("'linkEditor' must be an editor; a terminal app would run the files it opens")
            }
            s.linkEditor = id
        case "gapsCatchClicks": s.gapsCatchClicks = try bool()
        case "sidebarCollapsed": s.sidebarCollapsed = try bool()
        case "reattachSessions": s.reattachSessions = try bool()
        case "resumeClaude": s.resumeClaude = try bool()
        case "checkUpdates": s.checkUpdates = try bool()
        case "installUpdatesWhenIdle": s.installUpdatesWhenIdle = try bool()
        case "showStartHint": s.showStartHint = try bool()
        case "sidebarShowBranch": s.sidebarShowBranch = try bool()
        case "sidebarShowDirectory": s.sidebarShowDirectory = try bool()
        case "sidebarShowStatus": s.sidebarShowStatus = try bool()
        case "sidebarShowPorts": s.sidebarShowPorts = try bool()
        case "sidebarShowAgentDots": s.sidebarShowAgentDots = try bool()
        case "sidebarShowShortcuts": s.sidebarShowShortcuts = try bool()
        case "sidebarShowPin": s.sidebarShowPin = try bool()
        case "sidebarShowIcons": s.sidebarShowIcons = try bool()
        case "statusLinkSchemes":
            let items = v.isNull ? [] : v.arrayValue?.compactMap(\.stringValue).map { $0.lowercased() }
            guard let items, items.allSatisfy({ StatusLink.isScheme($0) && !StatusLink.alwaysOpen.contains($0) && StatusLink.mayRemember($0) }) else {
                throw ControlError.invalidParams("'statusLinkSchemes' needs a list of URL schemes other than http(s), file, shortcuts and x-apple.systempreferences (those are asked about every time)")
            }
            s.statusLinkSchemes = Array(NSOrderedSet(array: items)).compactMap { $0 as? String }
        case "linkOpenFolders":
            // reached by the Settings window only (the socket refuses the key before this)
            guard let items = v.isNull ? [] : v.arrayValue?.compactMap(\.stringValue),
                  items.allSatisfy({ $0.hasPrefix("/") }) else {
                throw ControlError.invalidParams("'linkOpenFolders' needs a list of absolute folder paths")
            }
            s.linkOpenFolders = Array(NSOrderedSet(array: items)).compactMap { $0 as? String }
        case "linkOpenSuffixes":
            guard let items = v.isNull ? [] : v.arrayValue?.compactMap(\.stringValue) else {
                throw ControlError.invalidParams("'linkOpenSuffixes' needs a list of suffixes")
            }
            s.linkOpenSuffixes = LinkOpen.normalizedSuffixes(items.joined(separator: " "))
        case "shortcuts":
            guard let o = v.objectValue else { throw ControlError.invalidParams("'shortcuts' needs an object {actionID: combination}") }
            for (id, c) in o { try setShortcut(&s, id: id, value: c) }
        default:
            if key.hasPrefix("shortcut.") {
                try setShortcut(&s, id: String(key.dropFirst(9)), value: v)
                return
            }
            throw ControlError.invalidParams("unknown setting '\(key)'; known: \(keys.joined(separator: ", "))")
        }
    }

    /// One action's shortcut: a combination, "none"/"" (no shortcut) or null/"default" (the default).
    static func setShortcut(_ s: inout Settings, id: String, value v: JSON) throws {
        guard let action = Shortcuts.action(id) else {
            throw ControlError.invalidParams("unknown shortcut action '\(id)'; known: \(Shortcuts.actions.map(\.id).joined(separator: ", "))")
        }
        let text = v.isNull ? "default" : (v.stringValue ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        switch text {
        case "default":
            s.shortcuts[id] = nil
        case "", "none":
            s.shortcuts[id] = action.defaultCombo == nil ? nil : ""
        default:
            guard let combo = KeyCombo(text) else {
                throw ControlError.invalidParams("'\(text)' is not a key combination; write it like cmd+shift+r")
            }
            guard combo.isUsable else {
                throw ControlError.invalidParams("'\(text)' needs cmd, ctrl or opt (a plain key would be typed into the terminal)")
            }
            s.shortcuts[id] = combo == action.defaultCombo ? nil : combo.text
        }
    }
}
