struct StreamCadence {
    private var lastUpdate: ContinuousClock.Instant?

    mutating func record(at now: ContinuousClock.Instant = .now) {
        lastUpdate = now
    }

    func deadline(now: ContinuousClock.Instant, hz: Int) -> ContinuousClock.Instant? {
        guard let lastUpdate else { return nil }
        let interval = Duration.nanoseconds(1_000_000_000 / min(60, max(30, hz / 2)))
        let next = lastUpdate + interval
        return next > now ? next : nil
    }
}
