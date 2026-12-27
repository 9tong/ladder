import AppKit

/// 单色标志，App 图标的简化版：中间一条最重，上下各一条。用在菜单栏和设置里。
enum Glyph {
    static let mark = make(18)

    static func make(_ side: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            let t = NSAffineTransform(); t.scale(by: side / 18); t.concat()
            NSColor.black.setFill()
            for (x, y, h, r) in [(2, 6.5, 5, 1.7), (3.5, 2.5, 2, 1), (3.5, 13.5, 2, 1)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
                NSBezierPath(roundedRect: NSRect(x: x, y: y, width: 18 - 2 * x, height: h), xRadius: r, yRadius: r).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
