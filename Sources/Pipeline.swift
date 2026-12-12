import CoreImage
import Vision

final class VisionMasks {
    var subjectAll: CIImage?
    var subjects: [CIImage] = []
    var peopleAll: CIImage?
    var people: [CIImage] = []
    var sky: CIImage?
    var skyFraction = 0.0
    var subjectState = State.idle
    var peopleState = State.idle
    var skyState = State.idle

    enum State { case idle, running, done, failed }

    func mask(for kind: MaskKind, instance: Int) -> CIImage? {
        switch kind {
        case .subject: return instance < 0 ? subjectAll : (instance < subjects.count ? subjects[instance] : nil)
        case .people: return instance < 0 ? peopleAll : (instance < people.count ? people[instance] : nil)
        case .sky: return sky
        default: return nil
        }
    }

    func count(for kind: MaskKind) -> Int {
        switch kind {
        case .subject: return subjects.count
        case .people: return people.count
        default: return 0
        }
    }

    func state(for kind: MaskKind) -> State {
        switch kind {
        case .subject: return subjectState
        case .people: return peopleState
        case .sky: return skyState
        default: return .done
        }
    }

    func copy() -> VisionMasks {
        let c = VisionMasks()
        c.subjectAll = subjectAll
        c.subjects = subjects
        c.peopleAll = peopleAll
        c.people = people
        c.sky = sky
        c.skyFraction = skyFraction
        c.subjectState = subjectState
        c.peopleState = peopleState
        c.skyState = skyState
        return c
    }

    func setState(_ s: State, for kind: MaskKind) {
        switch kind {
        case .subject: subjectState = s
        case .people: peopleState = s
        case .sky: skyState = s
        default: break
        }
    }

    func run(_ kind: MaskKind, on image: CGImage) {
        switch kind {
        case .sky:
            let r = SkyDetector.detect(image)
            sky = r?.mask
            skyFraction = r?.fraction ?? 0
            skyState = .done
        case .subject, .people:
            if let r = VisionMasks.detect(kind, in: image) {
                if kind == .people {
                    peopleAll = r.all
                    people = r.instances
                } else {
                    subjectAll = r.all
                    subjects = r.instances
                }
                setState(.done, for: kind)
            } else {
                setState(.failed, for: kind)
            }
        default:
            break
        }
    }

    static func detect(_ kind: MaskKind, in image: CGImage) -> (all: CIImage?, instances: [CIImage])? {
        let handler = VNImageRequestHandler(cgImage: image)
        let request: VNImageBasedRequest = kind == .people ? VNGeneratePersonInstanceMaskRequest() : VNGenerateForegroundInstanceMaskRequest()
        do {
            try handler.perform([request])
            guard let obs = request.results?.first as? VNInstanceMaskObservation else { return (nil, []) }
            let ids = obs.allInstances
            guard !ids.isEmpty else { return (nil, []) }
            let all = CIImage(cvPixelBuffer: try obs.generateScaledMaskForImage(forInstances: ids, from: handler))
            var each: [CIImage] = []
            for id in ids.sorted() {
                each.append(CIImage(cvPixelBuffer: try obs.generateScaledMaskForImage(forInstances: IndexSet(integer: id), from: handler)))
            }
            return (all, each)
        } catch {
            return nil
        }
    }
}

enum BrushRaster {
    private static var cache: [String: CIImage] = [:]
    private static var order: [String] = []
    private static let lock = NSLock()

    static func fingerprint(_ strokes: [Stroke]) -> String {
        var h = Hasher()
        for s in strokes {
            h.combine(s.points.count)
            h.combine(s.radius)
            h.combine(s.erase)
            if let lx = s.points.dropLast().last, let ly = s.points.last {
                h.combine(lx)
                h.combine(ly)
            }
        }
        return "\(strokes.count)-\(h.finalize())"
    }

    static func image(for id: UUID, strokes: [Stroke], size: CGSize, salt: String = "") -> CIImage? {
        guard !strokes.isEmpty else { return nil }
        let long = max(size.width, size.height)
        let bucket: CGFloat = [1024, 2048, 3072, 4096, 6144, 8192].first(where: { $0 >= long * 0.98 }) ?? 8192
        let scale = bucket / long
        let w = max(1, Int((size.width * scale).rounded())), h = max(1, Int((size.height * scale).rounded()))
        let key = "\(id)\(salt)-\(fingerprint(strokes))-\(w)x\(h)"
        lock.lock()
        if let hit = cache[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let longPx = CGFloat(max(w, h))
        for s in strokes {
            var pts: [CGPoint] = []
            pts.reserveCapacity(s.points.count / 2)
            var i = 0
            while i + 1 < s.points.count {
                let px = CGFloat(s.points[i]) * CGFloat(w)
                let py = CGFloat(s.points[i + 1]) * CGFloat(h)
                pts.append(CGPoint(x: px, y: py))
                i += 2
            }
            guard let first = pts.first else { continue }
            let radius = CGFloat(s.radius) * longPx
            ctx.setStrokeColor(gray: s.erase ? 0 : 1, alpha: 1)
            ctx.setFillColor(gray: s.erase ? 0 : 1, alpha: 1)
            if pts.count == 1 {
                ctx.fillEllipse(in: CGRect(x: first.x - radius, y: first.y - radius, width: radius * 2, height: radius * 2))
            } else {
                ctx.setLineWidth(radius * 2)
                ctx.beginPath()
                ctx.addLines(between: pts)
                ctx.strokePath()
            }
        }
        guard let cg = ctx.makeImage() else { return nil }
        let img = CIImage(cgImage: cg).transformed(by: CGAffineTransform(scaleX: size.width / CGFloat(w), y: size.height / CGFloat(h)))
        lock.lock()
        cache[key] = img
        order.append(key)
        while order.count > 6 {
            cache.removeValue(forKey: order.removeFirst())
        }
        lock.unlock()
        return img
    }
}

enum Geometry { case none, rotateOnly, full }

enum Pipeline {
    static let toneKernel: CIColorKernel = CIColorKernel(source: """
    kernel vec4 shotsortTone(__sample s, vec4 a, vec4 b, vec4 g) {
      vec3 c = max(s.rgb, vec3(0.0)) * g.rgb * a.x;
      float L = dot(c, vec3(0.2126, 0.7152, 0.0722));
      if (L > 0.000001) {
        float x = log2(L / 0.18);
        float y = x * (1.0 + a.y);
        y += a.z * 1.5 * smoothstep(0.0, 3.0, x);
        y += a.w * 1.5 * (1.0 - smoothstep(-4.0, 0.0, x));
        y += b.x * smoothstep(1.0, 3.5, x);
        y += b.y * (1.0 - smoothstep(-6.5, -2.5, x));
        float L2 = 0.18 * exp2(y);
        c = c * (L2 / L);
        L = L2;
      }
      float mx = max(c.r, max(c.g, c.b));
      float mn = min(c.r, min(c.g, c.b));
      float sat = mx > 0.000001 ? (mx - mn) / mx : 0.0;
      float f = (1.0 + b.z) * (1.0 + b.w * (1.0 - sat));
      c = vec3(L) + (c - vec3(L)) * f;
      return vec4(max(c, vec3(0.0)), s.a);
    }
    """)!

    static func applyTone(_ adj: Adjust, to img: CIImage) -> CIImage {
        let toneParams: [Param] = [.exposure, .contrast, .highlights, .shadows, .whites, .blacks, .temp, .tint, .vibrance, .saturation]
        guard toneParams.contains(where: { adj[$0] != 0 }) else { return img }
        let t = adj[.temp] / 100, u = adj[.tint] / 100
        var r = pow(2, 0.35 * t), g = pow(2, -0.25 * u), b = pow(2, -0.35 * t)
        let n = 0.2126 * r + 0.7152 * g + 0.0722 * b
        r /= n; g /= n; b /= n
        let a = CIVector(x: pow(2, adj[.exposure]), y: adj[.contrast] / 100 * 0.5, z: adj[.highlights] / 100, w: adj[.shadows] / 100)
        let bv = CIVector(x: adj[.whites] / 100, y: adj[.blacks] / 100, z: adj[.saturation] / 100, w: adj[.vibrance] / 100 * 0.8)
        let gv = CIVector(x: r, y: g, z: b, w: 1)
        return toneKernel.apply(extent: img.extent, arguments: [img, a, bv, gv]) ?? img
    }

    static func applyClarity(_ amount: Double, to img: CIImage, radius: CGFloat) -> CIImage {
        guard abs(amount) > 0.001 else { return img }
        return img.clampedToExtent()
            .applyingFilter("CIUnsharpMask", parameters: [kCIInputRadiusKey: radius, kCIInputIntensityKey: amount / 100 * 0.8])
            .cropped(to: img.extent)
    }

    static func maskImage(_ layer: MaskLayer, extent: CGRect, k: CGFloat, vision: VisionMasks?) -> CIImage? {
        let w = extent.width, h = extent.height
        let longEdge = max(w, h)
        var m: CIImage?
        switch layer.kind {
        case .subject, .people, .sky:
            guard let src = vision?.mask(for: layer.kind, instance: layer.instance) else { return nil }
            var scaled = src.transformed(by: CGAffineTransform(scaleX: w / src.extent.width, y: h / src.extent.height))
            let sigma = layer.feather / 100 * 0.006 * Double(longEdge)
            if sigma > 0.3 {
                scaled = scaled.clampedToExtent().applyingGaussianBlur(sigma: sigma)
            }
            m = scaled
        case let .brush(strokes):
            guard var raster = BrushRaster.image(for: layer.id, strokes: strokes, size: extent.size) else { return nil }
            let avg = strokes.map(\.radius).reduce(0, +) / Double(max(1, strokes.count))
            let sigma = layer.feather / 100 * avg * Double(longEdge) * 0.5
            if sigma > 0.3 {
                raster = raster.clampedToExtent().applyingGaussianBlur(sigma: sigma)
            }
            m = raster
        case let .linear(x0, y0, x1, y1):
            m = CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(x: x0 * w, y: y0 * h),
                "inputPoint1": CIVector(x: x1 * w, y: y1 * h),
                "inputColor0": CIColor(red: 1, green: 1, blue: 1),
                "inputColor1": CIColor(red: 0, green: 0, blue: 0),
            ])?.outputImage
        case let .radial(cx, cy, rx, ry):
            let inner = max(0, min(0.98, 1 - layer.feather / 100))
            m = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: 0, y: 0),
                "inputRadius0": inner * 1000,
                "inputRadius1": 1000,
                "inputColor0": CIColor(red: 1, green: 1, blue: 1),
                "inputColor1": CIColor(red: 0, green: 0, blue: 0),
            ])?.outputImage?
                .transformed(by: CGAffineTransform(scaleX: max(0.0005, rx) * w / 1000, y: max(0.0005, ry) * h / 1000))
                .transformed(by: CGAffineTransform(translationX: cx * w, y: cy * h))
        }
        guard var mask = m else { return nil }
        if layer.invert {
            mask = mask.applyingFilter("CIColorInvert")
        }
        if let refine = layer.refine, !refine.isEmpty {
            let avg = refine.map(\.radius).reduce(0, +) / Double(refine.count)
            let sigma = 0.35 * avg * Double(longEdge)
            func soft(_ img: CIImage) -> CIImage {
                sigma > 0.3 ? img.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: extent) : img
            }
            let adds = refine.filter { !$0.erase }
            let subs = refine.filter { $0.erase }.map { Stroke(points: $0.points, radius: $0.radius, erase: false) }
            if let add = BrushRaster.image(for: layer.id, strokes: adds, size: extent.size, salt: "+") {
                mask = soft(add).applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: mask.cropped(to: extent)])
            }
            if let sub = BrushRaster.image(for: layer.id, strokes: subs, size: extent.size, salt: "-") {
                mask = soft(sub).applyingFilter("CIColorInvert").applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: mask.cropped(to: extent)])
            }
        }
        let amt = max(0, min(1, layer.amount / 100))
        if amt < 0.999 {
            mask = mask.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: amt, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: amt, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: amt, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
        }
        return mask.cropped(to: extent)
    }

    static func applyGeometry(_ img: CIImage, crop: Crop?, frame: CGRect, mode: Geometry) -> CIImage {
        guard mode != .none, let c = crop else { return img }
        var out = img
        if abs(c.angle) > 0.001 {
            let t = CGAffineTransform(translationX: frame.midX, y: frame.midY)
                .rotated(by: -c.angle * .pi / 180)
                .translatedBy(x: -frame.midX, y: -frame.midY)
            out = out.transformed(by: t).cropped(to: frame)
        }
        if mode == .full {
            let r = CGRect(x: frame.minX + c.x * frame.width, y: frame.minY + c.y * frame.height, width: c.w * frame.width, height: c.h * frame.height).integral
            out = out.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
        }
        return out
    }

    static func render(base: CIImage, state: EditState, vision: VisionMasks?, k: CGFloat, overlay: UUID?, geometry: Geometry = .full) -> CIImage {
        let extent = base.extent
        let longEdge = max(extent.width, extent.height)
        var out = applyTone(state.global, to: base)
        out = applyClarity(state.global[.clarity], to: out, radius: max(1.5, 0.012 * longEdge))

        for layer in state.masks where !layer.hidden && !layer.adjust.isNeutral {
            guard let mask = maskImage(layer, extent: extent, k: k, vision: vision) else { continue }
            var adjusted = applyTone(layer.adjust, to: out)
            adjusted = applyClarity(layer.adjust[.clarity], to: adjusted, radius: max(1.5, 0.012 * longEdge))
            out = adjusted.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: out, kCIInputMaskImageKey: mask]).cropped(to: extent)
        }

        let sharpen = state.global[.sharpen] / 100
        if sharpen > 0.001 {
            out = out.clampedToExtent()
                .applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: sharpen * 1.2, kCIInputRadiusKey: max(0.6, 1.6 * k)])
                .cropped(to: extent)
        }

        if let overlay, let layer = state.masks.first(where: { $0.id == overlay }),
           let mask = maskImage(layer, extent: extent, k: k, vision: vision) {
            let raw = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
            let red = CIImage(color: CIColor(red: 0.95, green: 0.1, blue: 0.1, alpha: 1, colorSpace: raw)!).cropped(to: extent)
            let strength = mask.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.6, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 0.6, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0.6, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
            let display = out.applyingFilter("CIColorClamp").applyingFilter("CILinearToSRGBToneCurve")
            let tinted = red.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: display, kCIInputMaskImageKey: strength])
                .applyingFilter("CISRGBToneCurveToLinear")
            out = tinted.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: out, kCIInputMaskImageKey: mask.applyingFilter("CIColorClamp")]).cropped(to: extent)
        }

        out = applyGeometry(out, crop: state.activeCrop, frame: extent, mode: geometry)

        let vignette = state.global[.vignette] / 100
        if abs(vignette) > 0.001 {
            let frame = out.extent
            let diag = (frame.width * frame.width + frame.height * frame.height).squareRoot() / 2
            if let ring = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: frame.midX, y: frame.midY),
                "inputRadius0": diag * 0.45,
                "inputRadius1": diag * 1.0,
                "inputColor0": CIColor(red: 0, green: 0, blue: 0),
                "inputColor1": CIColor(red: 1, green: 1, blue: 1),
            ])?.outputImage?.cropped(to: frame) {
                let shifted = out.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: vignette * 2])
                out = shifted.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: out, kCIInputMaskImageKey: ring]).cropped(to: frame)
            }
        }
        return out
    }

    static func histogram(of image: CIImage, context: CIContext) -> [[Float]] {
        let extent = image.extent
        let scale = min(1, 640 / max(extent.width, extent.height))
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
            .applyingFilter("CILinearToSRGBToneCurve")
            .applyingFilter("CIColorClamp")
        guard let filter = CIFilter(name: "CIAreaHistogram", parameters: [
            kCIInputImageKey: small,
            kCIInputExtentKey: CIVector(cgRect: small.extent),
            "inputCount": 128,
            "inputScale": 1,
        ]), let out = filter.outputImage else { return [] }
        var px = [Float](repeating: 0, count: 128 * 4)
        context.render(out, toBitmap: &px, rowBytes: 128 * 16, bounds: CGRect(x: 0, y: 0, width: 128, height: 1), format: .RGBAf, colorSpace: nil)
        return (0..<3).map { c in (0..<128).map { px[$0 * 4 + c] } }
    }
}
