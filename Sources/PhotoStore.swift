import AppKit
import CoreImage
import ImageIO
import Metal

enum RenderMode: Hashable {
    case hdr, sdr
    var other: RenderMode { self == .hdr ? .sdr : .hdr }
    var label: String { self == .hdr ? "HDR" : "SDR" }
}

struct FullKey: Hashable {
    let url: URL
    let mode: RenderMode
    var noise = Noise()
}

struct FullImage {
    let image: CIImage
    let headroom: Float
    let decodeMs: Int
}

struct PhotoInfo {
    var pixelSize = CGSize.zero
    var camera = "—"
    var lens = "—"
    var focal = "—"
    var aperture = "—"
    var shutter = "—"
    var iso = "—"
    var exposure = "—"
    var taken = "—"
    var fileSize: Int64 = 0

    init() {}

    init(properties p: [CFString: Any], url: URL) {
        let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        let orientation = (p[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        pixelSize = orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let aux = p[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:]
        if let model = (tiff[kCGImagePropertyTIFFModel] as? String) ?? (tiff[kCGImagePropertyTIFFMake] as? String) {
            camera = model.trimmingCharacters(in: .whitespaces)
        }
        if let l = (exif[kCGImagePropertyExifLensModel] as? String) ?? (aux[kCGImagePropertyExifAuxLensModel] as? String), !l.isEmpty {
            lens = l
        }
        if let f = (exif[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue {
            focal = String(format: "%g mm", f)
        }
        if let n = (exif[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue {
            aperture = String(format: "ƒ/%g", n)
        }
        if let t = (exif[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue, t > 0 {
            shutter = t < 1 ? "1/\(Int((1 / t).rounded())) s" : String(format: "%g s", t)
        }
        if let isos = exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber], let first = isos.first {
            iso = "ISO \(first.intValue)"
        }
        if let b = (exif[kCGImagePropertyExifExposureBiasValue] as? NSNumber)?.doubleValue {
            exposure = abs(b) < 0.05 ? "0 EV" : String(format: "%+.1f EV", b)
        }
        if let d = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            let parts = d.split(separator: " ")
            taken = parts.count == 2 ? parts[0].replacingOccurrences(of: ":", with: "-") + "  " + parts[1] : d
        }
        fileSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
}

final class Preview {
    let image: CIImage
    let info: PhotoInfo
    let cgImage: CGImage

    init(image: CIImage, info: PhotoInfo, cgImage: CGImage) {
        self.image = image
        self.info = info
        self.cgImage = cgImage
    }
}

final class PhotoStore {
    static let space = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    static var flipTextures = false

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let context: CIContext
    private let previewQueue = DispatchQueue(label: "shotsort.preview", qos: .userInitiated, attributes: .concurrent)
    private let rawQueue = DispatchQueue(label: "shotsort.raw", qos: .userInitiated)
    private var previews: [URL: Preview] = [:]
    private var previewsLoading: Set<URL> = []
    private var previewFailed: Set<URL> = []
    private var fulls: [FullKey: FullImage] = [:]
    private var fullOrder: [FullKey] = []
    private var wanted: [FullKey] = []
    private var failed: Set<FullKey> = []
    private var busy = false
    private var renamed: [URL: URL] = [:]
    private var generation = 0
    let previewPixels: Int
    let maxFull = 5
    var onUpdate: ((URL) -> Void)?

    init(device: MTLDevice, previewPixels: Int) {
        self.device = device
        self.queue = device.makeCommandQueue()!
        self.context = CIContext(mtlCommandQueue: queue, options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
        self.previewPixels = previewPixels
    }

    func reset() {
        generation += 1
        previews = [:]
        previewsLoading = []
        previewFailed = []
        fulls = [:]
        fullOrder = []
        wanted = []
        failed = []
        renamed = [:]
    }

    func preview(_ url: URL) -> Preview? { previews[url] }
    func full(_ url: URL, _ mode: RenderMode, _ noise: Noise = Noise()) -> FullImage? { fulls[FullKey(url: url, mode: mode, noise: noise)] }
    func fullFailed(_ url: URL, _ mode: RenderMode, _ noise: Noise = Noise()) -> Bool { failed.contains(FullKey(url: url, mode: mode, noise: noise)) }

    func best(_ url: URL, mode: RenderMode, noise: Noise) -> (image: FullImage, key: FullKey)? {
        let exact = FullKey(url: url, mode: mode, noise: noise)
        if let f = fulls[exact] { return (f, exact) }
        let mine = fulls.filter { $0.key.url == url }
        if let same = mine.first(where: { $0.key.mode == mode }) { return (same.value, same.key) }
        if let other = mine.first(where: { $0.key.noise == noise }) { return (other.value, other.key) }
        if let any = mine.first { return (any.value, any.key) }
        return nil
    }

    func anyFull(_ url: URL, _ mode: RenderMode) -> FullImage? {
        fulls.first(where: { $0.key.url == url && $0.key.mode == mode })?.value
    }
    func previewFailed(_ url: URL) -> Bool { previewFailed.contains(url) }

    private func resolve(_ url: URL) -> URL {
        var u = url
        var hops = 0
        while let next = renamed[u], hops < 32 {
            u = next
            hops += 1
        }
        return u
    }

    func rename(_ from: URL, to: URL) {
        renamed[from] = to
        renamed.removeValue(forKey: to)
        if let p = previews.removeValue(forKey: from) { previews[to] = p }
        if previewFailed.remove(from) != nil { previewFailed.insert(to) }
        func move(_ k: FullKey) -> FullKey { k.url == from ? FullKey(url: to, mode: k.mode, noise: k.noise) : k }
        fulls = Dictionary(fulls.map { (move($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        failed = Set(failed.map(move))
        fullOrder = fullOrder.map(move)
        wanted = wanted.map(move)
    }

    func focus(items: [URL], index: Int, mode: RenderMode, noise: (URL) -> Noise = { _ in Noise() }) {
        guard index >= 0, index < items.count else {
            wanted = []
            return
        }
        var keys = [FullKey(url: items[index], mode: mode, noise: noise(items[index]))]
        for d in [1, 2] where index + d < items.count {
            keys.append(FullKey(url: items[index + d], mode: mode, noise: noise(items[index + d])))
        }
        if index > 0 { keys.append(FullKey(url: items[index - 1], mode: mode, noise: noise(items[index - 1]))) }
        wanted = keys
        pumpFull()

        let lo = max(0, index - 1)
        let hi = min(items.count - 1, index + 4)
        let window = Set(items[lo...hi])
        previews = previews.filter { window.contains($0.key) }
        loadPreview(items[index])
        for i in lo...hi where i != index {
            loadPreview(items[i])
        }
    }

    private func loadPreview(_ url: URL) {
        guard previews[url] == nil, !previewsLoading.contains(url), !previewFailed.contains(url) else { return }
        previewsLoading.insert(url)
        let gen = generation
        let px = previewPixels
        previewQueue.async { [weak self] in
            let p = PhotoStore.makePreview(url, maxPixel: px)
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                let now = self.resolve(url)
                self.previewsLoading.remove(url)
                self.previewsLoading.remove(now)
                if let p {
                    self.previews[now] = p
                } else if now == url {
                    self.previewFailed.insert(url)
                }
                self.onUpdate?(now)
            }
        }
    }

    private func pumpFull() {
        guard !busy, let key = wanted.first(where: { fulls[$0] == nil && !failed.contains($0) }) else { return }
        busy = true
        let gen = generation
        let device = self.device
        let queue = self.queue
        let context = self.context
        rawQueue.async { [weak self] in
            let image = PhotoStore.decodeFull(url: key.url, mode: key.mode, noise: key.noise, device: device, queue: queue, context: context)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                if gen == self.generation {
                    let now = FullKey(url: self.resolve(key.url), mode: key.mode, noise: key.noise)
                    if let image {
                        self.keep(image, for: now)
                    } else if now == key {
                        self.failed.insert(key)
                    }
                    self.onUpdate?(now.url)
                }
                self.pumpFull()
            }
        }
    }

    private func keep(_ image: FullImage, for key: FullKey) {
        fulls[key] = image
        fullOrder.removeAll { $0 == key }
        fullOrder.append(key)
        while fulls.count > maxFull, let victim = fullOrder.first(where: { !wanted.contains($0) }) {
            fulls.removeValue(forKey: victim)
            fullOrder.removeAll { $0 == victim }
        }
    }

    static func makePreview(_ url: URL, maxPixel: Int) -> Preview? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        var info = PhotoInfo(properties: props, url: url)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        if info.pixelSize.width < 1 || info.pixelSize.height < 1 {
            info.pixelSize = CGSize(width: cg.width, height: cg.height)
        }
        let sx = info.pixelSize.width / CGFloat(cg.width)
        let sy = info.pixelSize.height / CGFloat(cg.height)
        return Preview(image: CIImage(cgImage: cg).transformed(by: CGAffineTransform(scaleX: sx, y: sy)), info: info, cgImage: cg)
    }

    static func applyNoise(_ noise: Noise, to raw: CIRAWFilter) {
        func blend(_ base: Float, _ v: Double) -> Float {
            let t = Float(max(-1, min(1, v)))
            return t >= 0 ? base + (1 - base) * t : base * (1 + t)
        }
        if raw.isLuminanceNoiseReductionSupported, noise.lum != 0 {
            raw.luminanceNoiseReductionAmount = blend(raw.luminanceNoiseReductionAmount, noise.lum)
        }
        if raw.isColorNoiseReductionSupported, noise.color != 0 {
            raw.colorNoiseReductionAmount = blend(raw.colorNoiseReductionAmount, noise.color)
        }
    }

    static func decodeFull(url: URL, mode: RenderMode, noise: Noise = Noise(), device: MTLDevice, queue: MTLCommandQueue, context: CIContext) -> FullImage? {
        let start = Date()
        var decoded: CIImage?
        if let raw = CIRAWFilter(imageURL: url) {
            raw.extendedDynamicRangeAmount = mode == .hdr ? 2 : 0
            applyNoise(noise, to: raw)
            decoded = raw.outputImage
        } else {
            var options: [CIImageOption: Any] = [.applyOrientationProperty: true]
            if mode == .hdr { options[.expandToHDR] = true }
            decoded = CIImage(contentsOf: url, options: options)
        }
        guard var image = decoded, !image.extent.isInfinite, image.extent.width >= 1, image.extent.height >= 1 else { return nil }
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        let w = Int(image.extent.width.rounded())
        let h = Int(image.extent.height.rounded())
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite, .renderTarget]
        desc.storageMode = .private
        guard let texture = device.makeTexture(descriptor: desc), let buffer = queue.makeCommandBuffer() else { return nil }
        context.render(image, to: texture, commandBuffer: buffer, bounds: CGRect(x: 0, y: 0, width: w, height: h), colorSpace: space)
        buffer.commit()
        buffer.waitUntilCompleted()
        guard buffer.status == .completed, let stored = CIImage(mtlTexture: texture, options: [.colorSpace: space]) else { return nil }
        var out = flipTextures ? stored.oriented(.downMirrored) : stored
        out = out.transformed(by: CGAffineTransform(translationX: -out.extent.minX, y: -out.extent.minY))
        let headroom = mode == .hdr ? measureHeadroom(out, context: context) : 1
        return FullImage(image: out, headroom: headroom, decodeMs: Int(Date().timeIntervalSince(start) * 1000))
    }

    static func measureHeadroom(_ image: CIImage, context: CIContext) -> Float {
        let small = image.transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25), highQualityDownsample: true)
        guard let filter = CIFilter(name: "CIAreaMaximum", parameters: [kCIInputImageKey: small, kCIInputExtentKey: CIVector(cgRect: small.extent)]),
              let out = filter.outputImage else { return 1 }
        var px = [Float](repeating: 0, count: 4)
        context.render(out, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: out.extent.minX, y: out.extent.minY, width: 1, height: 1), format: .RGBAf, colorSpace: space)
        return max(1, px[0], px[1], px[2])
    }
}
