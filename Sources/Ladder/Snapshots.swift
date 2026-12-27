import AppKit
import ScreenCaptureKit
import LadderCore

/// 每格最近一次的窗口画面。IOSurface 直接交给图层显示，不经过 CPU 拷贝。
@MainActor
final class Snapshots {
    struct Shot { let surface: IOSurface; let frame: CGRect }   // frame 为 CG 坐标

    private(set) var shots: [String: Shot] = [:]
    private var windows: [CGWindowID: SCWindow] = [:]
    private var inFlight: Set<String> = []
    private let control: WindowControl
    var onUpdate: ((String, Shot) -> Void)?

    /// 拍下屏幕此刻真实显示的内容（不含 Ladder 自己）。
    /// 全屏 app 的工具栏是另外的窗口，只拍主窗口会缺一块，切换时工具栏就会闪。
    private var displayFilter: (id: CGDirectDisplayID, filter: SCContentFilter)?

    func prepare(_ display: CGDirectDisplayID) {
        guard Self.permitted, displayFilter?.id != display else { return }
        Task { _ = await filter(display) }
    }

    private func filter(_ display: CGDirectDisplayID) async -> SCContentFilter? {
        if let f = displayFilter, f.id == display { return f.filter }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
              let d = content.displays.first(where: { $0.displayID == display }) else { return nil }
        let me = content.applications.filter { $0.processID == getpid() }
        guard !me.isEmpty else { return nil }
        let f = SCContentFilter(display: d, excludingApplications: me, exceptingWindows: [])
        displayFilter = (display, f)
        return f
    }

    /// `frame`：要拍的区域（CG 全局坐标）。
    func screenShot(_ display: CGDirectDisplayID, frame: CGRect, scale: CGFloat) async -> Shot? {
        guard Self.permitted, let filter = await filter(display) else { return nil }
        let origin = CGDisplayBounds(display).origin
        let config = SCStreamConfiguration()
        config.sourceRect = frame.offsetBy(dx: -origin.x, dy: -origin.y)
        config.width = Int(frame.width * scale)
        config.height = Int(frame.height * scale)
        config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        return await shoot(filter, config, frame)
    }

    static var permitted: Bool { CGPreflightScreenCaptureAccess() }

    init(control: WindowControl) { self.control = control }

    func clear() { shots = [:]; generation += 1 }
    private var generation = 0
    func forget(_ id: String) { shots[id] = nil }
    func put(_ id: String, _ shot: Shot) { shots[id] = shot }

    func refresh(_ slots: [Slot], home: Home, screen: NSScreen) {
        let scale = screen.backingScaleFactor
        let whole = NSScreen.flip(screen.frame), area = NSScreen.flip(screen.visibleFrame)
        guard Self.permitted, WindowControl.trusted else { return }
        let todo = slots.filter { !inFlight.contains($0.id) }
        guard !todo.isEmpty else { return }
        todo.forEach { inFlight.insert($0.id) }
        let g = generation
        Task {
            defer { todo.forEach { inFlight.remove($0.id) } }
            let ids = await control.windowIDs(todo, home: home)
            if ids.values.contains(where: { windows[$0] == nil }) {
                guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return }
                windows = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
            }
            for slot in todo {
                guard let id = ids[slot.id], let window = windows[id], let bounds = WindowInfo.bounds(id) else { continue }
                // 窗口还在别的屏幕上：画面按它搬过来之后的样子摆。比例差太多会变形，就用图标卡片。
                var target = bounds
                if !whole.contains(CGPoint(x: bounds.midX, y: bounds.midY)) {
                    let full = NSScreen.screens.contains { NSScreen.flip($0.frame) == bounds }
                    target = full ? whole : area
                    guard abs((bounds.width / bounds.height) / (target.width / target.height) - 1) < 0.05 else { continue }
                }
                if let raw = await capture(window, bounds: bounds, scale: scale), g == generation {
                    let shot = Shot(surface: raw.surface, frame: target)
                    shots[slot.id] = shot
                    onUpdate?(slot.id, shot)
                }
            }
        }
    }

    private func capture(_ window: SCWindow, bounds: CGRect, scale: CGFloat) async -> Shot? {
        let config = SCStreamConfiguration()
        config.width = Int(bounds.width * scale)
        config.height = Int(bounds.height * scale)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.captureResolution = .best
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.backgroundColor = .clear
        return await shoot(SCContentFilter(desktopIndependentWindow: window), config, bounds)
    }

    private func shoot(_ filter: SCContentFilter, _ config: SCStreamConfiguration, _ frame: CGRect) async -> Shot? {
        guard let sample = try? await SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: config),
              let pixels = CMSampleBufferGetImageBuffer(sample),
              let surface = CVPixelBufferGetIOSurface(pixels)?.takeUnretainedValue() else { return nil }
        return Shot(surface: unsafeBitCast(surface, to: IOSurface.self), frame: frame)
    }
}
