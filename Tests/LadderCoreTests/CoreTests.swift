import XCTest
@testable import LadderCore

final class CoreTests: XCTestCase {
    typealias P = SwipeRecognizer.Point

    func fingers(_ n: Int, x: Double = 0.5, y: Double) -> [P] {
        (0..<n).map { P(id: $0, x: x + Double($0) * 0.1, y: y) }
    }

    /// 以 100Hz 喂入一段轨迹，返回产生的事件。
    func run(_ frames: [[P]], allowed: Bool = true) -> [SwipeRecognizer.Event] {
        var r = SwipeRecognizer()
        return frames.enumerated().flatMap { r.feed($1, time: Double($0) * 0.01, allowed: { allowed }) }
    }

    func testQuickVerticalSwipeClimbs() {
        let ev = run((0..<15).map { fingers(3, y: 0.3 + Double($0) * 0.015) } + [[]])
        XCTAssertEqual(ev.first, .touched)
        XCTAssertTrue(ev.contains(.began))
        guard case .ended(let v)? = ev.last else { return XCTFail() }
        XCTAssertEqual(v, 1.5, accuracy: 0.1)
    }

    func testRestThenMoveStaysADrag() {
        let ev = run((0..<40).map { _ in fingers(3, y: 0.3) } + (0..<20).map { fingers(3, y: 0.3 + Double($0) * 0.02) })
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

    /// 起步慢，但一直在竖着走：也是切换。
    func testSlowStartStillClimbs() {
        XCTAssertTrue(run((0..<60).map { fingers(3, y: 0.3 + Double($0) * 0.0006) }).contains(.began))
    }

    /// 真实记录里漏掉的一次：手指只接触了约 30 毫秒，移动了 5% 的高度。
    func testVeryFastFlickClimbs() {
        for left in [0, 1, 2] {
            let lifting: [[P]] = [fingers(left, y: 0.35), [], [], []]
            let ev = run([fingers(3, y: 0.3), fingers(3, y: 0.325)] + lifting)
            XCTAssertEqual(Array(ev.prefix(2)), [.touched, .began])
            guard ev.count == 3, case .ended(let v) = ev[2] else { return XCTFail("\(ev)") }
            XCTAssertGreaterThan(v, 1)
        }
        XCTAssertEqual(run([fingers(3, y: 0.3), fingers(3, y: 0.302), []]), [.touched, .declined])   // 点按
    }

    /// 停住时手指有一点点漂移，仍然是拖移。
    func testRestWithDriftStaysADrag() {
        var y: [Double] = (0..<50).map { 0.3 + min(Double($0) * 0.001, 0.008) }
        y += (0..<20).map { 0.308 + Double($0) * 0.02 }
        XCTAssertEqual(run(y.map { fingers(3, y: $0) }), [.touched, .declined])
    }

    /// 滑动中有一根手指漏掉两帧，回来时编号变了：手势不断，位移不跳。
    func testBriefFingerLossKeepsTheSwipe() {
        let frames: [[P]] = (0..<20).map { i in
            var f = fingers(3, y: 0.3 + Double(i) * 0.015)
            if i == 8 || i == 9 { f.removeLast() }
            if i > 9 { f[2].id = 9 }
            return f
        }
        let ev = run(frames + [[]])
        XCTAssertEqual(ev.filter { $0 == .began }.count, 1)
        XCTAssertEqual(ev.filter { if case .ended = $0 { return true }; return false }.count, 1)
        var last = 0.0
        for case .moved(let d) in ev { XCTAssertEqual(d - last, 0.015, accuracy: 0.001); last = d }
        let landing = (0..<12).map { fingers($0 == 1 ? 2 : 3, y: 0.3 + Double($0) * 0.015) }
        XCTAssertTrue(run(landing).contains(.began))
    }

    /// 上一次没抬干净（还剩一根手指），下一次照样能识别。
    func testLeftoverFingerDoesNotBlockTheNextSwipe() {
        let swipe = (0..<12).map { fingers(3, y: 0.3 + Double($0) * 0.015) }
        XCTAssertEqual(run(swipe + (0..<5).map { _ in fingers(1, y: 0.4) } + swipe).filter { $0 == .began }.count, 2)
        XCTAssertEqual(run(swipe + (0..<15).map { _ in fingers(2, y: 0.3) } + swipe).filter { $0 == .began }.count, 2)
    }

    /// 四指手势抬手时会经过三指、两指，不能误触发。
    func testLiftingFourFingersDoesNotClimb() {
        let counts = Array(repeating: 4, count: 10) + [3, 3, 3, 3, 2, 2, 3, 3, 3, 3]
        let ev = run(counts.enumerated().map { fingers($1, y: 0.3 + Double($0) * 0.02) })
        XCTAssertEqual(ev, [])
    }

    func testFourthFinger() {
        // 刚开始滑就多一根：四指手势，退回原处
        let early = run((0..<15).map { fingers($0 < 5 ? 3 : 4, y: 0.3 + Double($0) * 0.015) })
        XCTAssertEqual(early.last, .ended(velocity: 0))
        // 滑到一半手掌碰到：忽略
        let late = run((0..<25).map { fingers($0 < 15 ? 3 : 4, y: 0.3 + Double($0) * 0.01) } + [[]])
        guard case .ended(let v)? = late.last else { return XCTFail() }
        XCTAssertEqual(v, 1, accuracy: 0.1)
    }

    func testRestingThumbIsIgnored() {
        let thumb = P(id: 7, x: 0.5, y: 0.05)
        let rest = Array(repeating: [thumb], count: 40)
        XCTAssertTrue(run(rest + (0..<12).map { fingers(3, y: 0.4 + Double($0) * 0.015) + [thumb] }).contains(.began))
        // 拇指搁着、两指滚动，不是三指
        XCTAssertEqual(run(rest + (0..<20).map { fingers(2, y: 0.4 + Double($0) * 0.015) + [thumb] }), [])
    }

    // MARK: 手掌

    func twoFingers(_ i: Int, from: Int = 0) -> [P] { fingers(2, x: 0.4, y: 0.4 + Double(max(0, i - from)) * 0.012) }

    /// 手掌先搁在边缘，再两指滚动。
    func testPalmAtEdgeWithTwoFingersIsNotASwipe() {
        for palm in [P(id: 7, x: 0.97, y: 0.4), P(id: 7, x: 0.03, y: 0.3), P(id: 7, x: 0.5, y: 0.04)] {
            for lead in [0, 5, 50] {
                let ev = run((0..<(lead + 30)).map { i in (i >= lead ? twoFingers(i, from: lead) : []) + [palm] })
                XCTAssertFalse(ev.contains(.began), "\(palm) \(lead)")
            }
        }
    }

    /// 手掌离手指很近、也不在边缘，但没有跟着动。
    func testStillContactNextToMovingFingersIsNotASwipe() {
        let ev = run((0..<30).map { twoFingers($0) + [P(id: 7, x: 0.62, y: 0.3)] })
        XCTAssertEqual(ev, [.touched, .declined])
    }

    /// 滚动途中手掌才碰到，而且跟着手一起动。
    func testPalmLandingDuringScrollIsNotASwipe() {
        let ev = run((0..<40).map { i in twoFingers(i) + (i > 12 ? [P(id: 7, x: 0.62, y: 0.2 + Double(i) * 0.012)] : []) })
        XCTAssertEqual(ev, [])
    }

    /// 贴边的大面积触点跟着手一起动。
    func testLargeEdgeContactIsIgnored() {
        let two = { (i: Int) in [P(id: 0, x: 0.7, y: 0.3 + Double(i) * 0.012, size: 8), P(id: 1, x: 0.8, y: 0.3 + Double(i) * 0.012, size: 8)] }
        XCTAssertEqual(run((0..<20).map { i in two(i) + [P(id: 7, x: 0.94, y: 0.2 + Double(i) * 0.012, size: 20)] }), [])
        // 手掌搭着，真正的三指照常识别
        let three = { (i: Int) in two(i) + [P(id: 2, x: 0.6, y: 0.3 + Double(i) * 0.012, size: 8)] }
        XCTAssertTrue(run((0..<20).map { i in three(i) + [P(id: 7, x: 0.94, y: 0.1, size: 20)] }).contains(.began))
    }

    /// 真正的三指：放下有先后，走得也有快有慢，张得比较开。
    func testUnevenThreeFingerSwipeStillClimbs() {
        let ev = run((0..<20).map { i in
            let d = Double(i) * 0.012
            var f = [P(id: 0, x: 0.35, y: 0.3 + d), P(id: 1, x: 0.5, y: 0.4 + d * 0.9)]
            if i > 2 { f.append(P(id: 2, x: 0.68, y: 0.33 + d * 0.6)) }
            return f
        })
        XCTAssertTrue(ev.contains(.began))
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

    // MARK: 连续滚动

    func scroll(_ n: Int, at i: Int = 0) -> Climb { var c = climb(n, at: i); c.style = .scroll; return c }

    /// 松手后逐帧走完，返回每帧的位置。
    func coast(_ c: inout Climb, hz: Double = 120) -> [Double] {
        var out = [c.position]
        while !c.isSettled && out.count < 1000 { c.advance(by: 1 / hz); out.append(c.position) }
        return out
    }

    func testScrollFlicksLikeTheUsersMoveOneApp() {
        for v in [0.78, 0.96, 1.13, 1.26] {       // 实际记录到的轻扫速度，触控板高度每秒
            var c = scroll(8, at: 3)
            c.beginTracking(); c.track(delta: 0.17)
            XCTAssertEqual(c.endTracking(velocity: v / 0.34), 4)
            c = scroll(8, at: 3)
            c.beginTracking(); c.track(delta: -0.17)
            XCTAssertEqual(c.endTracking(velocity: -v / 0.34), 2)
        }
    }

    func testScrollHardFlickPassesSeveralApps() {
        var c = scroll(8)
        c.beginTracking(); c.track(delta: 0.4)
        XCTAssertGreaterThanOrEqual(c.endTracking(velocity: 10), 3)
    }

    func testScrollNeverJumpsReversesOrOvershoots() {
        for v in stride(from: 0.0, through: 16, by: 0.5) {
            for d in [0.05, 0.2, 0.45, 0.55, 0.8, 1.3] {
                var c = scroll(8, at: 1)
                c.beginTracking(); c.track(delta: d)
                let from = c.position, end = c.endTracking(velocity: v)
                let path = coast(&c), way = Double(end) >= from ? 1.0 : -1.0
                XCTAssertEqual(path.last!, Double(end))
                XCTAssertLessThan(Double(path.count) / 120, 2.6, "v \(v) d \(d)")
                for (a, b) in zip(path, path.dropFirst()) {
                    if v > 0 || d != 0.55 { XCTAssertGreaterThan((b - a) * way, -0.004, "v \(v) d \(d)") }
                    XCTAssertLessThan(abs(b - a) * 120, max(v * 1.3, 2.8) + 0.3)       // 松手后不会突然加速
                }
            }
        }
    }

    func testScrollEndsGiveOnlyALittle() {
        var c = scroll(3, at: 2)
        c.beginTracking(); c.track(delta: 0.3); c.endTracking(velocity: 6)
        XCTAssertLessThan(coast(&c).max()!, 2.2)
        c = scroll(3, at: 1)
        c.beginTracking(); c.track(delta: 0.3); c.endTracking(velocity: 12)
        XCTAssertLessThan(coast(&c).max()!, 2.02)
    }

    func testScrollSlowsDownBeforeLanding() {
        var c = scroll(8)
        c.beginTracking(); c.track(delta: 0.17); c.endTracking(velocity: 3.3)
        let path = coast(&c)
        let speed = zip(path, path.dropFirst()).map { ($1 - $0) * 120 }
        let middle = speed[path.firstIndex { $0 > 0.5 }!], late = speed[path.firstIndex { $0 > 0.93 }!]
        XCTAssertGreaterThan(middle, 2.2)       // 中途保持滚动的速度
        XCTAssertLessThan(late, middle * 0.35)  // 快到位时明显被阻住
    }

    func testScrollTrackingIsContinuousAcrossGrabs() {
        var c = scroll(8)
        c.beginTracking(); c.track(delta: 0.2); c.endTracking(velocity: 4)
        for _ in 0..<12 { c.advance(by: 1.0 / 120) }
        let p = c.position
        c.beginTracking(); c.track(delta: 0)
        XCTAssertEqual(c.position, p, accuracy: 1e-6)      // 半路按住，画面停在手下
        c.beginTracking(); c.track(delta: 1)
        XCTAssertEqual(c.position, p + 1, accuracy: 1e-6)  // 阻力不改变整格的总量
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
