import Foundation

struct WheelTicks {
    private var remainder: CGFloat = 0
    private var last = -Double.infinity

    mutating func consume(_ delta: CGFloat, precise: Bool, began: Bool, now: Double) -> Int8 {
        if began || now - last > 0.12 || remainder * delta < 0 { remainder = 0 }
        last = now
        remainder += precise ? delta / 9 : delta
        let whole = remainder.rounded(.towardZero)
        remainder -= whole
        return Int8(max(-4, min(4, whole)))
    }

    static func position(_ p: CGPoint, size: CGSize) -> [UInt8] {
        func axis(_ n: CGFloat) -> [UInt8] {
            let v = UInt16((max(0, min(1, n)) * 32767).rounded())
            return [UInt8(truncatingIfNeeded: v), UInt8(v >> 8)]
        }
        return [0] + axis(p.x / size.width) + axis(p.y / size.height)
    }
}

/// Budget in preview heights. Discard excess motion rather than replaying it later.
struct WiredWheel {
    private var available: CGFloat = 0.08
    private var previous: Double?

    mutating func step(_ distance: CGFloat, height: CGFloat, now: Double) -> CGFloat {
        guard height > 0 else { return 0 }
        let elapsed = max(0, now - (previous ?? now))
        previous = now
        available = min(0.08, available + elapsed * 1.25)
        let amount = min(abs(distance), available * height)
        available = max(0, available - amount / height)
        return distance < 0 ? -amount : amount
    }
}

/// A finite smoothing window. Overlapping ticks share the same five samples,
/// so fast input cannot build an unbounded queue or extend the coast.
struct WheelMotion {
    static let interval = 1.0 / 60
    private static let weights: [CGFloat] = [16, 30, 30, 17, 7]
    private var samples = Array(repeating: CGFloat.zero, count: weights.count)
    private var cursor = 0
    private var remaining = 0
    private var direction: CGFloat = 0

    mutating func add(_ distance: CGFloat) {
        guard distance != 0 else { return }
        if direction * distance < 0 { self = WheelMotion() }
        direction = distance
        for (offset, weight) in Self.weights.enumerated() {
            samples[(cursor + offset) % samples.count] += distance * weight / 100
        }
        remaining = samples.count
    }

    mutating func next() -> CGFloat? {
        guard remaining > 0 else { return nil }
        let step = samples[cursor]
        samples[cursor] = 0
        cursor = (cursor + 1) % samples.count
        remaining -= 1
        return step
    }
}
