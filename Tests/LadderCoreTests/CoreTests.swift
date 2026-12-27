import XCTest
@testable import LadderCore

final class CoreTests: XCTestCase {
    typealias P = SwipeRecognizer.Point

    func fingers(_ n: Int, x: Double = 0.5, y: Double) -> [P] {
        (0..<n).map { P(x: x + Double($0) * 0.1, y: y) }
    }

    /// 以 100Hz 喂入一段轨迹，返回产生的事件。
    func run(_ frames: [[P]], allowed: Bool = true) -> [SwipeRecognizer.Event] {
        var r = SwipeRecognizer()
        return frames.enumerated().compactMap { r.feed($1, time: Double($0) * 0.01, allowed: { allowed }) }
    }

    func testQuickVerticalSwipeClimbs() {
        let ev = run((0..<15).map { fingers(3, y: 0.3 + Double($0) * 0.015) } + [[]])
        XCTAssertEqual(ev.first, .touched)
        XCTAssertTrue(ev.contains(.began))
        guard case .ended(let v)? = ev.last else { return XCTFail() }
        XCTAssertEqual(v, 1.5, accuracy: 0.1)
    }

    func testRestThenMoveStaysADrag() {
        let ev = run((0..<30).map { _ in fingers(3, y: 0.3) } + (0..<20).map { fingers(3, y: 0.3 + Double($0) * 0.02) })
        XCTAssertEqual(ev, [.touched, .declined])
    }

    func testHorizontalStaysADrag() {
        XCTAssertEqual(run((0..<20).map { fingers(3, x: 0.2 + Double($0) * 0.02, y: 0.5) }), [.touched, .declined])
    }

    func testFourFingersNeverClimb() {
        let ev = run([fingers(3, y: 0.3), fingers(3, y: 0.31)] + (0..<20).map { fingers(4, y: 0.32 + Double($0) * 0.02) })
        XCTAssertEqual(ev, [.touched, .declined])
    }

    func testTwoFingerScrollAndDisallowedAreIgnored() {
        XCTAssertEqual(run((0..<20).map { fingers(2, y: Double($0) * 0.02) }), [])
        XCTAssertEqual(run((0..<20).map { fingers(3, y: Double($0) * 0.02) }, allowed: false), [])
    }

    func climb(_ n: Int, at i: Int = 0) -> Climb { var c = Climb(); c.count = n; c.jump(to: i); return c }

    func testFlickMovesOneRungAndSettles() {
        var c = climb(8)
        c.beginTracking(); c.track(delta: 0.2)
        XCTAssertEqual(c.endTracking(velocity: 4), 1)
        var t = 0.0, peak = 0.0, most = 0.0
        while !c.isSettled && t < 3 {
            c.advance(by: 1.0 / 60); t += 1.0 / 60; peak = max(peak, c.position)
            if most == 0, c.position > 0.9 { most = t }
        }
        XCTAssertGreaterThan(most, 0.25)     // 过渡要看得见，不能像硬切
        XCTAssertEqual(c.position, 1)
        XCTAssertLessThan(t, 1.1)
        XCTAssertLessThan(peak, 1.005)
    }

    func testLiftIsZeroAtRestAndFullBetweenRungs() {
        var c = climb(8, at: 3)
        XCTAssertEqual(c.lift, 0)
        c.beginTracking(); c.track(delta: 0.5)
        XCTAssertEqual(c.lift, 1, accuracy: 0.001)
    }

    func testRapidFlicksAccumulate() {
        var c = climb(8)
        for _ in 0..<3 {
            c.beginTracking(); c.track(delta: 0.2); c.endTracking(velocity: 4)
            for _ in 0..<4 { c.advance(by: 1.0 / 60) }
        }
        XCTAssertEqual(c.target, 3)
    }

    func testEndsAreElastic() {
        var c = climb(3, at: 2)
        c.beginTracking(); c.track(delta: 5)
        XCTAssertLessThan(c.position, 2.25)
        XCTAssertEqual(c.endTracking(velocity: 6), 2)
    }

    func testSlowSmallDragReturns() {
        var c = climb(3, at: 1)
        c.beginTracking(); c.track(delta: 0.3)
        XCTAssertEqual(c.endTracking(velocity: 0.1), 1)
    }

    func testSlotsCapacityDedupeAndMove() {
        var l = SlotList((0..<10).map { Slot(id: "\($0)", name: "", path: "") })
        XCTAssertEqual(l.items.count, 8)
        XCTAssertEqual(l.remove("2")?.index, 2)
        XCTAssertFalse(l.insert(Slot(id: "3", name: "", path: "")))
        l.move("0", to: 6)
        XCTAssertEqual(l.items.map(\.id), ["1", "3", "4", "5", "6", "7", "0"])
    }

    // MARK: 多个分组

    func slot(_ id: String) -> Slot { Slot(id: id, name: id, path: "") }
    func ids(_ l: Ladders, _ id: String) -> [String] { l[id]!.slots.map(\.id) }

    func testAnAppLivesInOnlyOneLadder() throws {
        var l = Ladders()
        let one = l.create(slots: [slot("a"), slot("b"), slot("c")])
        let two = l.create(slots: [slot("c"), slot("d")])
        XCTAssertEqual(ids(l, two), ["d"])                      // 迁移时不重复
        l.set([slot("d"), slot("a")], for: two)                 // 加入已在别处的 app = 搬过来
        XCTAssertEqual(ids(l, one), ["b", "c"])
        XCTAssertEqual(l.owner(of: "a")?.id, two)
        XCTAssertEqual(l.all.map(\.name), ["分组 1", "分组 2"])
        XCTAssertEqual(try JSONDecoder().decode(Ladders.self, from: JSONEncoder().encode(l)), l)
    }

    func testSwipeableNeedsTwoApps() {
        var l = Ladders()
        let one = l.create(slots: [slot("a"), slot("b")])
        l.create(slots: [slot("c")])
        XCTAssertEqual(l.swipeable, ["a", "b"])                 // c 那组只有一个 app，滑不起来
        l.delete(one)
        XCTAssertNil(l.owner(of: "a"))
        l.create()
        XCTAssertEqual(l.all.last?.name, "分组 1")               // 名字补空位
    }

    func testOldDataWithDisplayStillLoads() throws {
        let old = #"{"all":[{"id":"x","name":"工作","display":"81A7","slots":[{"id":"a","name":"A","path":"/A.app"}]}]}"#
        let l = try JSONDecoder().decode(Ladders.self, from: Data(old.utf8))
        XCTAssertEqual(l.all.map(\.name), ["工作"])
        XCTAssertEqual(ids(l, "x"), ["a"])
    }

    func testDefaultNamesFollowTheLanguage() {
        var l = Ladders()
        l.create(); l.create()
        l.rename(l.all[1].id, "工作")
        l.renameDefaults(to: "Group")
        l.create(prefix: "Group")
        XCTAssertEqual(l.all.map(\.name), ["Group 1", "工作", "Group 2"])
        l.renameDefaults(to: "分组")
        XCTAssertEqual(l.all.map(\.name), ["分组 1", "工作", "分组 2"])
    }

    func testLegacyDefaultNamesAreRenamedButCustomOnesStay() {
        var l = Ladders()
        let a = l.create(), b = l.create(), c = l.create()
        l.rename(a, "梯子 1"); l.rename(b, "我的梯子 2"); l.rename(c, "梯子 工作")
        l.renameDefaults(to: "分组")
        XCTAssertEqual(l.all.map(\.name), ["分组 1", "我的梯子 2", "梯子 工作"])
    }
}
