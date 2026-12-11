import AppKit
import MeumControl
import MeumCore
import QuartzCore

/// Owns the container window and keeps it in step with the store: one card view per card of the selected
/// workspace, one libghostty surface per tab of that workspace (hidden workspaces have none), animated
/// relayout, keyboard focus, the sidebar and the user actions behind the menu keys.
@MainActor
final class WorkspaceController: NSObject, SidebarHost {
    let store: WorkspaceStore
    let sessions: ZmxSessions
    var agents: AgentStateSource
    /// Tabs running claude that meum hears nothing from (AppControl.refreshSilentAgents); a hollow dot marks them.
    var silentAgentTabs: Set<UUID> = [] { didSet { if silentAgentTabs != oldValue { refreshChrome() } } }
    let paths: StatePaths
    let window: ContainerWindow
    /// "Where it lives…", Export… and Import… (set by the app delegate, which holds the settings).
    var places: PlacesController?
    let root = RootView()
    let sidebarCard = SidebarCardView(frame: NSRect(x: 0, y: 0, width: 240, height: 600))
    /// The widget cards under the sidebar, top to bottom (`WidgetManager` owns them).
    private(set) var widgetCards: [WidgetSlotCardView] = []
    /// The built-in Tips widget: first in the widget stack while `showStartHint` is on.
    let tipsCard = WidgetSlotCardView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
    /// Widgets other programs offered (`widget.offer`): first under the sidebar while there is one.
    let offerCard = WidgetSlotCardView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
    let offerView = OfferView(frame: .zero)
    /// What meum did by itself and tells the person (`NoteView`): first under the sidebar while there is one.
    let noteCard = WidgetSlotCardView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
    let noteView = NoteView(frame: .zero)
    private(set) var cardViews: [UUID: TerminalCardView] = [:]
    private(set) var shownWorkspaceID: UUID?
    /// Workspace id -> the card zoomed to fill the workspace's whole area (⇧⌘↩), its other cards hidden. In memory
    /// only; the zoom ends when the focus moves to another card or the card is gone.
    private var zoomedCards: [UUID: UUID] = [:]
    private let emptyHint = NSTextField(labelWithString: "")
    private let fixedFrame: CGRect?
    /// The screen's visible frame when the window last matched it: a window still that size follows screen changes.
    private var lastVisibleFrame: CGRect = .zero
    private var lastLaidOutSize: CGSize = .zero

    static let animationDuration: CFTimeInterval = 0.2
    /// The smallest a card gets when a split is resized with the mouse.
    static let minCardSize: CGFloat = 140

    /// The live settings (layout values are read from here; `applySettings` reacts to changes).
    var settings = Settings()
    var gap: CGFloat { CGFloat(settings.cardGap) }
    /// The sidebar's width as laid out: the narrow rail while collapsed.
    var sidebarWidth: CGFloat { settings.sidebarCollapsed ? Self.railWidth : CGFloat(settings.sidebarWidth) }
    /// The collapsed sidebar's width: workspace icons, and the widgets' collapsed looks.
    static let railWidth: CGFloat = 60
    /// Changes a setting through the live settings (saved, applied, published). Set by the control layer.
    var setSetting: ((String, JSON) -> Void)?

    /// Collapses or expands the sidebar (menu, shortcut, API). Goes through the settings, so it is saved.
    func setSidebarCollapsed(_ collapsed: Bool) {
        if collapsed { sidebarCard.sidebar.endEditing(commit: true) }
        setSetting?("sidebarCollapsed", .bool(collapsed))
    }
    /// A widget card's height; nil when the widget hid it (`setPreferredHeight(0)`).
    func widgetHeight(_ card: WidgetSlotCardView) -> CGFloat? {
        if card.requestedHeight() == 0 { return nil }
        if card === tipsCard || card === offerCard || card === noteCard { return card.requestedHeight() }
        return settings.widgetHeightAuto ? (card.preferredHeight ?? 150) : CGFloat(settings.widgetHeight)
    }

    /// Shows the offered widgets (none hides the card).
    func showOffers(_ items: [OfferView.Item]) {
        guard items != offerView.items else { return }
        offerView.show(items)
        reconcile(animate: true)
    }

    /// Shows meum's notes (none hides the card).
    func showNotes(_ notes: [NoteView.Note]) {
        guard notes != noteView.notes else { return }
        noteView.show(notes)
        reconcile(animate: true)
    }

    /// Replaces the widget cards (after a widget reload or reorder).
    func setWidgetCards(_ installed: [WidgetSlotCardView]) {
        let cards = [noteCard, offerCard, tipsCard] + installed
        for v in widgetCards where !cards.contains(where: { $0 === v }) {
            v.removeFromSuperview()
            currentFrames[ObjectIdentifier(v)] = nil
        }
        for v in cards where v.superview == nil {
            v.glass.reloadWallpaper()
            root.addSubview(v, positioned: .above, relativeTo: sidebarCard)
        }
        widgetCards = cards
    }

    /// Split ratios while a divider is dragged: layout uses them, the store gets the final one on mouse-up.
    var liveRatios: [UUID: Double] = [:]
    var dividerViews: [UUID: DividerView] = [:]
    /// The tab being dragged out of a strip, with its drop feedback.
    var tabDrag: TabDrag?
    let dropOverlay = DropOverlayView()

    /// Tells the control layer a status entry was clicked (it publishes `status.clicked`).
    var onStatusClicked: ((UUID, String, StatusEntry) -> Void)?
    /// Tells the control layer a tab's Claude session was started again with `--resume` (tab, session id).
    var onResumed: ((UUID, String) -> Void)?
    /// Opens a link (a status entry's, a terminal's). A debug instance records it instead (`openedURLs`), so tests
    /// open nothing.
    var openURL: (URL) -> Void = { InstalledAppOpen.open($0) }
    private var widgetClickMonitor: Any?
    private var modifierMonitor: Any?
    /// The widget host, told when the selected workspace changes.
    weak var widgets: WidgetManager?
    /// Called after every reconcile (the debug interface uses it to log).
    var afterReconcile: (() -> Void)?
    /// Per-workspace data outside the model (git branch, status entries), written by the control layer.
    var workspaceExtras: [UUID: WorkspaceExtras] = [:] { didSet { if workspaceExtras != oldValue { refreshChrome() } } }
    /// Prepended to PATH in every new tab (the bundle's bin/ with `meum` and `meum-hook`).
    var tabBinDir: String?

    init(store: WorkspaceStore, sessions: ZmxSessions, agents: AgentStateSource, paths: StatePaths,
         frame: CGRect?) {
        self.store = store
        self.sessions = sessions
        self.agents = agents
        self.paths = paths
        self.fixedFrame = frame
        let screen = NSScreen.main ?? NSScreen.screens[0]
        window = ContainerWindow(frame: frame ?? screen.visibleFrame)
        super.init()
        sessions.remoteScript = { [weak self] tab in
            MainActor.assumeIsolated { self?.remoteScript(for: tab) }
                ?? RemoteCommand.tabRefusalScript("meum is closing.")
        }
        Wallpaper.shared.load(for: screen)
        // the sidebar and widget cards exist before the wallpaper is loaded
        sidebarCard.glass.reloadWallpaper()
        root.frame = NSRect(origin: .zero, size: window.frame.size)
        root.wantsLayer = true
        root.catchClicks = settings.gapsCatchClicks
        window.contentView = root
        root.addSubview(sidebarCard)
        sidebarCard.sidebar.host = self
        emptyHint.stringValue = "No tabs. ⌘T opens one."
        emptyHint.textColor = NSColor(white: 1, alpha: 0.6)
        emptyHint.font = .systemFont(ofSize: 14, weight: .medium)
        emptyHint.isHidden = true
        root.addSubview(emptyHint)
        let hint = StartHintView(frame: .zero)
        hint.onClose = { [weak self] in self?.setSetting?("showStartHint", .bool(false)) }
        tipsCard.host(hint)
        tipsCard.requestedHeight = { [weak self, weak hint] in
            guard let self, let hint, self.settings.showStartHint, !self.settings.sidebarCollapsed else { return 0 }
            return hint.height(forWidth: self.sidebarWidth)
        }
        tipsCard.glass.reloadWallpaper()
        root.addSubview(tipsCard, positioned: .above, relativeTo: sidebarCard)
        offerCard.host(offerView)
        offerCard.requestedHeight = { [weak self] in
            guard let self, !self.settings.sidebarCollapsed else { return 0 }
            return self.offerView.height(forWidth: self.sidebarWidth)
        }
        offerCard.glass.reloadWallpaper()
        root.addSubview(offerCard, positioned: .above, relativeTo: sidebarCard)
        noteCard.host(noteView)
        noteCard.requestedHeight = { [weak self] in
            guard let self, !self.settings.sidebarCollapsed else { return 0 }
            return self.noteView.height(forWidth: self.sidebarWidth)
        }
        noteCard.glass.reloadWallpaper()
        root.addSubview(noteCard, positioned: .above, relativeTo: sidebarCard)
        widgetCards = [noteCard, offerCard, tipsCard]
        dropOverlay.frame = root.bounds
        dropOverlay.autoresizingMask = [.width, .height]
        root.addSubview(dropOverlay)

        store.onChange = { [weak self] change in
            switch change {
            case .structure(let animate): self?.reconcile(animate: animate)
            case .cosmetic: self?.refreshChrome()
            }
            self?.switcher.modelChanged()
            self?.groupLink.modelChanged()
        }
        agents.onChange = { [weak self] in self?.refreshChrome() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenChanged() }
        }
        // a window manager (Rectangle, macOS tiling) may move or resize the window: the cards follow
        lastVisibleFrame = window.screen?.visibleFrame ?? screen.visibleFrame
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowResized() }
        }
        nc.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reanchorGlass() }
        }
        nc.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.lastVisibleFrame = self.window.screen?.visibleFrame ?? self.lastVisibleFrame
                self.reloadWallpaper()
                self.reanchorGlass()
            }
        }
    }

    /// A test instance started with `--background`: its window goes behind the others and takes no focus.
    var background = false
    /// Workspace ▸ Go to Workspace… (⌘P).
    private(set) lazy var switcher = SwitcherController(controller: self)
    private(set) lazy var replies = RepliesController(controller: self)
    /// Sidebar groups kept through the group commands (Settings ▸ Groups).
    private(set) lazy var groupLink = GroupLinkRunner(store: store) { [weak self] in self?.settings.groupCommands }

    /// The shortcut of an action as the menu shows it ("⌘3"), nil when it has none.
    func shortcutDisplay(_ id: String) -> String? { Shortcuts.combo(id, in: settings)?.display }

    func start() {
        watchWidgetClicks()
        watchModifierKeys()
        if store.state.workspaces.isEmpty {
            store.mutate(.structure(animate: false)) { $0.addWorkspace(.make(name: "Workspace 1", cwd: NSHomeDirectory())) }
        }
        if background { window.orderBack(nil) } else { window.makeKeyAndOrderFront(nil) }
        reconcile(animate: false)
        groupLink.onProblemsChanged = { [weak self] in self?.refreshChrome() }
        groupLink.start()
        // the shown workspace's tabs have started theirs; the rest follow once launch has settled
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated { self?.resumeHiddenAgents() }
        }
    }

    private var wallpaperWork: DispatchWorkItem?

    /// Applies settings live: geometry (gap, sidebar, widget), card look (radius, background), click-through.
    func applySettings(_ new: Settings, old: Settings?) {
        settings = new
        if let old, old.groupCommands != new.groupCommands { groupLink.commandsChanged() }
        if old?.showStartHint != new.showStartHint, old != nil { reconcile(animate: true) }
        root.catchClicks = new.gapsCatchClicks
        var a = CardAppearance.current
        a.radius = CGFloat(new.cornerRadius)
        a.background = new.background
        a.wallpaper = new.wallpaper
        a.liquidStyle = new.liquidStyle
        a.frameSaturation = CGFloat(new.focusFrameSaturation)
        a.frameOpacity = CGFloat(new.focusFrameOpacity)
        a.tint = CGFloat(new.glassTint)
        a.solid = SidebarView.nsColor(hex: new.solidColor) ?? a.solid
        let looks = a != CardAppearance.current || old == nil
        CardAppearance.current = a
        if looks { for v in allCardHosts { v.applyAppearance() } }
        if let old, old.glassBlur != new.glassBlur {
            // re-blurring the wallpaper takes a moment: once the slider rests
            wallpaperWork?.cancel()
            let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.reloadWallpaper() } }
            wallpaperWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: w)
        } else if old == nil {
            Wallpaper.shared.blur = CGFloat(new.glassBlur)
        }
        sidebarCard.sidebar.collapsed = new.sidebarCollapsed
        sidebarCard.sidebar.display = SidebarDisplay(new)
        guard let old else { return }   // the first call comes before start(), which lays out
        if old.sidebarCollapsed != new.sidebarCollapsed {
            // widgets learn about the rail first, so a card's new preferred height is in the same animation
            widgets?.hostStateChanged()
            reconcile(animate: true)
            return
        }
        if old.cardGap == new.cardGap, old.sidebarWidth == new.sidebarWidth,
           old.widgetHeight == new.widgetHeight, old.widgetHeightAuto == new.widgetHeightAuto,
           old.widgetOrder == new.widgetOrder { return }
        reconcile(animate: false)
    }

    var allCardHosts: [CardHostView] { [sidebarCard] + widgetCards + Array(cardViews.values) }

    private func reloadWallpaper() {
        Wallpaper.shared.blur = CGFloat(settings.glassBlur)
        Wallpaper.shared.load(for: window.screen ?? NSScreen.main ?? NSScreen.screens[0])
        for v in allCardHosts { v.glass.reloadWallpaper() }
    }

    /// The display setup changed (a display added or removed, the Dock or menu bar resized). A window that filled
    /// its screen keeps filling it; one a window manager placed stays where it is, pulled back onto a screen if
    /// its screen is gone.
    private func screenChanged() {
        guard fixedFrame == nil, let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        if window.frame == lastVisibleFrame {
            window.setFrame(visible, display: true)
        } else if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(window.frame) }) {
            window.setFrame(visible, display: true)
        }
        lastVisibleFrame = visible
        root.frame = NSRect(origin: .zero, size: window.frame.size)
        Wallpaper.shared.load(for: screen)
        for v in allCardHosts { v.glass.reloadWallpaper() }
        reconcile(animate: false)
    }

    /// The window got a new size (from a window manager): lay the cards out in it and give the terminals their size.
    private func windowResized() {
        guard root.bounds.size != lastLaidOutSize else { reanchorGlass(); return }
        lastLaidOutSize = root.bounds.size
        reconcile(animate: false)
        for c in cardViews.values { c.commitSurfaceSizes() }
    }

    /// The window moved: every card's glass shows the wallpaper behind its new place on screen.
    func reanchorGlass() {
        for v in allCardHosts where !v.isHidden { v.glass.screenRect = screenRect(for: v.frame) }
    }

    // MARK: - Reconcile

    var selectedWorkspace: Workspace? { store.state.selectedWorkspace }

    /// Brings views and surfaces in line with the model.
    func reconcile(animate: Bool) {
        watchRemoteTabs()
        var animate = animate
        let ws = selectedWorkspace
        if ws?.id != shownWorkspaceID {
            parkCards()
            shownWorkspaceID = ws?.id
            animate = false
            // a workspace shown before comes back with its own card views: surfaces still attached, nothing replays
            if let id = ws?.id, let parked = parkedCards.removeValue(forKey: id) {
                cardViews = parked
                for v in parked.values { root.addSubview(v, positioned: .below, relativeTo: emptyHint) }
            }
        }
        prunePark()
        zoomedCards = zoomedCards.filter { store.state.workspace($0.key).flatMap { zoomedCard(in: $0) } != nil }
        let targets = targetFrames(for: ws)
        var newCards: Set<UUID> = []
        var liveSessions: Set<String>?

        if let ws {
            let wanted = Set(ws.cards.map(\.id))
            // A tab that moved to another card keeps its surface: detach it into a pool and re-add it below.
            // The libghostty surface and its zmx client survive the move; nothing restarts.
            let wantedTabs = Set(ws.allTabs.map(\.id))
            var pool: [UUID: SurfaceView] = [:]
            for (id, v) in cardViews {
                let keep = Set(ws.card(id)?.tabs.map(\.id) ?? [])
                for tab in Array(v.surfaces.keys) where !keep.contains(tab) {
                    guard let s = v.remove(tab: tab) else { continue }
                    if wantedTabs.contains(tab), ws.allTabs.first(where: { $0.id == tab })?.asleep == nil { pool[tab] = s } else { s.destroySurface() }
                }
            }
            // widget tabs: detach views from cards that no longer hold the tab; drop instances of closed tabs
            for v in cardViews.values {
                let keep = Set(ws.card(v.cardID)?.tabs.map(\.id) ?? [])
                for tab in Array(v.widgetViews.keys) where !keep.contains(tab) {
                    v.removeWidget(tab: tab)
                }
            }
            for (id, v) in cardViews where !wanted.contains(id) {
                v.removeFromSuperview()
                cardViews[id] = nil
                currentFrames[ObjectIdentifier(v)] = nil
            }
            for card in ws.cards {
                let v: TerminalCardView
                if let existing = cardViews[card.id] {
                    v = existing
                } else {
                    v = makeCardView(card.id)
                    cardViews[card.id] = v
                    root.addSubview(v, positioned: .below, relativeTo: emptyHint)
                    // new cards start at their final frame (so surfaces attach at their real size) and fade in
                    if let t = targets[.card(card.id)] { place(v, t) }
                    newCards.insert(card.id)
                }
                let tabIDs = Set(card.tabs.filter { $0.asleep == nil }.map(\.id))
                for tab in Array(v.surfaces.keys) where !tabIDs.contains(tab) { v.remove(tab: tab)?.destroySurface() }
                for tab in card.tabs where tab.isWidget && v.widgetView(for: tab.id) == nil {
                    guard let w = widgets else { continue }
                    v.addWidget(w.tileView(tab: tab.id, widget: tab.widget!), for: tab.id)
                }
                for tab in card.tabs where !tab.isWidget && tab.asleep == nil && v.surface(for: tab.id) == nil {
                    if let moved = pool.removeValue(forKey: tab.id) {
                        v.add(moved, for: tab.id)
                        continue
                    }
                    if liveSessions == nil { liveSessions = sessions.list() }
                    v.add(makeSurface(tab: tab, workspace: ws, live: liveSessions!), for: tab.id)
                }
                syncSummaries(v, card: card)
                v.select(card.selectedTabID)
            }
            for s in pool.values { s.destroySurface() }
        }
        // widget instances of closed tabs (in any workspace) go
        widgets?.releaseTiles(notIn: Set(store.state.workspaces.flatMap { $0.allTabs.filter(\.isWidget).map(\.id) }))
        refreshChrome()
        emptyHint.isHidden = !(ws?.cards.isEmpty ?? true)
        if !emptyHint.isHidden, let area = targets[.area] {
            emptyHint.sizeToFit()
            emptyHint.frame.origin = NSPoint(x: area.midX - emptyHint.frame.width / 2, y: area.midY - 10)
        }
        applyLayout(targets, animate: animate, fadeIn: newCards)
        focusTerminal()
        afterReconcile?()
    }

    /// Card views of hidden workspaces, by workspace. Their terminals stay attached to their zmx sessions (only
    /// occluded, so Ghostty doesn't draw them): switching back reattaches nothing and replays nothing, and the
    /// terminal keeps its own screen, scrollback and selection.
    private var parkedCards: [UUID: [UUID: TerminalCardView]] = [:]

    /// Takes the shown workspace's card views out of the window and keeps them for its next showing.
    private func parkCards() {
        for v in cardViews.values {
            for s in v.surfaces.values { s.setVisible(false) }
            v.removeFromSuperview()
            currentFrames[ObjectIdentifier(v)] = nil
        }
        if let id = shownWorkspaceID, store.state.workspace(id) != nil, !cardViews.isEmpty {
            parkedCards[id] = cardViews
        } else {
            for v in cardViews.values { destroy(v) }
        }
        cardViews = [:]
    }

    /// Drops what the model no longer has from the parked views: closed workspaces, removed cards, tabs that
    /// closed or moved (a moved tab gets a fresh surface where it is now, so the old one must let go of its session).
    private func prunePark() {
        let state = store.state
        for (wsID, views) in parkedCards {
            guard let w = state.workspace(wsID) else {
                for v in views.values { destroy(v) }
                parkedCards[wsID] = nil
                continue
            }
            var kept = views
            for (cardID, v) in views {
                guard let card = w.card(cardID) else {
                    destroy(v)
                    kept[cardID] = nil
                    continue
                }
                let tabs = Set(card.tabs.map(\.id))
                for tab in Array(v.surfaces.keys) where !tabs.contains(tab) { v.remove(tab: tab)?.destroySurface() }
                for tab in Array(v.widgetViews.keys) where !tabs.contains(tab) { v.removeWidget(tab: tab) }
            }
            parkedCards[wsID] = kept.isEmpty ? nil : kept
        }
    }

    private func destroy(_ v: TerminalCardView) {
        for tab in Array(v.widgetViews.keys) { v.removeWidget(tab: tab) }
        for tab in Array(v.surfaces.keys) { v.remove(tab: tab)?.destroySurface() }
        v.removeFromSuperview()
        currentFrames[ObjectIdentifier(v)] = nil
    }

    /// Takes every widget tab's view out of its card and drops the widget instances (workspace hidden, or the
    /// widgets reload); the next reconcile makes new ones for the shown workspace.
    func dropWidgetTiles() {
        for v in cardViews.values + parkedCards.values.flatMap(\.values) {
            for tab in Array(v.widgetViews.keys) { v.removeWidget(tab: tab) }
        }
        widgets?.releaseAllTiles()
    }

    private func makeCardView(_ id: UUID) -> TerminalCardView {
        let v = TerminalCardView(cardID: id)
        v.applyAppearance()
        v.strip.onDragBegan = { [weak self] tab, p in self?.tabDragBegan(tab, from: id, at: p) }
        v.strip.onDragMoved = { [weak self] p in self?.tabDragMoved(p) }
        v.strip.onDragEnded = { [weak self] p in self?.tabDragEnded(p) }
        // a one-tab card has no strip: its grab handle drags that tab the same way
        v.grabHandle.onDragBegan = { [weak self] tab, p in self?.tabDragBegan(tab, from: id, at: p) }
        v.grabHandle.onDragMoved = { [weak self] p in self?.tabDragMoved(p) }
        v.grabHandle.onDragEnded = { [weak self] p in self?.tabDragEnded(p) }
        v.strip.onSelect = { [weak self] tab in
            self?.store.mutate(.structure(animate: false), save: true) { s in
                guard let ws = s.workspace(containingTab: tab) else { return }
                s.updateWorkspace(ws.id) { $0.selectTab(tab) }
            }
        }
        v.strip.onClose = { [weak self] tab in self?.closeTab(tab) }
        v.strip.onNew = { [weak self] in self?.newTab(inCard: id) }
        v.strip.onActivate = { [weak self] in self?.focusCard(id) }
        return v
    }

    /// The folder a tab's shell starts in: its own, else the workspace's, else home.
    private func startDirectory(tab: Tab, workspace ws: Workspace) -> String {
        let cwd = tab.cwd ?? ws.cwd ?? NSHomeDirectory()
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: cwd, isDirectory: &isDir) || !isDir.boolValue {
            return NSHomeDirectory()
        }
        return cwd
    }

    /// The environment a tab's session starts with: meum's socket and ids, and its own CLI first on PATH.
    private func sessionEnvironment(tab: Tab, workspace ws: Workspace) -> [String: String] {
        var env = [
            "\(Product.envPrefix)SOCKET": paths.socket.path,
            "\(Product.envPrefix)WORKSPACE": ws.id.uuidString,
            "\(Product.envPrefix)TAB": tab.id.uuidString,
            // a link any program in the tab may hand on (with a question it asks the person, say) to bring this very
            // tab forward; a neutral name, so a tool needn't know meum (meum.v1)
            "TERMINAL_FOCUS_URL": "meum://focus?tab=\(tab.id.uuidString)",
            "COLORTERM": "truecolor",
        ]
        if let bin = tabBinDir {
            let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            env["PATH"] = ([bin] + path.split(separator: ":").map(String.init).filter { $0 != bin }).joined(separator: ":")
            // the Claude Code plugin starts `$MEUM_CLI mcp`: this meum's own CLI, wherever the app lives
            env["\(Product.envPrefix)CLI"] = bin + "/meum"
        }
        return env
    }

    /// Starts the saved Claude sessions of the workspaces not on screen, one every `interval` seconds, so after a
    /// reboot every session comes back shortly after launch, not only when its workspace is first shown. Each runs
    /// in its tab's zmx session as the tab would start it; showing the workspace later attaches to it.
    func resumeHiddenAgents(interval: TimeInterval = 1.2) {
        let live = sessions.list()
        var queue = store.state.workspaces.flatMap { ws in
            ws.allTabs.filter { $0.agent != nil && !$0.isWidget && $0.asleep == nil && !live.contains(sessions.name(for: $0.id)) }.map(\.id)
        }
        guard !queue.isEmpty else { return }
        Log.info("resume: \(queue.count) saved Claude session(s) to start in the background")
        func step() {
            guard !queue.isEmpty else { return }
            let id = queue.removeFirst()
            // the workspace may have been shown meanwhile (its tabs started themselves) or the tab closed
            if let ws = store.state.workspace(containingTab: id), let tab = ws.allTabs.first(where: { $0.id == id }),
               ws.id != shownWorkspaceID, parkedCards[ws.id] == nil, tab.asleep == nil,
               !sessions.list().contains(sessions.name(for: id)),
               let args = sessions.backgroundStart(for: tab) {
                sessions.run(args, env: sessionEnvironment(tab: tab, workspace: ws), cwd: startDirectory(tab: tab, workspace: ws))
                if let sid = tab.agent?.sessionID {
                    Log.info("tab \(id): session gone, resuming agent \(sid) in the background")
                    onResumed?(id, sid)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + interval) { MainActor.assumeIsolated { step() } }
            } else {
                step()
            }
        }
        step()
    }

    /// Starts the session of a terminal tab just opened in a workspace not on screen (`tab.new` from a script), so
    /// its command runs now, not when the workspace is first shown; showing it attaches to the session.
    func startIfHidden(tab id: UUID) {
        guard let ws = store.state.workspace(containingTab: id), ws.id != shownWorkspaceID,
              let tab = ws.allTabs.first(where: { $0.id == id }), !tab.isWidget,
              !sessions.list().contains(sessions.name(for: id)) else { return }
        guard sessions.run(sessions.detachedStart(for: tab), env: sessionEnvironment(tab: tab, workspace: ws),
                           cwd: startDirectory(tab: tab, workspace: ws)) else {
            Log.error("tab \(id): could not start its session in the background; it starts when its workspace is shown")
            return
        }
        Log.info("tab \(id): started in the background (its workspace is not shown)")
    }

    private func makeSurface(tab: Tab, workspace ws: Workspace, live: Set<String>) -> SurfaceView {
        let cwd = startDirectory(tab: tab, workspace: ws)
        let (command, resumed) = sessions.command(for: tab, live: live)
        if resumed, let sid = tab.agent?.sessionID {
            Log.info("tab \(tab.id): session gone, resuming agent \(sid)")
            onResumed?(tab.id, sid)
        }
        let env = sessionEnvironment(tab: tab, workspace: ws)
        let s = SurfaceView(tabID: tab.id, workingDirectory: cwd, command: command, env: env)
        let remote = tab.remote != nil
        s.onFocus = { [weak self] s in self?.surfaceFocused(s) }
        s.linkHost = self
        s.onExit = { [weak self] s in self?.surfaceExited(s) }
        s.onTitle = { [weak self] s, title in
            self?.store.mutate(.cosmetic, save: false) { $0.updateTab(s.tabID) { $0.title = title } }
        }
        s.onPwd = { [weak self] s, pwd in
            // a path on another machine is not a folder here: a remote tab keeps no cwd
            guard !remote else { return }
            let path = URL(string: pwd)?.path ?? pwd
            self?.store.mutate(.cosmetic, save: false) { $0.updateTab(s.tabID) { $0.cwd = path } }
        }
        return s
    }

    private func surfaceFocused(_ s: SurfaceView) {
        guard let ws = selectedWorkspace, let card = ws.card(containingTab: s.tabID),
              ws.focusedCardID != card.id else { return }
        store.mutate(.structure(animate: false), save: false) { st in
            st.updateWorkspace(ws.id) { $0.focusCard(card.id) }
        }
    }

    private func surfaceExited(_ s: SurfaceView) {
        if s.exitedEarly() {
            // a failed start (zmx missing, bad command): leave ghostty's notice on screen. Its next close
            // callback (after a key press) comes back here and closes the tab.
            Log.error("tab \(s.tabID): process exited right after start; leaving it open")
            return
        }
        closeTab(s.tabID)
    }

    /// Redraws everything that is not geometry: strips, focus borders, sidebar.
    func refreshChrome() {
        let ws = selectedWorkspace
        if let ws {
            for card in ws.cards {
                guard let v = cardViews[card.id] else { continue }
                v.strip.items = card.tabs.map { t in
                    TabStripView.Item(id: t.id, title: Self.title(for: t), name: t.agent?.name,
                                      labels: remoteLabel(t) + (t.agent?.labels ?? []), agent: agents.state(forTab: t.id),
                                      silent: silentAgentTabs.contains(t.id))
                }
                // a one-tab card has no strip: its grab handle names the session instead
                v.grabHandle.labels = remoteLabel(card.selectedTab) + (card.selectedTab.agent?.labels ?? [])
                v.grabHandle.setToolTip(name: card.selectedTab.agent?.name)
                v.strip.selectedID = card.selectedTabID
                for t in card.tabs { if let m = summaryModels[t.id] { updateSummary(m, t) } }
                let focused = card.id == ws.focusedCard?.id
                v.strip.focused = focused
                v.glass.focused = focused
                v.glass.accent = SidebarView.nsColor(hex: ws.color)   // its saturation and opacity: CardAppearance
            }
        }
        sidebarCard.sidebar.reload()
        widgets?.hostStateChanged()   // the selected workspace, its name, colour or directory may have changed
    }

    static func title(for t: Tab) -> String { WorkspaceSearch.tabTitle(t) }

    // MARK: - Session summary

    /// Models of tabs shown as their session's summary, kept across card moves.
    private var summaryModels: [UUID: SessionSummaryModel] = [:]

    /// Puts the summary over the terminal of each tab that asks for it, and takes it away from the others.
    private func syncSummaries(_ v: TerminalCardView, card: Card) {
        let ids = Set(card.tabs.map(\.id))
        for tab in Array(v.summaryViews.keys) where !ids.contains(tab) { v.hideSummary(tab: tab) }
        for t in card.tabs where !t.isWidget {
            let wants = t.summary == true || t.asleep != nil
            if wants, v.summaryView(for: t.id) == nil {
                let m = summaryModels[t.id] ?? SessionSummaryModel(tab: t.id)
                summaryModels[t.id] = m
                updateSummary(m, t)
                let id = t.id
                v.showSummary(SessionSummaryView.host(model: m) { [weak self] in self?.summaryPrimary(tab: id) }, for: t.id)
            } else if !wants, v.summaryView(for: t.id) != nil {
                v.hideSummary(tab: t.id)
            }
        }
        let all = Set(store.state.workspaces.flatMap { $0.allTabs.filter { $0.summary == true || $0.asleep != nil }.map(\.id) })
        summaryModels = summaryModels.filter { all.contains($0.key) }
    }

    private func updateSummary(_ m: SessionSummaryModel, _ t: Tab) {
        m.update(title: Self.title(for: t), agent: agents.state(forTab: t.id),
                 transcript: agents.transcriptPath(forTab: t.id) ?? t.agent?.transcriptPath, asleep: t.asleep)
    }

    /// The summary's button and Return: an asleep tab wakes, another goes back to its terminal.
    private func summaryPrimary(tab id: UUID) {
        if store.state.workspace(containingTab: id)?.tab(id)?.asleep != nil { wake(tabs: [id]) } else { toggleSummary(tab: id) }
    }

    // MARK: - Sleeping tabs

    /// Why a tab can't sleep, nil when it can: only a Claude tab meum can resume, on this Mac, not mid-turn and not
    /// waiting on a question (stopping it would lose the turn or the question).
    func sleepProblem(_ t: Tab) -> String? {
        if t.isWidget || t.remote != nil { return "only a Claude tab on this Mac can sleep" }
        if t.asleep != nil { return "it is asleep already" }
        guard t.agent != nil else { return "it has no Claude session to resume" }
        switch agents.state(forTab: t.id)?.phase {
        case .running?: return "Claude is working in it"
        case .needsInput?: return "Claude is waiting for you in it"
        default: return nil
        }
    }

    /// Puts tabs to sleep: each keeps its place, unread mark and summary; its session's process is stopped (its zmx
    /// session ended, which the session reports as ended by a signal, so the tab keeps what it needs to resume).
    /// Returns how many went to sleep.
    @discardableResult
    func sleep(tabs ids: [UUID]) -> Int {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let now = f.string(from: Date())
        var slept: [UUID] = []
        for id in ids {
            guard let t = store.state.workspace(containingTab: id)?.tab(id) else { continue }
            if let why = sleepProblem(t) { Log.info("tab \(id): not put to sleep: \(why)"); continue }
            slept.append(id)
        }
        guard !slept.isEmpty else { return 0 }
        let unread = Dictionary(uniqueKeysWithValues: slept.map { ($0, agents.state(forTab: $0)?.unread == true) })
        store.mutate(.structure(animate: false)) { s in
            for id in slept { _ = s.updateTab(id) { $0.asleep = TabSleep(since: now, unread: unread[id] == true ? true : nil) } }
        }
        sessions.kill(tabs: slept)
        Log.info("sleep: \(slept.count) tab(s) put to sleep")
        return slept.count
    }

    /// Wakes tabs: the next time each is on screen its session resumes in its terminal, as after a restart.
    func wake(tabs ids: [UUID]) {
        let asleep = ids.filter { store.state.workspace(containingTab: $0)?.tab($0)?.asleep != nil }
        guard !asleep.isEmpty else { return }
        store.mutate(.structure(animate: false)) { s in
            for id in asleep { _ = s.updateTab(id) { $0.asleep = nil; $0.summary = nil } }
        }
        for id in asleep { startIfHidden(tab: id) }
        focusTerminal()
        Log.info("wake: \(asleep.count) tab(s) woken")
    }

    /// Terminal ▸ Put Tab to Sleep / Wake Tab: the focused tab.
    func toggleSleep() {
        guard let t = selectedWorkspace?.focusedCard?.selectedTab else { return }
        if t.asleep != nil { wake(tabs: [t.id]) } else if let why = sleepProblem(t) { Log.info("sleep: \(why)"); NSSound.beep() } else { sleep(tabs: [t.id]) }
    }

    /// The sidebar's Put Workspace to Sleep / Wake Workspace.
    func sleepableTabs(_ ws: UUID) -> [UUID] {
        (store.state.workspace(ws)?.allTabs ?? []).filter { sleepProblem($0) == nil }.map(\.id)
    }
    func asleepTabs(_ ws: UUID) -> [UUID] {
        (store.state.workspace(ws)?.allTabs ?? []).filter { $0.asleep != nil }.map(\.id)
    }

    /// Terminal ▸ Show Session Summary (⌥⌘J): the focused tab (or `tab`) switches between terminal and summary.
    func toggleSummary(tab: UUID? = nil) {
        guard let ws = selectedWorkspace, let id = tab ?? ws.focusedCard?.selectedTab.id,
              let t = ws.allTabs.first(where: { $0.id == id }), !t.isWidget, t.asleep == nil else { return }
        store.mutate(.structure(animate: false)) { s in
            _ = s.updateTab(id) { $0.summary = t.summary == true ? nil : true }
        }
    }

    var summaryDebugState: [String: Any] {
        guard let ws = selectedWorkspace else { return [:] }
        var out: [String: Any] = [:]
        for card in ws.cards {
            guard let v = cardViews[card.id] else { continue }
            for (id, _) in v.summaryViews {
                let m = summaryModels[id]
                out[id.uuidString] = ["state": m?.state ?? "", "line": m?.line ?? "", "turns": m?.log?.turns.count ?? -1,
                                      "visible": card.selectedTabID == id, "asleep": m?.asleepSince != nil,
                                      "surface": v.surface(for: id) != nil]
            }
        }
        return out
    }

    // MARK: - Tabs on another machine

    /// Remote tabs the person just opened from the window: only these connect at once. A remote tab whose session is
    /// started again later (after the Mac restarted) waits for Return.
    private var remoteTabsToConnect: Set<UUID> = []

    /// The marker chip of a tab on another machine: the machine's name, and "reconnecting" or "gave up" while its
    /// connection is down (read from the tab's trace).
    func remoteLabel(_ t: Tab) -> [String] {
        guard let r = t.remote else { return [] }
        let name = "on " + (settings.machines.first { $0.id == r.machine }?.name ?? "a removed machine")
        switch remoteStates[t.id] {
        case "retry", "dropped": return [name + " · reconnecting"]
        case "gave-up": return [name + " · gave up"]
        case "refused": return [name + " · login refused"]
        default: return [name]
        }
    }

    /// The trace of a remote tab: one `<UTC time> <event>` line per connect, drop, retry, give-up or refusal.
    func remoteTrace(_ tab: UUID) -> URL {
        paths.directory.appendingPathComponent("remote", isDirectory: true).appendingPathComponent("\(tab.uuidString).log")
    }

    /// The last event of each remote tab's trace, as the chip shows it.
    private var remoteStates: [UUID: String] = [:]
    private var remoteWatch: Timer?

    /// Reads the remote tabs' traces every 2 s while there are any, and refreshes the chips when a state changed.
    private func watchRemoteTabs() {
        let tabs = store.state.workspaces.flatMap { $0.allTabs.filter { $0.remote != nil } }.map(\.id)
        if tabs.isEmpty { remoteWatch?.invalidate(); remoteWatch = nil; remoteStates = [:]; return }
        if remoteWatch == nil {
            remoteWatch = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.readRemoteStates() }
            }
        }
        readRemoteStates()
    }

    private func readRemoteStates() {
        var next: [UUID: String] = [:]
        for ws in store.state.workspaces {
            for t in ws.allTabs where t.remote != nil {
                next[t.id] = RemoteTrace.lastEvent(at: remoteTrace(t.id))
            }
        }
        if next != remoteStates { remoteStates = next; refreshChrome() }
    }

    var remoteDebugState: [String: Any] {
        Dictionary(uniqueKeysWithValues: remoteStates.map { ($0.key.uuidString, $0.value) })
    }

    /// What a remote tab's new session runs (`ZmxSessions.remoteScript`).
    func remoteScript(for tab: Tab) -> String {
        guard let r = tab.remote else { return RemoteCommand.tabRefusalScript("this tab is not on another machine.") }
        let connectNow = remoteTabsToConnect.remove(tab.id) != nil
        guard let m = settings.machines.first(where: { $0.id == r.machine }) else {
            return RemoteCommand.tabRefusalScript("its machine is no longer in Settings ▸ Machines.")
        }
        do {
            try? FileManager.default.createDirectory(at: remoteTrace(tab.id).deletingLastPathComponent(), withIntermediateDirectories: true)
            return RemoteCommand.tabScript(
                machineName: m.name, run: try RemoteCommand.tab(r, machine: m),
                retryRun: r.kind == .attach ? try RemoteCommand.tab(r, machine: m, options: ["-o", "BatchMode=yes"] + RemoteCommand.tabOptions) : nil,
                connectNow: connectNow, trace: remoteTrace(tab.id).path)
        } catch {
            return RemoteCommand.tabRefusalScript("\(error)")
        }
    }

    /// Opens a tab on another machine in a workspace, on the person's press (the sidebar's context menu): shows the
    /// workspace and adds the tab to its focused card, which connects at once.
    func openRemoteTab(in workspace: UUID, _ r: RemoteTab, title: String) {
        guard store.state.workspace(workspace) != nil else { return }
        let tab = Tab(title: title, remote: r)
        remoteTabsToConnect.insert(tab.id)
        store.mutate { s in
            _ = s.selectWorkspace(workspace)
            s.updateWorkspace(workspace) { _ = $0.addTab(tab) }
        }
    }

    /// The remote tabs a workspace offers: a shell on each machine, in each of its folders cloned there, and an attach
    /// on each machine with an attach command. Machines from Settings; folders from the workspace's record.
    func remoteChoices(_ id: UUID) -> [SidebarRemoteChoice] {
        guard let ws = store.state.workspace(id) else { return [] }
        var out: [SidebarRemoteChoice] = []
        for m in settings.machines {
            var shells: [(String, RemoteTab)] = (ws.folders ?? []).compactMap { f in
                f.path(on: m.id).map { ("\(f.name) (\($0))", RemoteTab(machine: m.id, kind: .shell, path: $0)) }
            }
            shells.append(("Home Folder", RemoteTab(machine: m.id, kind: .shell)))
            let home = (ws.folders ?? []).first
            let attach = (m.attach ?? "").isEmpty ? nil
                : RemoteTab(machine: m.id, kind: .attach, path: home?.path(on: m.id), session: RemoteTab.suggestedSession(home?.name ?? ws.name))
            out.append(SidebarRemoteChoice(machine: m.name, shells: shells, attach: attach))
        }
        return out
    }

    // MARK: - Geometry and animation

    enum Slot: Hashable { case sidebar, widget(Int), area, card(UUID) }

    func targetFrames(for ws: Workspace?) -> [Slot: NSRect] {
        let b = root.bounds
        let g = gap
        let sw = sidebarWidth
        var out: [Slot: NSRect] = [:]
        // widget cards stack upward from the bottom edge; the sidebar takes what is left above them
        let heights = widgetCards.map { widgetHeight($0) }
        let stack = heights.compactMap { $0 }.reduce(0) { $0 + $1 + g }
        out[.sidebar] = NSRect(x: g, y: g, width: sw, height: max(100, b.height - 2 * g - stack))
        var y = out[.sidebar]!.maxY + g
        for (i, h) in heights.enumerated() {
            guard let h else { continue }
            out[.widget(i)] = NSRect(x: g, y: y, width: sw, height: h)
            y += h + g
        }
        let area = NSRect(x: g + sw + g, y: g, width: max(100, b.width - (g + sw + g) - g),
                          height: max(100, b.height - 2 * g))
        out[.area] = area
        if let z = zoomedCard(in: ws) {
            out[.card(z)] = area
        } else {
            for (id, r) in layoutWorkspace(ws)?.frames(in: area, gap: g) ?? [:] { out[.card(id)] = r }
        }
        return out
    }

    /// The card that fills the workspace: zoomed, still there, still focused, and not the only card.
    func zoomedCard(in ws: Workspace?) -> UUID? {
        guard let ws, let z = zoomedCards[ws.id], ws.focusedCardID == z, ws.card(z) != nil, ws.cards.count > 1
        else { return nil }
        return z
    }

    /// Zooms the focused card to fill the workspace's area, or back to its place in the layout.
    func toggleZoom() {
        guard let ws = selectedWorkspace, let card = ws.focusedCardID, ws.cards.count > 1 else { NSSound.beep(); return }
        zoomedCards[ws.id] = zoomedCard(in: ws) == nil ? card : nil
        reconcile(animate: true)
    }

    /// The workspace as laid out right now: with the ratios of a divider drag in progress.
    func layoutWorkspace(_ ws: Workspace?) -> Workspace? {
        guard var ws, !liveRatios.isEmpty else { return ws }
        for (id, r) in liveRatios { ws.setRatio(split: id, ratio: r) }
        return ws
    }

    func screenRect(for r: NSRect) -> NSRect {
        let wf = window.frame
        return NSRect(x: wf.minX + r.minX, y: wf.maxY - r.maxY, width: r.width, height: r.height)
    }

    func placeCard(_ v: CardHostView, _ r: NSRect) { place(v, r) }
    var lastSurfaceResize: CFTimeInterval { get { _lastSurfaceResize } set { _lastSurfaceResize = newValue } }
    static let surfaceResizeInterval: CFTimeInterval = 0.1

    private func place(_ v: CardHostView, _ r: NSRect) {
        v.place(r, screenRect: screenRect(for: r))
        currentFrames[ObjectIdentifier(v)] = r
    }

    private var currentFrames: [ObjectIdentifier: NSRect] = [:]
    private var _lastSurfaceResize: CFTimeInterval = 0
    private struct Anim { let view: CardHostView; let from: NSRect; let to: NSRect; let fade: Bool }
    private var anims: [Anim] = []
    private var animStart: CFTimeInterval = 0
    private var link: CADisplayLink?

    private func applyLayout(_ targets: [Slot: NSRect], animate: Bool, fadeIn: Set<UUID>) {
        var pairs: [(CardHostView, NSRect, Bool)] = []
        if let r = targets[.sidebar] { pairs.append((sidebarCard, r, false)) }
        for (i, v) in widgetCards.enumerated() {
            let r = targets[.widget(i)]
            v.isHidden = r == nil
            if r == nil { currentFrames[ObjectIdentifier(v)] = nil }   // fades in again when shown
            if let r { pairs.append((v, r, currentFrames[ObjectIdentifier(v)] == nil)) }
        }
        for (id, v) in cardViews {
            // a card without a frame is hidden behind a zoomed card; it fades in again when the zoom ends
            guard let r = targets[.card(id)] else { v.isHidden = true; continue }
            let wasHidden = v.isHidden
            v.isHidden = false
            pairs.append((v, r, fadeIn.contains(id) || wasHidden))
        }
        finishAnimation()
        layoutDividers(targets)
        if !animate {
            for (v, r, _) in pairs { place(v, r); v.alphaValue = 1 }
            if !liveRatios.isEmpty { return }   // a divider drag sizes the surfaces itself (throttled)
            for v in cardViews.values { v.commitSurfaceSizes() }
            return
        }
        anims = pairs.map { v, r, fade in
            Anim(view: v, from: currentFrames[ObjectIdentifier(v)] ?? r, to: r, fade: fade)
        }
        for v in cardViews.values { v.setLiveResize(false) }
        for a in anims where a.fade { a.view.alphaValue = 0; place(a.view, a.to) }
        animStart = CACurrentMediaTime()
        if link == nil {
            link = window.displayLink(target: self, selector: #selector(tick(_:)))
            link?.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link?.add(to: .main, forMode: .common)
        }
        link?.isPaused = false
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard !anims.isEmpty else { l.isPaused = true; return }
        var p = min(1, (CACurrentMediaTime() - animStart) / Self.animationDuration)
        p = 1 - pow(1 - p, 3) // ease-out cubic
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for a in anims {
            if a.fade {
                a.view.alphaValue = CGFloat(p)
                continue
            }
            let f = a.from, t = a.to
            let r = p >= 1 ? t : NSRect(x: (f.minX + (t.minX - f.minX) * p).rounded(),
                                        y: (f.minY + (t.minY - f.minY) * p).rounded(),
                                        width: (f.width + (t.width - f.width) * p).rounded(),
                                        height: (f.height + (t.height - f.height) * p).rounded())
            place(a.view, r)
        }
        CATransaction.commit()
        if p >= 1 { finishAnimation() }
    }

    /// Jumps a running animation to its end and gives every surface its final size, once.
    private func finishAnimation() {
        guard !anims.isEmpty else { return }
        let done = anims
        anims = []
        link?.isPaused = true
        for a in done { place(a.view, a.to); a.view.alphaValue = 1 }
        for v in cardViews.values { v.commitSurfaceSizes() }
    }

    var isAnimating: Bool { !anims.isEmpty }

    // MARK: - Focus

    func focusTerminal() {
        guard !sidebarCard.sidebar.isEditing, let ws = selectedWorkspace, let card = ws.focusedCard,
              let v = cardViews[card.id] else { return }
        if let sv = v.summaryView(for: card.selectedTab.id) {
            if let r = window.firstResponder as? NSView, r.isDescendant(of: sv) { return }
            window.makeFirstResponder(sv)
            return
        }
        if card.selectedTab.isWidget {
            // a widget keeps whatever it focused inside itself; otherwise its view takes the keyboard
            guard let w = v.widgetView(for: card.selectedTab.id) else { return }
            if let r = window.firstResponder as? NSView, r.isDescendant(of: w) { return }
            window.makeFirstResponder(w.subviews.first ?? w)
            return
        }
        guard let s = v.selectedSurface else { return }
        if window.firstResponder !== s { window.makeFirstResponder(s) }
    }

    /// A click into a widget tab focuses its card (terminals report focus themselves). Installed once.
    func watchWidgetClicks() {
        widgetClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            guard let self, e.window === self.window, let ws = self.selectedWorkspace else { return e }
            let p = self.root.convert(e.locationInWindow, from: nil)
            for card in ws.cards where card.id != ws.focusedCardID {
                guard let v = self.cardViews[card.id],
                      let w = v.widgetView(for: card.selectedTab.id) ?? v.summaryView(for: card.selectedTab.id),
                      w.convert(w.bounds, to: self.root).contains(p) else { continue }
                self.store.mutate(.structure(animate: false), save: false) { $0.updateWorkspace(ws.id) { $0.focusCard(card.id) } }
            }
            return e
        }
    }

    /// ⌘ held over a terminal the keyboard is not in underlines its links too (see `modifiersChangedElsewhere`).
    func watchModifierKeys() {
        modifierMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            guard let self, e.window === self.window, let content = self.window.contentView else { return e }
            let p = content.convert(self.window.mouseLocationOutsideOfEventStream, from: nil)
            if let s = content.hitTest(p) as? SurfaceView, self.window.firstResponder !== s {
                s.modifiersChangedElsewhere(e)
            }
            return e
        }
    }

    /// Terminal ▸ Open Link…: letters on the focused terminal's links. False when it shows none.
    func showLinkHints() -> Bool { focusedSurface?.showLinkHints() ?? false }

    var focusedSurface: SurfaceView? {
        guard let ws = selectedWorkspace, let card = ws.focusedCard else { return nil }
        return cardViews[card.id]?.selectedSurface
    }

    func surface(forTab id: UUID) -> SurfaceView? {
        for v in cardViews.values + parkedCards.values.flatMap(\.values) { if let s = v.surface(for: id) { return s } }
        return nil
    }

    func focusCard(_ id: UUID) {
        guard let ws = selectedWorkspace else { return }
        store.mutate(.structure(animate: false), save: false) { $0.updateWorkspace(ws.id) { $0.focusCard(id) } }
        focusTerminal()
    }

    // MARK: - Actions

    var terminalArea: NSRect { targetFrames(for: nil)[.area] ?? root.bounds }

    private func focusedTabCwd() -> String? {
        guard let ws = selectedWorkspace else { return nil }
        return ws.focusedCard?.selectedTab.cwd ?? ws.cwd
    }

    @discardableResult
    func newWorkspace(name: String? = nil, cwd: String? = nil, color: String? = nil) -> UUID {
        let n = store.state.workspaces.count + 1
        var nameToUse = name ?? "Workspace \(n)"
        if name == nil {
            var i = n
            let names = Set(store.state.workspaces.map(\.name))
            while names.contains(nameToUse) { i += 1; nameToUse = "Workspace \(i)" }
        }
        let ws = Workspace.make(name: nameToUse, cwd: cwd ?? NSHomeDirectory(), color: color)
        store.mutate { $0.addWorkspace(ws) }
        return ws.id
    }

    /// Shows a tab: selects its workspace, focuses its card and selects it there.
    @discardableResult
    func selectTab(_ tabID: UUID) -> Bool {
        guard let ws = store.state.workspace(containingTab: tabID) else { return false }
        store.mutate(.structure(animate: false)) { s in
            s.selectWorkspace(ws.id)
            s.updateWorkspace(ws.id) { $0.selectTab(tabID) }
        }
        focusTerminal()
        return true
    }

    /// meum to the front with its window, as a click on its Dock icon would (a link from another app).
    func bringToFront() {
        if background { return }   // a test instance never takes the user's focus
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Shows the tab whose session started waiting for the user most recently, else the most recently finished unread
    /// one; pressed again, the next older (Workspace ▸ Go to Next Waiting Session, `NextWaiting`). False when none.
    @discardableResult
    func selectNextWaitingSession() -> Bool {
        let tabs = store.state.workspaces.flatMap(\.allTabs).map(\.id)
        var entries: [NextWaiting.Entry] = []
        for (i, t) in tabs.enumerated() {
            guard let a = agents.state(forTab: t), a.phase == .needsInput || a.unread else { continue }
            entries.append(.init(id: t, waiting: a.phase == .needsInput, since: a.since, order: i))
        }
        let current = selectedWorkspace?.focusedCard?.selectedTab.id
        guard let next = NextWaiting.pick(entries: entries, current: current, last: lastWaitingJump) else { return false }
        lastWaitingJump = entries.first { $0.id == next }
        return selectTab(next)
    }

    /// Where ⌘J went last, as that tab was then: the walk back in time goes on from there.
    private var lastWaitingJump: NextWaiting.Entry?

    func selectWorkspace(at index: Int) { store.mutate { $0.selectWorkspace(at: index) } }
    func selectAdjacentWorkspace(_ d: Int) { store.mutate { $0.selectAdjacentWorkspace(d) } }

    func newTab(inCard card: UUID? = nil) {
        guard let ws = selectedWorkspace else { newWorkspace(); return }
        let tab = Tab(cwd: focusedTabCwd())
        store.mutate { $0.updateWorkspace(ws.id) { $0.addTab(tab, toCard: card) } }
    }

    /// Adds a widget tab as a new card to the right of the focused card (in the selected workspace).
    @discardableResult
    func addWidgetTab(_ widgetID: String) -> UUID? {
        guard let ws = selectedWorkspace, let e = widgets?.entry(widgetID) else { return nil }
        let tab = Tab(title: e.displayName, cwd: ws.cwd, widget: e.id)
        store.mutate { $0.updateWorkspace(ws.id) { $0.split(placement: .right, tab: tab) } }
        return tab.id
    }

    func split(_ placement: SplitPlacement) {
        guard let ws = selectedWorkspace else { return }
        let tab = Tab(cwd: focusedTabCwd())
        store.mutate { $0.updateWorkspace(ws.id) { $0.split(placement: placement, tab: tab) } }
    }

    /// Closes a tab and ends its zmx session. Closing a workspace's last tab closes the workspace.
    func closeTab(_ tabID: UUID) {
        guard let ws = store.state.workspace(containingTab: tabID) else { return }
        if ws.allTabs.count == 1 {
            closeWorkspace(ws.id)
            return
        }
        store.mutate { $0.updateWorkspace(ws.id) { $0.closeTab(tabID) } }
        sessions.kill(tabs: [tabID])
    }

    func closeFocusedTab() {
        guard let tab = selectedWorkspace?.focusedCard?.selectedTab else { return }
        closeTab(tab.id)
    }

    /// Closes a workspace and ends the zmx sessions of all its tabs. The last workspace is replaced by a
    /// fresh one, so the window is never empty.
    func closeWorkspace(_ id: UUID) {
        guard let ws = store.state.workspace(id) else { return }
        let tabs = ws.allTabs.map(\.id)
        store.mutate { s in
            s.closeWorkspace(id)
            if s.workspaces.isEmpty { s.addWorkspace(.make(name: "Workspace 1", cwd: NSHomeDirectory())) }
        }
        sessions.kill(tabs: tabs)
    }

    func moveFocus(_ d: Direction) {
        guard let ws = selectedWorkspace else { return }
        let area = terminalArea
        let g = gap
        store.mutate(.structure(animate: false), save: false) {
            $0.updateWorkspace(ws.id) { $0.moveFocus(d, in: area, gap: g) }
        }
    }

    /// Moves a tab into a card at a position (`index` is its position there afterwards; nil: the end).
    @discardableResult
    func moveTab(_ tab: UUID, toCard card: UUID, index: Int?) -> Bool {
        var ok = false
        store.mutate { ok = $0.moveTab(tab, toCard: card, index: index) }
        focusTerminal()
        return ok
    }

    /// Splits `card` and moves the tab into the new card on `side`. Returns the new card's id.
    @discardableResult
    func moveTab(_ tab: UUID, splitting card: UUID, side: Direction) -> UUID? {
        var new: UUID?
        store.mutate { new = $0.moveTab(tab, splitting: card, side: side) }
        focusTerminal()
        return new
    }

    @discardableResult
    func setRatio(split: UUID, ratio: Double) -> Bool {
        var ok = false
        store.mutate { ok = $0.setRatio(split: split, ratio: ratio) }
        return ok
    }

    func resize(_ d: Direction) {
        guard let ws = selectedWorkspace else { return }
        store.mutate { $0.updateWorkspace(ws.id) { $0.resizeFocused(d, delta: 0.05) } }
    }

    func selectAdjacentTab(_ d: Int) {
        guard let ws = selectedWorkspace else { return }
        store.mutate(.structure(animate: false)) { $0.updateWorkspace(ws.id) { $0.selectAdjacentTab(d) } }
    }

    func renameSelectedWorkspace() {
        guard let id = store.state.selectedWorkspaceID else { return }
        if settings.sidebarCollapsed {
            // no room for a name in the rail: expand, and open the field once the sidebar has its width
            setSidebarCollapsed(false)
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.animationDuration + 0.05) { [weak self] in
                self?.sidebarCard.sidebar.beginRename(id)
            }
            return
        }
        sidebarCard.sidebar.beginRename(id)
    }

    func closeSelectedWorkspace() {
        guard let id = store.state.selectedWorkspaceID else { return }
        closeWorkspace(id)
    }

    // MARK: - SidebarHost

    var sidebarItems: [SidebarItem] {
        let sel = store.state.selectedWorkspaceID
        return store.state.workspaces.map { ws in
            let ex = workspaceExtras[ws.id]
            return SidebarItem(id: ws.id, name: ws.name, color: ws.color, icon: ws.icon, pinned: ws.pinned, selected: ws.id == sel,
                               agents: agents.summary(forWorkspace: ws), branch: ex?.branch,
                               status: ex?.status.map { SidebarStatus(key: $0.key, value: $0.entry.value, color: $0.entry.color,
                                                                     url: $0.entry.url) } ?? [],
                               directory: ws.focusedCard?.selectedTab.cwd ?? ws.cwd,
                               ports: ex?.ports ?? [], group: ws.group,
                               labels: ws.labels ?? [],
                               linkedProject: linkOn && ws.project != nil, apart: linkOn && ws.groupApart == true,
                               groupProblem: linkOn ? groupLink.problems[ws.id] : nil)
        }
    }

    func sidebarSelect(_ id: UUID) { store.mutate { $0.selectWorkspace(id) }; focusTerminal() }
    func sidebarNew() { newWorkspace() }
    func sidebarRename(_ id: UUID, to name: String) { store.mutate(.cosmetic) { $0.renameWorkspace(id, to: name) } }
    func sidebarClose(_ id: UUID) { closeWorkspace(id) }
    func sidebarMove(_ id: UUID, to index: Int) { store.mutate(.cosmetic) { $0.moveWorkspace(id, to: index) } }
    func sidebarSetIcon(_ id: UUID, _ icon: String?) {
        store.mutate(.cosmetic) { $0.setIcon(id, icon) }
    }

    func sidebarSetColor(_ id: UUID, _ hex: String?) {
        store.mutate(.cosmetic) { $0.setColor(id, hex) }
    }
    func sidebarSetPinned(_ id: UUID, _ pinned: Bool) { store.mutate(.cosmetic) { $0.setPinned(id, pinned) } }
    func sidebarDidEndInteraction() { focusTerminal() }
    var sidebarGroups: [SidebarGroup] {
        store.state.groups.map {
            SidebarGroup(id: $0.id, name: $0.name, collapsed: $0.collapsed, linked: linkOn && $0.link != nil,
                         problem: linkOn ? groupLink.problems[$0.id] : nil)
        }
    }
    private var linkOn: Bool { settings.groupCommands?.isOn == true }

    /// The person's own change to the groups: with the group commands on, the other workspaces of a moved project
    /// follow it, and what changed is queued to be saved there (`GroupLink.swift`). The control API's group methods
    /// don't come through here: they stay local.
    private func personGroups(_ change: (inout AppState) -> Void) {
        let before = store.state
        let on = linkOn
        store.mutate(.cosmetic) { s in
            change(&s)
            guard on else { return }
            let (pending, moved) = s.groupLinkChanges(from: before)
            s.followProjects(moved)
            s.queueGroupLink(pending)
        }
        if on { groupLink.kick() }
    }
    func sidebarSetApart(_ id: UUID, _ apart: Bool) {
        store.mutate(.cosmetic) { s in s.updateWorkspace(id) { $0.groupApart = apart ? true : nil } }
        // back with its project: the next read places it
        if !apart { groupLink.kick() }
    }
    func sidebarNewGroup(_ ids: [UUID]) -> UUID? {
        var made: UUID?
        let names = Set(store.state.groups.map(\.name))
        let name = (1...).lazy.map { $0 == 1 ? "Group" : "Group \($0)" }.first { !names.contains($0) }!
        personGroups { made = $0.createGroup(name: name, workspaces: ids) }
        return made
    }
    func sidebarSetGroup(_ ids: [UUID], _ group: UUID?) { personGroups { $0.setGroup(ids, to: group) } }
    func sidebarMoveWorkspaces(_ ids: [UUID], before anchor: UUID?, group: UUID?) {
        personGroups { $0.moveWorkspaces(ids, before: anchor, group: group) }
    }
    func sidebarMoveGroup(_ id: UUID, before anchor: UUID?) { store.mutate(.cosmetic) { $0.moveGroup(id, before: anchor) } }
    func sidebarRenameGroup(_ id: UUID, to name: String) { personGroups { $0.renameGroup(id, to: name) } }
    func sidebarSetGroupCollapsed(_ id: UUID, _ collapsed: Bool) {
        store.mutate(.cosmetic) { $0.setGroupCollapsed(id, collapsed) }
    }
    func sidebarUngroup(_ id: UUID) { personGroups { $0.ungroup(id) } }
    func sidebarPlaces(_ id: UUID) { places?.showPlaces(id) }
    func sidebarExport(_ id: UUID) { places?.export(id) }
    func sidebarImport() { places?.importWorkspaces() }
    func sidebarRemoteChoices(_ id: UUID) -> [SidebarRemoteChoice] { remoteChoices(id) }
    func sidebarSleepCounts(_ id: UUID) -> (sleepable: Int, asleep: Int) { (sleepableTabs(id).count, asleepTabs(id).count) }
    func sidebarSleep(_ id: UUID) { sleep(tabs: sleepableTabs(id)) }
    func sidebarWake(_ id: UUID) { wake(tabs: asleepTabs(id)) }
    func sidebarOpenRemote(_ id: UUID, _ tab: RemoteTab, title: String) { openRemoteTab(in: id, tab, title: title) }
    func sidebarAttachRemote(_ id: UUID, _ tab: RemoteTab) {
        guard let m = settings.machines.first(where: { $0.id == tab.machine }) else { return }
        let alert = NSAlert()
        alert.messageText = "Attach to a session on \(m.name)"
        alert.informativeText = "meum runs, in a new tab: ssh -t -- \(m.host) \(m.attach ?? "")\n"
            + "with {name} the session name below. The session must already be running there: meum starts none."
        let field = NSTextField(string: tab.session ?? "")
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Attach")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        if let why = RemoteTab.sessionProblem(name) {
            let a = NSAlert()
            a.messageText = why
            a.runModal()
            return
        }
        var t = tab
        t.session = name
        openRemoteTab(in: id, t, title: name)
    }
    func sidebarOpenPort(_ port: Int) {
        if let url = URL(string: "http://localhost:\(port)") { openURL(url) }
    }
    func sidebarStatusClicked(_ id: UUID, key: String) {
        guard let entry = workspaceExtras[id]?.status.first(where: { $0.key == key })?.entry else { return }
        onStatusClicked?(id, key, entry)
        guard let s = entry.url, let url = URL(string: s) else { return }
        switch StatusLink.decide(url, allowed: settings.statusLinkSchemes) {
        case .open: openURL(url)
        case .refuse: Log.error("status link \(s): not a URL meum opens")
        case .ask(let scheme):
            let name = store.state.workspace(id)?.name ?? "a workspace"
            let what = "open a \(scheme): link from \(name)'s status"
            Log.ask(what)
            let yes = confirmLinkScheme(scheme, url, name)
            Log.answer(what, yes ? (StatusLink.mayRemember(scheme) ? "open and allow" : "open") : "cancel")
            guard yes else { return }
            if StatusLink.mayRemember(scheme) {
                setSetting?("statusLinkSchemes", .array((settings.statusLinkSchemes + [scheme]).map { .string($0) }))
            }
            openURL(url)
        }
    }

    /// Asks whether links of a new kind may open from status entries (yes: this one opens and later ones of the kind
    /// open without asking). A debug instance records the question and answers no.
    var confirmLinkScheme: (_ scheme: String, _ url: URL, _ workspace: String) -> Bool = { scheme, url, workspace in
        let alert = NSAlert()
        let risky = StatusLink.alwaysAsk[scheme]
        alert.messageText = risky == nil ? "Open “\(scheme):” links from the sidebar?" : "Open this “\(scheme):” link?"
        alert.informativeText = "A status entry in \(workspace) links to \(url.absoluteString)\n\nAny program running in a tab "
            + "can set a status entry. "
            + (risky.map { "A \(scheme): link \($0), so meum asks every time." }
                ?? "Links of this kind can open apps or change settings. If you allow them, later \(scheme): links open "
                    + "without asking (Settings ▸ Sidebar lists them).")
        alert.addButton(withTitle: risky == nil ? "Open and Allow" : "Open")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
