import AppKit

enum Phase { case began, changed, ended }

class RowView: FlippedView {
    var rowHeight: CGFloat { 28 }

    override func draw(_ dirtyRect: NSRect) {
        Theme.panel.setFill()
        bounds.fill()
    }
}

final class FormContent: PanelContent {
    private(set) var rows: [RowView] = []
    var onHeightChange: (() -> Void)?
    private let pad: CGFloat = 6

    override var contentHeight: CGFloat { rows.reduce(pad * 2) { $0 + $1.rowHeight } }

    func setRows(_ newRows: [RowView]) {
        let before = contentHeight
        rows.forEach { $0.removeFromSuperview() }
        rows = newRows
        rows.forEach { addSubview($0) }
        needsLayout = true
        if contentHeight != before { onHeightChange?() }
    }

    override func layout() {
        super.layout()
        var y = pad
        for r in rows {
            r.frame = NSRect(x: 0, y: y, width: bounds.width, height: r.rowHeight)
            y += r.rowHeight
        }
    }
}

final class SliderRow: RowView {
    let title: String
    let range: ClosedRange<Double>
    let defaultValue: Double
    let format: (Double) -> String
    let step: Double
    var value: Double { didSet { needsDisplay = true } }
    var onChange: ((Double, Phase) -> Void)?
    private var dragging = false

    init(title: String, range: ClosedRange<Double>, value: Double, defaultValue: Double = 0, step: Double = 1, format: @escaping (Double) -> String) {
        self.title = title
        self.range = range
        self.value = value
        self.defaultValue = defaultValue
        self.step = step
        self.format = format
        super.init(frame: .zero)
    }

    convenience init(param: Param, value: Double) {
        self.init(title: param.title, range: param.range, value: value, step: param.step, format: param.format)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var rowHeight: CGFloat { 36 }

    private var track: NSRect { NSRect(x: 14, y: 25, width: bounds.width - 28, height: 3) }

    private func x(for v: Double) -> CGFloat {
        track.minX + track.width * CGFloat((v - range.lowerBound) / (range.upperBound - range.lowerBound))
    }

    private func value(at px: CGFloat) -> Double {
        let t = Double(max(0, min(1, (px - track.minX) / track.width)))
        let raw = range.lowerBound + t * (range.upperBound - range.lowerBound)
        let snapped = (raw / step).rounded() * step
        return abs(snapped - defaultValue) < step * 0.6 ? defaultValue : min(range.upperBound, max(range.lowerBound, snapped))
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let changed = abs(value - defaultValue) > step * 0.01
        drawText(title, Theme.ui, changed ? Theme.text : Theme.text2, x: 14, midY: 12)
        drawText(format(value), Theme.digits, changed ? Theme.text : Theme.text3, x: bounds.width - 14, midY: 12, right: true)
        Theme.track.setFill()
        NSBezierPath(roundedRect: track, xRadius: 1.5, yRadius: 1.5).fill()
        let zero = x(for: min(max(defaultValue, range.lowerBound), range.upperBound))
        let at = x(for: value)
        if changed {
            Theme.accent.setFill()
            NSRect(x: min(zero, at), y: track.minY, width: abs(at - zero), height: track.height).fill()
        }
        if range.lowerBound < defaultValue {
            Theme.line2.setFill()
            NSRect(x: zero - 0.5, y: track.minY - 3, width: 1, height: track.height + 6).fill()
        }
        let knob = NSRect(x: at - 6, y: track.midY - 6, width: 12, height: 12)
        (dragging ? Theme.text : NSColor(hex: 0xd8d8db)).setFill()
        NSBezierPath(ovalIn: knob).fill()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            value = defaultValue
            onChange?(value, .began)
            onChange?(value, .changed)
            onChange?(value, .ended)
            return
        }
        dragging = true
        onChange?(value, .began)
        set(event)
    }

    override func mouseDragged(with event: NSEvent) {
        set(event)
    }

    override func mouseUp(with event: NSEvent) {
        dragging = false
        needsDisplay = true
        onChange?(value, .ended)
    }

    private func set(_ event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let v = value(at: p.x)
        if v != value {
            value = v
            onChange?(v, .changed)
        }
    }
}

final class ButtonsRow: RowView {
    struct Item {
        let title: String
        let enabled: Bool
        let action: () -> Void
    }

    private let items: [Item]
    private var pressed: Int?

    init(_ items: [Item]) {
        self.items = items
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var rowHeight: CGFloat { 32 }

    private func rect(_ i: Int) -> NSRect {
        let gap: CGFloat = 6
        let w = (bounds.width - 28 - gap * CGFloat(items.count - 1)) / CGFloat(items.count)
        return NSRect(x: 14 + CGFloat(i) * (w + gap), y: 4, width: w, height: 24)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        for (i, item) in items.enumerated() {
            let r = rect(i).insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
            (pressed == i ? Theme.accent : Theme.win).setFill()
            path.fill()
            Theme.line2.setStroke()
            path.lineWidth = 1
            path.stroke()
            let color = item.enabled ? (pressed == i ? NSColor.white : Theme.text) : Theme.text3
            let w = textSize(item.title, Theme.ui).width
            drawText(item.title, Theme.ui, color, x: r.midX - w / 2, midY: r.midY)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let i = items.indices.first(where: { rect($0).contains(p) }), items[i].enabled else { return }
        pressed = i
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let i = pressed else { return }
        pressed = nil
        needsDisplay = true
        let p = convert(event.locationInWindow, from: nil)
        if rect(i).contains(p) { items[i].action() }
    }
}

final class ToggleRow: RowView {
    let title: String
    let hint: String?
    var isOn: Bool { didSet { needsDisplay = true } }
    var onChange: ((Bool) -> Void)?

    init(title: String, isOn: Bool, hint: String? = nil) {
        self.title = title
        self.isOn = isOn
        self.hint = hint
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var rowHeight: CGFloat { 26 }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let box = NSRect(x: 14.5, y: bounds.midY - 7, width: 14, height: 14)
        let path = NSBezierPath(roundedRect: box, xRadius: 3.5, yRadius: 3.5)
        (isOn ? Theme.accent : Theme.field).setFill()
        path.fill()
        (isOn ? Theme.accent : Theme.line2).setStroke()
        path.lineWidth = 1
        path.stroke()
        if isOn {
            let check = NSBezierPath()
            check.move(to: NSPoint(x: box.minX + 3.5, y: box.midY))
            check.line(to: NSPoint(x: box.minX + 6, y: box.maxY - 3.5))
            check.line(to: NSPoint(x: box.maxX - 3, y: box.minY + 3.5))
            check.lineWidth = 1.8
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            NSColor.white.setStroke()
            check.stroke()
        }
        drawText(title, Theme.ui, Theme.text, x: 36, midY: bounds.midY)
        if let hint {
            drawKeycap(hint, x: bounds.width - 14 - max(20, ceil(textSize(hint, Theme.keycap).width) + 10), midY: bounds.midY)
        }
    }

    override func mouseDown(with event: NSEvent) {
        isOn.toggle()
        onChange?(isOn)
    }
}

final class ChoiceRow: RowView {
    let title: String
    let options: [String]
    var selected: Int { didSet { needsDisplay = true } }
    var onChange: ((Int) -> Void)?

    init(title: String, options: [String], selected: Int) {
        self.title = title
        self.options = options
        self.selected = selected
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var rowHeight: CGFloat { 30 }

    private func rect(_ i: Int) -> NSRect {
        let pad: CGFloat = title.isEmpty ? 12 : 16
        let widths = options.map { max(28, ceil(textSize($0, Theme.ui).width) + pad) }
        let total = widths.reduce(0, +) + 4
        var x = bounds.width - 14 - total + 2
        for j in 0..<i { x += widths[j] }
        return NSRect(x: x, y: bounds.midY - 10, width: widths[i], height: 20)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawText(title, Theme.ui, Theme.text2, x: 14, midY: bounds.midY)
        guard !options.isEmpty else { return }
        let first = rect(0), last = rect(options.count - 1)
        let bg = NSRect(x: first.minX - 2, y: first.minY - 2, width: last.maxX - first.minX + 4, height: first.height + 4)
        Theme.hover.setFill()
        NSBezierPath(roundedRect: bg, xRadius: 6, yRadius: 6).fill()
        for (i, o) in options.enumerated() {
            let r = rect(i)
            if i == selected {
                Theme.selDim.setFill()
                NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
            }
            let w = textSize(o, Theme.ui).width
            drawText(o, Theme.ui, i == selected ? Theme.text : Theme.text2, x: r.midX - w / 2, midY: r.midY)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let i = options.indices.first(where: { rect($0).contains(p) }), i != selected {
            selected = i
            onChange?(i)
        }
    }
}

final class LabelRow: RowView {
    let text: String
    let color: NSColor
    let height: CGFloat

    init(_ text: String, color: NSColor = Theme.text3, height: CGFloat = 24) {
        self.text = text
        self.color = color
        self.height = height
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var rowHeight: CGFloat { height }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawText(text, Theme.smallSemibold, color, in: NSRect(x: 14, y: 0, width: bounds.width - 28, height: bounds.height))
    }
}

final class MaskRowView: RowView {
    let layer0: MaskLayer
    let selected: Bool
    let status: String?
    var onSelect: (() -> Void)?
    var onToggleHidden: (() -> Void)?
    var onDelete: (() -> Void)?

    init(layer: MaskLayer, selected: Bool, status: String?) {
        self.layer0 = layer
        self.selected = selected
        self.status = status
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var rowHeight: CGFloat { 36 }

    private var deleteRect: NSRect { NSRect(x: bounds.width - 34, y: bounds.midY - 10, width: 20, height: 20) }
    private var eyeRect: NSRect { NSRect(x: bounds.width - 58, y: bounds.midY - 10, width: 20, height: 20) }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let r = NSRect(x: 6, y: 2, width: bounds.width - 12, height: bounds.height - 4)
        if selected {
            Theme.selDim.setFill()
            NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        }
        let kw = drawKeycap(layer0.kind.badge, x: 14, midY: bounds.midY)
        let textColor = layer0.hidden ? Theme.text3 : Theme.text
        var detail = status ?? (layer0.adjust.isNeutral ? "no changes yet" : "\(layer0.adjust.count) change\(layer0.adjust.count == 1 ? "" : "s")")
        if layer0.hidden { detail = "hidden" }
        let nameW = bounds.width - 14 - kw - 10 - 70
        drawText(layer0.title, Theme.ui, textColor, in: NSRect(x: 14 + kw + 8, y: 3, width: nameW, height: 16))
        drawText(detail, Theme.small, Theme.text3, in: NSRect(x: 14 + kw + 8, y: 18, width: nameW, height: 14))
        let eye = layer0.hidden ? "○" : "●"
        drawText(eye, Theme.small, layer0.hidden ? Theme.text3 : Theme.text2, x: eyeRect.midX - textSize(eye, Theme.small).width / 2, midY: eyeRect.midY)
        drawText("×", NSFont.systemFont(ofSize: 15), Theme.text2, x: deleteRect.midX - textSize("×", NSFont.systemFont(ofSize: 15)).width / 2, midY: deleteRect.midY)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if deleteRect.contains(p) {
            onDelete?()
        } else if eyeRect.contains(p) {
            onToggleHidden?()
        } else {
            onSelect?()
        }
    }
}

final class HistogramView: RowView {
    var bins: [[Float]] = [] { didSet { needsDisplay = true } }
    var caption = "" { didSet { needsDisplay = true } }

    override var rowHeight: CGFloat { 122 }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let box = NSRect(x: 14, y: 6, width: bounds.width - 28, height: 84)
        Theme.field.setFill()
        NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
        if bins.count == 3, let n = bins.first?.count, n > 1 {
            let inner = box.insetBy(dx: 2, dy: 2)
            let peak = max(0.0001, bins.flatMap { $0.dropFirst().dropLast() }.max() ?? 0.0001)
            let colors = [NSColor(srgbRed: 1, green: 0.25, blue: 0.25, alpha: 0.6), NSColor(srgbRed: 0.25, green: 1, blue: 0.35, alpha: 0.6), NSColor(srgbRed: 0.3, green: 0.5, blue: 1, alpha: 0.6)]
            NSGraphicsContext.current?.saveGraphicsState()
            NSGraphicsContext.current?.compositingOperation = .plusLighter
            for c in 0..<3 {
                let path = NSBezierPath()
                path.move(to: NSPoint(x: inner.minX, y: inner.maxY))
                for i in 0..<n {
                    let v = CGFloat(min(1, bins[c][i] / peak))
                    path.line(to: NSPoint(x: inner.minX + inner.width * CGFloat(i) / CGFloat(n - 1), y: inner.maxY - v * inner.height))
                }
                path.line(to: NSPoint(x: inner.maxX, y: inner.maxY))
                path.close()
                colors[c].setFill()
                path.fill()
            }
            NSGraphicsContext.current?.restoreGraphicsState()
            let lowClip = bins.map { $0.first ?? 0 }.max() ?? 0
            let highClip = bins.map { $0.last ?? 0 }.max() ?? 0
            let clipText = String(format: "Shadows clipped %.1f%%   Highlights clipped %.1f%%", lowClip * 100, highClip * 100)
            drawText(clipText, Theme.small, (lowClip > 0.01 || highClip > 0.01) ? Theme.warn : Theme.text3, in: NSRect(x: 14, y: 92, width: bounds.width - 28, height: 14))
        }
        drawText(caption, Theme.small, Theme.text2, in: NSRect(x: 14, y: 106, width: bounds.width - 28, height: 14))
    }
}
