import CoreGraphics
import CoreImage

enum SkyDetector {
    static let context = CIContext(options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])

    struct Result {
        let mask: CIImage
        let fraction: Double
    }

    static func detect(_ image: CGImage) -> Result? {
        let long = 480.0
        let scale = min(1, long / Double(max(image.width, image.height)))
        let w = max(8, Int(Double(image.width) * scale)), h = max(8, Int(Double(image.height) * scale))
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        let n = w * h
        var r = [Float](repeating: 0, count: n), g = r, b = r, lum = r
        for i in 0..<n {
            r[i] = Float(rgba[i * 4]) / 255
            g[i] = Float(rgba[i * 4 + 1]) / 255
            b[i] = Float(rgba[i * 4 + 2]) / 255
            lum[i] = 0.2126 * r[i] + 0.7152 * g[i] + 0.0722 * b[i]
        }
        var grad = [Float](repeating: 1, count: n)
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                let gx = (lum[i - w + 1] + 2 * lum[i + 1] + lum[i + w + 1]) - (lum[i - w - 1] + 2 * lum[i - 1] + lum[i + w - 1])
                let gy = (lum[i + w - 1] + 2 * lum[i + w] + lum[i + w + 1]) - (lum[i - w - 1] + 2 * lum[i - w] + lum[i - w + 1])
                grad[i] = (gx * gx + gy * gy).squareRoot() / 4
            }
        }
        func candidate(_ i: Int) -> Bool {
            let mx = max(r[i], g[i], b[i]), mn = min(r[i], g[i], b[i])
            let sat = mx > 0 ? (mx - mn) / mx : 0
            let blueish = b[i] >= r[i] - 0.02 && b[i] >= g[i] - 0.10 && lum[i] > 0.28
            let paleBright = lum[i] > 0.72 && sat < 0.22
            return (blueish || paleBright) && grad[i] < 0.07
        }

        var topLums: [Float] = []
        for x in 0..<w {
            for y in 0..<min(3, h) where candidate(y * w + x) {
                topLums.append(lum[y * w + x])
            }
        }
        guard topLums.count > w / 8 else { return nil }
        topLums.sort()
        let skyLum = topLums[topLums.count / 2]
        let floor = skyLum * 0.8

        var sky = [Bool](repeating: false, count: n)
        var ref = [Float](repeating: 0, count: n)
        var queue: [Int] = []
        queue.reserveCapacity(n)
        for x in 0..<w {
            for y in 0..<min(3, h) where candidate(y * w + x) && lum[y * w + x] >= floor {
                let i = y * w + x
                if !sky[i] {
                    sky[i] = true
                    ref[i] = lum[i]
                    queue.append(i)
                }
            }
        }
        var head = 0
        while head < queue.count {
            let i = queue[head]
            head += 1
            let x = i % w, y = i / w
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let nx = x + dx, ny = y + dy
                guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                let j = ny * w + nx
                if sky[j] || !candidate(j) || lum[j] < floor || lum[j] < ref[i] * 0.9 { continue }
                let step = lum[j] - lum[i]
                if dy == 1 {
                    if step < -0.012 || step > 0.06 { continue }
                } else if abs(step) > 0.04 {
                    continue
                }
                let dc = abs(r[j] - r[i]) + abs(g[j] - g[i]) + abs(b[j] - b[i])
                if dc > 0.12 { continue }
                sky[j] = true
                ref[j] = max(ref[i], lum[j])
                queue.append(j)
            }
        }
        let filled = queue.count
        guard filled > n / 300 else { return nil }

        var mr: Float = 0, mg: Float = 0, mb: Float = 0
        for i in queue {
            mr += r[i]
            mg += g[i]
            mb += b[i]
        }
        mr /= Float(filled)
        mg /= Float(filled)
        mb /= Float(filled)
        let lowest = queue.map { $0 / w }.max() ?? 0
        let limit = min(h, lowest + 1)
        let meanLum = 0.2126 * mr + 0.7152 * mg + 0.0722 * mb
        for y in 0..<limit {
            for x in 0..<w {
                let i = y * w + x
                if sky[i] || !candidate(i) || lum[i] < floor || lum[i] < meanLum * 0.9 { continue }
                let dc = abs(r[i] - mr) + abs(g[i] - mg) + abs(b[i] - mb)
                if dc < 0.12 { sky[i] = true }
            }
        }

        var maskBytes = [UInt8](repeating: 0, count: n)
        var count = 0
        for i in 0..<n where sky[i] {
            maskBytes[i] = 255
            count += 1
        }
        guard let provider = CGDataProvider(data: Data(maskBytes) as CFData),
              let coarse = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }

        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        var mask = CIImage(cgImage: coarse)
            .transformed(by: CGAffineTransform(scaleX: CGFloat(image.width) / CGFloat(w), y: CGFloat(image.height) / CGFloat(h)))
            .clampedToExtent()
            .applyingGaussianBlur(sigma: 1.5 / scale)
            .cropped(to: full)
        let guide = CIImage(cgImage: image).applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
        if let guided = CIFilter(name: "CIGuidedFilter", parameters: [
            kCIInputImageKey: mask,
            "inputGuideImage": guide,
            "inputRadius": max(4, 6 / scale),
            "inputEpsilon": 0.0008,
        ])?.outputImage {
            mask = guided.applyingFilter("CIColorClamp").cropped(to: full)
        }
        guard let baked = context.createCGImage(mask, from: full, format: .L8, colorSpace: CGColorSpaceCreateDeviceGray()) else { return nil }
        return Result(mask: CIImage(cgImage: baked), fraction: Double(count) / Double(n))
    }
}
