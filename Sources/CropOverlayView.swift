import AppKit

final class CropOverlayView: NSView {
    weak var photo: PhotoView?
    var crop = Crop() { didSet { needsDisplay = true } }
    var onChange: ((Crop, Phase) -> Void)?
    var onDone: (() -> Void)?

    private enum Handle { case move, left, right, top, bottom, tl, tr, bl, br }
    private var active: Handle?
    private var startCrop = Crop()
    private var startPoint = CGPoint.zero

    private var size: CGSize { photo?.contentSize ?? .zero }

    private func viewRect() -> NSRect {
        guard let photo else { return .zero }
        let r = crop.pixelRect(in: size)
        let a = photo.viewPoint(forImage: CGPoint(x: r.minX, y: r.minY))
        let b = photo.viewPoint(forImage: CGPoint(x: r.maxX, y: r.maxY))
        return NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    private func normalized(_ p: NSPoint) -> CGPoint {
        guard let photo, size.width > 0, size.height > 0 else { return .zero }
        let c = photo.imagePoint(forView: p)
        return CGPoint(x: c.x / size.width, y: c.y / size.height)
    }

    private func handle(at p: NSPoint) -> Handle? {
        let r = viewRect()
        let t: CGFloat = 14
        let nearL = abs(p.x - r.minX) < t, nearR = abs(p.x - r.maxX) < t
        let nearB = abs(p.y - r.minY) < t, nearT = abs(p.y - r.maxY) < t
        let inX = p.x > r.minX - t && p.x < r.maxX + t, inY = p.y > r.minY - t && p.y < r.maxY + t
        if nearL && nearT { return .tl }
        if nearR && nearT { return .tr }
        if nearL && nearB { return .bl }
        if nearR && nearB { return .br }
        if crop.aspect == 0 {
            if nearL && inY { return .left }
            if nearR && inY { return .right }
            if nearT && inX { return .top }
            if nearB && inX { return .bottom }
        }
        if r.contains(p) { return .move }
        return nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        return bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func scrollWheel(with event: NSEvent) { photo?.scrollWheel(with: event) }
    override func magnify(with event: NSEvent) { photo?.magnify(with: event) }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2, viewRect().contains(p) {
            onDone?()
            return
        }
        active = handle(at: p)
        startCrop = crop
        startPoint = normalized(p)
        if active != nil { onChange?(crop, .began) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let active else { return }
        let n = normalized(convert(event.locationInWindow, from: nil))
        let dx = Double(n.x - startPoint.x), dy = Double(n.y - startPoint.y)
        var c = startCrop
        let minSide = 0.03
        switch active {
        case .move:
            c.x = startCrop.x + dx
            c.y = startCrop.y + dy
            c.x = min(max(0, c.x), 1 - c.w)
            c.y = min(max(0, c.y), 1 - c.h)
            if !c.fits(imageSize: size) { c = c.constrained(imageSize: size) }
        case .left:
            let right = startCrop.x + startCrop.w
            c.x = min(right - minSide, max(0, startCrop.x + dx))
            c.w = right - c.x
        case .right:
            c.w = max(minSide, min(1 - startCrop.x, startCrop.w + dx))
        case .bottom:
            let top = startCrop.y + startCrop.h
            c.y = min(top - minSide, max(0, startCrop.y + dy))
            c.h = top - c.y
        case .top:
            c.h = max(minSide, min(1 - startCrop.y, startCrop.h + dy))
        case .tl, .tr, .bl, .br:
            let anchorX = (active == .tl || active == .bl) ? startCrop.x + startCrop.w : startCrop.x
            let anchorY = (active == .bl || active == .br) ? startCrop.y + startCrop.h : startCrop.y
            var w = abs(Double(n.x) - anchorX)
            var h = abs(Double(n.y) - anchorY)
            if let ratio = startCrop.aspectRatio(imageSize: size) {
                let norm = Double(ratio * size.height / max(1, size.width))
                if w / max(h, 0.0001) > norm { h = w / norm } else { w = h * norm }
            }
            w = max(minSide, w)
            h = max(minSide, h)
            c.w = w
            c.h = h
            c.x = (active == .tl || active == .bl) ? anchorX - w : anchorX
            c.y = (active == .bl || active == .br) ? anchorY - h : anchorY
            if c.x < 0 || c.y < 0 || c.x + c.w > 1 || c.y + c.h > 1 || !c.fits(imageSize: size) {
                var lo = 0.0, hi = 1.0
                for _ in 0..<24 {
                    let mid = (lo + hi) / 2
                    var t = c
                    t.w = c.w * mid
                    t.h = c.h * mid
                    t.x = (active == .tl || active == .bl) ? anchorX - t.w : anchorX
                    t.y = (active == .bl || active == .br) ? anchorY - t.h : anchorY
                    if t.x >= 0 && t.y >= 0 && t.x + t.w <= 1 && t.y + t.h <= 1 && t.fits(imageSize: size) { lo = mid } else { hi = mid }
                }
                c.w *= lo
                c.h *= lo
                c.x = (active == .tl || active == .bl) ? anchorX - c.w : anchorX
                c.y = (active == .bl || active == .br) ? anchorY - c.h : anchorY
            }
        }
        if active != .move, !c.fits(imageSize: size) { c = c.constrained(imageSize: size) }
        crop = c
        onChange?(c, .changed)
    }

    override func mouseUp(with event: NSEvent) {
        if active != nil { onChange?(crop, .ended) }
        active = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = viewRect()
        let shade = NSBezierPath(rect: bounds)
        shade.append(NSBezierPath(rect: r).reversed)
        NSColor(white: 0, alpha: 0.6).setFill()
        shade.fill()
        NSColor(white: 1, alpha: 0.28).setStroke()
        for i in 1...2 {
            let f = CGFloat(i) / 3
            let v = NSBezierPath()
            v.move(to: NSPoint(x: r.minX + r.width * f, y: r.minY))
            v.line(to: NSPoint(x: r.minX + r.width * f, y: r.maxY))
            v.move(to: NSPoint(x: r.minX, y: r.minY + r.height * f))
            v.line(to: NSPoint(x: r.maxX, y: r.minY + r.height * f))
            v.lineWidth = 1
            v.stroke()
        }
        let border = NSBezierPath(rect: r.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1
        NSColor(white: 1, alpha: 0.9).setStroke()
        border.stroke()
        let l: CGFloat = 18
        let corners = NSBezierPath()
        for (p, sx, sy) in [(NSPoint(x: r.minX, y: r.minY), 1.0, 1.0), (NSPoint(x: r.maxX, y: r.minY), -1.0, 1.0),
                            (NSPoint(x: r.minX, y: r.maxY), 1.0, -1.0), (NSPoint(x: r.maxX, y: r.maxY), -1.0, -1.0)] {
            corners.move(to: NSPoint(x: p.x + CGFloat(sx) * l, y: p.y))
            corners.line(to: p)
            corners.line(to: NSPoint(x: p.x, y: p.y + CGFloat(sy) * l))
        }
        if crop.aspect == 0 {
            for p in [NSPoint(x: r.midX, y: r.minY), NSPoint(x: r.midX, y: r.maxY)] {
                corners.move(to: NSPoint(x: p.x - l / 2, y: p.y))
                corners.line(to: NSPoint(x: p.x + l / 2, y: p.y))
            }
            for p in [NSPoint(x: r.minX, y: r.midY), NSPoint(x: r.maxX, y: r.midY)] {
                corners.move(to: NSPoint(x: p.x, y: p.y - l / 2))
                corners.line(to: NSPoint(x: p.x, y: p.y + l / 2))
            }
        }
        corners.lineWidth = 4
        NSColor.white.setStroke()
        corners.stroke()
    }
}
