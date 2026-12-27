import AppKit
import os

let log = Logger(subsystem: "local.ladder.app", category: "ladder")

/// 只读查询 macOS 桌面（Space）。系统没有公开接口，运行时动态加载；加载失败时退回「不区分桌面」。
/// 注意：系统不允许把别的 app 的窗口搬到指定桌面，所以这里只读不写。
enum Spaces {
    struct Space: Equatable {
        let id: UInt64, uuid: String, display: String, isFullscreen: Bool
        /// 少数系统上第一个桌面没有 uuid，用屏幕代替。
        var key: String { uuid.isEmpty ? "display:" + display : uuid }
        let number: Int     // 第几个普通桌面，从 1 开始；全屏空间为 0
    }

    private typealias MainFn = @convention(c) () -> Int32
    private typealias AllFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias OfFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias AnimatingFn = @convention(c) (Int32, CFString) -> Bool
    private typealias CreateFn = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
    private typealias LevelFn = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias ShowFn = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddFn = @convention(c) (Int32, UInt64, CFArray, Int32) -> Int32
    private typealias MoveFn = @convention(c) (Int32, CFArray, UInt64) -> Void

    private static let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
    private static func load<T>(_ name: String, _ type: T.Type) -> T? {
        dlsym(handle, name).map { unsafeBitCast($0, to: type) }
    }
    private static let connection = load("CGSMainConnectionID", MainFn.self)?() ?? 0
    private static let copyAll = load("CGSCopyManagedDisplaySpaces", AllFn.self)
    private static let copyOf = load("CGSCopySpacesForWindows", OfFn.self)
    private static let moveOwn = load("SLSMoveWindowsToManagedSpace", MoveFn.self)

    private static let animating = load("SLSManagedDisplayIsAnimating", AnimatingFn.self)

    /// 系统正在播放切换空间的横移动画。
    static func isAnimating(_ display: String) -> Bool { animating?(connection, display as CFString) ?? false }

    /// 独立于所有桌面的一层。放在里面的窗口在系统切换空间时纹丝不动。
    private static let overlay: UInt64? = {
        guard let create = load("SLSSpaceCreate", CreateFn.self), let level = load("SLSSpaceSetAbsoluteLevel", LevelFn.self),
              let show = load("SLSShowSpaces", ShowFn.self) else { return nil }
        let s = create(connection, 1, nil)
        guard s != 0 else { return nil }
        _ = level(connection, s, 1)
        _ = show(connection, [NSNumber(value: s)] as CFArray)
        return s
    }()
    static func pinAboveSpaces(_ window: Int) {
        guard let overlay, let add = load("SLSSpaceAddWindowsAndRemoveFromSpaces", AddFn.self) else { return }
        _ = add(connection, overlay, [NSNumber(value: window)] as CFArray, 7)
        let now = (copyOf?(connection, 0xff, [NSNumber(value: window)] as CFArray)?.takeRetainedValue() as? [NSNumber] ?? []).map(\.uint64Value)
        log.notice("pinned window: \(now == [overlay])")
    }

    private static func raw() -> [[String: Any]] {
        copyAll?(connection)?.takeRetainedValue() as? [[String: Any]] ?? []
    }

    private static func parse(_ d: [String: Any]) -> [Space] {
        let display = d["Display Identifier"] as? String ?? ""
        var n = 0
        return (d["Spaces"] as? [[String: Any]] ?? []).compactMap { s in
            guard let id = (s["id64"] as? NSNumber)?.uint64Value else { return nil }
            let type = (s["type"] as? NSNumber)?.intValue ?? 0
            if type == 0 { n += 1 }
            return Space(id: id, uuid: s["uuid"] as? String ?? "", display: display, isFullscreen: type == 4, number: type == 0 ? n : 0)
        }
    }

    static func all() -> [Space] { raw().flatMap(parse) }

    static func displayUUID(_ id: CGDirectDisplayID) -> String {
        guard let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return "" }
        return CFUUIDCreateString(nil, u) as String
    }

    /// 某块屏幕此刻显示的空间。
    static func current(_ display: String) -> Space? {
        let list = raw()
        guard let d = list.first(where: { $0["Display Identifier"] as? String == display }) ?? (list.count == 1 ? list[0] : nil),
              let id = ((d["Current Space"] as? [String: Any])?["id64"] as? NSNumber)?.uint64Value else { return nil }
        return parse(d).first { $0.id == id }
    }

    /// 某块屏幕上的普通桌面。
    static func desktops(on display: String) -> [Space] {
        let mine = all().filter { !$0.isFullscreen }
        let own = mine.filter { $0.display == display }
        return own.isEmpty ? mine : own
    }

    static func containing(_ window: CGWindowID) -> [UInt64] {
        (copyOf?(connection, 7, [NSNumber(value: window)] as CFArray)?.takeRetainedValue() as? [NSNumber] ?? []).map(\.uint64Value)
    }

    /// 只对自己的窗口有效。
    static func moveOwnWindow(_ window: CGWindowID, to space: UInt64) {
        moveOwn?(connection, [NSNumber(value: window)] as CFArray, space)
    }
}

/// 显示器，以及它最近显示过的普通桌面（从全屏空间里打开普通窗口时回到那里）。
struct Home: Sendable {
    var display = ""
    var desktop = ""
}
