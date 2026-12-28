import Foundation

/// 从触控板原始触点里识别三指竖滑。
///
/// 和系统「三指拖移」共存的规则：三指放下后竖着滑 = 切换，慢慢起步也算；
/// 先停一下再移动，或者横着移动 = 照常拖移。
public struct SwipeRecognizer {
    public struct Point {
        public var id: Int
        public var x, y: Double     // 归一化坐标，y 向上
        public var size: Double     // 接触面的长径，手掌比指尖大得多
        public init(id: Int = 0, x: Double, y: Double, size: Double = 0) { self.id = id; self.x = x; self.y = y; self.size = size }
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
    private var recent: [Int: [(t: Double, at: Point)]] = [:]   // 最近 0.1 秒的轨迹
    private var walked: [Int: Double] = [:]                 // 手势开始以来每根手指各自的竖向位移
    private var palms: Set<Int> = []                        // 手掌或搁着的拇指，抬起之前都不算手指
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

        recent = recent.filter { ids.contains($0.key) }
        for p in touches { recent[p.id] = (recent[p.id] ?? []).filter { time - $0.t <= 0.1 } + [(time, p)] }
        palms.formIntersection(ids)
        palms.formUnion(findPalms(touches, time))
        let fingers = touches.filter { !palms.contains($0.id) }
        let n = fingers.count

        switch state {
        case .idle:
            if n > 3 { block("4+ fingers", time); return nil }
            guard n == 3, !isTwoFingersAndPalm(fingers) else { return nil }
            startTime = time; dx = 0; dy = 0
            walked = Dictionary(uniqueKeysWithValues: fingers.map { ($0.id, 0) })
            if isScrolling(fingers, time) { block("scrolling", time); return nil }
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
                if abs(dy) > slop, abs(dy) > 1.4 * abs(dx), time > startTime, straggler() == nil {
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
            if let still = straggler() {
                // 两根手指在滑，第三个触点没跟上：是手掌搁在板面上，两指滚动而已。
                if abs(dy) > slop {
                    palms.insert(still)
                    block("palm", time)
                    return .declined
                }
            } else if age > settleTime, abs(dy) > slop, vertical {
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
        // 刚放下（或漏掉后回来）的手指从平均位置算起，不因为晚到而被当成没跟上。
        for p in here {
            if let q = last[p.id], let w = walked[p.id] { walked[p.id] = w + p.y - q.y } else { walked[p.id] = dy }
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
        // 每个触点：位置、大小、各自走了多远。
        for p in last.values.sorted(by: { $0.x < $1.x }) {
            note += String(format: " [%.2f,%.2f s%.1f %+.3f]", p.x, p.y, p.size, walked[p.id] ?? 0)
        }
    }

    /// 还在朝同一个方向慢慢移动，而不是停住了。
    private func isCreeping(_ now: Double) -> Bool {
        guard abs(dy) > 0.006, let before = samples.last(where: { now - $0.t >= 0.1 }) else { return false }
        return (dy - before.y) * (dy > 0 ? 1 : -1) > 0.002
    }

    // MARK: 手掌

    /// 触控板大约 1.6 倍宽，换算成同一把尺子再比距离（单位是板面高度）。
    private func distance(_ a: Point, _ b: Point) -> Double { hypot((a.x - b.x) * 1.6, a.y - b.y) }

    private func isAtEdge(_ p: Point) -> Bool { p.x < 0.1 || p.x > 0.9 || p.y < 0.12 }

    /// 肯定不是手指的触点：贴着边、面积大得多的手掌，或者搁在一旁好一阵没动的拇指、手掌。
    private func findPalms(_ touches: [Point], _ time: Double) -> [Int] {
        guard touches.count >= 2 else { return [] }
        let busy = state == .pending || state == .tracking
        return touches.filter { p in
            if palms.contains(p.id) || (busy && members.contains(p.id)) { return false }
            let others = touches.filter { $0.id != p.id && !palms.contains($0.id) }
            guard !others.isEmpty else { return false }
            let sizes = others.map(\.size).sorted()
            if isAtEdge(p), sizes[0] > 0, p.size > 1.7 * sizes[sizes.count / 2] { return true }
            guard let b = born[p.id], time - b.t > 0.3, abs(p.x - b.at.x) < 0.02, abs(p.y - b.at.y) < 0.02 else { return false }
            let below = p.y < 0.3 && others.allSatisfy { $0.y - p.y > 0.2 }
            return below || (isAtEdge(p) && others.allSatisfy { distance($0, p) > 0.4 })
        }.map(\.id)
    }

    /// 三个触点里有一个离得很远：同一只手并排的三根手指不会这样，是两指加手掌。
    private func isTwoFingersAndPalm(_ three: [Point]) -> Bool {
        three.contains { p in
            let near = three.filter { $0.id != p.id }.map { distance($0, p) }.min() ?? 0
            return near > (isAtEdge(p) ? 0.4 : 0.6)
        }
    }

    /// 两指正滚动着，第三个触点才出现：继续当作滚动。
    private func isScrolling(_ three: [Point], _ time: Double) -> Bool {
        three.filter { p in
            guard let first = recent[p.id]?.first, time - first.t > 0.06 else { return false }
            return hypot(p.x - first.at.x, p.y - first.at.y) > 0.012
        }.count >= 2
    }

    /// 没有跟着其他手指一起移动的那个触点。
    private func straggler() -> Int? {
        members.min { along($0) < along($1) }.flatMap { along($0) < 0.35 * abs(dy) ? $0 : nil }
    }

    private func along(_ id: Int) -> Double { (walked[id] ?? 0) * (dy < 0 ? -1 : 1) }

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
