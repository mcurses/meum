// User settings: `settings.json` in the state dir. Every field has a default, and a file with missing or
// unknown keys still loads, so settings can be added without a version bump. The key/value view the control
// API uses (`settings.get` / `settings.set`) is MeumControl's `SettingsJSON`.

import Foundation

public struct Settings: Codable, Equatable, Sendable {
    /// The cards' material. Every material but `solid` can sit over the pinned wallpaper (`wallpaper`).
    public enum Background: String, Codable, Sendable, CaseIterable {
        /// A dark tint (`glassTint`) and nothing else: over the pinned wallpaper this is the "wallpaper glass" look.
        case glass
        /// The system's frosted vibrancy material.
        case vibrancy
        /// macOS 26 Liquid Glass (`NSGlassEffectView`); vibrancy on older systems.
        case liquid
        /// One solid colour (`solidColor`).
        case solid
    }

    public enum LiquidStyle: String, Codable, Sendable, CaseIterable {
        /// Frosted: what is behind is blurred enough for text in front of it.
        case regular
        /// Clear: lets more through, with stronger refraction.
        case clear
    }

    /// How meum asks the Claude session in a workspace without an icon or colour to give it one.
    public enum AgentIconAsk: String, Codable, Sendable, CaseIterable {
        /// Asked at session start and with every prompt, to set them now without asking, until both are set.
        case set
        /// Told once, at session start, that it may set them.
        case suggest
        /// Not told.
        case never
    }

    /// Points between cards and around the edges.
    public var cardGap: Double = 12
    public var cornerRadius: Double = 12
    public var sidebarWidth: Double = 240
    /// The sidebar is collapsed to a narrow rail: workspace icons, and the widgets' collapsed looks.
    public var sidebarCollapsed: Bool = false
    /// What a sidebar row shows besides the workspace name (Settings ▸ Sidebar).
    public var sidebarShowBranch: Bool = true   // git branch of the focused tab's folder
    public var sidebarShowDirectory: Bool = false   // the focused tab's folder
    public var sidebarShowStatus: Bool = true   // `status.set` entries
    public var sidebarShowPorts: Bool = true   // ports the tabs' processes listen on (dev servers)
    public var sidebarShowAgentDots: Bool = true   // one dot per Claude session
    public var sidebarShowShortcuts: Bool = true   // the ⌘1…⌘9 hints
    public var sidebarShowPin: Bool = true   // the pin on pinned workspaces
    public var sidebarShowIcons: Bool = false   // the workspace's icon before its name (the rail always shows it)
    /// Link schemes (besides http and https) a status entry's click may open without asking: each added when the
    /// user said yes to its first link (`StatusLink`). Changed only in meum, never over the socket.
    public var statusLinkSchemes: [String] = []
    /// Folders a `meum://open?path=…` link from another app may open files from (in their default app), and the
    /// suffixes it may open. The user's trust decision: set only in Settings, never over the socket.
    /// (Named boardOpen… until 0.5.6; settings saved under the old names are read, see `init(from:)`.)
    public var linkOpenFolders: [String] = []
    public var linkOpenSuffixes: [String] = ["md", "txt", "pdf"]
    /// Height of the widget card under the sidebar, unless `widgetHeightAuto`.
    public var widgetHeight: Double = 150
    /// The widget card takes the hosted widget's own height (150 when it has none).
    public var widgetHeightAuto: Bool = true
    /// Widget ids, top to bottom, for the stacked cards under the sidebar. Workspace widgets always sit above
    /// global ones; this orders them within each group. Widgets not listed follow, by folder name.
    public var widgetOrder: [String] = []
    /// Where the widget library's catalog comes from.
    public var widgetCatalogURL: String = Settings.defaultWidgetCatalogURL
    public static let defaultWidgetCatalogURL = "https://raw.githubusercontent.com/mcurses/meum-widgets/main/catalog.json"
    /// Widgets signed (Developer ID) by these teams load without a pinned hash. Default: the publisher's team.
    public var widgetTeamIDs: [String] = ["XHXWK3RG86"]
    /// Load any widget, verified or not (for people building widgets).
    public var widgetDeveloperMode: Bool = false
    public var background: Background = .glass
    /// The desktop picture, blurred and pinned to the screen, under the cards' material: the material then shows a
    /// calm, still picture instead of whatever is behind meum. Ignored by `solid`.
    public var wallpaper: Bool = true
    /// The Liquid Glass variant.
    public var liquidStyle: LiquidStyle = .regular
    /// Default suggest: a new user's agents learn they may set icon and colour, and act without asking only once the
    /// user has chosen that.
    public var agentIconAsk: AgentIconAsk = .suggest
    /// The focused card's frame: how much of the workspace colour it keeps (1 full colour, 0 grey) and how strong
    /// it is (its opacity).
    public var focusFrameSaturation: Double = 1
    public var focusFrameOpacity: Double = 0.8
    /// Gaussian blur of the wallpaper glass, in points.
    public var glassBlur: Double = 4
    /// Opacity of the dark tint over the wallpaper glass, 0…1.
    public var glassTint: Double = 0.35
    /// `#rrggbb` for the solid background.
    public var solidColor: String = "#16181d"
    /// Terminal font family; nil uses Ghostty's default.
    public var fontFamily: String?
    public var fontSize: Double = 13
    /// A Ghostty colour theme by name (one of the themes bundled with meum); nil keeps meum's own colours.
    public var terminalTheme: String?

    /// A value that goes into a Ghostty config line (a font family, a theme name) without its control characters
    /// and quotes, so it can never end that line and start another one.
    public static func configSafe(_ value: String) -> String {
        String(String.UnicodeScalarView(value.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && $0 != "\"" && $0 != "\u{2028}" && $0 != "\u{2029}"
        }))
    }

    /// Whether `name` can be a bundled theme's name: no path (Ghostty loads a theme given as a path as a config
    /// file), nothing `configSafe` would change.
    public static func isThemeName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\\") && configSafe(name) == name
    }
    /// The app a ⌘-clicked file opens in (a bundle id); nil: the file's default app, and a text editor for a
    /// script or a file without one. An editor with a line URL scheme (VS Code, Cursor, Zed…) or Xcode opens
    /// at the line of `file.swift:42`.
    public var linkEditor: String?
    /// An extra Ghostty config file loaded after meum's own (and after `<state dir>/ghostty.conf`).
    public var ghosttyConfigPath: String?
    /// Clicks in the gaps between cards stay in meum instead of reaching the app behind.
    public var gapsCatchClicks: Bool = false
    /// On launch, reattach the tabs' zmx sessions that are still running. Off: those sessions are ended and
    /// every tab starts a fresh shell.
    public var reattachSessions: Bool = true
    /// After a reboot (session gone), resume the tab's Claude Code session from its snapshot.
    public var resumeClaude: Bool = true
    /// Look for a new meum release at launch and once a day (release builds only).
    public var checkUpdates: Bool = true
    /// A new release the daily check found installs by itself once the person has been away from the Mac for a while
    /// (no keyboard or mouse input), instead of asking; a note says so afterwards. Off (the default): it asks; the
    /// update dialog's "Install, and from now on while I'm away" installs and turns this on.
    public var installUpdatesWhenIdle: Bool = false
    /// The one-line hint at the bottom of the window (gestures, terminals survive quitting, Settings, Help), until
    /// it is closed.
    public var showStartHint: Bool = true
    /// The first-launch setup sheet was shown (answered or not); it never comes back by itself. Not a control API
    /// key: only meum's own sheet sets it.
    public var setupOffered: Bool = false
    /// Keyboard shortcut overrides: action id (`Shortcuts.actions`) -> "cmd+shift+r", or "" for none.
    public var shortcuts: [String: String] = [:]
    /// Other machines a workspace can live on (Settings ▸ Machines). Not a control API key: set only in meum's
    /// window, and the hosts are never shown over the socket (`Places.swift`).
    public var machines: [Machine] = []
    /// The commands that keep sidebar groups somewhere else (Settings ▸ Groups; `GroupLink.swift`). Not a control
    /// API key: set only in meum's window, never by an import.
    public var groupCommands: GroupCommands?

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? nil ?? def }
        cardGap = v(.cardGap, d.cardGap)
        cornerRadius = v(.cornerRadius, d.cornerRadius)
        sidebarWidth = v(.sidebarWidth, d.sidebarWidth)
        sidebarCollapsed = v(.sidebarCollapsed, d.sidebarCollapsed)
        sidebarShowBranch = v(.sidebarShowBranch, d.sidebarShowBranch)
        sidebarShowDirectory = v(.sidebarShowDirectory, d.sidebarShowDirectory)
        sidebarShowStatus = v(.sidebarShowStatus, d.sidebarShowStatus)
        sidebarShowPorts = v(.sidebarShowPorts, d.sidebarShowPorts)
        sidebarShowAgentDots = v(.sidebarShowAgentDots, d.sidebarShowAgentDots)
        sidebarShowShortcuts = v(.sidebarShowShortcuts, d.sidebarShowShortcuts)
        sidebarShowPin = v(.sidebarShowPin, d.sidebarShowPin)
        sidebarShowIcons = v(.sidebarShowIcons, d.sidebarShowIcons)
        statusLinkSchemes = v(.statusLinkSchemes, d.statusLinkSchemes)
        // renamed in 0.5.7 (boardOpen… -> linkOpen…): a settings file of an older meum keeps its folders
        let legacy = try? decoder.container(keyedBy: LegacyKey.self)
        func old<T: Decodable>(_ name: String) -> T? { (try? legacy?.decodeIfPresent(T.self, forKey: LegacyKey(name))) ?? nil }
        linkOpenFolders = (try? c.decodeIfPresent([String].self, forKey: .linkOpenFolders)) ?? nil
            ?? old("boardOpenFolders") ?? d.linkOpenFolders
        linkOpenSuffixes = (try? c.decodeIfPresent([String].self, forKey: .linkOpenSuffixes)) ?? nil
            ?? old("boardOpenSuffixes") ?? d.linkOpenSuffixes
        widgetHeight = v(.widgetHeight, d.widgetHeight)
        widgetHeightAuto = v(.widgetHeightAuto, d.widgetHeightAuto)
        widgetOrder = v(.widgetOrder, d.widgetOrder)
        widgetCatalogURL = v(.widgetCatalogURL, d.widgetCatalogURL)
        widgetTeamIDs = v(.widgetTeamIDs, d.widgetTeamIDs)
        widgetDeveloperMode = v(.widgetDeveloperMode, d.widgetDeveloperMode)
        background = v(.background, d.background)
        // settings from before the switch existed: the pinned wallpaper was part of "glass" only
        wallpaper = (try? c.decodeIfPresent(Bool.self, forKey: .wallpaper)) ?? nil ?? (background == .glass)
        liquidStyle = v(.liquidStyle, d.liquidStyle)
        agentIconAsk = v(.agentIconAsk, d.agentIconAsk)
        focusFrameSaturation = v(.focusFrameSaturation, d.focusFrameSaturation)
        focusFrameOpacity = v(.focusFrameOpacity, d.focusFrameOpacity)
        glassBlur = v(.glassBlur, d.glassBlur)
        glassTint = v(.glassTint, d.glassTint)
        solidColor = v(.solidColor, d.solidColor)
        fontFamily = (try? c.decodeIfPresent(String.self, forKey: .fontFamily)) ?? nil
        fontSize = v(.fontSize, d.fontSize)
        terminalTheme = (try? c.decodeIfPresent(String.self, forKey: .terminalTheme)) ?? nil
        ghosttyConfigPath = (try? c.decodeIfPresent(String.self, forKey: .ghosttyConfigPath)) ?? nil
        linkEditor = (try? c.decodeIfPresent(String.self, forKey: .linkEditor)) ?? nil
        gapsCatchClicks = v(.gapsCatchClicks, d.gapsCatchClicks)
        reattachSessions = v(.reattachSessions, d.reattachSessions)
        resumeClaude = v(.resumeClaude, d.resumeClaude)
        shortcuts = v(.shortcuts, d.shortcuts)
        checkUpdates = v(.checkUpdates, d.checkUpdates)
        installUpdatesWhenIdle = v(.installUpdatesWhenIdle, d.installUpdatesWhenIdle)
        showStartHint = v(.showStartHint, d.showStartHint)
        setupOffered = v(.setupOffered, d.setupOffered)
        machines = v(.machines, d.machines)
        groupCommands = (try? c.decodeIfPresent(GroupCommands.self, forKey: .groupCommands)) ?? nil
    }
}

/// A settings file key that is no longer a property (read once, when migrating).
private struct LegacyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

extension StatePaths {
    public var settings: URL { directory.appendingPathComponent("settings.json") }
}

/// Reads and writes `settings.json` atomically (mode 0600).
public struct SettingsStore: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }
    public init(paths: StatePaths) { self.url = paths.settings }

    /// Defaults when there is no file; throws on a file that is not JSON.
    public func load() throws -> Settings {
        guard FileManager.default.fileExists(atPath: url.path) else { return Settings() }
        return try JSONDecoder().decode(Settings.self, from: Data(contentsOf: url))
    }

    public func save(_ s: Settings) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(s).write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
