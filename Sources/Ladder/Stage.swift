import AppKit
import AVFoundation
import CoreImage
import LadderCore

/// 切换时盖在屏幕上的动画层。
/// 真实窗口全程不动，动的是 GPU 里的窗口画面，所以不受各个 app 自身响应速度影响。
@MainActor
final class Stage: NSObject {
    private final class Card: CALayer {
        let image = CALayer()
        let placeholder = CALayer()
        let icon = CALayer()
        let title = CATextLayer()
        let shade = CALayer()       // 离开视线的一格渐渐变暗

        func setup(_ slot: Slot, size: CGSize, scale: CGFloat) {
            bounds = CGRect(origin: .zero, size: size)
            shadowOpacity = 0.45; shadowRadius = 28; shadowOffset = CGSize(width: 0, height: -10)
            shadowPath = CGPath(roundedRect: bounds, cornerWidth: 12, cornerHeight: 12, transform: nil)

            placeholder.frame = bounds
            placeholder.cornerRadius = 14
            placeholder.backgroundColor = NSColor(white: 0.13, alpha: 1).cgColor
            placeholder.borderColor = NSColor(white: 1, alpha: 0.08).cgColor
            placeholder.borderWidth = 1
            let side: CGFloat = 128
            icon.frame = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2 + 16, width: side, height: side)
            icon.contents = Icons.cgImage(slot.path, side: side * scale)
            title.string = slot.name
            title.font = NSFont.systemFont(ofSize: 20, weight: .medium)
            title.fontSize = 20
            title.alignmentMode = .center
            title.foregroundColor = NSColor(white: 1, alpha: 0.75).cgColor
            title.contentsScale = scale
            title.frame = CGRect(x: 0, y: icon.frame.minY - 44, width: size.width, height: 28)
            placeholder.addSublayer(icon); placeholder.addSublayer(title)
            addSublayer(placeholder)

            image.contentsGravity = .resize
            image.isHidden = true
            image.masksToBounds = true
            addSublayer(image)
            shade.backgroundColor = .black
            shade.opacity = 0
            shade.frame = bounds
            addSublayer(shade)
        }

        func round(_ radius: CGFloat) {
            image.cornerRadius = radius; shade.cornerRadius = radius; placeholder.cornerRadius = radius
        }

        func show(_ surface: IOSurface, frame: CGRect) {
            image.contents = surface
            image.frame = frame
            image.isHidden = false
            shade.frame = frame
            placeholder.isHidden = true
            shadowPath = CGPath(roundedRect: frame, cornerWidth: 12, cornerHeight: 12, transform: nil)
        }
    }

    var climb = Climb()
    /// 真实窗口已就位，动画层可以退场。
    var isReady = true
    var onFrame: ((Double) -> Void)?
    var onDismiss: (() -> Void)?
    var onSettle: (() -> Void)?
    private var settledAt: CFTimeInterval?
    private(set) var isPresented = false
    private(set) var intervals: [Double] = []       // 仅性能测试使用
    var recordsIntervals = false

    private let window: NSPanel
    private let root = CALayer()
    private let backdrop = CAGradientLayer()
    private let wallpaper = CALayer()
    private var cards: [Card] = []
    private var ids: [String] = []
    private var screen: NSScreen
    private var area = CGRect.zero                  // 可用区域，相对屏幕左下角
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var dismissToken = 0
    private var pinned = false
    private let gap: CGFloat = 28

    init(screen: NSScreen) {
        self.screen = screen
        window = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)  // 菜单栏和程序坞保持可见
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let view = NSView()
        view.layer = root
        view.wantsLayer = true
        window.contentView = view
        root.masksToBounds = true
        wallpaper.contentsGravity = .resizeAspectFill
        wallpaper.opacity = 0.4      // 淡淡叠在渐变上：亮壁纸不刺眼，暗壁纸不死黑
        backdrop.colors = [NSColor(red: 0.17, green: 0.20, blue: 0.30, alpha: 1).cgColor, NSColor(red: 0.07, green: 0.08, blue: 0.13, alpha: 1).cgColor]
        backdrop.startPoint = CGPoint(x: 0.5, y: 1); backdrop.endPoint = CGPoint(x: 0.5, y: 0)
        backdrop.addSublayer(wallpaper)
        root.addSublayer(backdrop)
        move(to: screen)
    }

    func move(to screen: NSScreen) {
        self.screen = screen
        window.setFrame(screen.frame, display: false)
        area = screen.visibleFrame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        quietly { backdrop.frame = CGRect(origin: .zero, size: screen.frame.size); wallpaper.frame = backdrop.frame }
        link?.invalidate()
        let l = screen.displayLink(target: self, selector: #selector(tick(_:)))
        l.isPaused = true
        l.add(to: .main, forMode: .common)
        link = l
        loadWallpaper()
    }

    /// 盖上动画层。此刻画面和真实窗口完全重合，看不出切换。
    /// `coversMenuBar`：全程都在桌面上时让出菜单栏，免得它跟着消失又出现。
    func present(_ slots: [Slot], shots: [String: Snapshots.Shot], coversMenuBar: Bool = true) {
        if !isPresented {
            var f = screen.frame
            if !coversMenuBar { f.size.height = area.maxY }
            window.setFrame(f, display: false)
        }
        guard !isPresented else { return }
        dismissToken += 1
        isPresented = true
        root.removeAnimation(forKey: "fade")     // 上一次的淡出可能还没播完
        quietly {
            root.opacity = 1
            cards.forEach { $0.removeFromSuperlayer() }
            ids = slots.map(\.id)
            cards = slots.map { slot in
                let c = Card()
                c.setup(slot, size: area.size, scale: screen.backingScaleFactor)
                if let s = shots[slot.id] { c.show(s.surface, frame: local(s.frame)) }
                root.addSublayer(c)
                return c
            }
            layout()
        }
        window.orderFrontRegardless()
        if !pinned { Spaces.pinAboveSpaces(window.windowNumber); pinned = true }
        last = 0
        link?.isPaused = false
    }

    func update(_ id: String, _ shot: Snapshots.Shot) {
        guard isPresented, let i = ids.firstIndex(of: id) else { return }
        quietly { cards[i].show(shot.surface, frame: local(shot.frame)) }
    }

    private func local(_ cg: CGRect) -> CGRect {
        NSScreen.flip(cg).offsetBy(dx: -screen.frame.minX - area.minX, dy: -screen.frame.minY - area.minY)
    }

    @objc private func tick(_ l: CADisplayLink) {
        let dt = last == 0 ? l.duration : l.targetTimestamp - last
        if recordsIntervals, last != 0 { intervals.append(dt) }
        last = l.targetTimestamp
        climb.advance(by: dt)
        if climb.isSettled, settledAt == nil { settledAt = CACurrentMediaTime(); onSettle?() }
        if !climb.isSettled { settledAt = nil }
        quietly { layout() }
        onFrame?(climb.position)
        if climb.isSettled, isReady { dismiss() }
    }

    private func layout() {
        // 镜头先微微后退，露出圆角和阴影，爬过一格，再推近落位。
        // 停稳时缩放正好为 1、圆角为 0，和真窗口逐像素重合，所以交接时不会跳。
        let p = climb.position, lift = CGFloat(climb.lift)
        let zoom = 1 - 0.10 * lift
        let stride = screen.frame.height + gap
        for (i, c) in cards.enumerated() {
            let d = Double(i) - p
            let hidden = abs(d) > 1.15
            c.isHidden = hidden
            if hidden { continue }
            let far = CGFloat(min(abs(d), 1))
            let s = zoom * (1 - 0.04 * far)
            let mid = root.bounds.midY
            c.position = CGPoint(x: area.midX, y: mid + (area.midY - mid - CGFloat(d) * stride) * zoom)
            c.transform = CATransform3DMakeScale(s, s, 1)
            c.round(20 * lift)
            c.shade.opacity = Float(0.45 * far * far)
        }
    }

    private func dismiss() {
        if let s = settledAt { log.notice("handoff \(Int((CACurrentMediaTime() - s) * 1000))ms after settling") }
        link?.isPaused = true
        dismissToken += 1
        let token = dismissToken
        isPresented = false
        settledAt = nil
        // 从画面柔和地过渡到真窗口；两者内容基本一致，看不出交接。
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.dismissToken == token else { return }
                self.window.orderOut(nil)
                self.quietly { self.cards.forEach { $0.removeFromSuperlayer() }; self.cards = [] }
            }
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.22
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        root.opacity = 0
        root.add(fade, forKey: "fade")
        CATransaction.commit()
        onDismiss?()
    }

    private func quietly(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    /// 背景是预先模糊好的壁纸，运行时没有实时模糊的开销。
    private func loadWallpaper() {
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return }
        Task.detached(priority: .utility) {
            guard let small = await Self.thumbnail(url) else { return }
            let input = CIImage(cgImage: small)
            let out = input.clampedToExtent().applyingGaussianBlur(sigma: 18)
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.1])
                .cropped(to: input.extent)
            guard let image = CIContext().createCGImage(out, from: input.extent) else { return }
            await MainActor.run { self.quietly { self.wallpaper.contents = image } }
        }
    }

    /// 静态壁纸直接缩小；视频壁纸取开头的一帧。
    private nonisolated static func thumbnail(_ url: URL) async -> CGImage? {
        if ["mov", "mp4", "m4v"].contains(url.pathExtension.lowercased()) {
            let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            g.maximumSize = CGSize(width: 640, height: 640)
            g.appliesPreferredTrackTransform = true
            return try? await g.image(at: .zero).image
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 640,
        ] as CFDictionary)
    }

    var windowNumber: Int { window.windowNumber }
}

enum Icons {
    private static let cache = NSCache<NSString, NSImage>()
    static func image(_ path: String) -> NSImage {
        if let i = cache.object(forKey: path as NSString) { return i }
        let i = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(i, forKey: path as NSString)
        return i
    }
    static func cgImage(_ path: String, side: CGFloat) -> CGImage? {
        var r = CGRect(x: 0, y: 0, width: side, height: side)
        return image(path).cgImage(forProposedRect: &r, context: nil, hints: nil)
    }
}
