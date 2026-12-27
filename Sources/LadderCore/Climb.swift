import Foundation

/// 分组的位置：0 是最上面一格，数值越大越靠下。可以是小数（正在两格之间）。
/// 跟手阶段直接由手指驱动，松手后由弹簧接管，并继承松手时的速度，所以两段之间没有跳变。
public struct Climb {
    public private(set) var position: Double = 0
    public private(set) var velocity: Double = 0
    public private(set) var target: Int = 0
    public private(set) var isTracking = false
    public var count: Int = 0

    /// 镜头后退的程度：停在某一格时为 0，走到两格中间时为 1。
    public var lift: Double {
        let x = min(abs(position - position.rounded()) * 2, 1)
        return x * x * (3 - 2 * x)
    }

    private var anchor: Double = 0
    private var anchorTarget = 0

    /// 弹簧参数：临界阻尼，起步顺着手势的速度，收尾长而柔，不回弹。
    /// 快扫时手指只接触 0.07 秒左右，过渡几乎全靠这段弹簧；太短看起来就像硬切。
    private let response = 0.60
    private let damping = 1.0

    public init() {}

    public var isSettled: Bool {
        !isTracking && abs(position - Double(target)) < 0.0008 && abs(velocity) < 0.02
    }

    public mutating func jump(to index: Int) {
        target = clamp(index)
        position = Double(target)
        velocity = 0
        isTracking = false
    }

    public mutating func climb(to index: Int) {
        isTracking = false
        target = clamp(index)
    }

    public mutating func beginTracking() {
        anchor = position
        anchorTarget = target
        velocity = 0
        isTracking = true
    }

    /// `delta`：本次手势累计移动的格数。
    public mutating func track(delta: Double) {
        guard isTracking else { return }
        position = rubberBand(anchor + delta)
    }

    /// 松手。轻扫至少走一格；动画途中连续轻扫会逐格累加。
    @discardableResult
    public mutating func endTracking(velocity v: Double) -> Int {
        guard isTracking else { return target }
        isTracking = false
        velocity = max(-7, min(7, v))
        let next: Int
        if v > 0.9 {
            next = max(Int(position.rounded(.down)) + 1, anchorTarget + 1)
        } else if v < -0.9 {
            next = min(Int(position.rounded(.up)) - 1, anchorTarget - 1)
        } else {
            next = Int(position.rounded())
        }
        target = clamp(next)
        return target
    }

    /// 推进弹簧动画。用小步长积分，掉帧时也不会发散。
    public mutating func advance(by dt: Double) {
        guard !isTracking else { return }
        let omega = 2 * Double.pi / response
        var left = min(max(dt, 0), 0.05)
        while left > 0 {
            let h = min(left, 1.0 / 480)
            let a = -omega * omega * (position - Double(target)) - 2 * damping * omega * velocity
            velocity += a * h
            position += velocity * h
            left -= h
        }
        if isSettled { position = Double(target); velocity = 0 }
    }

    private func clamp(_ i: Int) -> Int { max(0, min(max(count - 1, 0), i)) }

    private func rubberBand(_ x: Double) -> Double {
        let top = 0.0, bottom = Double(max(count - 1, 0))
        func soft(_ d: Double) -> Double { 0.22 * (1 - 1 / (d * 1.8 + 1)) }
        if x < top { return top - soft(top - x) }
        if x > bottom { return bottom + soft(x - bottom) }
        return x
    }
}
