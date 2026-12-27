import AppKit
import Combine
import LadderCore

/// 全局部分：触控板、鼠标闸门、设置，以及每块屏幕各一个控制器。
@MainActor
final class Hub: ObservableObject {
    @Published private(set) var ladders = Ladders()
    @Published private(set) var fingers = 0
    @Published private(set) var swipes = 0
    /// 显示器增减时递增，让设置窗口刷新。
    @Published private(set) var revision = 0
    @Published var enabled: Bool { didSet { UserDefaults.standard.set(enabled, forKey: "enabled"); configureGate() } }
    @Published var reversed: Bool { didSet { UserDefaults.standard.set(reversed, forKey: "reversed") } }
    /// 连续滚动，而不是一格一格地切换。
    @Published var seamless: Bool { didSet { UserDefaults.standard.set(seamless, forKey: "seamless"); applyStyle() } }
    /// 手指走过触控板高度的多少算一格。
    @Published var travel: Double { didSet { UserDefaults.standard.set(travel, forKey: "travel") } }

    let simulated: Bool
    let windows = WindowControl()
    var onSettings: () -> Void = {}
    private(set) var controllers: [Controller] = []
    private var rails: [RailPanel] = []
    private let gate = MouseGate()
    private var trackpad: Trackpad?
    private var target: Controller?     // 正在接收手势的屏幕

    init(simulated: Bool = false) {
        self.simulated = simulated
        let d = UserDefaults.standard
        enabled = d.object(forKey: "enabled") as? Bool ?? true
        reversed = !simulated && d.bool(forKey: "reversed")
        seamless = simulated ? CommandLine.arguments.contains("--scroll") : d.bool(forKey: "seamless")
        travel = d.object(forKey: "travel") as? Double ?? 0.34
        if !simulated { ladders = Self.load() }
        syncScreens()
        guard !simulated else { return }

        trackpad = Trackpad()
        trackpad?.allowed = { [gate] in gate.cursorInRegion }
        trackpad?.onRaw = { [gate] in gate.feed($0) }
        trackpad?.onEvent = { [weak self] e in MainActor.assumeIsolated { self?.route(e) } }
        trackpad?.onFingers = { [weak self] n in MainActor.assumeIsolated { self?.fingers = n } }

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.controllers.forEach { $0.resolve() } }
        }
        ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.controllers.forEach { $0.resolve() } }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncScreens() }
        }
        permissionsChanged()
    }

    // MARK: - 分组

    private static func load() -> Ladders {
        let d = UserDefaults.standard
        if let data = d.data(forKey: "ladderConfigs"), var l = try? JSONDecoder().decode(Ladders.self, from: data) {
            let before = l
            l.renameDefaults(to: tr("默认分组名"))
            if l != before { d.set(try? JSONEncoder().encode(l), forKey: "ladderConfigs") }
            return l
        }
        // 从旧版迁移：0.3 是每个桌面一套，更早只有一套。旧数据留着不删。
        struct PerDesktop: Decodable { let byDesktop: [String: [Slot]] }
        var old: [(desktop: String, slots: [Slot])] = []
        if let data = d.data(forKey: "ladders"), let v = try? JSONDecoder().decode(PerDesktop.self, from: data) {
            old = v.byDesktop.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        } else if let data = d.data(forKey: "slots"), let v = try? JSONDecoder().decode([Slot].self, from: data) {
            old = [(String((d.string(forKey: "scope") ?? "").dropFirst(8)), v)]
        }
        var l = Ladders()
        for o in old where !o.slots.isEmpty {
            l.create(prefix: tr("默认分组名"), slots: o.slots)
        }
        d.set(try? JSONEncoder().encode(l), forKey: "ladderConfigs")
        log.notice("migrated \(l.all.count) ladders")
        return l
    }

    func save(_ slots: SlotList, for id: String) { ladders.set(slots.items, for: id); changed() }
    func newLadder() -> String { let id = ladders.create(prefix: tr("默认分组名")); changed(); return id }
    func delete(_ id: String) { ladders.delete(id); changed() }
    func rename(_ id: String, _ name: String) { ladders.rename(id, name); changed() }

    private func changed() {
        configureGate()
        if !simulated { UserDefaults.standard.set(try? JSONEncoder().encode(ladders), forKey: "ladderConfigs") }
        controllers.forEach { $0.reload() }
    }

    // MARK: - 屏幕

    private func syncScreens() {
        let screens = simulated ? [NSScreen.screens[0]] : NSScreen.screens
        let ids = screens.map { Spaces.displayUUID($0.id) }
        for (i, c) in controllers.enumerated().reversed() where !ids.contains(c.display) {
            rails.remove(at: i).close()
            controllers.remove(at: i)
        }
        for (s, id) in zip(screens, ids) {
            if let c = controllers.first(where: { $0.display == id }) { c.screenChanged(s); continue }
            let c = Controller(hub: self, screen: s)
            controllers.append(c)
            rails.append(RailPanel(controller: c))
        }
        applyStyle()
        configureGate()
        revision += 1
    }

    private func applyStyle() { controllers.forEach { $0.stage.climb.style = seamless ? .scroll : .step } }

    private func configureGate() {
        let on = enabled && WindowControl.trusted
        gate.configure(on ? controllers.map { .init(rect: NSScreen.flip($0.screen.frame), apps: ladders.swipeable) } : [])
    }

    func permissionsChanged() {
        log.notice("accessibility=\(WindowControl.trusted) recording=\(Snapshots.permitted) ladders=\(self.ladders.all.count)")
        if WindowControl.trusted { gate.start() }
        configureGate()
        controllers.forEach { $0.snapshots.prepare($0.screen.id); $0.rearrange() }
    }

    // MARK: - 手势分发

    /// 指针在哪块屏幕，就操作哪块屏幕的分组。
    var pointed: Controller {
        let p = NSEvent.mouseLocation
        return controllers.first { NSMouseInRect(p, $0.screen.frame, false) } ?? controllers[0]
    }

    private func route(_ e: SwipeRecognizer.Event) {
        if case .touched = e { target = pointed }
        target?.handle(e)
    }

    func countSwipe() { swipes += 1 }
    func step(_ d: Int) { pointed.step(d) }
    func rail(for c: Controller) -> RailPanel? { controllers.firstIndex { $0 === c }.map { rails[$0] } }
    func edit() { let c = pointed; c.resolve(); rail(for: c)?.openPicker() }

    /// 打开某个分组来编辑。
    func edit(_ id: String) {
        guard ladders[id] != nil else { return }
        let c = pointed
        c.show(id)
        rail(for: c)?.openPicker()
    }
}
