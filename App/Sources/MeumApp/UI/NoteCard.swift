import AppKit

/// The card under the sidebar that tells the person something meum did or found by itself (an update it installed
/// while they were away, a new release): a header, one line, a sentence, action buttons and a button that puts the
/// note away (OK, or Later). It waits for nothing and takes no keys: no button answers Return, so a key meant for a
/// terminal never presses one. One note at a time, oldest first.
final class NoteView: NSView {
    struct Note: Equatable {
        var id: String
        var header: String
        var title: String
        var detail: String
        struct Action: Equatable {
            var id: String
            var label: String
        }
        /// The action buttons, left to right before the dismiss button; they wrap to more rows in a narrow card.
        var actions: [Action] = []
        /// The label of the button that puts the note away.
        var dismiss = "OK"
    }

    private(set) var notes: [Note] = []
    private let header = NSTextField(labelWithString: "")
    private let counter = NSTextField(labelWithString: "")
    private let title = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private var actionButtons: [NSButton] = []
    private let ok = NSButton(title: "OK", target: nil, action: nil)
    /// An action button of a note was pressed: (note id, action id). The note stays unless the handler removes it.
    var onAction: ((String, String) -> Void)?
    /// OK / Later: the note is put away.
    var onDismiss: ((String) -> Void)?
    override var isFlipped: Bool { true }

    private static let titleFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let detailFont = NSFont.systemFont(ofSize: 11)

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.maximumNumberOfLines = 2
        title.lineBreakMode = .byTruncatingTail
        header.font = .systemFont(ofSize: 10, weight: .bold)
        header.textColor = NSColor(white: 1, alpha: 0.45)
        counter.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        counter.textColor = NSColor(white: 1, alpha: 0.35)
        counter.alignment = .right
        title.font = Self.titleFont
        title.textColor = NSColor(white: 1, alpha: 0.9)
        detail.font = Self.detailFont
        detail.textColor = NSColor(white: 1, alpha: 0.55)
        Self.style(ok, self)
        ok.action = #selector(okClicked)
        for v in [header, counter, title, detail, ok] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func style(_ b: NSButton, _ target: AnyObject) {
        b.bezelStyle = .rounded
        b.controlSize = .small
        b.font = .systemFont(ofSize: 11)
        b.target = target
        b.keyEquivalent = ""
    }

    func show(_ notes: [Note]) {
        self.notes = notes
        guard let n = notes.first else { return }
        header.stringValue = n.header.uppercased()
        title.stringValue = n.title
        detail.stringValue = n.detail
        ok.title = n.dismiss
        actionButtons.forEach { $0.removeFromSuperview() }
        actionButtons = n.actions.enumerated().map { i, a in
            let b = NSButton(title: a.label, target: nil, action: #selector(actionClicked(_:)))
            Self.style(b, self)
            b.tag = i
            addSubview(b)
            return b
        }
        counter.stringValue = notes.count > 1 ? "1 / \(notes.count)" : ""
        needsLayout = true
    }

    @objc private func actionClicked(_ b: NSButton) {
        if let n = notes.first, n.actions.indices.contains(b.tag) { onAction?(n.id, n.actions[b.tag].id) }
    }
    /// For tests: press an action of the shown note, or `dismiss`.
    func press(_ action: String) -> Bool {
        guard let n = notes.first else { return false }
        if action == "dismiss" { onDismiss?(n.id); return true }
        guard n.actions.contains(where: { $0.id == action }) else { return false }
        onAction?(n.id, action)
        return true
    }
    @objc private func okClicked() { if let n = notes.first { onDismiss?(n.id) } }

    private static let measure = NSTextField(wrappingLabelWithString: "")
    private static func textHeight(_ s: String, _ font: NSFont, width: CGFloat) -> CGFloat {
        measure.font = font
        measure.stringValue = s
        return ceil(measure.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)).height)
    }

    func height(forWidth w: CGFloat) -> CGFloat {
        guard !notes.isEmpty else { return 0 }
        let tw = w - 24
        let rows = buttonLayout(width: w).map(\.1.maxY).max() ?? 22
        return 30 + Self.textHeight(title.stringValue, Self.titleFont, width: tw) + 4
            + Self.textHeight(detail.stringValue, Self.detailFont, width: tw) + 10 + rows + 12
    }

    /// Each button with its frame from y 0: right-aligned rows of the card's inner width, the dismiss button last on
    /// the bottom row and the actions before it; what doesn't fit goes to a row above, so the actions read first.
    private func buttonLayout(width w: CGFloat) -> [(NSButton, NSRect)] {
        let inner = w - 24
        var rows: [[NSButton]] = [[]]   // bottom row first
        var used: CGFloat = 0
        for b in (actionButtons + [ok]).reversed() {
            b.sizeToFit()
            let bw = min(b.frame.width, inner)
            if !rows[rows.count - 1].isEmpty, used + 6 + bw > inner { rows.append([]); used = 0 }
            used += (rows[rows.count - 1].isEmpty ? 0 : 6) + bw
            rows[rows.count - 1].insert(b, at: 0)
        }
        var out: [(NSButton, NSRect)] = []
        for (r, row) in rows.reversed().enumerated() {
            var x = w - 12
            for b in row.reversed() {
                let bw = min(b.frame.width, inner)
                x -= bw
                out.append((b, NSRect(x: x, y: CGFloat(r) * 28, width: bw, height: 22)))
                x -= 6
            }
        }
        return out
    }

    override func layout() {
        super.layout()
        let w = bounds.width, tw = w - 24
        header.frame = NSRect(x: 12, y: 10, width: w - 84, height: 14)
        counter.frame = NSRect(x: w - 60, y: 10, width: 48, height: 14)
        let th = Self.textHeight(title.stringValue, Self.titleFont, width: tw)
        title.preferredMaxLayoutWidth = tw
        title.frame = NSRect(x: 12, y: 30, width: tw, height: th)
        let dh = Self.textHeight(detail.stringValue, Self.detailFont, width: tw)
        detail.preferredMaxLayoutWidth = tw
        detail.frame = NSRect(x: 12, y: 30 + th + 4, width: tw, height: dh)
        let by = 30 + th + 4 + dh + 10
        for (b, f) in buttonLayout(width: w) { b.frame = f.offsetBy(dx: 0, dy: by) }
    }
}
