import AppKit
import LadderCore

/// 系统开了「三指拖移」时，三指一动就会产生鼠标按下和拖动。
/// 切换时把这些事件吞掉；判定为拖移时原样放行，所以不需要用户关掉系统设置。
/// 事件监听跑在独立线程，不会拖慢系统的鼠标事件。
final class MouseGate {
    private enum Mode { case pass, hold, swallow }
    private static let marker: Int64 = 0x4C414444

    private let lock = NSLock()
    private var mode = Mode.pass
    private var held: CGEvent?
    private var sawDown = false
    private var lastFeed = 0.0
    private var fingersUpAt: CFAbsoluteTime?
    private var cursor: CGPoint?
    private var tap: CFMachPort?
    /// 已经放行给 app、还没抬起的那次按下（从哪里按下的）。
    private var pressed: CGPoint?

    /// 一块屏幕上，最前面是哪些 app 时可以滑动。
    struct Zone { let rect: CGRect; let apps: Set<String> }
    private var zones: [Zone] = []

    func configure(_ zones: [Zone]) { lock.lock(); self.zones = zones; lock.unlock() }

    /// 指针所在屏幕最前面的 app 在不在分组里（触控板线程）。不在就完全不插手，三指手势照常归系统。
    var cursorInRegion: Bool {
        guard let p = CGEvent(source: nil)?.location else { return false }
        if isDragging(at: p) { log.notice("still dragging"); return false }
        lock.lock(); let zone = zones.first { $0.rect.contains(p) }; lock.unlock()
        guard let zone, !zone.apps.isEmpty, let app = WindowInfo.frontApp(in: zone.rect) else { return false }
        if !zone.apps.contains(app) { log.notice("not in a group: \(app, privacy: .public)"); return false }
        return true
    }

    /// 正拖着东西：三指拖移中途抬手再放下是接着拖，不能当成切换。
    private func isDragging(at p: CGPoint) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let from = pressed else { return false }
        guard CGEventSource.buttonState(.combinedSessionState, button: .left) else { pressed = nil; return false }
        return hypot(p.x - from.x, p.y - from.y) > 60
    }

    var isRunning: Bool { tap != nil }

    func start() {
        guard tap == nil else { return }
        let mask: CGEventMask = [CGEventType.leftMouseDown, .leftMouseDragged, .leftMouseUp]
            .reduce(0) { $0 | (1 << $1.rawValue) }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                eventsOfInterest: mask, callback: { _, type, event, ctx in
            Unmanaged<MouseGate>.fromOpaque(ctx!).takeUnretainedValue().handle(type, event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        log.notice("mouse gate \(self.tap != nil ? "on" : "FAILED", privacy: .public)")
        guard let tap else { return }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        let thread = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CFRunLoopRun()
        }
        thread.qualityOfService = .userInteractive
        thread.name = "ladder.mouse-gate"
        thread.start()
    }

    func feed(_ event: SwipeRecognizer.Event) {
        guard tap != nil else { return }
        lock.lock()
        var replay: CGEvent?
        var letGo = false
        lastFeed = CFAbsoluteTimeGetCurrent()
        switch event {
        case .touched:
            mode = .hold; held = nil; sawDown = false; fingersUpAt = nil
            cursor = CGEvent(source: nil)?.location
        case .declined:
            if mode == .hold { replay = held; pressed = held?.location ?? pressed; held = nil; mode = .pass }
        case .began:
            // app 已经收到了按下，后面的抬起却会被吞掉：先替它补上抬起，免得一直停在拖移状态。
            letGo = pressed != nil && held == nil && CGEventSource.buttonState(.combinedSessionState, button: .left)
            sawDown = held != nil || letGo
            pressed = nil
            held = nil; mode = .swallow
        case .moved:
            break
        case .ended:
            if mode == .swallow {
                fingersUpAt = CFAbsoluteTimeGetCurrent()
                if !sawDown { mode = .pass }
            }
        }
        let home = (event.isEnd && sawDown) ? cursor : nil
        lock.unlock()
        if let replay { post(replay) }
        if letGo, let p = CGEvent(source: nil)?.location,
           let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left) { post(up) }
        if let home { CGWarpMouseCursorPosition(home) }
    }

    private func post(_ e: CGEvent) {
        e.setIntegerValueField(.eventSourceUserData, value: Self.marker)
        e.post(tap: .cgSessionEventTap)
    }

    private func track(_ type: CGEventType, _ event: CGEvent) {
        if type == .leftMouseDown { pressed = event.location }
        if type == .leftMouseUp { pressed = nil }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.marker { return pass }
        lock.lock(); defer { lock.unlock() }
        // 保险：触控板数据中断（如蓝牙断开）时，绝不能一直拦着鼠标。
        if mode != .pass, CFAbsoluteTimeGetCurrent() - lastFeed > 1.2 {
            mode = .pass
            if let down = held, type != .leftMouseDown { held = nil; pressed = type == .leftMouseUp ? nil : down.location; post(down); if let e = event.copy() { post(e) }; return nil }
            held = nil
        }
        switch mode {
        case .pass:
            track(type, event)
            return pass
        case .hold:
            if type == .leftMouseDown { held = event.copy(); return nil }
            guard let down = held else { track(type, event); return pass }
            if type == .leftMouseUp {       // 三指点按得很快：补发按下，再放行抬起
                held = nil; mode = .pass
                post(down); 
                if let up = event.copy() { post(up) }
            }
            return nil
        case .swallow:
            // 系统会在抬手后稍晚才补一个「鼠标抬起」，等到它或者超时为止。
            if let t = fingersUpAt, CFAbsoluteTimeGetCurrent() - t > 1.2 { mode = .pass; track(type, event); return pass }
            if type == .leftMouseDown {
                if fingersUpAt != nil { mode = .pass; track(type, event); return pass }
                sawDown = true
            }
            if type == .leftMouseUp, sawDown {
                sawDown = false
                if fingersUpAt != nil { mode = .pass }
            }
            return nil
        }
    }
}

private extension SwipeRecognizer.Event {
    var isEnd: Bool { if case .ended = self { return true }; return false }
}
