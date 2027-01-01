import AppKit
import Combine
import SwiftUI
import LadderCore
import UniformTypeIdentifiers

@MainActor
final class RailState: ObservableObject {
    @Published var shown = false
    @Published var picking = false
    @Published var dragging = false
    @Published var onLeft = false
}

/// 只在编辑分组（要用搜索框）时接收键盘。
/// 面板一直在屏幕上，平时若也能接收键盘，系统会在 Ladder 启动、关闭设置窗口等时候把键盘交给这个看不见的面板，用户就打不了字。
private final class KeyPanel: NSPanel {
    var wantsKeyboard = false {
        didSet {
            guard wantsKeyboard != oldValue else { return }
            if wantsKeyboard { makeKey() } else if isKeyWindow {
                // 没有“交还键盘”的接口：移出屏幕再放回来，系统就会把键盘还给最前面的 app。
                orderOut(nil)
                orderFrontRegardless()
            }
        }
    }
    override var canBecomeKey: Bool { wantsKeyboard }
}

/// 面板不接收键盘时，第一下点按也要生效。
private final class RailHost: NSHostingView<RailView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 贴在屏幕边缘的分组。平时隐藏，指针碰到边缘或切换时浮现。
/// 面板一直在屏幕上，只是全透明，内容早已画好；浮现只动图层，滑动期间 SwiftUI 不需要重绘。
@MainActor
final class RailPanel {
    let state = RailState()
    private let controller: Controller
    private let panel: KeyPanel
    private var monitors: [Any] = []
    private var watching: AnyCancellable?
    private var opened = Date.distantPast
    private var activation: NSObjectProtocol?
    private var dwell: Date?
    private var pinnedUntil = Date.distantPast
    private var timer: Timer?
    private var dragCount = NSPasteboard(name: .drag).changeCount
    static let width: CGFloat = 470

    init(controller: Controller) {
        self.controller = controller
        panel = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let host = RailHost(rootView: RailView(controller: controller, state: state, settings: { [weak self] in self?.hide(); controller.hub.onSettings() }))
        host.wantsLayer = true
        panel.contentView = host
        controller.onSwipe = { [weak self] in self?.show(for: 0.9) }
        controller.onScreenChange = { [weak self] in self?.reposition() }
        reposition()
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        Spaces.pinAboveSpaces(panel.windowNumber)     // 和动画层同一层，才不会被它盖住

        watching = state.$picking.removeDuplicates().sink { [weak self] on in self?.panel.wantsKeyboard = on }
        // 编辑分组时用 ⌘Tab 换了 app：收起分组，把键盘让给新的 app。点分组里的图标切换，或刚从设置窗口过来时不收。
        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let pid = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                guard let self, pid != getpid(), self.state.picking, !self.controller.stage.isPresented,
                      Date().timeIntervalSince(self.opened) > 0.6 else { return }
                self.hide()
            }
        }

        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.pointerMoved(dragging: e.type == .leftMouseDragged) }
        }) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }) { monitors.append(m) }
    }

    /// 选没有连着另一块屏幕的那一侧，指针才能停在边上。
    private func reposition() {
        let f = controller.screen.frame
        let others = NSScreen.screens.filter { $0.id != controller.screen.id }
        let leftTaken = others.contains { abs($0.frame.maxX - f.minX) < 2 && $0.frame.minY < f.maxY && $0.frame.maxY > f.minY }
        state.onLeft = !leftTaken
        let v = controller.screen.visibleFrame
        panel.setFrame(CGRect(x: state.onLeft ? f.minX : f.maxX - Self.width, y: v.minY, width: Self.width, height: v.height), display: true)
    }

    func show(for seconds: TimeInterval = 1.2) {
        pinnedUntil = max(pinnedUntil, Date().addingTimeInterval(seconds))
        guard !state.shown else { return }
        state.shown = true
        panel.ignoresMouseEvents = false
        panel.orderFrontRegardless()
        slide(in: true)
        timer?.invalidate()
        timer = .scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIdle() }
        }
    }

    func openPicker() {
        show(for: 2)
        opened = Date()
        controller.isEditing = true
        state.picking = true
    }

    func close() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        watching = nil
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        timer?.invalidate()
        panel.close()
    }

    func hide() {
        guard state.shown else { return }
        state.shown = false
        controller.isEditing = false
        state.picking = false
        timer?.invalidate()
        panel.ignoresMouseEvents = true
        slide(in: false)
    }

    private func slide(in entering: Bool) {
        let away: CGFloat = state.onLeft ? -110 : 110
        if let layer = panel.contentView?.layer {
            let move = CASpringAnimation(perceptualDuration: 0.36, bounce: entering ? 0.15 : 0)
            move.keyPath = "transform.translation.x"
            let now = layer.presentation()?.value(forKeyPath: "transform.translation.x") as? CGFloat ?? 0
            move.fromValue = entering && now == 0 ? away : now
            move.toValue = entering ? 0 : away
            move.duration = move.settlingDuration
            move.fillMode = .forwards
            move.isRemovedOnCompletion = entering
            layer.add(move, forKey: "slide")
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = entering ? 0.16 : 0.22
            panel.animator().alphaValue = entering ? 1 : 0
        }
    }

    private func checkIdle() {
        if state.picking { if !panel.isKeyWindow { panel.makeKey() }; return }
        if state.dragging || NSEvent.pressedMouseButtons != 0 || controller.stage.isPresented { return }
        let near = panel.frame.insetBy(dx: Self.width / 2 - 65, dy: 0)
            .offsetBy(dx: (state.onLeft ? -1 : 1) * (Self.width / 2 - 65), dy: 0)
        if near.contains(NSEvent.mouseLocation) { pinnedUntil = max(pinnedUntil, Date().addingTimeInterval(0.5)) }
        if Date() > pinnedUntil, controller.removed == nil { hide() }
    }

    private func pointerMoved(dragging: Bool) {
        guard !state.shown else { return }
        let p = NSEvent.mouseLocation, f = controller.screen.frame
        let atEdge = state.onLeft ? p.x - f.minX < 2 && p.x >= f.minX : f.maxX - p.x < 2 && p.x <= f.maxX
        guard atEdge, abs(p.y - f.midY) < f.height * 0.32 else { dwell = nil; return }
        if dragging {
            // 只有从访达拖着 app 过来才展开，拖窗口贴边时不打扰。
            let pb = NSPasteboard(name: .drag)
            guard pb.changeCount != dragCount, let u = NSURL(from: pb) as URL?, u.pathExtension == "app" else { return }
        }
        guard dwell == nil else { return }
        let mark = Date()
        dwell = mark
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, self.dwell == mark else { return }
            self.dwell = nil
            self.controller.resolve()
            self.show()
        }
    }
}

// MARK: - 视图

private let rung: CGFloat = 58
private let railWidth: CGFloat = 72
private let inset: CGFloat = 8          // 玻璃边缘到高亮块；圆角因此同心
private let spring = Animation.spring(response: 0.34, dampingFraction: 0.8)

extension View {
    /// macOS 26 起用系统的 Liquid Glass；更早的系统用普通材质代替。
    /// `backing`：玻璃里垫多少底色。文字越多垫得越厚，背后再花也读得清。
    @ViewBuilder func glass<S: InsettableShape>(_ shape: S, backing: Double = 0.45) -> some View {
        if #available(macOS 26, *) {
            background(Color(nsColor: .windowBackgroundColor).opacity(backing), in: shape).glassEffect(.regular, in: shape)
        } else {
            background { shape.fill(.regularMaterial).shadow(color: .black.opacity(0.2), radius: 12, y: 4) }
                .overlay(shape.strokeBorder(.primary.opacity(0.1)))
        }
    }

    /// 同一容器里的玻璃一起渲染，彼此不会互相折射。
    @ViewBuilder func glassGroup() -> some View {
        if #available(macOS 26, *) { GlassEffectContainer(spacing: 4) { self } } else { self }
    }
}

private func rounded(_ r: CGFloat) -> RoundedRectangle { RoundedRectangle(cornerRadius: r, style: .continuous) }

struct RailView: View {
    @ObservedObject var controller: Controller
    @ObservedObject var state: RailState
    let settings: () -> Void

    var body: some View {
        let side: Alignment = state.onLeft ? .leading : .trailing
        ZStack(alignment: side) {
            Color.clear
            HStack(alignment: .center, spacing: 12) {
                if state.onLeft { ladder; picker } else { picker; ladder }
            }
            .padding(.horizontal, 12)
            .glassGroup()
        }
        .animation(spring, value: state.picking)
        .onExitCommand { state.picking = false }
    }

    private var ladder: some View {
        LadderView(controller: controller, state: state)
            .overlay(alignment: .bottom) { undo.offset(y: 44).fixedSize() }
            .contextMenu { Button(tr("设置…"), action: settings) }
    }

    @ViewBuilder private var picker: some View {
        if state.picking {
            PickerView(controller: controller, state: state)
                .transition(.scale(scale: 0.94, anchor: state.onLeft ? .leading : .trailing).combined(with: .opacity))
        }
    }

    @ViewBuilder private var undo: some View {
        if controller.removed != nil {
            Button { withAnimation(spring) { controller.undoRemove() } } label: {
                Label(tr("撤销"), systemImage: "arrow.uturn.backward")
                    .font(.system(size: 12, weight: .medium)).padding(.horizontal, 12).frame(height: 30)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain).glass(Capsule())
            .transition(.scale(scale: 0.8).combined(with: .opacity))
        }
    }
}

/// 一条竖直的玻璃，长度随 App 数量变化；图标之间的短横只作分隔。
struct LadderView: View {
    @ObservedObject var controller: Controller
    @ObservedObject var state: RailState
    @State private var hovered: String?
    @State private var drag: (id: String, at: CGPoint)?
    @State private var dropping = false

    private var items: [Slot] { controller.slots.items }
    private var height: CGFloat { rung * CGFloat(items.count + (controller.slots.isFull ? 0 : 1)) }
    private func y(_ i: Int) -> CGFloat { rung * (CGFloat(i) + 0.5) }
    private var leaving: Bool { drag.map { abs($0.at.x - railWidth / 2) > 90 } ?? false }

    var body: some View {
        ZStack(alignment: .topLeading) {
            rungs
            if !items.isEmpty { Marker(motion: controller.motion) }
            ForEach(Array(items.enumerated()), id: \.element.id) { i, slot in
                row(slot, i)
            }
            if !controller.slots.isFull { plus }
        }
        .frame(width: railWidth, height: height)
        .coordinateSpace(name: "rail")
        .padding(.vertical, inset)
        .glass(rounded(24), backing: 0.2)
        .overlay(rounded(24).strokeBorder(Color.accentColor, lineWidth: dropping ? 2 : 0))
        .overlay(alignment: .topLeading) { label.padding(.top, inset) }
        .dropDestination(for: URL.self) { urls, at in
            withAnimation(spring) {
                urls.compactMap(Apps.slot(at:)).reduce(false) { controller.add($1, at: Int((at.y - inset) / rung)) || $0 }
            }
        } isTargeted: { dropping = $0 }
    }

    private var rungs: some View {
        ForEach(1..<max(items.count + (controller.slots.isFull ? 0 : 1), 1), id: \.self) { i in
            Capsule().fill(.primary.opacity(0.28)).frame(width: 16, height: 2)
                .position(x: railWidth / 2, y: rung * CGFloat(i))
        }
        .allowsHitTesting(false)
    }

    private func row(_ slot: Slot, _ i: Int) -> some View {
        let dragged = drag?.id == slot.id
        let hot = hovered == slot.id && drag == nil
        return Image(nsImage: Icons.image(slot.path))
            .resizable().frame(width: 44, height: 44)
            .scaleEffect(dragged ? 1.15 : hot ? 1.08 : 1)
            .opacity(dragged && leaving ? 0.45 : 1)
            .shadow(color: .black.opacity(dragged ? 0.35 : 0), radius: 10, y: 5)
            .frame(width: railWidth, height: rung)
            .contentShape(Rectangle())
            .overlay(alignment: .topTrailing) { if hot { removeButton(slot) } }
            .onHover { inside in
                withAnimation(.easeOut(duration: 0.14)) { if inside { hovered = slot.id } else if hovered == slot.id { hovered = nil } }
            }
            .onTapGesture { controller.climb(to: i) }
            .gesture(reorder(slot))
            .position(dragged ? drag!.at : CGPoint(x: railWidth / 2, y: y(i)))
            .zIndex(dragged ? 2 : 1)
            .transition(.scale(scale: 0.3).combined(with: .opacity))
            .accessibilityLabel(slot.name)
            .accessibilityAddTraits(.isButton)
    }

    private func removeButton(_ slot: Slot) -> some View {
        Button { hovered = nil; withAnimation(spring) { controller.remove(slot.id) } } label: {
            Image(systemName: "xmark.circle.fill").font(.system(size: 17))
                .symbolRenderingMode(.palette).foregroundStyle(.white, Color(white: 0.35))
                .contentShape(Circle().inset(by: -4))
        }
        .buttonStyle(.plain).padding(.top, 2).padding(.trailing, 7)
        .transition(.scale.combined(with: .opacity))
        .help(tr("移除")).accessibilityLabel(tr("移除“%@”", slot.name))
    }

    private var plus: some View {
        Button { state.picking.toggle() } label: {
            Image(systemName: "plus").font(.system(size: 18, weight: .medium)).foregroundStyle(.secondary)
                .rotationEffect(.degrees(state.picking ? 45 : 0))
                .frame(width: railWidth, height: rung).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .position(x: railWidth / 2, y: y(items.count))
        .help(state.picking ? tr("完成") : tr("添加 App")).accessibilityLabel(state.picking ? tr("完成") : tr("添加 App"))
    }

    /// 拖动排序；拖离分组松手即移除，和程序坞一样。
    private func reorder(_ slot: Slot) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named("rail"))
            .onChanged { g in
                state.dragging = true
                hovered = nil
                drag = (slot.id, g.location)
                let to = min(max(Int(g.location.y / rung), 0), items.count - 1)
                if !leaving, controller.slots.index(of: slot.id) != to {
                    withAnimation(spring) { controller.move(slot.id, to: to) }
                }
            }
            .onEnded { _ in
                state.dragging = false
                let out = leaving
                withAnimation(spring) { drag = nil; if out { controller.remove(slot.id) } }
            }
    }

    /// 图标旁的名字。
    @ViewBuilder private var label: some View {
        let id = drag?.id ?? hovered
        if !state.picking, let id, let i = controller.slots.index(of: id) {
            Text(drag != nil && leaving ? tr("移除") : items[i].name)
                .font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize()
                .padding(.horizontal, 12).frame(height: 28)
                .glass(Capsule())
                .fixedSize()
                .frame(width: 0, alignment: state.onLeft ? .leading : .trailing)
                .offset(x: state.onLeft ? railWidth + 10 : -10,
                        y: (drag?.at.y ?? y(i)) - 14 + (drag != nil && leaving ? 44 : 0))
                .allowsHitTesting(false)
        }
    }
}

/// 当前位置的高亮块。滑动时每帧都在动，所以直接改图层位置：
/// 交给 SwiftUI 重绘的话，窗口刚出现时会在主线程上等缓冲，卡住约 100ms。
private struct Marker: NSViewRepresentable {
    let motion: RailMotion

    final class MarkerView: NSView {
        private let block = CALayer()
        private var position = 0.0
        override var isFlipped: Bool { true }

        init(_ motion: RailMotion) {
            super.init(frame: .zero)
            wantsLayer = true
            block.bounds = CGRect(x: 0, y: 0, width: 56, height: 56)
            block.cornerRadius = 16
            block.cornerCurve = .continuous
            block.borderWidth = 0.5
            layer?.addSublayer(block)
            position = motion.position
            motion.onChange = { [weak self] p in self?.position = p; self?.place() }
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layout() { super.layout(); recolor(); place() }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); recolor() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func recolor() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                block.backgroundColor = NSColor(white: dark ? 1 : 0, alpha: dark ? 0.22 : 0.17).cgColor
                block.borderColor = NSColor(white: 1, alpha: dark ? 0.18 : 0.35).cgColor
            }
        }
        private func place() {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            block.position = CGPoint(x: railWidth / 2, y: (position + 0.5) * rung)
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> MarkerView { MarkerView(motion) }
    func updateNSView(_ v: MarkerView, context: Context) {}
}

struct PickerView: View {
    @ObservedObject var controller: Controller
    @ObservedObject var state: RailState
    @State private var query = ""
    @State private var running: [Slot] = []
    @State private var installed: [Slot] = []
    @FocusState private var focused: Bool

    private func match(_ list: [Slot]) -> [Slot] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return list }
        return list.filter {
            $0.name.localizedStandardContains(q) || $0.id.localizedStandardContains(q)
                || ($0.name.applyingTransform(.toLatin, reverse: false)?.replacingOccurrences(of: " ", with: "").localizedStandardContains(q) ?? false)
        }
    }

    var body: some View {
        let open = match(running)
        let openIDs = Set(open.map(\.id))
        let rest = match(installed).filter { !openIDs.contains($0.id) }
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(tr("搜索 App"), text: $query).textFieldStyle(.plain).focused($focused)
                    .onSubmit { if let s = (open + rest).first(where: { controller.hub.ladders.owner(of: $0.id) == nil }) { toggle(s); query = "" } }
                Text("\(controller.slots.items.count)/\(SlotList.capacity)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            .font(.system(size: 14)).padding(.horizontal, 12).frame(height: 36)
            .background(.primary.opacity(0.08), in: Capsule())
            .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 4)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    section(tr("已打开"), open)
                    section(tr("所有 App"), rest)
                    if open.isEmpty && rest.isEmpty && !installed.isEmpty {
                        Text(tr("未找到“%@”", query)).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 40)
                    }
                }
                .padding(8)
            }
        }
        .frame(width: 300, height: 480)
        .clipShape(rounded(24))
        .glass(rounded(24), backing: 0.6)
        .onAppear { running = Apps.running(); focused = true }
        .task { installed = await Task.detached(priority: .userInitiated) { Apps.installed() }.value }
    }

    @ViewBuilder private func section(_ title: String, _ list: [Slot]) -> some View {
        if !list.isEmpty {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 3)
            ForEach(list) { slot in
                AppRow(slot: slot, added: controller.slots.index(of: slot.id) != nil, full: controller.slots.isFull,
                       elsewhere: controller.hub.ladders.owner(of: slot.id).flatMap { $0.id == controller.ladderID ? nil : $0.name }) { toggle(slot) }
            }
        }
    }

    private func toggle(_ slot: Slot) {
        withAnimation(spring) {
            if controller.slots.index(of: slot.id) != nil { controller.remove(slot.id) } else { controller.add(slot) }
        }
    }
}

private struct AppRow: View {
    let slot: Slot, added: Bool, full: Bool
    let elsewhere: String?      // 已在另一个分组里：点了就搬过来
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(nsImage: Icons.image(slot.path)).resizable().frame(width: 28, height: 28)
                Text(slot.name).font(.system(size: 13)).lineLimit(1)
                Spacer(minLength: 4)
                if let elsewhere { Text(hover ? tr("移到这里") : tr("在“%@”中", elsewhere)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                Image(systemName: added ? "checkmark.circle.fill" : "plus.circle")
                    .font(.system(size: 16))
                    .foregroundStyle(added ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                    .opacity(added || hover ? 1 : 0.35)
                    .contentTransition(.symbolEffect(.replace))
            }
            .padding(.horizontal, 8).frame(height: 38)
            .background(.primary.opacity(hover ? 0.08 : 0), in: rounded(12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(full && !added).opacity(full && !added ? 0.4 : 1)
        .onHover { hover = $0 }
    }
}
