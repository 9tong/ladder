import AppKit
import ApplicationServices
import LadderCore

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// 通过辅助功能接口摆放、唤起其他 app 的窗口。
/// 所有调用都在后台串行队列里，某个 app 响应慢也不会卡住动画。
final class WindowControl: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ladder.windows", qos: .userInteractive)
    private var original: [String: CGRect] = [:]    // 加入分组前的窗口位置，移除时还原
    private let lock = NSLock()
    private var generation = 0

    private var movingFullscreen = false
    /// 正在把一个全屏窗口从别的屏幕搬过来，要好几秒。
    var isMovingFullscreen: Bool { lock.lock(); defer { lock.unlock() }; return movingFullscreen }
    private func setMoving(_ on: Bool) { lock.lock(); movingFullscreen = on; lock.unlock() }

    static var trusted: Bool { AXIsProcessTrusted() }

    /// 作废还没执行的唤起请求。连续快扫时，中途路过的 app 不会被真的激活。
    func cancelPending() { lock.lock(); generation += 1; lock.unlock() }
    private func isCurrent(_ g: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return g == generation }

    /// 唤起一格。普通窗口铺满区域；全屏 app 保持全屏，直接切到它的空间。窗口在别的屏幕上时搬过来。
    /// 完成（或放弃）后在主线程回调。
    func bring(_ slot: Slot, to area: CGRect, home: Home, done: @escaping () -> Void) {
        cancelPending()
        lock.lock(); let g = generation; lock.unlock()
        queue.async { [self] in
            defer { DispatchQueue.main.async(execute: done) }
            guard isCurrent(g) else { return }
            let startSpace = Spaces.current(home.display)?.id
            var window = locate(slot, home, g)
            if window == nil {
                goHome(home, g)
                launch(slot)
                window = wait(10, g) { self.app(slot).flatMap { self.windows($0).first?.element } }
            }
            guard let window, let app = app(slot), isCurrent(g) else {
                log.notice("bring \(slot.id, privacy: .public): no window")
                return
            }
            if app.isHidden { app.unhide() }
            var full = get(window, "AXFullScreen") == true
            if full, let id = windowID(window), !isOn(home.display, id) {
                full = moveFullscreen(window, app, slot, to: area, home: home)
            }
            if !full {
                if let f = frame(window), !area.contains(CGPoint(x: f.midX, y: f.midY)) { goHome(home, g) }
                place(window, slot: slot, in: area)
            }
            guard isCurrent(g) else { return }
            set(window, kAXMainAttribute, kCFBooleanTrue)
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            activate(app)
            // 等真窗口确实到了最前面，再让动画层退场，避免闪一下。
            let id = windowID(window)
            let ok = wait(1.6, g) { () -> Bool? in
                if let id, let now = Spaces.current(home.display)?.id {
                    guard Spaces.containing(id).contains(now) else { return nil }
                    if full { return true }     // 全屏空间里只有它自己
                }
                return WindowInfo.frontPID(in: area) == app.processIdentifier || WindowInfo.frontApp(in: area) == slot.id ? true : nil
            }
            // 换了空间：等系统的横移动画在动画层后面真正播完。
            if Spaces.current(home.display)?.id != startSpace {
                // 看到动画开始就等它结束；没看到就保守地多停一会儿。
                let since = Date()
                var seen = false, still = 0
                _ = wait(1.5, g) { () -> Bool? in
                    if Spaces.isAnimating(home.display) { seen = true; still = 0 } else { still += 1 }
                    return still >= 4 && (seen || Date().timeIntervalSince(since) > 0.6) ? true : nil
                }
                log.notice("space transition: seen=\(seen) waited=\(Int(Date().timeIntervalSince(since) * 1000))ms")
            }
            log.notice("bring \(slot.id, privacy: .public): full=\(full) front=\(ok == true)")
        }
    }

    private func isOn(_ display: String, _ id: CGWindowID) -> Bool {
        let here = Set(Spaces.all().filter { $0.display == display }.map(\.id))
        // 关掉“显示器具有单独的空间”时分不出是哪块屏幕，就当在这里，不搬。
        return here.isEmpty || !here.isDisjoint(with: Spaces.containing(id))
    }

    /// 系统不能直接搬全屏窗口：先退出全屏，挪到这块屏幕，再重新进入全屏。
    /// 一旦开始就做完，不理会中途的取消，免得把窗口丢在半路。返回最后是否全屏。
    private func moveFullscreen(_ w: AXUIElement, _ app: NSRunningApplication, _ slot: Slot, to area: CGRect, home: Home) -> Bool {
        setMoving(true)
        defer { setMoving(false) }
        let start = Date()
        func until(_ seconds: Double, _ test: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while !test() { if Date() > end { return false }; usleep(16_000) }
            return true
        }
        func idle() -> Bool { !Set(Spaces.all().map(\.display)).contains(where: Spaces.isAnimating) }
        set(w, "AXFullScreen", kCFBooleanFalse)
        let left = until(3) { get(w, "AXFullScreen") != true && windowID(w).map { id in
            Spaces.all().contains { !$0.isFullscreen && Spaces.containing(id).contains($0.id) } } == true && idle() }
        lock.lock(); let g = generation; lock.unlock()
        goHome(home, g)
        // 刚退出全屏时系统还会把窗口放回原位，挪一次不一定算数，直到它真的到了这块屏幕为止。
        let moved = until(2.5) {
            place(w, slot: slot, in: area)
            usleep(80_000)
            return windowID(w).map { isOn(home.display, $0) } == true && frame(w).map { area.contains(CGPoint(x: $0.midX, y: $0.midY)) } == true
        }
        set(w, kAXMainAttribute, kCFBooleanTrue)
        activate(app)
        set(w, "AXFullScreen", kCFBooleanTrue)
        let entered = until(3) { get(w, "AXFullScreen") == true && windowID(w).map { id in
            Spaces.current(home.display).map { $0.isFullscreen && Spaces.containing(id).contains($0.id) } == true } == true && idle() }
        log.notice("move fullscreen \(slot.id, privacy: .public): left=\(left) moved=\(moved) entered=\(entered) \(Int(Date().timeIntervalSince(start) * 1000))ms")
        return get(w, "AXFullScreen") == true
    }

    private struct Found { let element: AXUIElement; let id: CGWindowID?; let spaces: [UInt64]; let full: Bool }

    /// 辅助功能此刻看得到的标准窗口，主窗口排第一。别的空间里的窗口通常看不到。
    private func windows(_ app: NSRunningApplication) -> [Found] {
        let e = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(e, 0.6)
        var all: [AXUIElement] = []
        if let w: AXUIElement = get(e, kAXMainWindowAttribute) { all.append(w) }
        for w in get(e, kAXWindowsAttribute) as [AXUIElement]? ?? [] where !all.contains(where: { CFEqual($0, w) }) { all.append(w) }
        return all.filter(isStandard).map { w in
            let id = windowID(w)
            return Found(element: w, id: id, spaces: id.map(Spaces.containing) ?? [], full: get(w, "AXFullScreen") == true)
        }
    }

    /// 选出要切过去的窗口：先找这块显示器此刻显示着的，再找它其他空间里的，最后才用别的显示器上的。
    private func locate(_ slot: Slot, _ home: Home, _ g: Int) -> AXUIElement? {
        guard let app = app(slot) else { return nil }
        let now = Spaces.current(home.display)?.id
        let here = Set(Spaces.all().filter { $0.display == home.display }.map(\.id))
        func best(_ list: [Found]) -> AXUIElement? {
            (list.first { w in now.map(w.spaces.contains) ?? false } ?? list.first { !here.isDisjoint(with: $0.spaces) })?.element
        }
        var seen = windows(app)
        if let w = best(seen) { return w }
        let listed = listedWindows(app)
        guard listed.contains(where: { !here.isDisjoint(with: $0.spaces) }) || (seen.isEmpty && !listed.isEmpty) else {
            return seen.first?.element
        }
        activate(app)       // 窗口在别的空间，辅助功能还看不到：激活后系统会切过去
        _ = wait(1.5, g) { () -> Bool? in seen = self.windows(app); return best(seen) != nil ? true : nil }
        return best(seen) ?? seen.first?.element
    }

    private func wait<T>(_ seconds: Double, _ g: Int, _ probe: () -> T?) -> T? {
        let end = Date().addingTimeInterval(seconds)
        while isCurrent(g) {
            if let v = probe() { return v }
            if Date() > end { return nil }
            usleep(16_000)
        }
        return nil
    }

    private func activate(_ app: NSRunningApplication) {
        set(AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute, kCFBooleanTrue)
        DispatchQueue.main.async { app.activate() }
    }

    /// 让屏幕回到分组所在的桌面：在那里放一个看不见的小窗口并激活它，系统就会切过去。
    private func goHome(_ home: Home, _ g: Int) {
        guard let now = Spaces.current(home.display), now.isFullscreen else { return }
        guard let target = Spaces.desktops(on: now.display).first(where: { $0.key == home.desktop }) else { return }
        DispatchQueue.main.sync { MainActor.assumeIsolated { Anchor.activate(in: target.id) } }
        let ok = wait(1.2, g) { Spaces.current(home.display)?.id == target.id ? true : nil }
        log.notice("go home ok=\(ok == true)")
        usleep(300_000)
        DispatchQueue.main.async { MainActor.assumeIsolated { Anchor.dismiss() } }
    }

    /// 只摆好位置，不抢焦点、不切桌面。只动这块显示器上看得见的窗口，不碰全屏的。
    func arrange(_ slots: [Slot], in area: CGRect, home: Home, done: @escaping () -> Void) {
        queue.async { [self] in
            defer { DispatchQueue.main.async(execute: done) }
            guard let now = Spaces.current(home.display) else { return }
            for s in slots {
                guard let app = app(s) else { continue }
                let list = windows(app)
                if let w = list.first(where: { $0.spaces.contains(now.id) }) {
                    if !w.full { place(w.element, slot: s, in: area) }
                }
            }
        }
    }

    func restore(_ slot: Slot) {
        queue.async { [self] in
            guard let r = original.removeValue(forKey: slot.id), let w = app(slot).flatMap({ windows($0).first }), !w.full else { return }
            setFrame(w.element, r)
        }
    }

    /// 截图用：每一格对应的窗口，优先级和 `locate` 一致，但不切换空间。
    func windowIDs(_ slots: [Slot], home: Home) async -> [String: CGWindowID] {
        await withCheckedContinuation { c in
            queue.async { [self] in
                let spaces = Spaces.all()
                let now = Spaces.current(home.display)?.id ?? 0
                let here = Set(spaces.filter { $0.display == home.display }.map(\.id))
                var out: [String: CGWindowID] = [:]
                for s in slots {
                    guard let a = app(s) else { continue }
                    let list = listedWindows(a)
                    out[s.id] = (list.first { $0.spaces.contains(now) } ?? list.first { !here.isDisjoint(with: $0.spaces) } ?? list.first)?.id
                }
                c.resume(returning: out)
            }
        }
    }

    // MARK: - 辅助功能细节

    private func app(_ slot: Slot) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: slot.id).first { !$0.isTerminated }
    }

    private func launch(_ slot: Slot) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: slot.path), configuration: config)
    }

    private func windowID(_ w: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(w, &id) == .success && id != 0 ? id : nil
    }

    /// 系统窗口列表里这个 app 的窗口，含其他空间的，从大到小。
    private func listedWindows(_ app: NSRunningApplication) -> [(id: CGWindowID, spaces: [UInt64])] {
        let all = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        return all.compactMap { w -> (id: CGWindowID, spaces: [UInt64], size: CGFloat)? in
            guard (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == app.processIdentifier,
                  (w[kCGWindowLayer as String] as? Int) == 0, (w[kCGWindowAlpha as String] as? Double ?? 0) > 0,
                  let d = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: d),
                  r.width >= 300, r.height >= 200, let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { return nil }
            let spaces = Spaces.containing(id)
            return spaces.isEmpty ? nil : (id, spaces, r.width * r.height)
        }.sorted { $0.size > $1.size }.map { ($0.id, $0.spaces) }
    }

    private func isStandard(_ w: AXUIElement) -> Bool {
        let sub: String? = get(w, kAXSubroleAttribute)
        return sub == kAXStandardWindowSubrole
    }

    private func place(_ w: AXUIElement, slot: Slot, in area: CGRect) {
        if get(w, kAXMinimizedAttribute) == true { set(w, kAXMinimizedAttribute, kCFBooleanFalse) }
        guard let now = frame(w) else { return }
        if original[slot.id] == nil, now != area { original[slot.id] = now }
        guard now != area else { return }
        setFrame(w, area)
        // 跨屏幕时，系统可能还按旧屏幕限制大小，等它认出新屏幕后再设一次。
        if !area.contains(CGPoint(x: now.midX, y: now.midY)) {
            for _ in 0..<3 where frame(w) != area { usleep(40_000); setFrame(w, area) }
        }
        // 有些 app 的窗口大小固定或按字符网格取整，居中放。
        if let got = frame(w), got.width < area.width - 40 || got.height < area.height - 40 {
            setPosition(w, CGPoint(x: area.midX - got.width / 2, y: max(area.minY, area.midY - got.height / 2)))
        }
    }

    private func frame(_ w: AXUIElement) -> CGRect? {
        guard let p: AXValue = get(w, kAXPositionAttribute), let s: AXValue = get(w, kAXSizeAttribute) else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p, .cgPoint, &point); AXValueGetValue(s, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    private func setFrame(_ w: AXUIElement, _ r: CGRect) {
        // 先移动再缩放再移动：跨屏幕时尺寸会先被旧屏幕限制住。
        setPosition(w, r.origin)
        var size = r.size
        if let v = AXValueCreate(.cgSize, &size) { set(w, kAXSizeAttribute, v) }
        setPosition(w, r.origin)
    }

    private func setPosition(_ w: AXUIElement, _ p: CGPoint) {
        var p = p
        if let v = AXValueCreate(.cgPoint, &p) { set(w, kAXPositionAttribute, v) }
    }

    private func get<T>(_ e: AXUIElement, _ key: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success, let v else { return nil }
        if T.self == AXUIElement.self, CFGetTypeID(v) != AXUIElementGetTypeID() { return nil }
        if T.self == AXValue.self, CFGetTypeID(v) != AXValueGetTypeID() { return nil }
        return v as? T
    }

    private func set(_ e: AXUIElement, _ key: String, _ v: CFTypeRef) {
        AXUIElementSetAttributeValue(e, key as CFString, v)
    }
}

/// 用来切回指定桌面的隐形小窗口。
@MainActor
private enum Anchor {
    private static var window: NSWindow?
    static func activate(in space: UInt64) {
        let w = window ?? NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1, height: 1), styleMask: .borderless, backing: .buffered, defer: false)
        window = w
        w.isReleasedWhenClosed = false
        w.alphaValue = 0.01
        w.orderFrontRegardless()
        Spaces.moveOwnWindow(CGWindowID(w.windowNumber), to: space)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
    static func dismiss() { window?.orderOut(nil) }
}
