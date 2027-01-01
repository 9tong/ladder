import AppKit
import Combine
import ServiceManagement
import SwiftUI
import LadderCore

enum SettingsPane: String, CaseIterable, Identifiable {
    case ladders = "分组", gestures = "手势", permissions = "权限", general = "通用"
    var id: Self { self }
    var title: String { tr(rawValue) }
}

/// 设置窗口：左侧边栏、右侧分组表单，和系统设置同样的结构。
struct SettingsView: View {
    @ObservedObject var hub: Hub
    let openLadder: (String) -> Void
    @State private var pane: SettingsPane?
    @State private var trusted = WindowControl.trusted
    @State private var recording = Snapshots.permitted
    @State private var login = LoginItem.status
    @State private var loginError: String?
    @State private var asked = false
    @State private var askedRecording = false
    @State private var deleting: Ladder?
    @State private var checking = false
    @State private var verdict: String?
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    static func window(_ hub: Hub, pane: SettingsPane? = nil, openLadder: @escaping (String) -> Void) -> NSWindow {
        let host = NSHostingController(rootView: SettingsView(hub: hub, pane: pane, openLadder: openLadder))
        host.sceneBridgingOptions = .all
        let w = NSWindow(contentViewController: host)
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.title = "Ladder"
        w.toolbarStyle = .unified
        w.isReleasedWhenClosed = false
        w.setContentSize(NSSize(width: 700, height: 520))
        return w
    }

    init(hub: Hub, pane: SettingsPane? = nil, openLadder: @escaping (String) -> Void) {
        self.hub = hub
        self.openLadder = openLadder
        _pane = State(initialValue: pane ?? (WindowControl.trusted ? .ladders : .permissions))
    }

    var body: some View {
        NavigationSplitView {
            List(SettingsPane.allCases, selection: $pane) { p in
                Label { Text(p.title) } icon: { icon(p) }
                    .badge(p == .permissions && !trusted ? Text(Image(systemName: "exclamationmark.circle.fill")).foregroundStyle(.orange) : nil)
            }
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(180)
        } detail: {
            Group {
                switch pane ?? .ladders {
                case .ladders: ladders
                case .gestures: gestures
                case .permissions: permissions
                case .general: general
                }
            }
            .formStyle(.grouped)
            .navigationTitle((pane ?? .ladders).title)
        }
        // 工具栏一直都在，切换页面时标题栏高度不变。
        .toolbar {
            if pane == .ladders {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: create) { Label(tr("新建分组"), systemImage: "plus") }.help(tr("新建分组"))
                }
            } else if #available(macOS 26, *) {
                ToolbarItem(placement: .primaryAction) { Color.clear.frame(width: 28, height: 28).accessibilityHidden(true) }
                    .sharedBackgroundVisibility(.hidden)
            }
        }
        .frame(minWidth: 640, minHeight: 440)
        .confirmationDialog(tr("要删除“%@”吗？", deleting?.name ?? ""), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { l in
            Button(tr("删除"), role: .destructive) { hub.delete(l.id) }
            Button(tr("取消"), role: .cancel) {}
        } message: { _ in Text(tr("分组里的 App 不受影响。")) }
        .onReceive(timer) { _ in
            if pane == .general { refreshLogin() }
            let t = WindowControl.trusted, r = Snapshots.permitted
            if t != trusted || r != recording { trusted = t; recording = r; hub.permissionsChanged() }
        }
    }

    @ViewBuilder private func icon(_ p: SettingsPane) -> some View {
        switch p {
        case .ladders: Image(nsImage: Glyph.mark)
        case .gestures: Image(systemName: "hand.draw")
        case .permissions: Image(systemName: "lock")
        case .general: Image(systemName: "gearshape")
        }
    }

    // MARK: 分组

    @ViewBuilder private var ladders: some View {
        Group {
            if hub.ladders.all.isEmpty {
                ContentUnavailableView {
                    Label { Text(tr("还没有分组")) } icon: { Image(nsImage: Glyph.make(44)).foregroundStyle(.secondary) }
                } description: {
                    Text(tr("新建一个分组，放入常用的 App。"))
                } actions: {
                    Button(tr("新建分组"), action: create)
                }
            } else {
                Form {
                    if !trusted {
                        Section {
                            HStack {
                                Label(tr("允许“辅助功能”后，才能切换 App。"), systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                                Spacer()
                                Button(tr("前往")) { pane = .permissions }
                            }
                        }
                    }
                    ForEach(hub.ladders.all) { section($0) }
                    Section {} footer: {
                        Text(tr("轻扫时，会在当前 App 所在的分组里切换，下一个 App 出现在同一块屏幕上。每个 App 只能放在一个分组里。"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    private func create() { _ = hub.newLadder() }

    private func section(_ l: Ladder) -> some View {
        Section {
            HStack(spacing: 8) {
                if l.slots.isEmpty { Text(tr("还没有 App")).foregroundStyle(.secondary) }
                ForEach(l.slots) { Image(nsImage: Icons.image($0.path)).resizable().frame(width: 32, height: 32).help($0.name) }
                Spacer()
                Button(l.slots.isEmpty ? tr("添加 App…") : tr("编辑…")) { openLadder(l.id) }
            }
            .frame(minHeight: 36)
            TextField(tr("名称"), text: Binding(get: { hub.ladders[l.id]?.name ?? "" }, set: { hub.rename(l.id, $0) }))
        } header: {
            HStack {
                Text(l.name)
                Spacer()
                Button { deleting = l } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help(tr("删除分组")).accessibilityLabel(tr("删除“%@”", l.name))
            }
        } footer: {
            if l.slots.count == 1 { Text(tr("再添加一个 App，就可以上下切换了。")) }
        }
    }

    // MARK: 手势

    private var gestures: some View {
        Form {
            Section {
                Toggle(isOn: $hub.enabled) { row(tr("轻扫切换 App"), tr("三指上下轻扫")) }
                Picker(selection: $hub.seamless) {
                    Text(tr("逐个切换")).tag(false)
                    Text(tr("连续滚动")).tag(true)
                } label: {
                    row(tr("滑动效果"), hub.seamless ? tr("App 上下相接，像滚动一页长页面，停靠时带一点阻尼") : tr("一次一个，画面微微后退再落位"))
                }
                .disabled(!hub.enabled)
                Picker(tr("向上轻扫"), selection: $hub.reversed) {
                    Text(tr("下一个 App")).tag(false)
                    Text(tr("上一个 App")).tag(true)
                }
                .disabled(!hub.enabled)
                LabeledContent(tr("灵敏度")) {
                    Slider(value: Binding(get: { 0.7 - hub.travel }, set: { hub.travel = 0.7 - $0 }), in: 0.2...0.52) {
                        EmptyView()
                    } minimumValueLabel: { Text(tr("低")) } maximumValueLabel: { Text(tr("高")) }
                        .frame(width: 240)
                }
                .disabled(!hub.enabled)
            }
            Section {
                LabeledContent(tr("触控板")) {
                    Text(hub.fingers > 0 ? tr("%d 指", hub.fingers) : hub.swipes > 0 ? tr("已切换 %d 次", hub.swipes) : tr("放上三指试试"))
                        .monospacedDigit().foregroundStyle(hub.fingers == 3 ? Color.accentColor : .secondary)
                }
            }
            Section(tr("键盘快捷键")) {
                LabeledContent(tr("上一个 App"), value: "⌃⌥⌘↑")
                LabeledContent(tr("下一个 App"), value: "⌃⌥⌘↓")
                LabeledContent(tr("编辑分组"), value: "⌃⌥⌘L")
            }
        }
    }

    // MARK: 权限

    private var permissions: some View {
        Form {
            Section {
                permission(tr("辅助功能"), tr("用于识别轻扫，以及切换和排列窗口。"), trusted) {
                    asked = true
                    askAccessibility()
                }
                if asked && !trusted {
                    note(tr("已经打开，却没有生效？"), tr("重新授权")) {
                        resetGrant("Accessibility")
                        askAccessibility()
                    }
                }
            }
            Section {
                permission(tr("录屏与系统录音"), tr("用于在切换时显示窗口画面，不会保存。未允许时以图标代替。"), recording) {
                    askedRecording = true
                    CGRequestScreenCaptureAccess()
                }
                if askedRecording && !recording {
                    note(tr("重新打开 Ladder 后生效。"), tr("退出并重新打开")) { AppDelegate.relaunch() }
                }
            }
            Section {
                HStack {
                    row(tr("流畅度检查"), verdict ?? tr("自动切换几次，看看画面是否闪烁。约需 10 秒，请勿操作。"))
                    Spacer()
                    Button(checking ? tr("正在检查…") : tr("开始检查")) {
                        checking = true
                        Verify.start(hub.pointed) { verdict = $0; checking = false }
                    }
                    .disabled(checking || !trusted || !recording || hub.pointed.slots.items.count < 2)
                }
            }
        }
    }

    // MARK: 通用

    private var general: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { login == .enabled || login == .requiresApproval }, set: { on in
                    loginError = LoginItem.set(on)
                    refreshLogin()
                })) { row(tr("登录时打开"), tr("登录 Mac 后自动在后台运行，不弹出窗口。")) }
                if login == .requiresApproval {
                    note(tr("还需要在“系统设置”的“登录项”里允许 Ladder。"), tr("前往设置")) { SMAppService.openSystemSettingsLoginItems() }
                } else if let loginError {
                    Text(tr("未能更改：%@", loginError)).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear(perform: refreshLogin)
    }

    /// 用户可能在“系统设置”里改过。
    private func refreshLogin() {
        let s = LoginItem.status
        if s != login { login = s }
    }

    private func askAccessibility() {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    private func resetGrant(_ service: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", service, Bundle.main.bundleIdentifier ?? "local.ladder.app"]
        try? p.run(); p.waitUntilExit()
    }

    private func row(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func note(_ text: String, _ button: String, _ action: @escaping () -> Void) -> some View {
        HStack { Text(text).foregroundStyle(.secondary); Spacer(); Button(button, action: action) }
    }

    private func permission(_ title: String, _ detail: String, _ ok: Bool, _ ask: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            row(title, detail)
            Spacer()
            if ok {
                Label(tr("已允许"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else { Button(tr("允许…"), action: ask) }
        }
    }
}
