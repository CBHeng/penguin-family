import Foundation

/// 被拎著時跟著手指擺的鐘擺（ADR 0014）：模擬每個節拍走一步，不分物種，數字是被拎著的動作的 `hold.swing`。
///
/// 捏的地方在畫面上橫向加速時，身體往反方向落後（角度變大），再自己擺回來、慢慢停下來；最多擺 `maxDegrees` 度。
/// 位置每個節拍才更新一次，所以速度、加速度先平滑再用；擺動切成固定的小步算，節拍長短不同時結果也差不多。
/// 算式和私有素材 repo 的原型（`pickup-prototype.html` 的 `Pendulum`）相同。
nonisolated struct HeldSwing: Equatable, Sendable {
    /// 速度、加速度平滑的時間常數（秒）。
    static let smoothing = 0.03
    /// 擺動每一小步最長幾秒。
    static let substep = 0.004

    /// 角度（弧度；畫面上順時針為正，也就是重心往左）。
    private(set) var theta = 0.0
    /// 角速度（弧度／秒）。
    private(set) var omega = 0.0
    /// 上一步捏的地方在畫面上的橫向位置（單位）；還沒走過是 nil。
    private var lastX: Double?
    /// 平滑過的橫向速度（單位／秒）與加速度（單位／秒²）。
    private var velocity = 0.0
    private var acceleration = 0.0

    init() {}

    /// 現在的角度（度）。
    var degrees: Double { theta * 180 / .pi }

    /// 走 `dt` 秒：`x` 是這一刻捏的地方在畫面上的橫向位置（單位）。
    mutating func step(x: Double, dt: Double, spec: CharacterMotions.Hold.Swing) {
        guard dt > 0 else { return }
        if let lastX {
            let k = 1 - exp(-dt / Self.smoothing)
            let v = velocity + ((x - lastX) / dt - velocity) * k
            acceleration += ((v - velocity) / dt - acceleration) * k
            velocity = v
        }
        lastX = x
        let w0 = 2 * Double.pi * spec.hz, limit = spec.maxDegrees * .pi / 180
        let n = Int((dt / Self.substep).rounded(.up)), h = dt / Double(n)
        for _ in 0..<n {
            let alpha = -w0 * w0 * sin(theta) + spec.gain * acceleration / spec.length * cos(theta) - spec.damping * omega
            omega += alpha * h
            theta += omega * h
            if abs(theta) > limit {
                theta = theta < 0 ? -limit : limit
                if omega * theta > 0 { omega = 0 }
            }
        }
    }

    /// 照現在的擺動能量，擺到最高時是幾度。
    func amplitude(_ spec: CharacterMotions.Hold.Swing) -> Double {
        let w0 = 2 * Double.pi * spec.hz
        let energy = 0.5 * omega * omega + w0 * w0 * (1 - cos(theta))
        return acos(max(-1, 1 - energy / (w0 * w0))) * 180 / .pi
    }

    /// 身體重心正往畫面哪邊動（右 1、左 -1）：甩出去的方向。幾乎沒在動時，往擺回來的那邊。
    func direction(_ spec: CharacterMotions.Hold.Swing) -> Double {
        let vx = velocity - spec.length * omega * cos(theta)
        if abs(vx) > 1 { return vx > 0 ? 1 : -1 }
        return theta > 0 ? -1 : 1
    }
}
