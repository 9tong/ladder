import Foundation

/// 从触控板原始触点里识别三指竖滑。
///
/// 和系统「三指拖移」共存的规则：三指放下后立刻竖着滑 = 切换；
/// 先停一下再移动，或者横着移动 = 照常拖移。
public struct SwipeRecognizer {
    public struct Point { 
        public var x, y: Double
        public init(x: Double, y: Double) { self.x = x; self.y = y }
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
    private var start = Point(x: 0, y: 0)
    private var startTime = 0.0
    private var origin = 0.0
    private var samples: [(t: Double, y: Double)] = []

    public var slop = 0.018
    public var holdTimeout = 0.22
    /// 四指手势的手指往往先后落下，先等一小会儿再判定。
    public var settleTime = 0.025

    public init() {}

    public mutating func feed(_ touches: [Point], time: Double, allowed: () -> Bool) -> Event? {
        let n = touches.count
        let mean = Point(x: touches.map(\.x).reduce(0, +) / Double(max(n, 1)),
                         y: touches.map(\.y).reduce(0, +) / Double(max(n, 1)))
        switch state {
        case .idle:
            if n > 3 { state = .blocked; return nil }
            guard n == 3 else { return nil }
            guard allowed() else { state = .blocked; return nil }
            state = .pending
            start = mean; startTime = time
            return .touched

        case .pending:
            guard n == 3 else {
                state = n == 0 ? .idle : .blocked
                return .declined
            }
            let dx = mean.x - start.x, dy = mean.y - start.y
            let age = time - startTime
            if age > settleTime, abs(dy) > slop, abs(dy) > 1.4 * abs(dx) {
                state = .tracking
                origin = mean.y     // 从识别的那一刻起跟手，避免起步时跳一下
                samples = [(startTime, start.y), (time, mean.y)]
                return .began
            }
            if age > holdTimeout || abs(dx) > slop * 1.6 {
                state = .blocked
                return .declined
            }
            return nil

        case .tracking:
            guard n == 3 else {
                state = n == 0 ? .idle : .blocked
                return .ended(velocity: velocity(at: time))
            }
            samples.append((time, mean.y))
            if samples.count > 40 { samples.removeFirst(20) }
            return .moved(mean.y - origin)

        case .blocked:
            if n == 0 { state = .idle }
            return nil
        }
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
