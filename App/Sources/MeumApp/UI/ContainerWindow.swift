import AppKit

/// Approach A from the floating-layout spike (docs/research/spike-floating-layout.md): one clear window holding every card, screen-sized by default.
/// Clicks on fully transparent pixels (the gaps) fall through to whatever is behind, by the window server's
/// own alpha hit test.
///
/// It is a titled, resizable window with all its chrome hidden (no title bar, no buttons, no shadow), so macOS
/// and window managers treat it as a standard window: its edges and corners resize it, the Window menu and
/// tiling work, Rectangle moves it. By mouse, only the sidebar's header moves it, as a title bar would: the window is
/// not movable otherwise (`isMovable` off), because the hidden title bar covers the top of every card and a press
/// on a tab there would move the window instead of the tab. A terminal card's top bar moves that card.
final class ContainerWindow: NSWindow {
    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.titled, .resizable, .miniaturizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { standardWindowButton(b)?.isHidden = true }
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        minSize = NSSize(width: 480, height: 320)
        isReleasedWhenClosed = false
        collectionBehavior = [.managed, .fullScreenNone]
        title = "meum"
        acceptsMouseMovedEvents = true
        isMovable = false
    }

    // borderless windows can't become key (no keyboard input) unless they say so
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// The container's content view: flipped, so card frames from MeumCore (top-left origin) map 1:1.
final class RootView: NSView {
    /// With `catchClicks`, the gaps get a 1% fill so clicks there stay in meum instead of passing through.
    var catchClicks = false { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard catchClicks else { return }
        NSColor(white: 0, alpha: 0.01).setFill()
        dirtyRect.fill()
    }
}

extension NSWindow {
    /// What a mouse down on a title bar does: a drag moves the window, a double click does what the user's
    /// "double-click a window's title bar" setting says (zoom by default). For meum's stand-in for a title bar, the
    /// sidebar's header: the window is movable only for this drag.
    func titleBarMouseDown(_ event: NSEvent) {
        if event.clickCount == 2 {
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "Minimize": performMiniaturize(nil)
            case "None": break
            default: performZoom(nil)
            }
            return
        }
        isMovable = true
        performDrag(with: event)
        endHeaderDrag()
    }

    /// Back to not movable once the button is up (the drag may run on after `performDrag` returns).
    private func endHeaderDrag() {
        guard NSEvent.pressedMouseButtons & 1 == 0 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.endHeaderDrag() }
            return
        }
        isMovable = false
    }
}
