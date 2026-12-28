import AppKit

extension NSScreen {
    var id: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
    /// Cocoa（左下原点）与 CG / 辅助功能（左上原点）坐标互转，两个方向是同一个公式。
    static func flip(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: (screens.first?.frame.maxY ?? 0) - r.maxY, width: r.width, height: r.height)
    }
}

enum WindowInfo {
    /// 窗口当前位置（CG 坐标）。
    static func bounds(_ id: CGWindowID) -> CGRect? {
        guard let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first,
              let d = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: d)
    }

    /// 这块屏幕上最靠前的普通窗口属于哪个进程。忽略小窗口和 Ladder 自己的窗口。
    static func frontPID(in screen: CGRect) -> pid_t? {
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in all where (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid != getpid(),
                  (w[kCGWindowAlpha as String] as? Double ?? 0) > 0.05,
                  let d = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: d),
                  r.width >= 300, r.height >= 200, screen.contains(CGPoint(x: r.midX, y: r.midY)) else { continue }
            return pid
        }
        return nil
    }

    static func frontApp(in screen: CGRect) -> String? {
        frontPID(in: screen).flatMap(NSRunningApplication.init(processIdentifier:)).flatMap(owner)
    }

    /// 有些 app 的窗口开在自带的辅助进程里（比如飞书的 Lark Helper），算作主 app 的窗口。
    /// 只认框架和 Helpers 目录里的，像 Xcode 自带的模拟器这种独立 app 不受影响。
    static func owner(of app: NSRunningApplication) -> String? {
        guard let path = app.bundleURL?.path, let outer = hostPath(of: path) else { return app.bundleIdentifier }
        return Bundle(path: outer)?.bundleIdentifier ?? app.bundleIdentifier
    }

    static func hostPath(of path: String) -> String? {
        guard let r = path.range(of: ".app/Contents/"),
              ["Frameworks/", "Helpers/"].contains(where: path[r.upperBound...].hasPrefix) else { return nil }
        return String(path[..<r.lowerBound]) + ".app"
    }
}
