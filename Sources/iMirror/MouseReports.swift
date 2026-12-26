import Foundation

/// Preserve button edges even when the radio is busy. Only adjacent moves
/// may replace one another. Times are measured from successful BLE submission.
struct MouseReports {
    enum Event: Equatable {
        case aim([UInt8]), down, move([UInt8]), up, homeDown, switcherDown

        var bytes: [UInt8] {
            switch self {
            case let .aim(p): return p
            case let .move(p): return [1] + p.dropFirst()
            case .down: return [1, 0, 0, 0]
            case .switcherDown: return [2, 0, 0, 0]
            case .homeDown: return [4, 0, 0, 0]
            case .up: return [0, 0, 0, 0]
            }
        }

        var delay: Double {
            switch self {
            case .aim: return 0.035
            case .down, .homeDown, .switcherDown: return 0.030
            case .move, .up: return 0.012
            }
        }
    }
    private(set) var pending: [Event] = []
    private(set) var pressed = false
    private(set) var tracking = false
    private var last: [UInt8] = []

    // AssistiveTouch maps button 3 on this device to Home.
    mutating func home() {
        guard !tracking, pending.count < 12 else { return }
        pending += [.homeDown, .up]
    }

    mutating func appSwitcher() {
        guard !tracking, pending.count < 12 else { return }
        pending += [.switcherDown, .up]
    }

    mutating func begin(_ point: [UInt8]) {
        guard !tracking, pending.count < 12 else { return }
        tracking = true
        last = point
        pending += [.aim(point), .down]
    }

    mutating func move(_ point: [UInt8]) {
        guard tracking, point != last else { return }
        // Retain a short trail for curves, including the first points that
        // arrive while the pointer is positioning and the button is going down.
        if pending.count >= 5, case .move = pending[pending.count - 5] {
            let tail = pending.suffix(5)
            if tail.allSatisfy({ if case .move = $0 { return true }; return false }) {
                pending.remove(at: pending.count - 2)
            }
        }
        pending.append(.move(point))
        last = point
    }

    mutating func finish() {
        guard tracking else { return }
        tracking = false
        pending.append(.up)
    }

    mutating func sent() {
        switch pending.removeFirst() {
        case .down, .homeDown, .switcherDown: pressed = true
        case .up: pressed = false
        default: break
        }
    }

    mutating func cancel() {
        tracking = false
        pending = pressed ? [.up] : []
    }
}
