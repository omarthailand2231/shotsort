import Foundation
import CoreGraphics
import CryptoKit

enum Param: String, CaseIterable, Codable {
    case exposure, contrast, highlights, shadows, whites, blacks
    case temp, tint, vibrance, saturation
    case clarity, sharpen, vignette
    case noise, colorNoise

    var title: String {
        switch self {
        case .exposure: return "Exposure"
        case .contrast: return "Contrast"
        case .highlights: return "Highlights"
        case .shadows: return "Shadows"
        case .whites: return "Whites"
        case .blacks: return "Blacks"
        case .temp: return "Temperature"
        case .tint: return "Tint"
        case .vibrance: return "Vibrance"
        case .saturation: return "Saturation"
        case .clarity: return "Clarity"
        case .sharpen: return "Sharpen"
        case .vignette: return "Vignette"
        case .noise: return "Noise reduction"
        case .colorNoise: return "Color noise"
        }
    }

    var range: ClosedRange<Double> {
        switch self {
        case .exposure: return -4...4
        case .sharpen: return 0...100
        default: return -100...100
        }
    }

    func format(_ v: Double) -> String {
        switch self {
        case .exposure: return v == 0 ? "0.00" : String(format: "%+.2f", v)
        case .sharpen: return String(format: "%.0f", v)
        case .noise, .colorNoise: return v == 0 ? "Auto" : String(format: "%+.0f", v)
        default: return v == 0 ? "0" : String(format: "%+.0f", v)
        }
    }

    var step: Double { self == .exposure ? 0.01 : 1 }

    static let light: [Param] = [.exposure, .contrast, .highlights, .shadows, .whites, .blacks]
    static let color: [Param] = [.temp, .tint, .vibrance, .saturation]
    static let effects: [Param] = [.clarity, .vignette]
    static let detail: [Param] = [.sharpen, .noise, .colorNoise]
    static let local: [Param] = [.exposure, .contrast, .highlights, .shadows, .whites, .blacks, .temp, .tint, .saturation, .clarity]
}

struct Adjust: Codable, Equatable {
    var values: [String: Double] = [:]

    subscript(_ p: Param) -> Double {
        get { values[p.rawValue] ?? 0 }
        set { values[p.rawValue] = abs(newValue) < 0.0001 ? nil : newValue }
    }

    var isNeutral: Bool { values.isEmpty }
    var count: Int { values.count }
}

struct Stroke: Codable, Equatable {
    var points: [Double]
    var radius: Double
    var erase: Bool
}

enum MaskKind: Codable, Equatable {
    case subject
    case people
    case sky
    case linear(x0: Double, y0: Double, x1: Double, y1: Double)
    case radial(cx: Double, cy: Double, rx: Double, ry: Double)
    case brush(strokes: [Stroke])

    var usesVision: Bool {
        switch self {
        case .subject, .people, .sky: return true
        default: return false
        }
    }

    var isBrush: Bool {
        if case .brush = self { return true }
        return false
    }

    var badge: String {
        switch self {
        case .subject: return "S"
        case .people: return "P"
        case .sky: return "K"
        case .linear: return "L"
        case .radial: return "R"
        case .brush: return "B"
        }
    }
}

struct Noise: Hashable {
    var lum: Double = 0
    var color: Double = 0
}

struct Crop: Codable, Equatable {
    var x = 0.0
    var y = 0.0
    var w = 1.0
    var h = 1.0
    var angle = 0.0
    var aspect = 0

    static let aspectNames = ["Free", "Original", "1:1", "4:5", "16:9", "9:16"]

    var isIdentity: Bool {
        abs(angle) < 0.001 && abs(x) < 0.0001 && abs(y) < 0.0001 && abs(w - 1) < 0.0001 && abs(h - 1) < 0.0001
    }

    func aspectRatio(imageSize: CGSize) -> CGFloat? {
        switch aspect {
        case 1: return imageSize.width / max(1, imageSize.height)
        case 2: return 1
        case 3: return 4.0 / 5.0
        case 4: return 16.0 / 9.0
        case 5: return 9.0 / 16.0
        default: return nil
        }
    }

    func pixelRect(in size: CGSize) -> CGRect {
        CGRect(x: x * size.width, y: y * size.height, width: w * size.width, height: h * size.height)
    }

    func fits(imageSize s: CGSize) -> Bool {
        guard x >= -0.0001, y >= -0.0001, x + w <= 1.0001, y + h <= 1.0001, w > 0, h > 0 else { return false }
        if abs(angle) < 0.001 { return true }
        let t = angle * .pi / 180
        let c = cos(t), sn = sin(t)
        let cx = s.width / 2, cy = s.height / 2
        let r = pixelRect(in: s)
        for p in [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)] {
            let dx = p.x - cx, dy = p.y - cy
            let qx = cx + dx * c - dy * sn
            let qy = cy + dx * sn + dy * c
            let margin = 2 + 0.002 * max(s.width, s.height)
            if qx < margin || qy < margin || qx > s.width - margin || qy > s.height - margin { return false }
        }
        return true
    }

    func constrained(imageSize s: CGSize) -> Crop {
        var base = self
        base.w = min(1, max(0.02, w))
        base.h = min(1, max(0.02, h))
        base.x = min(max(0, x), 1 - base.w)
        base.y = min(max(0, y), 1 - base.h)
        if base.fits(imageSize: s) { return base }
        func candidate(_ t: Double) -> Crop {
            var c = base
            let scale = 1 - t * 0.98
            let mx = base.x + base.w / 2, my = base.y + base.h / 2
            let nx = mx + (0.5 - mx) * t, ny = my + (0.5 - my) * t
            c.w = base.w * scale
            c.h = base.h * scale
            c.x = nx - c.w / 2
            c.y = ny - c.h / 2
            return c
        }
        var lo = 0.0, hi = 1.0
        for _ in 0..<30 {
            let mid = (lo + hi) / 2
            if candidate(mid).fits(imageSize: s) { hi = mid } else { lo = mid }
        }
        return candidate(hi)
    }

    func withAspect(_ index: Int, imageSize s: CGSize) -> Crop {
        var c = self
        c.aspect = index
        guard let ratio = c.aspectRatio(imageSize: s) else { return c.constrained(imageSize: s) }
        let norm = Double(ratio * s.height / s.width)
        var w = 1.0, h = 1.0
        if norm > 1 { h = 1 / norm } else { w = norm }
        let mx = x + self.w / 2, my = y + self.h / 2
        c.w = w
        c.h = h
        c.x = mx - w / 2
        c.y = my - h / 2
        return c.constrained(imageSize: s)
    }
}

struct MaskLayer: Codable, Equatable, Identifiable {
    var id = UUID()
    var kind: MaskKind
    var instance = -1
    var invert = false
    var feather: Double = 40
    var amount: Double = 100
    var hidden = false
    var adjust = Adjust()
    var refine: [Stroke]?

    var title: String {
        var base: String
        switch kind {
        case .subject: base = "Subject"
        case .people: base = "People"
        case .sky: base = "Sky"
        case .linear: base = "Linear gradient"
        case .radial: base = "Radial gradient"
        case let .brush(strokes): base = strokes.isEmpty ? "Brush (paint on the photo)" : "Brush · \(strokes.count) stroke\(strokes.count == 1 ? "" : "s")"
        }
        if kind.usesVision, instance >= 0 {
            base += kind == .people ? " · person \(instance + 1)" : " · \(instance + 1)"
        }
        if invert { base += " (inverted)" }
        return base
    }
}

struct EditState: Codable, Equatable {
    var global = Adjust()
    var masks: [MaskLayer] = []
    var crop: Crop?

    var activeCrop: Crop? {
        guard let crop, !crop.isIdentity else { return nil }
        return crop
    }

    var isEmpty: Bool { global.isNeutral && masks.isEmpty && activeCrop == nil }

    var noise: Noise {
        Noise(lum: global[.noise] / 100, color: global[.colorNoise] / 100)
    }

    var summary: String {
        if isEmpty { return "None" }
        var parts: [String] = []
        if !global.isNeutral { parts.append("\(global.count) adjustment\(global.count == 1 ? "" : "s")") }
        if !masks.isEmpty { parts.append("\(masks.count) mask\(masks.count == 1 ? "" : "s")") }
        if let c = activeCrop { parts.append(abs(c.angle) > 0.001 ? String(format: "cropped %+.1f°", c.angle) : "cropped") }
        return parts.joined(separator: " · ")
    }

    func copiedWithNewIDs() -> EditState {
        var s = self
        s.masks = s.masks.map { var m = $0; m.id = UUID(); return m }
        return s
    }
}

struct ExportRecord: Codable, Equatable {
    var path: String
    var hash: String
}

final class EditStore {
    private(set) var edits: [String: EditState] = [:]
    private(set) var exports: [String: ExportRecord] = [:]
    private let file: URL
    private let exportsFile: URL
    private var pending: DispatchWorkItem?

    init(root: URL) {
        let dir = root.appendingPathComponent(".shotsort", isDirectory: true)
        file = dir.appendingPathComponent("edits.json")
        exportsFile = dir.appendingPathComponent("exports.json")
        if let data = try? Data(contentsOf: file), let decoded = try? JSONDecoder().decode([String: EditState].self, from: data) {
            edits = decoded
        }
        if let data = try? Data(contentsOf: exportsFile), let decoded = try? JSONDecoder().decode([String: ExportRecord].self, from: data) {
            exports = decoded
        }
    }

    static func fingerprint(_ state: EditState, hdr: Bool) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        var data = (try? enc.encode(state)) ?? Data()
        data.append(hdr ? 1 : 0)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func exportRecord(_ key: String) -> ExportRecord? {
        exports[key]
    }

    func setExportRecord(_ record: ExportRecord?, for key: String) {
        exports[key] = record
        scheduleSave()
    }

    static func key(for url: URL) -> String {
        var base = url.deletingPathExtension().lastPathComponent
        if let r = base.range(of: #" \d+$"#, options: .regularExpression) {
            base.removeSubrange(r)
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return "\(base)|\(size)"
    }

    func state(for key: String) -> EditState {
        edits[key] ?? EditState()
    }

    func set(_ state: EditState, for key: String) {
        if state.isEmpty {
            edits.removeValue(forKey: key)
        } else {
            edits[key] = state
        }
        scheduleSave()
    }

    func hasEdits(_ url: URL) -> Bool {
        edits[EditStore.key(for: url)] != nil
    }

    private func scheduleSave() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flush() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func flush() {
        pending?.cancel()
        pending = nil
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(edits).write(to: file, options: .atomic)
            try enc.encode(exports).write(to: exportsFile, options: .atomic)
        } catch {
            NSLog("ShotSort: couldn't save edits: \(error)")
        }
    }
}
