import AppKit
import CoreImage
import Metal

enum SelfTest {
    static func ms(_ t: Date) -> Int { Int(Date().timeIntervalSince(t) * 1000) }

    static func luma(_ img: CIImage, ctx: CIContext, w: Int) -> [Double] {
        let base = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        let h = max(1, Int((CGFloat(w) * base.extent.height / base.extent.width).rounded()))
        let small = base.transformed(by: CGAffineTransform(scaleX: CGFloat(w) / base.extent.width, y: CGFloat(h) / base.extent.height), highQualityDownsample: true)
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        ctx.render(small, toBitmap: &buf, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return stride(from: 0, to: buf.count, by: 4).map { Double(buf[$0]) * 0.3 + Double(buf[$0 + 1]) * 0.59 + Double(buf[$0 + 2]) * 0.11 }
    }

    static func corr(_ a: [Double], _ b: [Double]) -> Double {
        let n = Double(min(a.count, b.count))
        guard n > 1 else { return 0 }
        let ma = a.prefix(Int(n)).reduce(0, +) / n
        let mb = b.prefix(Int(n)).reduce(0, +) / n
        var num = 0.0, da = 0.0, db = 0.0
        for i in 0..<Int(n) {
            num += (a[i] - ma) * (b[i] - mb)
            da += (a[i] - ma) * (a[i] - ma)
            db += (b[i] - mb) * (b[i] - mb)
        }
        return da > 0 && db > 0 ? num / (da * db).squareRoot() : 0
    }

    static func run(root: URL) -> Bool {
        var ok = true
        func check(_ cond: Bool, _ msg: String) {
            print(cond ? "PASS" : "FAIL", msg)
            if !cond { ok = false }
        }
        let fm = FileManager.default
        let s = Sorter(root: root)
        let total = s.items.count
        check(total >= 4, "found \(total) photos")
        guard total >= 4 else { return false }

        let device = MTLCreateSystemDefaultDevice()!
        let queue = device.makeCommandQueue()!
        let ctx = CIContext(mtlCommandQueue: queue, options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])

        for url in s.items {
            var t = Date()
            guard let pv = PhotoStore.makePreview(url, maxPixel: 2560) else {
                check(false, "\(url.lastPathComponent) preview")
                continue
            }
            let i = pv.info
            check(true, "\(url.lastPathComponent) preview \(ms(t)) ms · \(Int(i.pixelSize.width))×\(Int(i.pixelSize.height)) · \(i.camera) · \(i.lens) · \(i.focal) · \(i.aperture) · \(i.shutter) · \(i.iso) · \(i.exposure) · \(i.taken)")
            let ref = luma(pv.image, ctx: ctx, w: 48)
            for mode in [RenderMode.hdr, .sdr] {
                t = Date()
                guard let f = PhotoStore.decodeFull(url: url, mode: mode, device: device, queue: queue, context: ctx) else {
                    check(false, "\(url.lastPathComponent) full \(mode.label) decode")
                    continue
                }
                let elapsed = ms(t)
                let sizeOK = abs(f.image.extent.width - i.pixelSize.width) < 2 && abs(f.image.extent.height - i.pixelSize.height) < 2
                let same = corr(ref, luma(f.image, ctx: ctx, w: 48))
                let flipped = corr(ref, luma(f.image.oriented(.downMirrored), ctx: ctx, w: 48))
                check(sizeOK && same > flipped && same > 0.8, String(format: "%@ full %@ %d×%d in %d ms · headroom %.2f · match %.3f (flipped %.3f)", url.lastPathComponent, mode.label, Int(f.image.extent.width), Int(f.image.extent.height), elapsed, f.headroom, same, flipped))
            }
        }

        let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let gray = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, alpha: 1, colorSpace: linear)!).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 100))
        func px(_ img: CIImage, _ x: Int, _ y: Int) -> Float {
            var v = [Float](repeating: 0, count: 4)
            ctx.render(img, toBitmap: &v, rowBytes: 16, bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBAf, colorSpace: linear)
            return v[1]
        }
        func near(_ a: Float, _ b: Float) -> Bool { abs(a - b) < 0.01 }
        var st = EditState()
        check(near(px(Pipeline.render(base: gray, state: st, vision: nil, k: 1, overlay: nil), 50, 50), 0.18), "no edits = unchanged pixels")
        st.global[.exposure] = 1
        check(near(px(Pipeline.render(base: gray, state: st, vision: nil, k: 1, overlay: nil), 50, 50), 0.36), "exposure +1 doubles brightness")
        st = EditState()
        var lin = MaskLayer(kind: .linear(x0: 0.5, y0: 1, x1: 0.5, y1: 0))
        lin.adjust[.exposure] = -1
        st.masks = [lin]
        let g = Pipeline.render(base: gray, state: st, vision: nil, k: 1, overlay: nil)
        check(px(g, 50, 99) < 0.1 && near(px(g, 50, 0), 0.18), String(format: "linear gradient darkens the top (%.3f) and leaves the bottom (%.3f)", px(g, 50, 99), px(g, 50, 0)))
        var rad = MaskLayer(kind: .radial(cx: 0.5, cy: 0.5, rx: 0.3, ry: 0.3))
        rad.adjust[.exposure] = 1
        st.masks = [rad]
        let rr = Pipeline.render(base: gray, state: st, vision: nil, k: 1, overlay: nil)
        check(near(px(rr, 50, 50), 0.36) && near(px(rr, 2, 2), 0.18), String(format: "radial brightens the middle (%.3f) not the corner (%.3f)", px(rr, 50, 50), px(rr, 2, 2)))
        rad.invert = true
        st.masks = [rad]
        let ri = Pipeline.render(base: gray, state: st, vision: nil, k: 1, overlay: nil)
        check(near(px(ri, 50, 50), 0.18) && near(px(ri, 2, 2), 0.36), String(format: "inverted radial brightens the corner (%.3f) not the middle (%.3f)", px(ri, 2, 2), px(ri, 50, 50)))
        st = EditState()
        st.global[.temp] = 60
        let warm = Pipeline.render(base: gray, state: st, vision: nil, k: 1, overlay: nil)
        var wv = [Float](repeating: 0, count: 4)
        ctx.render(warm, toBitmap: &wv, rowBytes: 16, bounds: CGRect(x: 50, y: 50, width: 1, height: 1), format: .RGBAf, colorSpace: linear)
        check(wv[0] > wv[2], String(format: "temperature + makes it warmer (R %.3f > B %.3f)", wv[0], wv[2]))

        let frame = CGSize(width: 600, height: 400)
        let big = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, alpha: 1, colorSpace: linear)!).cropped(to: CGRect(origin: .zero, size: frame))
        st = EditState()
        st.crop = Crop(x: 0.1, y: 0.2, w: 0.5, h: 0.5, angle: 0, aspect: 0)
        let cropped = Pipeline.render(base: big, state: st, vision: nil, k: 1, overlay: nil)
        check(cropped.extent == CGRect(x: 0, y: 0, width: 300, height: 200), "crop outputs exactly the box (\(Int(cropped.extent.width))×\(Int(cropped.extent.height)), origin \(Int(cropped.extent.minX)),\(Int(cropped.extent.minY)))")
        var tilted = Crop()
        tilted.angle = 8
        let fitted = tilted.constrained(imageSize: frame)
        check(fitted.fits(imageSize: frame) && fitted.w < 1 && fitted.w > 0.6, String(format: "straighten 8° shrinks the crop to %.0f%% so no empty corners show", fitted.w * 100))
        st.crop = fitted
        let rot = Pipeline.render(base: big, state: st, vision: nil, k: 1, overlay: nil)
        var corner = [Float](repeating: 0, count: 4)
        ctx.render(rot, toBitmap: &corner, rowBytes: 16, bounds: CGRect(x: 1, y: 1, width: 1, height: 1), format: .RGBAf, colorSpace: linear)
        check(abs(corner[1] - 0.18) < 0.02 && corner[3] > 0.99, String(format: "straightened corners are real photo, not empty (%.3f, alpha %.2f)", corner[1], corner[3]))
        let square = Crop().withAspect(2, imageSize: frame)
        check(abs(square.w * 600 - square.h * 400) < 1, String(format: "1:1 aspect gives a square (%.0f × %.0f px)", square.w * 600, square.h * 400))

        st = EditState()
        var brush = MaskLayer(kind: .brush(strokes: [
            Stroke(points: [0.1, 0.5, 0.9, 0.5], radius: 0.05, erase: false),
            Stroke(points: [0.5, 0.45, 0.5, 0.55], radius: 0.05, erase: true),
        ]))
        brush.feather = 0
        brush.adjust[.exposure] = 1
        st.masks = [brush]
        let painted = Pipeline.render(base: big, state: st, vision: nil, k: 1, overlay: nil)
        check(near(px(painted, 150, 200), 0.36) && near(px(painted, 150, 50), 0.18) && near(px(painted, 300, 200), 0.18),
              String(format: "brush paints where stroked (%.3f), not elsewhere (%.3f), and erase works (%.3f)", px(painted, 150, 200), px(painted, 150, 50), px(painted, 300, 200)))

        var refined = MaskLayer(kind: .radial(cx: 0.5, cy: 0.5, rx: 0.4, ry: 0.4))
        refined.feather = 0
        refined.adjust[.exposure] = 1
        refined.refine = [Stroke(points: [0.5, 0.5], radius: 0.03, erase: true), Stroke(points: [0.05, 0.05], radius: 0.03, erase: false)]
        st.masks = [refined]
        let rf = Pipeline.render(base: big, state: st, vision: nil, k: 1, overlay: nil)
        check(near(px(rf, 300, 200), 0.18) && near(px(rf, 360, 200), 0.36) && near(px(rf, 30, 20), 0.36),
              String(format: "refine brush erases a hole (%.3f), keeps the rest (%.3f), and adds outside (%.3f)", px(rf, 300, 200), px(rf, 360, 200), px(rf, 30, 20)))

        let skyW = 320, skyH = 240
        var synth = [UInt8](repeating: 0, count: skyW * skyH * 4)
        for y in 0..<skyH {
            for x in 0..<skyW {
                let i = (y * skyW + x) * 4
                if y < skyH / 2 {
                    synth[i] = UInt8(110 + y / 4); synth[i + 1] = UInt8(160 + y / 4); synth[i + 2] = 235
                } else {
                    let noise = UInt8((x * 37 + y * 91) % 60)
                    synth[i] = 40 + noise; synth[i + 1] = 90 + noise; synth[i + 2] = 30
                }
                synth[i + 3] = 255
            }
        }
        let synthCG = CGContext(data: &synth, width: skyW, height: skyH, bitsPerComponent: 8, bytesPerRow: skyW * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        if let sky = SkyDetector.detect(synthCG) {
            var top = [Float](repeating: 0, count: 4), bottom = [Float](repeating: 0, count: 4)
            ctx.render(sky.mask, toBitmap: &top, rowBytes: 16, bounds: CGRect(x: 160, y: 200, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
            ctx.render(sky.mask, toBitmap: &bottom, rowBytes: 16, bounds: CGRect(x: 160, y: 40, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
            check(abs(sky.fraction - 0.5) < 0.08 && top[0] > 0.9 && bottom[0] < 0.1, String(format: "sky finder: %.0f%% sky, top %.2f, ground %.2f", sky.fraction * 100, top[0], bottom[0]))
        } else {
            check(false, "sky finder found nothing on a blue-sky test image")
        }

        if let rawURL = s.items.first(where: { CIRAWFilter(imageURL: $0) != nil }) {
            func grain(_ n: Noise) -> Double {
                guard let f = PhotoStore.decodeFull(url: rawURL, mode: .sdr, noise: n, device: device, queue: queue, context: ctx) else { return -1 }
                let c = f.image.extent
                let patch = CGRect(x: c.midX, y: c.midY, width: 64, height: 64)
                var v = [Float](repeating: 0, count: 64 * 64 * 4)
                ctx.render(f.image.cropped(to: patch), toBitmap: &v, rowBytes: 64 * 16, bounds: patch, format: .RGBAf, colorSpace: linear)
                var d = 0.0
                for y in 0..<64 { for x in 1..<64 { d += Double(abs(v[(y * 64 + x) * 4 + 1] - v[(y * 64 + x - 1) * 4 + 1])) } }
                return d / Double(64 * 63)
            }
            let less = grain(Noise(lum: -1, color: 0)), auto = grain(Noise()), more = grain(Noise(lum: 1, color: 1))
            check(less > auto && auto > more, String(format: "noise reduction: −100 %.4f > Auto %.4f > +100 %.4f (pixel grain)", less, auto, more))
        }

        let q = allBins[0], sMgmt = allBins[5], fMgmt = allBins[7], r = allBins[3]
        let p0 = s.items[0], p1 = s.items[1]
        do {
            try s.send(to: q)
            let dest0 = s.folder(for: q).appendingPathComponent(p0.lastPathComponent)
            check(fm.fileExists(atPath: dest0.path) && !fm.fileExists(atPath: p0.path), "Q moved photo 1 into Cinematic/")
            check(s.index == 1, "moved on to photo 2")
            try s.send(to: sMgmt)
            check(fm.fileExists(atPath: s.folder(for: sMgmt).appendingPathComponent(p1.lastPathComponent).path), "S moved photo 2 into Management/Cool/")
            s.back()
            check(s.index == 1 && s.bin(at: 1) == sMgmt, "← goes back and knows photo 2 is in Management/Cool")
            try s.send(to: fMgmt)
            check(fm.fileExists(atPath: s.folder(for: fMgmt).appendingPathComponent(p1.lastPathComponent).path)
                  && !fm.fileExists(atPath: s.folder(for: sMgmt).appendingPathComponent(p1.lastPathComponent).path), "F re-filed photo 2 into Management/Discard/")
            _ = try s.undo()
            check(fm.fileExists(atPath: s.folder(for: sMgmt).appendingPathComponent(p1.lastPathComponent).path) && s.index == 1, "Z put photo 2 back in Management/Cool/")
            _ = try s.undo()
            _ = try s.undo()
            check(fm.fileExists(atPath: p0.path) && fm.fileExists(atPath: p1.path) && s.index == 0, "Z Z put both photos back where they started")
            check(try s.undo() == nil, "Z with nothing left does nothing")

            let names = Dictionary(grouping: s.items.indices, by: { s.items[$0].lastPathComponent })
            if let pair = names.values.first(where: { $0.count >= 2 }) {
                s.index = pair[0]
                try s.send(to: r)
                s.index = pair[1]
                try s.send(to: r)
                let name = s.items[pair[0]].lastPathComponent
                let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
                let second = s.folder(for: r).appendingPathComponent("\(base) 2.\(ext)")
                check(fm.fileExists(atPath: second.path), "same-name photos both kept in Discard/ (second renamed \(second.lastPathComponent))")
            } else {
                print("SKIP no same-name photos in test folder")
            }

            let rescan = Sorter(root: root)
            let leaked = rescan.items.filter { url in allBins.contains { url.path.hasPrefix(rescan.folder(for: $0).path + "/") } }
            check(leaked.isEmpty, "reopening skips already-sorted photos (\(rescan.items.count) left of \(total))")
        } catch {
            check(false, "file move threw \(error)")
        }
        print(ok ? "ALL PASS" : "SOME FAILED")
        return ok
    }
}
