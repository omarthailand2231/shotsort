import AppKit

class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

class PanelContent: FlippedView {
    var contentHeight: CGFloat { 0 }

    override func draw(_ dirtyRect: NSRect) {
        Theme.panel.setFill()
        bounds.fill()
    }
}

final class PanelView: FlippedView {
    static let headerHeight: CGFloat = 28
    let title: String
    let content: PanelContent
    var onToggle: (() -> Void)?
    var collapsed: Bool {
        didSet {
            UserDefaults.standard.set(collapsed, forKey: "fold.\(title)")
            needsLayout = true
            needsDisplay = true
        }
    }

    init(title: String, content: PanelContent) {
        self.title = title
        self.content = content
        self.collapsed = UserDefaults.standard.bool(forKey: "fold.\(title)")
        super.init(frame: .zero)
        addSubview(content)
    }

    required init?(coder: NSCoder) { fatalError() }

    var height: CGFloat { collapsed ? Self.headerHeight : Self.headerHeight + content.contentHeight + 1 }

    override func layout() {
        super.layout()
        content.isHidden = collapsed
        content.frame = NSRect(x: 0, y: Self.headerHeight, width: bounds.width, height: content.contentHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        let head = NSRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight)
        Theme.panelHead.setFill()
        head.fill()
        Theme.line.setFill()
        NSRect(x: 0, y: Self.headerHeight - 1, width: bounds.width, height: 1).fill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        let chevron = NSBezierPath()
        let cx: CGFloat = 14, cy = Self.headerHeight / 2
        if collapsed {
            chevron.move(to: NSPoint(x: cx - 2, y: cy - 4))
            chevron.line(to: NSPoint(x: cx + 2, y: cy))
            chevron.line(to: NSPoint(x: cx - 2, y: cy + 4))
        } else {
            chevron.move(to: NSPoint(x: cx - 4, y: cy - 2))
            chevron.line(to: NSPoint(x: cx, y: cy + 2))
            chevron.line(to: NSPoint(x: cx + 4, y: cy - 2))
        }
        chevron.lineWidth = 1.3
        chevron.lineCapStyle = .round
        chevron.lineJoinStyle = .round
        Theme.text2.setStroke()
        chevron.stroke()
        drawText(title, Theme.uiSemibold, Theme.text, x: 26, midY: cy)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if p.y < Self.headerHeight {
            collapsed.toggle()
            onToggle?()
        }
    }
}

final class DockView: NSView {
    private let scroll = NSScrollView()
    private let doc = FlippedView()
    let panels: [PanelView]

    init(panels: [PanelView]) {
        self.panels = panels
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = doc
        addSubview(scroll)
        for p in panels {
            doc.addSubview(p)
            p.onToggle = { [weak self] in self?.relayout() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        scroll.frame = NSRect(x: 1, y: 0, width: bounds.width - 1, height: bounds.height)
        relayout()
    }

    func relayout() {
        let w = scroll.contentSize.width
        var y: CGFloat = 0
        for p in panels {
            p.frame = NSRect(x: 0, y: y, width: w, height: p.height)
            p.needsLayout = true
            p.needsDisplay = true
            y += p.height
        }
        doc.frame = NSRect(x: 0, y: 0, width: w, height: max(y, scroll.contentSize.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.panel.setFill()
        bounds.fill()
        Theme.line.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
    }
}

final class SortContent: PanelContent {
    var counts: [String: Int] = [:] { didSet { needsDisplay = true } }
    var currentBin: Bin? { didSet { needsDisplay = true } }
    var onPick: ((Bin) -> Void)?
    private var flashing: Bin?
    private var flashToken = 0
    private let rowH: CGFloat = 28
    private let groupH: CGFloat = 24

    override var contentHeight: CGFloat { groupH * 2 + rowH * 8 + 10 }

    private func rowRect(_ i: Int) -> NSRect {
        let group = CGFloat(i / 4)
        return NSRect(x: 6, y: 4 + groupH * (group + 1) + rowH * CGFloat(i), width: bounds.width - 12, height: rowH)
    }

    func flash(_ bin: Bin) {
        flashToken += 1
        let token = flashToken
        flashing = bin
        needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in
            guard let self, self.flashToken == token else { return }
            self.flashing = nil
            self.needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        for (g, title) in ["General", "Management team"].enumerated() {
            let top = 4 + CGFloat(g) * (groupH + rowH * 4)
            drawText(title, Theme.smallSemibold, Theme.text3, x: 12, midY: top + groupH / 2 + 2)
        }
        for (i, bin) in allBins.enumerated() {
            let r = rowRect(i)
            let isFlash = flashing == bin
            let isCurrent = currentBin == bin
            if isFlash || isCurrent {
                (isFlash ? Theme.accent : Theme.selDim).setFill()
                NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
            }
            let kw = drawKeycap(bin.letter, x: r.minX + 6, midY: r.midY)
            let dot = NSRect(x: r.minX + 6 + kw + 10, y: r.midY - 4, width: 8, height: 8)
            Theme.color(for: bin).setFill()
            NSBezierPath(ovalIn: dot).fill()
            drawText(bin.name, Theme.ui, isFlash ? .white : Theme.text, x: dot.maxX + 8, midY: r.midY)
            if isCurrent && !isFlash {
                drawText("this photo", Theme.small, Theme.text2, x: r.maxX - 46, midY: r.midY, right: true)
            }
            drawText("\(counts[bin.path] ?? 0)", Theme.digits, isFlash ? .white : Theme.text2, x: r.maxX - 8, midY: r.midY, right: true)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let i = allBins.indices.first(where: { rowRect($0).contains(p) }) {
            onPick?(allBins[i])
        }
    }
}

final class KeysContent: PanelContent {
    struct Row {
        let keys: [String]
        let mouse: String?
        let text: String
    }

    private let rows: [Row]

    init(rows: [Row]) {
        self.rows = rows
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    static let editRows: [Row] = [
        Row(keys: ["←", "→"], mouse: nil, text: "Previous / next photo"),
        Row(keys: ["Esc"], mouse: nil, text: "Back to sorting"),
        Row(keys: ["K", "L"], mouse: nil, text: "Shadows − / +"),
        Row(keys: ["I", "O"], mouse: nil, text: "Highlights − / +"),
        Row(keys: ["P"], mouse: nil, text: "Export edited JPG"),
        Row(keys: ["\\"], mouse: nil, text: "Before / after"),
        Row(keys: ["M"], mouse: nil, text: "Show mask in red"),
        Row(keys: ["⌫"], mouse: nil, text: "Delete selected mask"),
        Row(keys: ["C"], mouse: nil, text: "Crop & straighten"),
        Row(keys: ["[", "]"], mouse: nil, text: "Brush smaller / bigger"),
        Row(keys: ["⌥"], mouse: nil, text: "Hold while painting = erase"),
        Row(keys: ["Z"], mouse: nil, text: "Undo edit (⇧⌘Z redo)"),
        Row(keys: ["⌘C", "⌘V"], mouse: nil, text: "Copy / paste edits"),
        Row(keys: ["H"], mouse: nil, text: "Switch HDR / SDR"),
        Row(keys: ["0", "1"], mouse: nil, text: "Fit / 100%"),
        Row(keys: [], mouse: "Double-click", text: "Slider back to 0"),
        Row(keys: [], mouse: "Drag dots", text: "Move a gradient"),
    ]

    static let sortRows: [Row] = [
        Row(keys: ["↩"], mouse: nil, text: "Edit this photo"),
        Row(keys: ["K", "L", "I", "O"], mouse: nil, text: "Quick shadows / highlights"),
        Row(keys: ["C"], mouse: nil, text: "Crop"),
        Row(keys: ["Space", "→"], mouse: nil, text: "Skip"),
        Row(keys: ["←"], mouse: nil, text: "Back"),
        Row(keys: ["Z"], mouse: nil, text: "Undo last move"),
        Row(keys: ["H"], mouse: nil, text: "Switch HDR / SDR"),
        Row(keys: ["0"], mouse: nil, text: "Fit to window"),
        Row(keys: ["1"], mouse: nil, text: "100% · full res"),
        Row(keys: ["=", "-"], mouse: nil, text: "Zoom in / out"),
        Row(keys: [], mouse: "Scroll · pinch", text: "Zoom at cursor"),
        Row(keys: [], mouse: "Drag", text: "Pan around"),
        Row(keys: [], mouse: "Double-click", text: "Fit ↔ 100%"),
        Row(keys: ["⌘O"], mouse: nil, text: "Open another folder"),
        Row(keys: ["⌘R"], mouse: nil, text: "Show photo in Finder"),
    ]
    private let rowH: CGFloat = 22

    override var contentHeight: CGFloat { CGFloat(rows.count) * rowH + 12 }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        for (i, row) in rows.enumerated() {
            let mid = 6 + rowH * CGFloat(i) + rowH / 2
            var x: CGFloat = 12
            if let mouse = row.mouse {
                drawText(mouse, Theme.small, Theme.text3, x: x, midY: mid)
            } else {
                for k in row.keys {
                    x += drawKeycap(k, x: x, midY: mid) + 4
                }
            }
            drawText(row.text, Theme.ui, Theme.text2, x: 112, midY: mid)
        }
    }
}

final class InfoContent: PanelContent {
    var rows: [(String, String, NSColor?)] = [] { didSet { needsDisplay = true } }
    static let rowCount = 17
    private let rowH: CGFloat = 19

    override var contentHeight: CGFloat { CGFloat(Self.rowCount) * rowH + 14 }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        for (i, row) in rows.prefix(Self.rowCount).enumerated() {
            let top = 7 + rowH * CGFloat(i)
            drawText(row.0, Theme.small, Theme.text2, in: NSRect(x: 12, y: top, width: 92, height: rowH))
            drawText(row.1, Theme.small, row.2 ?? Theme.text, in: NSRect(x: 106, y: top, width: bounds.width - 116, height: rowH), mode: .byTruncatingMiddle)
        }
    }
}

final class ProgressContent: PanelContent {
    var total = 0
    var left = 0
    var skipped = 0
    var moved = 0
    var undoSteps = 0

    override var contentHeight: CGFloat { 112 }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let done = total - left
        drawText("Sorted \(done) of \(total)", Theme.uiSemibold, Theme.text, x: 12, midY: 18)
        let pct = total > 0 ? Double(done) / Double(total) : 0
        drawText(String(format: "%.0f%%", pct * 100), Theme.digits, Theme.text2, x: bounds.width - 12, midY: 18, right: true)
        let track = NSRect(x: 12, y: 32, width: bounds.width - 24, height: 4)
        Theme.track.setFill()
        NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
        if pct > 0 {
            Theme.accent.setFill()
            NSBezierPath(roundedRect: NSRect(x: track.minX, y: track.minY, width: max(4, track.width * pct), height: 4), xRadius: 2, yRadius: 2).fill()
        }
        let stats: [(String, Int)] = [("Left to sort", left), ("Skipped, behind you", skipped), ("Moved this session", moved), ("Undo steps", undoSteps)]
        for (i, s) in stats.enumerated() {
            let mid = 52 + 17 * CGFloat(i)
            drawText(s.0, Theme.small, Theme.text2, x: 12, midY: mid)
            drawText("\(s.1)", Theme.smallDigits, Theme.text, x: bounds.width - 12, midY: mid, right: true)
        }
    }
}

final class ToolbarView: NSView {
    let titleLabel = NSTextField(labelWithString: "ShotSort")
    let modeSeg = NSSegmentedControl(labels: ["Sort", "Edit"], trackingMode: .selectOne, target: nil, action: nil)
    let folderLabel = NSTextField(labelWithString: "")
    let counterLabel = NSTextField(labelWithString: "")
    let filterLabel = NSTextField(labelWithString: "Show")
    let filterPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let hdrSeg = NSSegmentedControl(labels: ["HDR", "SDR"], trackingMode: .selectOne, target: nil, action: nil)
    let zoomSeg = NSSegmentedControl(labels: ["Fit", "100%"], trackingMode: .selectOne, target: nil, action: nil)
    let zoomLabel = NSTextField(labelWithString: "")
    let exportButton = NSButton(title: "Save JPG", target: nil, action: nil)
    let openButton = NSButton(title: "Open Folder…", target: nil, action: nil)

    override init(frame: NSRect) {
        super.init(frame: frame)
        titleLabel.font = Theme.title
        titleLabel.textColor = Theme.text
        folderLabel.font = Theme.ui
        folderLabel.textColor = Theme.text2
        folderLabel.lineBreakMode = .byTruncatingMiddle
        counterLabel.font = Theme.digits
        counterLabel.textColor = Theme.text
        counterLabel.alignment = .center
        filterLabel.font = Theme.ui
        filterLabel.textColor = Theme.text2
        zoomLabel.font = Theme.digits
        zoomLabel.textColor = Theme.text2
        zoomLabel.alignment = .right
        for seg in [modeSeg, hdrSeg, zoomSeg] {
            seg.font = Theme.ui
            seg.segmentStyle = .rounded
            seg.refusesFirstResponder = true
        }
        modeSeg.selectedSegment = 0
        modeSeg.toolTip = "Return = Edit, Esc = Sort"
        hdrSeg.toolTip = "H"
        zoomSeg.toolTip = "0 = Fit, 1 = 100%"
        filterPopup.font = Theme.ui
        filterPopup.refusesFirstResponder = true
        for b in [openButton, exportButton] {
            b.bezelStyle = .rounded
            b.font = Theme.ui
            b.refusesFirstResponder = true
        }
        exportButton.toolTip = "⌘E"
        exportButton.isHidden = true
        for v in [titleLabel, modeSeg, folderLabel, counterLabel, filterLabel, filterPopup, hdrSeg, zoomSeg, zoomLabel, exportButton, openButton] as [NSView] {
            addSubview(v)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { true }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        let mid = bounds.height / 2
        func place(_ v: NSView, x: CGFloat, width: CGFloat? = nil) {
            let size = v.fittingSize
            v.frame = NSRect(x: x, y: (mid - size.height / 2).rounded(), width: width ?? size.width, height: size.height)
        }
        let leftInset: CGFloat = (window?.styleMask.contains(.fullScreen) ?? false) ? 14 : 84
        place(titleLabel, x: leftInset)
        place(modeSeg, x: titleLabel.frame.maxX + 12)
        let folderX = modeSeg.frame.maxX + 12
        var right = bounds.width - 12
        right -= openButton.fittingSize.width
        place(openButton, x: right)
        if !exportButton.isHidden {
            right -= 6 + exportButton.fittingSize.width
            place(exportButton, x: right)
        }
        right -= 14 + zoomSeg.fittingSize.width
        place(zoomSeg, x: right)
        right -= 50
        place(zoomLabel, x: right, width: 44)
        right -= 10 + hdrSeg.fittingSize.width
        place(hdrSeg, x: right)
        let popupW = max(130, filterPopup.fittingSize.width)
        right -= 14 + popupW
        place(filterPopup, x: right, width: popupW)
        right -= 4 + filterLabel.fittingSize.width
        place(filterLabel, x: right)
        let counterW: CGFloat = 150
        let counterX = max(folderX + 80, min((bounds.width - counterW) / 2, right - counterW - 10))
        place(counterLabel, x: counterX, width: counterW)
        place(folderLabel, x: folderX, width: max(30, counterX - folderX - 10))
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.win.setFill()
        bounds.fill()
        Theme.line.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
}

final class StatusBarView: FlippedView {
    var left = "" { didSet { needsDisplay = true } }
    var middle = "" { didSet { needsDisplay = true } }
    var right = "" { didSet { needsDisplay = true } }
    var middleColor = Theme.text2 { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        Theme.win.setFill()
        bounds.fill()
        Theme.line.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        let mid = bounds.height / 2 + 0.5
        drawText(left, Theme.smallDigits, Theme.text2, x: 12, midY: mid)
        drawText(right, Theme.smallDigits, Theme.text2, x: bounds.width - 12, midY: mid, right: true)
        let w = textSize(middle, Theme.smallDigits).width
        drawText(middle, Theme.smallDigits, middleColor, x: (bounds.width - w) / 2, midY: mid)
    }
}

final class ToastView: FlippedView {
    private var text = ""
    private var dot: NSColor?
    private var token = 0
    var onSizeChange: (() -> Void)?

    var preferredSize: NSSize {
        NSSize(width: ceil(textSize(text, Theme.uiSemibold).width) + (dot == nil ? 32 : 46), height: 32)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ message: String, dot color: NSColor?) {
        text = message
        dot = color
        token += 1
        let mine = token
        alphaValue = 1
        isHidden = false
        onSizeChange?()
        needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.token == mine else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                self.animator().alphaValue = 0
            }, completionHandler: {
                if self.token == mine { self.isHidden = true }
            })
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let body = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: body, xRadius: 8, yRadius: 8)
        Theme.field.withAlphaComponent(0.94).setFill()
        path.fill()
        Theme.line2.setStroke()
        path.lineWidth = 1
        path.stroke()
        var x: CGFloat = 16
        if let dot {
            dot.setFill()
            NSBezierPath(ovalIn: NSRect(x: x, y: bounds.midY - 4, width: 8, height: 8)).fill()
            x += 16
        }
        drawText(text, Theme.uiSemibold, Theme.text, x: x, midY: bounds.midY)
    }
}
