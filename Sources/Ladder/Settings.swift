import AppKit
import Combine
import SwiftUI
import LadderCore

enum SettingsPane: String, CaseIterable, Identifiable {
    case ladders = "分组", gestures = "手势", permissions = "权限"
    var id: Self { self }
}

/// 设置窗口：左侧边栏、右侧分组表单，和系统设置同样的结构。
struct SettingsView: View {
    @ObservedObject var hub: Hub
    let openLadder: (String) -> Void
    @State private var pane: SettingsPane?
    @State private var trusted = WindowControl.trusted
    @State private var recording = Snapshots.permitted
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
                Label { Text(p.rawValue) } icon: { icon(p) }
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
                }
            }
            .formStyle(.grouped)
            .navigationTitle((pane ?? .ladders).rawValue)
        }
        // 工具栏一直都在，切换页面时标题栏高度不变。
        .toolbar {
            if pane == .ladders {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: create) { Label("新建分组", systemImage: "plus") }.help("新建分组")
                }
            } else if #available(macOS 26, *) {
                ToolbarItem(placement: .primaryAction) { Color.clear.frame(width: 28, height: 28).accessibilityHidden(true) }
                    .sharedBackgroundVisibility(.hidden)
            }
        }
        .frame(minWidth: 640, minHeight: 440)
        .confirmationDialog("要删除“\(deleting?.name ?? "")”吗？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { l in
            Button("删除", role: .destructive) { hub.delete(l.id) }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("分组里的 App 不受影响。") }
        .onReceive(timer) { _ in
            let t = WindowControl.trusted, r = Snapshots.permitted
            if t != trusted || r != recording { trusted = t; recording = r; hub.permissionsChanged() }
        }
    }

    @ViewBuilder private func icon(_ p: SettingsPane) -> some View {
        switch p {
        case .ladders: Image(nsImage: Glyph.mark)
        case .gestures: Image(systemName: "hand.draw")
        case .permissions: Image(systemName: "lock")
        }
    }

    // MARK: 分组

    @ViewBuilder private var ladders: some View {
        Group {
            if hub.ladders.all.isEmpty {
                ContentUnavailableView {
                    Label { Text("还没有分组") } icon: { Image(nsImage: Glyph.make(44)).foregroundStyle(.secondary) }
                } description: {
                    Text("新建一个分组，放入常用的 App。")
                } actions: {
                    Button("新建分组", action: create)
                }
            } else {
                Form {
                    if !trusted {
                        Section {
                            HStack {
                                Label("允许“辅助功能”后，才能切换 App。", systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                                Spacer()
                                Button("前往") { pane = .permissions }
                            }
                        }
                    }
                    ForEach(hub.ladders.all) { section($0) }
                    Section {} footer: {
                        Text("轻扫时，会在当前 App 所在的分组里切换，下一个 App 出现在同一块屏幕上。每个 App 只能放在一个分组里。")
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
                if l.slots.isEmpty { Text("还没有 App").foregroundStyle(.secondary) }
                ForEach(l.slots) { Image(nsImage: Icons.image($0.path)).resizable().frame(width: 32, height: 32).help($0.name) }
                Spacer()
                Button(l.slots.isEmpty ? "添加 App…" : "编辑…") { openLadder(l.id) }
            }
            .frame(minHeight: 36)
            TextField("名称", text: Binding(get: { hub.ladders[l.id]?.name ?? "" }, set: { hub.rename(l.id, $0) }))
        } header: {
            HStack {
                Text(l.name)
                Spacer()
                Button { deleting = l } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("删除分组").accessibilityLabel("删除“\(l.name)”")
            }
        } footer: {
            if l.slots.count == 1 { Text("再添加一个 App，就可以上下切换了。") }
        }
    }

    // MARK: 手势

    private var gestures: some View {
        Form {
            Section {
                Toggle(isOn: $hub.enabled) { row("轻扫切换 App", "三指上下轻扫") }
                Picker("向上轻扫", selection: $hub.reversed) {
                    Text("下一个 App").tag(false)
                    Text("上一个 App").tag(true)
                }
                .disabled(!hub.enabled)
                LabeledContent("灵敏度") {
                    Slider(value: Binding(get: { 0.7 - hub.travel }, set: { hub.travel = 0.7 - $0 }), in: 0.2...0.52) {
                        EmptyView()
                    } minimumValueLabel: { Text("低") } maximumValueLabel: { Text("高") }
                        .frame(width: 240)
                }
                .disabled(!hub.enabled)
            }
            Section {
                LabeledContent("触控板") {
                    Text(hub.fingers > 0 ? "\(hub.fingers) 指" : hub.swipes > 0 ? "已切换 \(hub.swipes) 次" : "放上三指试试")
                        .monospacedDigit().foregroundStyle(hub.fingers == 3 ? Color.accentColor : .secondary)
                }
            }
            Section("键盘快捷键") {
                LabeledContent("上一个 App", value: "⌃⌥⌘↑")
                LabeledContent("下一个 App", value: "⌃⌥⌘↓")
                LabeledContent("编辑分组", value: "⌃⌥⌘L")
            }
        }
    }

    // MARK: 权限

    private var permissions: some View {
        Form {
            Section {
                permission("辅助功能", "用于识别轻扫，以及切换和排列窗口。", trusted) {
                    asked = true
                    askAccessibility()
                }
                if asked && !trusted {
                    note("已经打开，却没有生效？", "重新授权") {
                        resetGrant("Accessibility")
                        askAccessibility()
                    }
                }
            }
            Section {
                permission("录屏与系统录音", "用于在切换时显示窗口画面，不会保存。未允许时以图标代替。", recording) {
                    askedRecording = true
                    CGRequestScreenCaptureAccess()
                }
                if askedRecording && !recording {
                    note("重新打开 Ladder 后生效。", "退出并重新打开") { AppDelegate.relaunch() }
                }
            }
            Section {
                HStack {
                    row("流畅度检查", verdict ?? "自动切换几次，看看画面是否闪烁。约需 10 秒，请勿操作。")
                    Spacer()
                    Button(checking ? "正在检查…" : "开始检查") {
                        checking = true
                        Verify.start(hub.pointed) { verdict = $0; checking = false }
                    }
                    .disabled(checking || !trusted || !recording || hub.pointed.slots.items.count < 2)
                }
            }
        }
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
                Label("已允许", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else { Button("允许…", action: ask) }
        }
    }
}
