/// Retry advertising twice without destroying GATT services or an active pairing.
struct HIDRecovery {
    enum Action { case pause, refresh, rediscover, prompt }
    private var attempts = 0

    mutating func next(activeHosts: Int, canIndicate: Bool, partial: Bool) -> Action {
        guard activeHosts == 0 else { return .pause }
        guard attempts < 2 else { return .prompt }
        attempts += 1
        if canIndicate { return .rediscover }
        return partial ? .pause : .refresh
    }
}
