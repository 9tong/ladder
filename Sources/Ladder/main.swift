import AppKit
import Carbon.HIToolbox
import SwiftUI
import LadderCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var hub: Hub!
    private var status: NSStatusItem!
    private var settingsWindow: NSWindow?
    private var hotKeys: [EventHotKeyRef?] = []
    static var hotKeyAction: ((UInt32) -> Void)?

    func applicationDidFinishLaunching(_ n: Notification) {
        if CommandLine.arguments.contains("--bench") { Bench.run(); return }
        hub = Hub()
        setupStatusItem()
        setupHotKeys()
        hub.onSettings = { [weak self] in self?.showSettings() }
        showSettings()      // 手动打开 app 就给出设置窗口，不依赖菜单栏图标
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let b = self?.status.button else { return }
            log.notice("status item visible=\(self?.status.isVisible == true) occluded=\(b.window?.occlusionState.contains(.visible) == false) frame=\(String(describing: b.window?.frame), privacy: .public)")
        }
    }

    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSettings()
        return false
    }

    static func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 0.6; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }

    // MARK: 菜单栏

    private func setupStatusItem() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = Glyph.mark
        status.button?.setAccessibilityLabel("Ladder")
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func item(_ title: String, _ action: Selector?, on: Bool = false, in m: NSMenu? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self; i.state = on ? .on : .off
            (m ?? menu).addItem(i)
            return i
        }
        _ = item(tr("编辑分组…"), #selector(edit))
        menu.addItem(.separator())
        _ = item(tr("轻扫切换 App"), #selector(toggleEnabled), on: hub.enabled)
        menu.addItem(.separator())
        _ = item(tr("设置…"), #selector(showSettings))
        _ = item(tr("退出 Ladder"), #selector(quit))
    }

    @objc private func edit() { hub.edit() }
    @objc private func toggleEnabled() { hub.enabled.toggle() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func showSettings() {
        if settingsWindow == nil {
            let w = SettingsView.window(hub) { [weak self] id in
                self?.settingsWindow?.close()
                self?.hub.edit(id)
            }
            w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
        // 打开时不要选中名称输入框。
        DispatchQueue.main.async { [weak self] in self?.settingsWindow?.makeFirstResponder(nil) }
    }

    // MARK: 快捷键

    private func setupHotKeys() {
        AppDelegate.hotKeyAction = { [weak self] id in
            MainActor.assumeIsolated {
                switch id {
                case 1: self?.hub.step(-1)
                case 2: self?.hub.step(1)
                default: self?.hub.edit()
                }
            }
        }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            AppDelegate.hotKeyAction?(id.id)
            return noErr
        }, 1, &spec, nil, nil)
        for (id, key) in [(1, kVK_UpArrow), (2, kVK_DownArrow), (3, kVK_ANSI_L)] {
            var ref: EventHotKeyRef?
            RegisterEventHotKey(UInt32(key), UInt32(controlKey | optionKey | cmdKey),
                                EventHotKeyID(signature: 0x4C414444, id: UInt32(id)), GetApplicationEventTarget(), 0, &ref)
            hotKeys.append(ref)
        }
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
