import AppKit
import CoreImage
import ImageIO

enum Exporter {
    static let queue = DispatchQueue(label: "shotsort.export", qos: .userInitiated)

    static func decode(_ url: URL, hdr: Bool, noise: Noise = Noise()) -> CIImage? {
        if let raw = CIRAWFilter(imageURL: url) {
            raw.extendedDynamicRangeAmount = hdr ? 2 : 0
            PhotoStore.applyNoise(noise, to: raw)
            return raw.outputImage
        }
        var options: [CIImageOption: Any] = [.applyOrientationProperty: true]
        if hdr { options[.expandToHDR] = true }
        return CIImage(contentsOf: url, options: options)
    }

    static func metadata(_ url: URL) -> [String: Any] {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] else { return [:] }
        var out: [String: Any] = [:]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyExifAuxDictionary] as [CFString] {
            if let v = props[key as String] { out[key as String] = v }
        }
        if var tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            tiff[kCGImagePropertyTIFFSoftware as String] = "ShotSort"
            out[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        out[kCGImagePropertyOrientation as String] = 1
        return out
    }

    static func completeVision(_ base: VisionMasks?, for state: EditState, url: URL) -> VisionMasks? {
        let kinds = [MaskKind.subject, .people, .sky].filter { k in state.masks.contains { $0.kind == k } }
        guard !kinds.isEmpty else { return base }
        let vm = base ?? VisionMasks()
        let missing = kinds.filter { vm.state(for: $0) != .done }
        if !missing.isEmpty, let cg = PhotoStore.makePreview(url, maxPixel: 2560)?.cgImage {
            for k in missing { vm.run(k, on: cg) }
        }
        return vm
    }

    static func export(url: URL, state: EditState, vision: VisionMasks?, hdr: Bool, to dest: URL, context: CIContext) throws -> URL {
        guard var sdr = decode(url, hdr: false, noise: state.noise) else { throw NSError(domain: "ShotSort", code: 1, userInfo: [NSLocalizedDescriptionKey: "Couldn't read \(url.lastPathComponent)"]) }
        sdr = sdr.transformed(by: CGAffineTransform(translationX: -sdr.extent.minX, y: -sdr.extent.minY))
        let sdrOut = Pipeline.render(base: sdr, state: state, vision: vision, k: 1, overlay: nil).settingProperties(metadata(url))
        var options: [CIImageRepresentationOption: Any] = [
            CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.92,
        ]
        if hdr, var full = decode(url, hdr: true, noise: state.noise) {
            full = full.transformed(by: CGAffineTransform(translationX: -full.extent.minX, y: -full.extent.minY))
            options[.hdrImage] = Pipeline.render(base: full, state: state, vision: vision, k: 1, overlay: nil)
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let data = context.jpegRepresentation(of: sdrOut, colorSpace: space, options: options) else {
            throw NSError(domain: "ShotSort", code: 2, userInfo: [NSLocalizedDescriptionKey: "Couldn't encode the JPEG"])
        }
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: dest, options: .atomic)
        return dest
    }
}
