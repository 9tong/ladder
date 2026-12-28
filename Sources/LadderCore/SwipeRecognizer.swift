import Foundation

/// 从触控板原始触点里识别三指竖滑。
///
/// 和系统「三指拖移」共存的规则：三指放下后竖着滑 = 切换，慢慢起步也算；
/// 先停一下再移动，或者横着移动 = 照常拖移。
public struct SwipeRecognizer {
    public struct Point {
        public var id: Int
        public var x, y: Double     // 归一化坐标，y 向上
        public init(id: Int = 0, x: Double, y: Double) { self.id = id; self.x = x; self.y = y }
    }

    public enum Event: Equatable {
        case touched                    // 三指刚放下，还不知道要做什么
        case declined                   // 不是切换，把事件还给系统
        case began
        case moved(Double)              // 累计位移（触控板高度的比例，向上为正）
        case ended(velocity: Double)    // 每秒位移
    }

    private enum State { case idle, pending, tracking, blocked }

    private var state = State.idle
    private var last: [Int: Point] = [:]                    // 上一帧的触点
    private var born: [Int: (t: Double, at: Point)] = [:]   // 每根手指何时、在哪里放下
    private var members: Set<Int> = []                      // 参与这次手势的三根手指
    private var thumb: Int?                                 // 搁在板面下方不动的拇指，不算数
    private var startTime = 0.0
    private var dx = 0.0, dy = 0.0                          // 手势开始以来的位移
    private var origin = 0.0
    private var samples: [(t: Double, y: Double)] = []
    private var gapSince: Double?                           // 从何时起少了一根手指
    private var gapVelocity = 0.0
    private var pairSince: Double?
    private var flick: Double?                              // 刚识别出的极快一扫的速度

    /// 最近一次没有识别成切换的原因，写进日志方便排查。
    public private(set) var note = ""

    public var slop = 0.018
    /// 三指停着不动超过这个时间，就是要拖移。
    public var holdTimeout = 0.30
    /// 已经在竖着移动、只是起步慢：多等一会儿再下结论。
    public var slowTimeout = 0.60
    /// 四指手势的手指往往先后落下，先等一小会儿再判定。
    public var settleTime = 0.025
    /// 滑动中有一根手指短暂抬起或没被感应到，这段时间内不算结束。
    public var gapTolerance = 0.05
    /// 刚开始滑就多出第四根手指，是四指手势；再晚就是不小心碰到，忽略。
    public var fourFingerWindow = 0.12

    public init() {}

    /// 喂入一帧触点。通常最多一个事件；极快的一扫会在抬手那一帧同时给出开始和结束。
    public mutating func feed(_ touches: [Point], time: Double, allowed: () -> Bool) -> [Event] {
        let event = step(touches, time, allowed)
        guard let flick else { return event.map { [$0] } ?? [] }
        self.flick = nil
        return [.began, .ended(velocity: flick)]
    }

    private mutating func step(_ touches: [Point], _ time: Double, _ allowed: () -> Bool) -> Event? {
        defer { last = Dictionary(touches.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
        let ids = Set(touches.map(\.id))
        born = born.filter { ids.contains($0.key) }
        for p in touches where born[p.id] == nil { born[p.id] = (time, p) }

        if state == .idle || state == .blocked { thumb = restingThumb(touches, time) }
        let fingers = touches.filter { $0.id != thumb }
        let n = fingers.count

        switch state {
        case .idle:
            if n > 3 { block("4+ fingers", time); return nil }
            guard n == 3 else { return nil }
            startTime = time; dx = 0; dy = 0
            guard allowed() else { block("not allowed here", time); return nil }
            state = .pending
            members = Set(fingers.map(\.id))
            samples = [(time, 0)]
            gapSince = nil
            return .touched

        case .pending:
            let m = follow(fingers)
            if n > m { block("4+ fingers", time); return .declined }
            if m < 3 {
                // 扫得极快：还没过观察期手指就抬起了，但已经明显竖着移动过。
                if abs(dy) > slop, abs(dy) > 1.4 * abs(dx), time > startTime {
                    flick = dy / (time - startTime)
                    release(m, "fast flick", time)
                    return nil
                }
                if m <= 1 || gapped(time) { release(m, "fingers lifted", time); return .declined }
                return nil
            }
            gapSince = nil
            samples.append((time, dy))
            let age = time - startTime
            let vertical = abs(dy) > 1.4 * abs(dx)
            if age > settleTime, abs(dy) > slop, vertical {
                state = .tracking
                origin = dy         // 从识别的那一刻起跟手，避免起步时跳一下
                return .began
            }
            if abs(dx) > slop * 1.6 { block("sideways", time); return .declined }
            if age > slowTimeout || (age > holdTimeout && !(vertical && isCreeping(time))) {
                block("rested", time)
                return .declined
            }
            return nil

        case .tracking:
            let m = follow(fingers)
            if n > m, time - startTime < fourFingerWindow {
                block("4+ fingers", time)
                return .ended(velocity: 0)
            }
            if m < 3 {
                if gapSince == nil { gapVelocity = velocity(at: time) }
                if m <= 1 || gapped(time) { release(m, "lifted", time); return .ended(velocity: gapVelocity) }
            } else {
                gapSince = nil
            }
            samples.append((time, dy))
            if samples.count > 60 { samples.removeFirst(30) }
            return .moved(dy - origin)

        case .blocked:
            // 不必等手指全部抬起：剩下一根，或者两根停留片刻，就可以开始下一次。
            if n == 2 { if pairSince == nil { pairSince = time } } else { pairSince = nil }
            if n <= 1 || time - (pairSince ?? time) > 0.06 { state = .idle; pairSince = nil; note = "" }
            return nil
        }
    }

    /// 累加手指的平均位移，返回还在板面上的成员数。
    /// 只比较前后两帧都在的手指，所以有手指抬起或放下时位置不会跳。
    private mutating func follow(_ fingers: [Point]) -> Int {
        var here = fingers.filter { members.contains($0.id) }
        // 漏掉一瞬的手指回来时编号会变，补进来。
        if here.count < 3, fingers.count == 3 {
            here = fingers
            members = Set(here.map(\.id))
        }
        let moved = here.compactMap { p in last[p.id].map { (p.x - $0.x, p.y - $0.y) } }
        if !moved.isEmpty {
            dx += moved.map(\.0).reduce(0, +) / Double(moved.count)
            dy += moved.map(\.1).reduce(0, +) / Double(moved.count)
        }
        return here.count
    }

    private mutating func gapped(_ time: Double) -> Bool {
        if gapSince == nil { gapSince = time }
        return time - gapSince! > gapTolerance
    }

    private mutating func block(_ why: String, _ time: Double) { state = .blocked; pairSince = nil; explain(why, time) }

    private mutating func release(_ left: Int, _ why: String, _ time: Double) {
        state = left <= 1 ? .idle : .blocked
        pairSince = nil
        explain(why, time)
    }

    private mutating func explain(_ why: String, _ time: Double) {
        note = String(format: "%@ %.0fms dx=%.3f dy=%.3f", why, (time - startTime) * 1000, dx, dy)
    }

    /// 还在朝同一个方向慢慢移动，而不是停住了。
    private func isCreeping(_ now: Double) -> Bool {
        guard abs(dy) > 0.006, let before = samples.last(where: { now - $0.t >= 0.1 }) else { return false }
        return (dy - before.y) * (dy > 0 ? 1 : -1) > 0.002
    }

    /// 很多人习惯把拇指搁在触控板下沿：放了一阵、几乎没动、又明显低于其他手指的那个触点。
    private func restingThumb(_ touches: [Point], _ time: Double) -> Int? {
        guard touches.count >= 2 else { return nil }
        let sorted = touches.sorted { $0.y < $1.y }
        let low = sorted[0]
        guard let b = born[low.id], time - b.t > 0.3, low.y < 0.3, sorted[1].y - low.y > 0.2,
              abs(low.x - b.at.x) < 0.02, abs(low.y - b.at.y) < 0.02 else { return nil }
        return low.id
    }

    private func velocity(at now: Double) -> Double {
        guard let last = samples.last, now - last.t < 0.08 else { return 0 }
        let window = samples.filter { last.t - $0.t <= 0.07 }
        guard let first = window.first, last.t - first.t > 0.004 else {
            guard let f = samples.first, last.t > f.t else { return 0 }
            return (last.y - f.y) / (last.t - f.t)
        }
        return (last.y - first.y) / (last.t - first.t)
    }
}
