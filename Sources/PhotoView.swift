import AppKit
import CoreImage
import MetalKit

final class PhotoView: MTKView {
    private let commandQueue: MTLCommandQueue
    private let ciContext: CIContext
    private(set) var source: CIImage?
    private(set) var logicalSize: CGSize = .zero
    private(set) var contentSize: CGSize = .zero
    var contentSizeFor: ((CGSize) -> CGSize)?
    private var sourceHeadroom: Float = 1
    private(set) var scale: CGFloat = 1
    private var center: CGPoint = .zero
    private(set) var fitMode = true
    private var lastDrag: NSPoint?
    private var cursorPushed = false
    var onZoomChange: (() -> Void)?
    var provider: ((CIImage, CGFloat) -> (CIImage, CGFloat))?
    var onFrameTime: ((Double) -> Void)?
    var hdr = true {
        didSet {
            configureLayer()
            needsDisplay = true
        }
    }

    init(device: MTLDevice) {
        commandQueue = device.makeCommandQueue()!
        ciContext = CIContext(mtlCommandQueue: commandQueue, options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
        super.init(frame: .zero, device: device)
        colorPixelFormat = .rgba16Float
        framebufferOnly = false
        isPaused = true
        enableSetNeedsDisplay = true
        autoResizeDrawable = true
        configureLayer()
    }

    required init(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        configureLayer()
    }

    private func configureLayer() {
        guard let metal = layer as? CAMetalLayer else { return }
        metal.wantsExtendedDynamicRangeContent = hdr
        metal.colorspace = PhotoStore.space
        metal.isOpaque = true
    }

    var pixelScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }
    var zoomPercent: Int { Int((currentScale * pixelScale * 100).rounded()) }
    var isActualSize: Bool { !fitMode && abs(scale * pixelScale - 1) < 0.001 }
    var displayHeadroom: CGFloat { window?.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1 }
    var potentialHeadroom: CGFloat { window?.screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1 }

    private var currentScale: CGFloat { fitMode ? fitScale() : scale }

    func refresh() {
        needsDisplay = true
    }

    func show(_ image: CIImage?, size: CGSize, headroom: Float, reset: Bool) {
        var display = image
        if let img = image, size.width > 0, size.height > 0,
           abs(img.extent.width - size.width) > 0.5 || abs(img.extent.height - size.height) > 0.5 {
            display = img.transformed(by: CGAffineTransform(scaleX: size.width / img.extent.width, y: size.height / img.extent.height))
        }
        let newContent = contentSizeFor?(size) ?? size
        let sizeChanged = newContent != contentSize
        source = display
        sourceHeadroom = headroom
        logicalSize = size
        contentSize = newContent
        if reset || sizeChanged {
            fitMode = true
        }
        if fitMode { applyFit() } else { clampCenter() }
        finish()
    }

    private func fitScale() -> CGFloat {
        guard contentSize.width > 0, contentSize.height > 0, bounds.width > 0, bounds.height > 0 else { return 1 }
        return min(bounds.width / contentSize.width, bounds.height / contentSize.height)
    }

    private func applyFit() {
        scale = fitScale()
        center = CGPoint(x: contentSize.width / 2, y: contentSize.height / 2)
    }

    var viewScale: CGFloat {
        if fitMode { applyFit() }
        return scale
    }

    func contentChanged(reset: Bool) {
        let newContent = contentSizeFor?(logicalSize) ?? logicalSize
        let changed = newContent != contentSize
        contentSize = newContent
        if reset || changed { fitMode = true }
        if fitMode { applyFit() } else { clampCenter() }
        finish()
    }

    private func finish() {
        needsDisplay = true
        onZoomChange?()
    }

    private func clampCenter() {
        let halfW = bounds.width / 2 / scale
        let halfH = bounds.height / 2 / scale
        center.x = contentSize.width <= halfW * 2 ? contentSize.width / 2 : min(max(center.x, halfW), contentSize.width - halfW)
        center.y = contentSize.height <= halfH * 2 ? contentSize.height / 2 : min(max(center.y, halfH), contentSize.height - halfH)
    }

    private func imagePoint(_ p: NSPoint) -> CGPoint {
        CGPoint(x: center.x + (p.x - bounds.midX) / scale, y: center.y + (p.y - bounds.midY) / scale)
    }

    func imagePoint(forView p: NSPoint) -> CGPoint {
        if fitMode { applyFit() }
        return imagePoint(p)
    }

    func viewPoint(forImage p: CGPoint) -> NSPoint {
        if fitMode { applyFit() }
        return NSPoint(x: bounds.midX + (p.x - center.x) * scale, y: bounds.midY + (p.y - center.y) * scale)
    }

    func zoomToFit() {
        fitMode = true
        applyFit()
        finish()
    }

    func zoomToActual(at point: NSPoint?) {
        setScale(1 / pixelScale, at: point)
    }

    func zoom(by factor: CGFloat, at point: NSPoint?) {
        if fitMode { applyFit() }
        setScale(scale * factor, at: point)
    }

    private func setScale(_ wanted: CGFloat, at point: NSPoint?) {
        guard source != nil else { return }
        if fitMode { applyFit() }
        let minScale = fitScale()
        let maxScale = max(8 / pixelScale, minScale)
        let target = min(max(wanted, minScale), maxScale)
        if target <= minScale * 1.0001 {
            zoomToFit()
            return
        }
        let anchor = point ?? NSPoint(x: bounds.midX, y: bounds.midY)
        let fixed = imagePoint(anchor)
        scale = target
        fitMode = false
        center = CGPoint(x: fixed.x - (anchor.x - bounds.midX) / target, y: fixed.y - (anchor.y - bounds.midY) / target)
        clampCenter()
        finish()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if fitMode { applyFit() } else { clampCenter() }
        needsDisplay = true
        onZoomChange?()
    }

    override func scrollWheel(with event: NSEvent) {
        guard source != nil else { return }
        let zoomModifier = event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option)
        if event.hasPreciseScrollingDeltas && !zoomModifier {
            guard !fitMode else { return }
            center.x -= event.scrollingDeltaX / scale
            center.y += event.scrollingDeltaY / scale
            clampCenter()
            finish()
            return
        }
        var dy = event.scrollingDeltaY
        if event.isDirectionInvertedFromDevice { dy = -dy }
        let step = event.hasPreciseScrollingDeltas ? dy * 0.01 : dy * 0.2
        zoom(by: exp(step), at: convert(event.locationInWindow, from: nil))
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, at: convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2 {
            if fitMode { zoomToActual(at: p) } else { zoomToFit() }
            return
        }
        lastDrag = p
        if !fitMode, !cursorPushed {
            NSCursor.closedHand.push()
            cursorPushed = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let last = lastDrag, !fitMode else { return }
        let p = convert(event.locationInWindow, from: nil)
        center.x -= (p.x - last.x) / scale
        center.y -= (p.y - last.y) / scale
        lastDrag = p
        clampCenter()
        finish()
    }

    override func mouseUp(with event: NSEvent) {
        lastDrag = nil
        if cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let drawable = currentDrawable, let buffer = commandQueue.makeCommandBuffer() else { return }
        let size = drawableSize
        let px = bounds.width > 0 ? size.width / bounds.width : pixelScale
        if fitMode { applyFit() }
        let canvas = CGRect(origin: .zero, size: size)
        var out = CIImage(color: CIColor(color: Theme.view) ?? CIColor.black).cropped(to: canvas)
        if let src = source {
            let s = scale * px
            let (img0, k) = provider?(src, s) ?? (src, 1)
            let rel = s / k
            let t = CGAffineTransform(translationX: size.width / 2, y: size.height / 2)
                .scaledBy(x: rel, y: rel)
                .translatedBy(x: -center.x * k, y: -center.y * k)
            var img = rel >= 2 ? img0.samplingNearest().transformed(by: t) : img0.transformed(by: t, highQualityDownsample: rel < 0.999)
            if hdr {
                let target = Float(displayHeadroom)
                if sourceHeadroom > target + 0.01, let f = CIFilter(name: "CIToneMapHeadroom") {
                    f.setValue(img, forKey: kCIInputImageKey)
                    f.setValue(sourceHeadroom, forKey: "inputSourceHeadroom")
                    f.setValue(target, forKey: "inputTargetHeadroom")
                    img = f.outputImage ?? img
                }
            } else {
                img = img.applyingFilter("CIColorClamp")
            }
            out = img.cropped(to: canvas).composited(over: out)
        }
        ciContext.render(out, to: drawable.texture, commandBuffer: buffer, bounds: canvas, colorSpace: PhotoStore.space)
        if let report = onFrameTime {
            buffer.addCompletedHandler { b in
                let ms = (b.gpuEndTime - b.gpuStartTime) * 1000
                DispatchQueue.main.async { report(ms) }
            }
        }
        buffer.present(drawable)
        buffer.commit()
    }
}
