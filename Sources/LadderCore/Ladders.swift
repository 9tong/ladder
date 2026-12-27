import Foundation

/// 一个分组：最多 8 个 app。和显示器无关，在哪块屏幕上滑就在哪块屏幕上切换。
public struct Ladder: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var name: String
    public fileprivate(set) var slots: [Slot]
    public var list: SlotList { SlotList(slots) }
}

/// 所有分组。规则：一个 app 只能出现在一个分组里。
public struct Ladders: Codable, Equatable, Sendable {
    public private(set) var all: [Ladder] = []

    public init() {}

    public subscript(id: String?) -> Ladder? { all.first { $0.id == id } }

    @discardableResult
    public mutating func create(prefix: String = "分组", slots: [Slot] = []) -> String {
        let used = Set(all.map(\.name))
        let n = (1...).first { !used.contains("\(prefix) \($0)") }!
        let id = UUID().uuidString
        all.append(Ladder(id: id, name: "\(prefix) \(n)", slots: []))
        set(slots, for: id, stealing: false)
        return id
    }

    public mutating func delete(_ id: String) { all.removeAll { $0.id == id } }

    public mutating func rename(_ id: String, _ name: String) { edit(id) { $0.name = name } }

    /// 更新一个分组的 app。已经在别的分组里的，`stealing` 时从那边搬过来，否则跳过。
    public mutating func set(_ slots: [Slot], for id: String, stealing: Bool = true) {
        guard self[id] != nil else { return }
        var slots = slots
        if stealing {
            let ids = Set(slots.map(\.id))
            for i in all.indices where all[i].id != id { all[i].slots.removeAll { ids.contains($0.id) } }
        } else {
            slots.removeAll { s in owner(of: s.id).map { $0.id != id } ?? false }
        }
        edit(id) { $0.slots = SlotList(slots).items }
    }

    /// 旧版的默认名“梯子 N”和其他语言的默认名，改成当前语言的默认名；用户自己起的名字不动。
    public mutating func renameDefaults(to prefix: String) {
        for i in all.indices {
            let parts = all[i].name.split(separator: " ", omittingEmptySubsequences: false)
            guard parts.count == 2, ["梯子", "分组", "Group"].contains(parts[0]), Int(parts[1]) != nil else { continue }
            let new = "\(prefix) \(parts[1])"
            if !all.contains(where: { $0.name == new }) { all[i].name = new }
        }
    }

    public func owner(of app: String) -> Ladder? { all.first { $0.slots.contains { $0.id == app } } }

    /// 最前面是哪些 app 时可以滑动。
    public var swipeable: Set<String> {
        Set(all.filter { $0.slots.count > 1 }.flatMap { $0.slots.map(\.id) })
    }

    private mutating func edit(_ id: String, _ body: (inout Ladder) -> Void) {
        if let i = all.firstIndex(where: { $0.id == id }) { body(&all[i]) }
    }
}
