import Foundation

/// 分组的位置：0 是最上面一格，数值越大越靠下。可以是小数（正在两格之间）。
/// 跟手阶段直接由手指驱动，松手后由弹簧接管，并继承松手时的速度，所以两段之间没有跳变。
public struct Climb {
    /// 滑动的手感。
    public enum Style: Sendable {
        /// 一次一格，松手后由弹簧送到位。
        case step
        /// 像滚动一页长页面：松手后带着惯性滑行，可以滑过好几格，快到某一格时才刹住、慢慢停稳。
        case scroll
    }
    public var style = Style.step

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

    /// 松手之后由谁接管。
    private enum Drive { case spring, glide, brake(omega: Double) }
    private var drive = Drive.spring

    // 滚动手感的参数，单位是格和秒。
    private let glideTime = 0.32        // 惯性能滑多远：速度 × 这个时间
    private let cruise = 2.2            // 滑行时速度慢慢趋向这个值，远的格子也不会拖沓
    private let relax = 0.40
    private let drag = 0.26             // 手指拖过一格时的阻力：0 = 完全没有
    private let notch = 0.30            // 滑行经过中间的格子时，速度最多降多少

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
        drive = .spring
    }

    public mutating func climb(to index: Int) {
        isTracking = false
        drive = .spring
        target = clamp(index)
    }

    public mutating func beginTracking() {
        anchor = style == .scroll ? unresisted(position) : position
        anchorTarget = target
        velocity = 0
        isTracking = true
    }

    /// `delta`：本次手势累计移动的格数。
    public mutating func track(delta: Double) {
        guard isTracking else { return }
        position = rubberBand(style == .scroll ? resisted(anchor + delta) : anchor + delta)
    }

    /// 松手。轻扫至少走一格；动画途中连续轻扫会逐格累加。
    @discardableResult
    public mutating func endTracking(velocity v: Double) -> Int {
        guard isTracking else { return target }
        isTracking = false
        if style == .scroll { return release(v) }
        drive = .spring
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
        var left = min(max(dt, 0), 0.05)
        while left > 0 {
            let h = min(left, 1.0 / 480)
            switch drive {
            case .spring: spring(2 * Double.pi / response, h)
            case .brake(let omega): spring(omega, h)
            case .glide: glide(h)
            }
            left -= h
        }
        if isSettled { position = Double(target); velocity = 0 }
    }

    private mutating func spring(_ omega: Double, _ h: Double) {
        let a = -omega * omega * (position - Double(target)) - 2 * damping * omega * velocity
        velocity += a * h
        position += velocity * h
    }

    // MARK: 滚动手感

    /// 松手：按惯性估出会停在哪一格。轻扫至少走一格，用力一扫可以滑过好几格。
    private mutating func release(_ v: Double) -> Int {
        let speed = max(-16, min(16, v))
        // 画面此刻的真实速度：手指速度乘上阻力，松手前后完全一致，不会突然加速。
        velocity = speed * (1 - drag * cos(2 * Double.pi * position))
        // 已经拉过了头尾：只留一点余势，轻轻弹回来。
        if (position < 0 && speed < 0) || (position > Double(count - 1) && speed > 0) { velocity *= 0.15 }
        var next = Int((position + speed * glideTime).rounded())
        if speed > 0.9 { next = max(next, Int(position.rounded(.down)) + 1, anchorTarget + 1) }
        if speed < -0.9 { next = min(next, Int(position.rounded(.up)) - 1, anchorTarget - 1) }
        target = clamp(next)
        drive = .glide
        brakeIfNear()
        return target
    }

    private mutating func glide(_ h: Double) {
        let way = Double(target) > position ? 1.0 : -1.0
        velocity += (way * cruise - velocity) * h / relax
        // 经过中间的格子时稍稍一沉，手上能感觉到“路过了一个 App”。
        let near = abs(position - position.rounded())
        let sink = Int(position.rounded()) != target && near < 0.25 ? notch * pow(cos(near / 0.25 * Double.pi / 2), 2) : 0
        position += velocity * (1 - sink) * h
        brakeIfNear()
    }

    /// 离目标够近就开始刹车。刹车的力度按当时的速度算好，正好停在格子上：不冲过头，也不回弹。
    private mutating func brakeIfNear() {
        let rest = Double(target) - position
        let toward = rest * velocity >= 0 ? abs(velocity) : 0
        let length = max(0.34, min(0.62, toward / 8))
        guard abs(rest) <= length || rest * velocity < 0 else { return }
        drive = .brake(omega: max(6.2, toward / max(abs(rest), 0.05)))
        // 快到两端时速度可能远大于剩下的距离，收一收，免得刹得太硬。
        if case .brake(let o) = drive, o > 16 { drive = .brake(omega: 16); velocity = velocity.sign == .minus ? -16 * abs(rest) : 16 * abs(rest) }
    }

    /// 手指位移 → 画面位移：停靠处稍微“沉”一点，两格中间稍微快一点，整格的总量不变。
    private func resisted(_ x: Double) -> Double { x - drag * sin(2 * Double.pi * x) / (2 * Double.pi) }

    private func unresisted(_ y: Double) -> Double {
        var x = y
        for _ in 0..<12 { x -= (resisted(x) - y) / (1 - drag * cos(2 * Double.pi * x)) }
        return x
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
