import AppKit
import LadderCore

/// 已安装和正在运行的 app 列表。
enum Apps {
    static func slot(at url: URL) -> Slot? {
        guard url.pathExtension == "app", let id = Bundle(url: url)?.bundleIdentifier, id != Bundle.main.bundleIdentifier else { return nil }
        var name = FileManager.default.displayName(atPath: url.path)
        if name.hasSuffix(".app") { name.removeLast(4) }
        return Slot(id: id, name: name, path: url.path)
    }

    static func running() -> [Slot] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { $0.bundleURL.flatMap(slot(at:)) }
            .uniqued().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func installed() -> [Slot] {
        let fm = FileManager.default
        let roots = ["/Applications", "/System/Applications", "/System/Cryptexes/App/System/Applications",
                     NSHomeDirectory() + "/Applications"].map { URL(fileURLWithPath: $0) }
        var urls: [URL] = [URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")]
        for root in roots {
            for u in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] {
                if u.pathExtension == "app" { urls.append(u) }
                else if u.hasDirectoryPath {
                    urls += ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
                        .filter { $0.pathExtension == "app" }
                }
            }
        }
        return urls.compactMap(slot(at:)).uniqued()
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

private extension Array where Element == Slot {
    func uniqued() -> [Slot] {
        var seen = Set<String>()
        return filter { seen.insert($0.id).inserted }
    }
}
