import AppKit

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }
}

enum Theme {
    static let win = NSColor(hex: 0x2a2a2c)
    static let panel = NSColor(hex: 0x1f1f21)
    static let field = NSColor(hex: 0x141416)
    static let view = NSColor(hex: 0x161618)
    static let hover = NSColor(white: 1, alpha: 0.06)
    static let line = NSColor(hex: 0x39393c)
    static let line2 = NSColor(hex: 0x4a4a4e)
    static let text = NSColor(hex: 0xe8e8ea)
    static let text2 = NSColor(hex: 0xa2a3a8)
    static let text3 = NSColor(hex: 0x6f7075)
    static let accent = NSColor(hex: 0x2f7cf6)
    static let selDim = NSColor(hex: 0x3a3a3e)
    static let panelHead = NSColor(hex: 0x29292b)
    static let track = NSColor(hex: 0x47474b)
    static let ok = NSColor(hex: 0x34c759)
    static let warn = NSColor(hex: 0xff9f0a)
    static let danger = NSColor(hex: 0xff453a)

    static let ui = NSFont.systemFont(ofSize: 12)
    static let uiSemibold = NSFont.systemFont(ofSize: 12, weight: .semibold)
    static let title = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let small = NSFont.systemFont(ofSize: 11)
    static let smallSemibold = NSFont.systemFont(ofSize: 11, weight: .semibold)
    static let keycap = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
    static let digits = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    static let smallDigits = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)

    static func color(for bin: Bin) -> NSColor {
        switch bin.name {
        case "Cinematic": return NSColor(hex: 0xbf5af2)
        case "Cool": return NSColor(hex: 0x64d2ff)
        case "Funny": return NSColor(hex: 0xffd60a)
        default: return NSColor(hex: 0xff453a)
        }
    }
}

func textSize(_ s: String, _ font: NSFont) -> NSSize {
    (s as NSString).size(withAttributes: [.font: font])
}

func drawText(_ s: String, _ font: NSFont, _ color: NSColor, x: CGFloat, midY: CGFloat, right: Bool = false) {
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    let size = (s as NSString).size(withAttributes: attrs)
    (s as NSString).draw(at: NSPoint(x: right ? x - size.width : x, y: midY - size.height / 2), withAttributes: attrs)
}

func drawText(_ s: String, _ font: NSFont, _ color: NSColor, in rect: NSRect, mode: NSLineBreakMode = .byTruncatingTail) {
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = mode
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
    let h = ceil((s as NSString).size(withAttributes: attrs).height)
    (s as NSString).draw(with: NSRect(x: rect.minX, y: rect.midY - h / 2, width: rect.width, height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
}

@discardableResult
func drawKeycap(_ label: String, x: CGFloat, midY: CGFloat) -> CGFloat {
    let size = textSize(label, Theme.keycap)
    let w = max(20, ceil(size.width) + 10)
    let rect = NSRect(x: x + 0.5, y: midY - 9.5, width: w - 1, height: 19)
    let path = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
    Theme.field.setFill()
    path.fill()
    Theme.line2.setStroke()
    path.lineWidth = 1
    path.stroke()
    drawText(label, Theme.keycap, Theme.text, x: x + (w - size.width) / 2, midY: midY)
    return w
}
