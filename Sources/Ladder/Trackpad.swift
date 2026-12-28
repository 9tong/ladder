import AppKit
import IOKit
import LadderCore

/// 直接读取触控板原始触点（系统私有框架 MultitouchSupport，运行时动态加载）。
/// 公开 API 只在自己的窗口里才给触点，做不到全局手势。
final class Trackpad {
    /// 在触控板线程上同步调用，用来第一时间拦下系统的拖移事件。
    var onRaw: ((SwipeRecognizer.Event) -> Void)?
    /// 是否允许开始手势（触控板线程）。
    var allowed: () -> Bool = { false }
    /// 主线程回调。
    var onEvent: ((SwipeRecognizer.Event) -> Void)?

    /// 手指数变化（主线程）。
    var onFingers: ((Int) -> Void)?
    private(set) var deviceCount = 0
    private var fingers: [Device: Int] = [:]

    fileprivate static var shared: Trackpad?

    private typealias Device = UnsafeMutableRawPointer
    private typealias Callback = @convention(c) (Device?, UnsafeRawPointer?, Int32, Double, Int32) -> Int32
    private typealias ListFn = @convention(c) () -> Unmanaged<CFArray>?
    private typealias RegisterFn = @convention(c) (Device, Callback) -> Void
    private typealias StartFn = @convention(c) (Device, Int32) -> Int32
    private typealias StopFn = @convention(c) (Device) -> Int32

    private let list: ListFn, register: RegisterFn, unregister: RegisterFn, start: StartFn, stop: StopFn
    private var devices: CFArray?
    private let lock = NSLock()
    private var recognizers: [Device: SwipeRecognizer] = [:]
    private var active: Device?
    private var notifyPort: IONotificationPortRef?
    private var restartWork: DispatchWorkItem?

    init?() {
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let h = dlopen(path, RTLD_NOW),
              let l = dlsym(h, "MTDeviceCreateList"),
              let r = dlsym(h, "MTRegisterContactFrameCallback"),
              let u = dlsym(h, "MTUnregisterContactFrameCallback"),
              let s = dlsym(h, "MTDeviceStart"),
              let e = dlsym(h, "MTDeviceStop") else { return nil }
        list = unsafeBitCast(l, to: ListFn.self)
        register = unsafeBitCast(r, to: RegisterFn.self)
        unregister = unsafeBitCast(u, to: RegisterFn.self)
        start = unsafeBitCast(s, to: StartFn.self)
        stop = unsafeBitCast(e, to: StopFn.self)
        Trackpad.shared = self
        open()
        watchForChanges()
    }

    private func each(_ body: (Device) -> Void) {
        guard let devices else { return }
        for i in 0..<CFArrayGetCount(devices) {
            if let p = CFArrayGetValueAtIndex(devices, i) { body(UnsafeMutableRawPointer(mutating: p)) }
        }
    }

    private func open() {
        devices = list()?.takeRetainedValue()
        deviceCount = 0
        each { register($0, Trackpad.callback); _ = start($0, 0); deviceCount += 1 }
        log.notice("trackpads \(self.deviceCount)")
    }

    private func close() {
        each { unregister($0, Trackpad.callback); _ = stop($0) }
        lock.lock(); let interrupted = active != nil; recognizers = [:]; active = nil; lock.unlock()
        if interrupted { for e in [SwipeRecognizer.Event.declined, .ended(velocity: 0)] { onRaw?(e); onEvent?(e) } }
        devices = nil
    }

    /// 蓝牙触控板重连、睡眠唤醒之后要重新注册。
    private func watchForChanges() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.scheduleRestart()
        }
        let port = IONotificationPortCreate(kIOMainPortDefault)
        notifyPort = port
        IONotificationPortSetDispatchQueue(port, .main)
        var iterator: io_iterator_t = 0
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, IOServiceMatching("AppleMultitouchDevice"), { ctx, it in
            while case let o = IOIteratorNext(it), o != 0 { IOObjectRelease(o) }
            Unmanaged<Trackpad>.fromOpaque(ctx!).takeUnretainedValue().scheduleRestart()
        }, ctx, &iterator)
        while case let o = IOIteratorNext(iterator), o != 0 { IOObjectRelease(o) }
    }

    private func scheduleRestart() {
        restartWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.close(); self?.open() }
        restartWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
    }

    private static let callback: Callback = { device, data, count, time, _ in
        if let device { Trackpad.shared?.frame(device, data, Int(count), time) }
        return 0
    }

    private func frame(_ device: Device, _ data: UnsafeRawPointer?, _ count: Int, _ time: Double) {
        // 每个触点 96 字节：16 = 编号，20 = 状态，32/36 = 归一化坐标，60 = 长径。状态 3、4 表示手指按在板面上。
        var points: [SwipeRecognizer.Point] = []
        if let data {
            for i in 0..<min(count, 16) {
                let t = data + i * 96
                let state = t.loadUnaligned(fromByteOffset: 20, as: Int32.self)
                guard state == 3 || state == 4 else { continue }
                points.append(.init(id: Int(t.loadUnaligned(fromByteOffset: 16, as: Int32.self)),
                                    x: Double(t.loadUnaligned(fromByteOffset: 32, as: Float.self)),
                                    y: Double(t.loadUnaligned(fromByteOffset: 36, as: Float.self)),
                                    size: Double(t.loadUnaligned(fromByteOffset: 60, as: Float.self))))
            }
        }
        lock.lock()
        let changed = fingers[device] != points.count
        fingers[device] = points.count
        let busy = active != nil && active != device
        var rec = recognizers[device] ?? SwipeRecognizer()
        let before = rec.note
        let events = rec.feed(points, time: time, allowed: { !busy && allowed() })
        recognizers[device] = rec
        let note = rec.note
        for event in events {
            switch event {
            case .touched: active = device
            case .declined, .ended: active = nil
            default: break
            }
        }
        lock.unlock()
        if changed { let n = points.count; DispatchQueue.main.async { self.onFingers?(n) } }
        if events.isEmpty, note != before, note.hasPrefix("not allowed") || note.hasPrefix("scrolling") { log.notice("gesture ignored: \(note, privacy: .public)") }
        for event in events {
            switch event {
            case .moved: break
            case .declined, .ended: log.notice("gesture \(String(describing: event), privacy: .public): \(note, privacy: .public)")
            default: log.notice("gesture \(String(describing: event), privacy: .public)")
            }
            onRaw?(event)
            DispatchQueue.main.async { self.onEvent?(event) }
        }
    }
}
