import Foundation

/// Main-thread trackpad input. Retain only the net motion since the last swipe.
struct ScrollBuffer {
    // Reverse only the vertical axis relative to the original preview. This applies only to
    // local wheel events, never to click-drags or remote input coordinates.
    static func localDelta(x: CGFloat, y: CGFloat, invertedBySystem: Bool) -> CGVector {
        let sign: CGFloat = invertedBySystem ? -1 : 1
        return CGVector(dx: -x * sign, dy: y * sign)
    }

    // Soften bursts accumulated while WDA was busy. Keep fine motion 1:1,
    // preserve direction and never queue a catch-up animation after release.
    static func step(_ d: CGVector, size: CGSize) -> (motion: CGVector, ms: Int) {
        let fraction = max(abs(d.dx) / size.width, abs(d.dy) / size.height)
        let excess = max(0, fraction - 0.10)
        let scale = excess > 0 ? (0.10 + 0.16 * excess / (0.16 + excess)) / fraction : 1
        let ms = 40 + Int(min(1, fraction / 0.25) * 15)
        return (CGVector(dx: d.dx * scale, dy: d.dy * scale), ms)
    }

    private var delta = CGVector.zero
    private var point = CGPoint.zero
    private var lastMotion = -Double.infinity

    mutating func add(_ d: CGVector, at p: CGPoint, now: TimeInterval) {
        if d == .zero { return }
        if now - lastMotion > 0.12 { delta = .zero }
        point = p
        lastMotion = now
        delta.dx += d.dx
        delta.dy += d.dy
    }

    mutating func take(now: TimeInterval, busy: Bool, minimum: CGFloat = 4) -> (CGPoint, CGVector)? {
        if now - lastMotion > 0.12 { delta = .zero }
        guard !busy, hypot(delta.dx, delta.dy) > minimum else { return nil }
        var d = delta
        delta = .zero
        if abs(d.dx) < abs(d.dy) * 0.3 { d.dx = 0 }
        else if abs(d.dy) < abs(d.dx) * 0.3 { d.dy = 0 }
        return (point, d)
    }
}
