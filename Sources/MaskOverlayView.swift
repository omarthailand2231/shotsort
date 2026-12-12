import AppKit

final class MaskOverlayView: NSView {
    weak var photo: PhotoView?
    var target: MaskLayer? { didSet { needsDisplay = true } }
    var onChange: ((MaskKind, Phase) -> Void)?
    var onPaint: ((CGPoint, Bool, Phase) -> Void)?
    var toContent: ((CGPoint) -> CGPoint)?
    var fromContent: ((CGPoint) -> CGPoint)?
    var brushRadiusContent: CGFloat = 40 { didSet { needsDisplay = true } }
    var eraseDefault = false { didSet { needsDisplay = true } }
    var brushActive = false { didSet { needsDisplay = true } }

    private enum Handle { case p0, p1, mid, center, rx, ry }
    private var active: Handle?
    private var dragStart: CGPoint = .zero
    private var kindAtStart: MaskKind?
    private var hover: NSPoint?
    private var painting = false
    private var paintErase = false
    private var tracking: NSTrackingArea?

    private var isBrush: Bool { brushActive || (target?.kind.isBrush ?? false) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    private func view(_ nx: Double, _ ny: Double) -> NSPoint {
        guard let photo else { return .zero }
        let c = toContent?(CGPoint(x: nx, y: ny)) ?? CGPoint(x: nx * photo.contentSize.width, y: ny * photo.contentSize.height)
        return photo.viewPoint(forImage: c)
    }

    private func normalized(_ p: NSPoint) -> CGPoint {
        guard let photo else { return .zero }
        let c = photo.imagePoint(forView: p)
        if let fromContent { return fromContent(c) }
        let size = photo.contentSize
        guard size.width > 0, size.height > 0 else { return .zero }
        return CGPoint(x: c.x / size.width, y: c.y / size.height)
    }

    private func handles() -> [(Handle, NSPoint)] {
        guard let kind = target?.kind else { return [] }
        switch kind {
        case let .linear(x0, y0, x1, y1):
            let a = view(x0, y0), b = view(x1, y1)
            return [(.p0, a), (.p1, b), (.mid, NSPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))]
        case let .radial(cx, cy, rx, ry):
            return [(.center, view(cx, cy)), (.rx, view(cx + rx, cy)), (.ry, view(cx, cy + ry))]
        default:
            return []
        }
    }

    private func handle(at p: NSPoint) -> Handle? {
        handles().min(by: { hypot($0.1.x - p.x, $0.1.y - p.y) < hypot($1.1.x - p.x, $1.1.y - p.y) })
            .flatMap { hypot($0.1.x - p.x, $0.1.y - p.y) <= 12 ? $0.0 : nil }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, target != nil || brushActive else { return nil }
        let p = convert(point, from: superview)
        if isBrush { return bounds.contains(p) ? self : nil }
        return handle(at: p) != nil ? self : nil
    }

    override func scrollWheel(with event: NSEvent) { photo?.scrollWheel(with: event) }
    override func magnify(with event: NSEvent) { photo?.magnify(with: event) }

    override func mouseMoved(with event: NSEvent) {
        hover = convert(event.locationInWindow, from: nil)
        if isBrush { needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) {
        hover = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if isBrush {
            painting = true
            paintErase = eraseDefault || event.modifierFlags.contains(.option)
            hover = p
            onPaint?(normalized(p), paintErase, .began)
            needsDisplay = true
            return
        }
        active = handle(at: p)
        dragStart = normalized(p)
        kindAtStart = target?.kind
        if active != nil, let k = target?.kind { onChange?(k, .began) }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if painting {
            hover = p
            onPaint?(normalized(p), paintErase, .changed)
            needsDisplay = true
            return
        }
        guard let active, let start = kindAtStart else { return }
        let n = normalized(p)
        let dx = n.x - dragStart.x, dy = n.y - dragStart.y
        var next = start
        switch (start, active) {
        case let (.linear(_, _, x1, y1), .p0):
            next = .linear(x0: n.x, y0: n.y, x1: x1, y1: y1)
        case let (.linear(x0, y0, _, _), .p1):
            next = .linear(x0: x0, y0: y0, x1: n.x, y1: n.y)
        case let (.linear(x0, y0, x1, y1), .mid):
            next = .linear(x0: x0 + dx, y0: y0 + dy, x1: x1 + dx, y1: y1 + dy)
        case let (.radial(_, _, rx, ry), .center):
            next = .radial(cx: n.x, cy: n.y, rx: rx, ry: ry)
        case let (.radial(cx, cy, _, ry), .rx):
            next = .radial(cx: cx, cy: cy, rx: max(0.01, abs(n.x - cx)), ry: ry)
        case let (.radial(cx, cy, rx, _), .ry):
            next = .radial(cx: cx, cy: cy, rx: rx, ry: max(0.01, abs(n.y - cy)))
        default:
            break
        }
        target?.kind = next
        onChange?(next, .changed)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if painting {
            painting = false
            onPaint?(normalized(convert(event.locationInWindow, from: nil)), paintErase, .ended)
            needsDisplay = true
            return
        }
        if active != nil, let k = target?.kind { onChange?(k, .ended) }
        active = nil
        kindAtStart = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let kind = target?.kind ?? (brushActive ? MaskKind.brush(strokes: []) : nil) else { return }
        let dark = NSColor(white: 0, alpha: 0.55)
        let light = NSColor(white: 1, alpha: 0.95)
        func strokeTwice(_ path: NSBezierPath) {
            path.lineWidth = 3
            dark.setStroke()
            path.stroke()
            path.lineWidth = 1.2
            light.setStroke()
            path.stroke()
        }
        func dot(_ p: NSPoint, filled: Bool) {
            let r = NSRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)
            let path = NSBezierPath(ovalIn: r)
            dark.setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: -1.5, dy: -1.5)).fill()
            (filled ? Theme.accent : NSColor.white).setFill()
            path.fill()
            light.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
        if brushActive, !kind.isBrush {
            drawBrushCursor(strokeTwice)
            return
        }
        switch kind {
        case let .linear(x0, y0, x1, y1):
            let a = view(x0, y0), b = view(x1, y1)
            let dx = b.x - a.x, dy = b.y - a.y
            let len = max(1, hypot(dx, dy))
            let px = -dy / len * 4000, py = dx / len * 4000
            for (p, dashed) in [(a, false), (b, true), (NSPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), true)] {
                let line = NSBezierPath()
                line.move(to: NSPoint(x: p.x - px, y: p.y - py))
                line.line(to: NSPoint(x: p.x + px, y: p.y + py))
                if dashed { line.setLineDash([6, 5], count: 2, phase: 0) }
                strokeTwice(line)
            }
            dot(a, filled: true)
            dot(b, filled: false)
            dot(NSPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), filled: false)
        case let .radial(cx, cy, rx, ry):
            let c = view(cx, cy), ex = view(cx + rx, cy), ey = view(cx, cy + ry)
            let w = hypot(ex.x - c.x, ex.y - c.y), h = hypot(ey.x - c.x, ey.y - c.y)
            strokeTwice(NSBezierPath(ovalIn: NSRect(x: c.x - w, y: c.y - h, width: w * 2, height: h * 2)))
            dot(c, filled: true)
            dot(ex, filled: false)
            dot(ey, filled: false)
        case .brush:
            drawBrushCursor(strokeTwice)
        default:
            break
        }
    }

    private func drawBrushCursor(_ strokeTwice: (NSBezierPath) -> Void) {
        guard let hover, let photo else { return }
        let r = max(2, brushRadiusContent * photo.viewScale)
        strokeTwice(NSBezierPath(ovalIn: NSRect(x: hover.x - r, y: hover.y - r, width: r * 2, height: r * 2)))
        let erasing = painting ? paintErase : (eraseDefault || NSEvent.modifierFlags.contains(.option))
        let mark = NSBezierPath()
        mark.move(to: NSPoint(x: hover.x - 4, y: hover.y))
        mark.line(to: NSPoint(x: hover.x + 4, y: hover.y))
        if !erasing {
            mark.move(to: NSPoint(x: hover.x, y: hover.y - 4))
            mark.line(to: NSPoint(x: hover.x, y: hover.y + 4))
        }
        strokeTwice(mark)
    }
}
