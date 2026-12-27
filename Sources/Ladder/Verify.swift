import AppKit
import ScreenCaptureKit
import os

/// 真机自检，由设置里的“流畅度检查”触发。
/// 自动切换几次，逐帧检查屏幕，只把数值写进日志，不保存任何画面。
/// 动画停下之后画面应当完全静止；若此时仍有大幅变化，就是露出了系统的空间切换或闪烁。
final class Verify: NSObject, SCStreamOutput, @unchecked Sendable {
    private struct Frame { let t: CFTimeInterval; let px: [UInt8] }
    private static var keep: Verify?
    private let lock = NSLock()
    private var frames: [Frame] = []
    private var checked = 0, bad = 0
    private var verdict: String {
        checked == 0 ? tr("未能完成检查，请再试一次。") : bad == 0 ? tr("切换 %d 次，画面正常。", checked) : tr("切换 %d 次，有 %d 次画面异常。", checked, bad)
    }
    private let w = 96, h = 54

    @MainActor static func start(_ c: Controller, done: @escaping (String) -> Void) {
        guard keep == nil else { return }
        let v = Verify(); keep = v
        Task { await v.run(c); keep = nil; done(v.verdict) }
    }

    @MainActor private func run(_ c: Controller) async {
        func idle() -> Double {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        }
        guard c.slots.items.count > 1,
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
              let d = content.displays.first(where: { $0.displayID == c.screen.id }) else { log.notice("verify: cannot capture"); return }
        let config = SCStreamConfiguration()
        config.width = w; config.height = h
        config.showsCursor = false
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        let stream = SCStream(filter: SCContentFilter(display: d, excludingWindows: []), configuration: config, delegate: nil)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "ladder.verify"))
            try await stream.startCapture()
        } catch { log.notice("verify: stream failed"); return }
        let display = c.display
        try? await Task.sleep(for: .seconds(0.5))
        let n = c.slots.items.count
        let path = [0] + Array(1..<n) + [n - 2]
        for (k, i) in path.enumerated() {
            if k > 0, idle() < 1 { log.notice("verify: user is back, stopped"); break }
            lock.withLock { frames = [] }
            var settle: CFTimeInterval?, dismiss: CFTimeInterval?, lastAnimating: CFTimeInterval?
            c.stage.onSettle = { settle = CACurrentMediaTime() }
            let t0 = CACurrentMediaTime()
            let old = c.stage.onDismiss
            c.stage.onDismiss = { dismiss = CACurrentMediaTime(); old?() }
            c.climb(to: i)
            while CACurrentMediaTime() - t0 < 3, dismiss.map({ CACurrentMediaTime() - $0 < 0.8 }) ?? true {
                if Spaces.isAnimating(display) { lastAnimating = CACurrentMediaTime() }
                try? await Task.sleep(for: .milliseconds(8))
            }
            c.stage.onDismiss = old
            c.stage.onSettle = nil
            let cur = Spaces.current(display)
            log.notice("verify state: front=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-", privacy: .public) space=\(cur?.id ?? 0) full=\(cur?.isFullscreen == true)")
            report(i, t0, settle, dismiss, lastAnimating, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == c.slots.items[i].id)
        }
        try? await stream.stopCapture()
        log.notice("verify: done")
    }

    private func report(_ i: Int, _ t0: CFTimeInterval, _ settle: CFTimeInterval?, _ dismiss: CFTimeInterval?, _ anim: CFTimeInterval?, _ arrived: Bool) {
        let all = lock.withLock { frames }
        func ms(_ t: CFTimeInterval?) -> Int { t.map { Int(($0 - t0) * 1000) } ?? -1 }
        guard let settle, let last = all.last else { log.notice("verify \(i): no data"); return }
        func diff(_ a: Frame, _ b: Frame) -> Double {
            zip(a.px, b.px).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(a.px.count)
        }
        let after = all.filter { $0.t > settle + 0.06 }
        let worst = after.map { ($0, diff($0, last)) }.max { $0.1 < $1.1 }
        // 单帧闪烁：与前后两帧都差很多，而前后两帧彼此相近。
        var blinks = 0
        for k in 1..<max(all.count - 1, 1) where all.count > 2 {
            let a = diff(all[k], all[k - 1]), b = diff(all[k], all[k + 1])
            if min(a, b) > 8, diff(all[k - 1], all[k + 1]) < min(a, b) * 0.4 { blinks += 1 }
        }
        // 落地后仍有大幅变化、出现单帧闪烁，或根本没切过去，都算异常。
        checked += 1
        if (worst?.1 ?? 0) > 10 || blinks > 0 || !arrived { bad += 1 }
        log.notice("verify \(i): arrived=\(arrived) settle=\(ms(settle)) systemAnimationEnd=\(ms(anim)) dismiss=\(ms(dismiss)) frames=\(all.count) maxChangeAfterSettle=\(worst?.1 ?? 0, format: .fixed(precision: 1))/255 at=\(ms(worst?.0.t)) blinks=\(blinks)")
    }

    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let p = CMSampleBufferGetImageBuffer(b) else { return }
        let t = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(b))
        CVPixelBufferLockBaseAddress(p, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(p) else { return }
        let row = CVPixelBufferGetBytesPerRow(p)
        var px = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { px[y * w + x] = base.load(fromByteOffset: y * row + x * 4 + 1, as: UInt8.self) } }
        lock.withLock { frames.append(Frame(t: t, px: px)) }
    }
}
