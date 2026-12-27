import AppKit
import Combine
import LadderCore

/// 分组上的位置指示。滑动时逐帧更新，刻意不走 SwiftUI。
@MainActor
final class RailMotion {
    var position = 0.0 { didSet { onChange?(position) } }
    var onChange: ((Double) -> Void)?
}

/// 一块显示器。最前面的 app 属于哪个分组，就用哪个。
@MainActor
final class Controller: ObservableObject {
    @Published private(set) var slots = SlotList()
    @Published private(set) var removed: (slot: Slot, index: Int, wasCurrent: Bool)?
    @Published private(set) var ladderID: String?
    let display: String
    private(set) var currentID: String? { didSet { if let ladderID { currents[ladderID] = currentID } } }
    /// 正在编辑分组时，不随前台 app 换来换去。
    var isEditing = false
    private var lastDesktop = ""

    let hub: Hub
    let motion = RailMotion()
    let snapshots: Snapshots
    let stage: Stage
    private(set) var screen: NSScreen
    var onSwipe: (() -> Void)?          // 切换开始，分组浮现
    var onScreenChange: (() -> Void)?

    private var windows: WindowControl { hub.windows }
    private var simulated: Bool { hub.simulated }
    private var travel: Double { hub.travel }
    private var currents: [String: String] = [:]    // 每个分组各自停在哪一格
    private var landing = 0
    private var undoTimer: Timer?

    init(hub: Hub, screen: NSScreen) {
        self.hub = hub
        self.screen = screen
        display = Spaces.displayUUID(screen.id)
        snapshots = Snapshots(control: hub.windows)
        stage = Stage(screen: screen)
        stage.onFrame = { [weak self] p in self?.motion.position = p }
        stage.onDismiss = { [weak self] in self?.settled() }
        snapshots.onUpdate = { [weak self] id, shot in if id != self?.currentID { self?.stage.update(id, shot) } }
        snapshots.prepare(screen.id)
        resolve()
    }

    // MARK: - 屏幕与桌面

    func screenChanged(_ s: NSScreen) {
        screen = s
        stage.move(to: s)
        onScreenChange?()
        rearrange()
    }

    private var home: Home {
        let now = Spaces.current(display)
        if let now, !now.isFullscreen { lastDesktop = now.key }
        let known = Spaces.desktops(on: display).map(\.key)
        return Home(display: display, desktop: known.contains(lastDesktop) ? lastDesktop : known.first ?? "")
    }

    /// 按最前面的 app 选分组。它不在任何分组里时保持原样，只是滑动不会响应。
    /// 返回最前面的 app 是否就在这个分组里。
    @discardableResult
    func resolve(force: Bool = false) -> Bool {
        guard !simulated, !stage.isPresented, force || !isEditing else { return false }
        if hub.ladders[ladderID] == nil { show(hub.ladders.all.first?.id) }
        guard let app = WindowInfo.frontApp(in: NSScreen.flip(screen.frame)),
              let owner = hub.ladders.owner(of: app) else { return false }
        if owner.id != ladderID { show(owner.id) }
        sync(app)
        return true
    }

    /// 换成另一个分组。
    func show(_ id: String?) {
        ladderID = id
        slots = hub.ladders[id]?.list ?? SlotList()
        removed = nil
        currentID = id.flatMap { currents[$0] }.flatMap { slots.index(of: $0) != nil ? $0 : nil } ?? slots.items.first?.id
        live = nil
        snapshots.clear()
        reposition()
        if let l = hub.ladders[id] { log.notice("ladder \(l.name, privacy: .public): \(self.slots.items.count) apps") }
        rearrange()
    }

    /// 分组在别处被改动（app 被搬走、分组被删除）后同步。
    func reload() {
        guard let l = hub.ladders[ladderID] else { return show(hub.ladders.all.first?.id) }
        guard l.list != slots else { return }
        slots = l.list
        if currentID.flatMap(slots.index(of:)) == nil { currentID = slots.items.first?.id }
        reposition()
    }

    func rearrange() {
        guard !simulated, WindowControl.trusted, !slots.items.isEmpty else { return }
        windows.arrange(slots.items, in: area, home: home) { [weak self] in
            guard let self else { return }
            self.snapshots.refresh(self.slots.items, home: self.home, screen: self.screen)
        }
    }

    private var area: CGRect { NSScreen.flip(screen.visibleFrame) }

    // MARK: - 切换

    func handle(_ e: SwipeRecognizer.Event) {
        let sign = hub.reversed ? -1.0 : 1.0
        switch e {
        case .touched:
            // 手指刚落下就抢拍当前画面。
            resolve(force: true)
            if !stage.isPresented { shootLive() }
        case .declined:
            break
        case .began:
            guard slots.items.count > 1 else { return }
            hub.countSwipe()
            landing += 1
            windows.cancelPending()
            stage.isReady = false
            swipe = Swipe()
            whenLive { [weak self] in
                guard let self, var s = self.swipe else { return }
                self.origin = self.stage.climb.target
                s.base = s.delta        // 从此刻开始跟手，起步不会跳
                s.started = true
                self.swipe = s
                self.stage.climb.beginTracking()
                self.present()
                self.onSwipe?()
                if let v = s.velocity { self.finish(v) }
            }
        case .moved(let d):
            swipe?.delta = sign * d / travel
            if let s = swipe, s.started { stage.climb.track(delta: s.delta - s.base) }
        case .ended(let v):
            guard swipe != nil else { return }
            swipe?.velocity = sign * v / travel
            if swipe?.started == true { finish(sign * v / travel) }
        }
    }

    private struct Swipe { var delta = 0.0, base = 0.0, started = false, velocity: Double? }
    private var swipe: Swipe?
    private var origin = 0

    private func finish(_ velocity: Double) {
        swipe = nil
        land(stage.climb.endTracking(velocity: velocity))
    }

    // MARK: 当前画面

    /// 屏幕此刻的真实画面。
    private var live: (shot: Snapshots.Shot?, at: CFTimeInterval)?
    private var shooting = false
    private var waiting: (() -> Void)?

    private func shootLive() {
        guard !simulated, Snapshots.permitted, !shooting else { return }
        shooting = true
        live = nil
        let start = CACurrentMediaTime()
        let full = Spaces.current(display)?.isFullscreen == true
        Task {
            let shot = await snapshots.screenShot(screen.id, frame: full ? NSScreen.flip(screen.frame) : area, scale: screen.backingScaleFactor)
            shooting = false
            live = (shot, CACurrentMediaTime())
            log.debug("live shot \((CACurrentMediaTime() - start) * 1000, format: .fixed(precision: 0))ms ok=\(shot != nil)")
            let w = waiting; waiting = nil; w?()
        }
    }

    /// 等当前画面就绪再盖上动画层。拿旧画面先盖上会闪一下；最多等 120ms。
    private func whenLive(_ body: @escaping () -> Void) {
        if stage.isPresented || simulated || !Snapshots.permitted { return body() }
        if !shooting, let l = live, CACurrentMediaTime() - l.at < 0.3 { return body() }
        shootLive()
        var done = false
        let once = { if !done { done = true; body() } }
        waiting = once
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { once() }
    }

    private func present() {
        guard !stage.isPresented else { return }
        var shots = snapshots.shots
        let i = stage.climb.target
        if let shot = live?.shot, slots.items.indices.contains(i) {
            let id = slots.items[i].id
            shots[id] = shot
            if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == id { snapshots.put(id, shot) }
        }
        live = nil
        // 上下几格只要有一格要进出全屏，就连菜单栏一起盖住。
        let height = screen.frame.height
        let full = Spaces.current(display)?.isFullscreen != false
            || slots.items.contains { (shots[$0.id]?.frame.height ?? 0) >= height }
        stage.present(slots.items, shots: shots, coversMenuBar: full)
    }

    func climb(to index: Int) {
        guard slots.items.indices.contains(index) else { return }
        landing += 1
        stage.isReady = false
        let token = landing
        whenLive { [weak self] in
            guard let self, self.landing == token else { return }
            self.origin = -1        // 明确要去某一格：即使就是当前格，也要把它唤到最前
            self.stage.climb.climb(to: index)
            self.present()
            self.land(index)
        }
    }

    func step(_ d: Int) {
        guard !slots.items.isEmpty else { return }
        // 最前面的 app 不在分组里：先回到分组上，而不是跳过一格。
        let d = stage.isPresented || resolve(force: true) ? d : 0
        onSwipe?()
        climb(to: max(0, min(slots.items.count - 1, stage.climb.target + d)))
    }

    private func land(_ index: Int) {
        guard slots.items.indices.contains(index) else { stage.isReady = true; return }
        let slot = slots.items[index]
        landing += 1
        let token = landing
        // 没滑过去、弹回原处：真窗口一直没动，不需要再唤起一次。
        if index == origin, !simulated {
            stage.isReady = true
            return
        }
        currentID = slot.id
        guard !simulated, WindowControl.trusted else {
            if !simulated { NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: slot.path), configuration: .init()) }
            stage.isReady = true
            return
        }
        windows.bring(slot, to: area, home: home) { [weak self] in
            guard let self, self.landing == token else { return }
            self.stage.isReady = true
        }
        giveUp(token, after: 2.4)
    }

    /// app 启动慢时不要一直挡着屏幕。正在把全屏窗口搬过来时多等一会儿，免得露出中间过程。
    private func giveUp(_ token: Int, after seconds: Double, last: Bool = false) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.landing == token, !self.stage.isReady else { return }
            if !last, self.windows.isMovingFullscreen { return self.giveUp(token, after: 4, last: true) }
            self.stage.isReady = true
        }
    }

    private func settled() {
        resolve()       // 动画期间没有理会桌面切换，这里补上
        motion.position = Double(stage.climb.target)
        let token = landing
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.landing == token, !self.stage.isPresented else { return }
            self.refresh(around: true)
        }
    }

    /// 停稳后存下当前格的真实画面，下次滑回来看到的就是它离开时的样子。
    /// 还没有画面的相邻格，用单窗口捕获先补上。
    private func refresh(around: Bool) {
        let i = stage.climb.target
        guard slots.items.indices.contains(i) else { return }
        remember(slots.items[i])
        let near = [i - 1, i + 1].filter(slots.items.indices.contains).map { slots.items[$0] }.filter { snapshots.shots[$0.id] == nil }
        if !near.isEmpty { snapshots.refresh(near, home: home, screen: screen) }
    }

    private func remember(_ slot: Slot) {
        guard !simulated, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == slot.id else { return }
        let full = Spaces.current(display)?.isFullscreen == true
        let token = landing
        Task {
            guard let shot = await snapshots.screenShot(screen.id, frame: full ? NSScreen.flip(screen.frame) : area, scale: screen.backingScaleFactor),
                  token == landing, !stage.isPresented,
                  NSWorkspace.shared.frontmostApplication?.bundleIdentifier == slot.id else { return }
            snapshots.put(slot.id, shot)
        }
    }

    private func sync(_ id: String) {
        guard let i = slots.index(of: id), id != currentID else { return }
        currentID = id
        stage.climb.jump(to: i)
        motion.position = Double(i)
    }

    // MARK: - 编辑分组

    @discardableResult
    func add(_ slot: Slot, at index: Int? = nil) -> Bool {
        if ladderID == nil { ladderID = hub.newLadder() }
        guard slots.insert(slot, at: index) else { return false }
        if currentID == nil { currentID = slot.id }
        changed()
        guard !simulated, WindowControl.trusted else { return true }
        windows.arrange([slot], in: area, home: home) { [weak self] in
            guard let self else { return }
            self.snapshots.refresh([slot], home: self.home, screen: self.screen)
        }
        return true
    }

    func remove(_ id: String) {
        guard let (slot, index) = slots.remove(id) else { return }
        let wasCurrent = currentID == id
        if wasCurrent { currentID = slots.items.isEmpty ? nil : slots.items[min(index, slots.items.count - 1)].id }
        changed()
        snapshots.forget(id)
        if !simulated, WindowControl.trusted { windows.restore(slot) }
        removed = (slot, index, wasCurrent)
        undoTimer?.invalidate()
        undoTimer = .scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.removed = nil }
        }
    }

    func undoRemove() {
        guard let r = removed else { return }
        removed = nil
        if add(r.slot, at: r.index), r.wasCurrent { currentID = r.slot.id; changed() }
    }

    func move(_ id: String, to index: Int) {
        slots.move(id, to: index)
        changed()
    }

    private func changed() {
        reposition()
        if let ladderID { hub.save(slots, for: ladderID) }
    }

    private func reposition() {
        stage.climb.count = slots.items.count
        let i = currentID.flatMap(slots.index(of:)) ?? 0
        stage.climb.jump(to: i)
        motion.position = Double(i)
    }
}
