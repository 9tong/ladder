import AppKit
import IOSurface
import ScreenCaptureKit
import SwiftUI
import LadderCore

/// 性能自测：`Ladder --bench`。用 8 张全分辨率画面模拟连续滑动，统计帧间隔。
/// 不读触控板、不碰其他 app、不改已保存的分组。
@MainActor
enum Bench {
    private static var keep: [Any] = []

    static func run() {
        let hub = Hub(simulated: true)
        let c = hub.controllers[0], rail = hub.rail(for: c)!
        keep = [hub]
        let scale = c.screen.backingScaleFactor
        let area = NSScreen.flip(c.screen.visibleFrame)
        for (i, s) in Apps.installed().prefix(8).enumerated() {
            c.add(s)
            if i != 5 { c.snapshots.put(s.id, .init(surface: surface(area.size, scale, i), frame: area)) }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--shots"), i + 1 < CommandLine.arguments.count {
            shots(c, rail, URL(fileURLWithPath: CommandLine.arguments[i + 1]))
            return
        }
        c.stage.recordsIntervals = true
        let hz = Double(c.screen.maximumFramesPerSecond)
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            for dir in [1.0, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1, -1, -1] {
                c.handle(.began)
                for k in 1...14 {
                    c.handle(.moved(dir * 0.012 * Double(k)))
                    try? await Task.sleep(for: .milliseconds(8))
                }
                c.handle(.ended(velocity: dir * 1.4))
                try? await Task.sleep(for: .milliseconds(650))
            }
            let ms = c.stage.intervals.map { $0 * 1000 }.sorted()
            let frame = 1000 / hz
            let late = ms.filter { $0 > frame * 1.5 }.count
            print(String(format: "%.0fHz  frames %d  median %.2fms  p99 %.2fms  max %.2fms  late %d",
                         hz, ms.count, ms[ms.count / 2], ms[Int(Double(ms.count) * 0.99)], ms.last ?? 0, late))
            print("late frames at", c.stage.intervals.enumerated().filter { $0.element * 1000 > frame * 1.5 }.map { "#\($0.offset) \(Int($0.element * 1000))ms" })
            print("end position", c.stage.climb.position)
            exit(0)
        }
    }

    /// `--bench --shots 目录 [--dark]`：把各个界面存成图片。
    /// 画面里只有 Ladder 自己的窗口和一张假背景，不会拍到桌面上的其他内容。
    private static func shots(_ c: Controller, _ rail: RailPanel, _ dir: URL) {
        Task {
            func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
            if CommandLine.arguments.contains("--dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
            let suffix = CommandLine.arguments.contains("--dark") ? "-dark" : ""
            let bed = NSWindow(contentRect: c.screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            bed.contentView = NSHostingView(rootView: Bed())
            bed.setFrame(c.screen.frame, display: true)
            bed.level = NSWindow.Level(rawValue: -1)
            bed.orderFrontRegardless()
            NSApp.setActivationPolicy(.regular); await pause(0.3)
            NSApp.activate(ignoringOtherApps: true); await pause(0.3)
            @MainActor func save(_ name: String, _ rect: CGRect) async {
                guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
                      let d = content.displays.first(where: { $0.displayID == c.screen.id }) else { print("no capture", name); return }
                let f = SCContentFilter(display: d, including: content.applications.filter { $0.processID == getpid() }, exceptingWindows: [])
                let config = SCStreamConfiguration(), k = c.screen.backingScaleFactor
                config.sourceRect = rect; config.width = Int(rect.width * k); config.height = Int(rect.height * k); config.showsCursor = false
                guard let image = try? await SCScreenshotManager.captureImage(contentFilter: f, configuration: config) else { print("no image", name); return }
                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name)\(suffix).png"))
            }
            let size = c.screen.frame.size
            @MainActor func around(_ w: NSWindow) -> CGRect {
                CGRect(x: w.frame.minX - c.screen.frame.minX, y: c.screen.frame.maxY - w.frame.maxY, width: w.frame.width, height: w.frame.height).insetBy(dx: -16, dy: -16)
            }
            for p in SettingsPane.allCases {
                let w = SettingsView.window(c.hub, pane: p) { _ in }
                w.setFrameOrigin(NSPoint(x: c.screen.frame.midX - 350, y: c.screen.frame.midY - 260)); w.orderFrontRegardless(); w.makeKeyAndOrderFront(nil); NSRunningApplication.current.activate(options: .activateAllWindows); NSApp.activate(ignoringOtherApps: true); await pause(0.4); w.makeFirstResponder(nil); await pause(0.8)
                await save("settings-\(["分组": "ladders", "手势": "gestures", "权限": "permissions"][p.rawValue]!)", around(w))
                w.orderOut(nil)
            }
            let side = CGRect(x: rail.state.onLeft ? 0 : size.width - 470, y: size.height / 2 - 340, width: 470, height: 680)
            c.handle(.began)
            c.handle(.moved(0.5 * c.hub.travel)); await pause(0.4)
            await save("swipe", CGRect(origin: .zero, size: size))
            c.handle(.ended(velocity: 1)); await pause(0.9)
            rail.show(for: 6); await pause(0.6)
            await save("rail-full", side)
            c.remove(c.slots.items[2].id); c.remove(c.slots.items[4].id); c.remove(c.slots.items[4].id); await pause(0.6)
            await save("rail", side)
            rail.openPicker(); await pause(1.2)
            await save("picker", side)
            rail.hide(); c.hub.delete(c.ladderID!)
            let w = SettingsView.window(c.hub, pane: .ladders) { _ in }
            w.setFrameOrigin(NSPoint(x: c.screen.frame.midX - 350, y: c.screen.frame.midY - 260)); w.orderFrontRegardless(); await pause(1)
            await save("settings-empty", around(w))
            exit(0)
        }
    }

    /// 假背景：彩色渐变加一扇“窗口”，用来看玻璃的折射和文字的清晰度。
    private struct Bed: View {
        var body: some View {
            ZStack {
                LinearGradient(colors: [.indigo, .cyan, .orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing)
                HStack(spacing: 40) { page(.white, .black); page(Color(white: 0.12), .white) }.padding(EdgeInsets(top: 90, leading: 160, bottom: 90, trailing: 60))
            }
        }
        private func page(_ paper: Color, _ ink: Color) -> some View {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(0..<22) { i in Capsule().fill(ink.opacity(0.55)).frame(width: CGFloat(300 + (i * 397) % 420), height: 12) }
            }
            .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            .background(paper, in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private static func surface(_ size: CGSize, _ scale: CGFloat, _ i: Int) -> IOSurface {
        let w = Int(size.width * scale), h = Int(size.height * scale)
        let s = IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA])!
        s.lock(options: [], seed: nil)
        let ctx = CGContext(data: s.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: s.bytesPerRow,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.setFillColor(NSColor(hue: CGFloat(i) / 8, saturation: 0.35, brightness: 0.9, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(NSColor(white: 1, alpha: 0.6).cgColor)
        for k in 0..<24 { ctx.fill(CGRect(x: 160, y: 160 + k * 80, width: 600 + (k * 397) % 2200, height: 28)) }
        s.unlock(options: [], seed: nil)
        return s
    }
}
