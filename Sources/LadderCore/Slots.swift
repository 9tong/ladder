import Foundation

public struct Slot: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String           // bundle identifier
    public var name: String
    public var path: String
    public init(id: String, name: String, path: String) {
        self.id = id; self.name = name; self.path = path
    }
}

public struct SlotList: Equatable {
    public static let capacity = 8
    public private(set) var items: [Slot]

    public init(_ items: [Slot] = []) {
        self.items = []
        for s in items { insert(s) }
    }

    public var isFull: Bool { items.count >= Self.capacity }
    public func index(of id: String) -> Int? { items.firstIndex { $0.id == id } }

    @discardableResult
    public mutating func insert(_ slot: Slot, at index: Int? = nil) -> Bool {
        guard !isFull, self.index(of: slot.id) == nil else { return false }
        items.insert(slot, at: min(max(index ?? items.count, 0), items.count))
        return true
    }

    @discardableResult
    public mutating func remove(_ id: String) -> (slot: Slot, index: Int)? {
        guard let i = index(of: id) else { return nil }
        return (items.remove(at: i), i)
    }

    public mutating func move(_ id: String, to index: Int) {
        guard let i = self.index(of: id) else { return }
        let s = items.remove(at: i)
        items.insert(s, at: min(max(index, 0), items.count))
    }
}
