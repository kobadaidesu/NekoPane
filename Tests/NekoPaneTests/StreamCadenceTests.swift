import Testing
@testable import NekoPaneKit

@Test func newAnswerAndSparseUpdatesNeedNoDelay() {
    let start = ContinuousClock.now
    var cadence = StreamCadence()
    #expect(cadence.deadline(now: start, hz: 60) == nil)
    cadence.record(at: start)
    #expect(cadence.deadline(now: start + .milliseconds(34), hz: 60) == nil)
    #expect(cadence.deadline(now: start + .seconds(1), hz: 30) == nil)
}

@Test func oneBurstSharesADeadlineFromThePreviousUpdate() {
    let start = ContinuousClock.now
    var cadence = StreamCadence()
    cadence.record(at: start)
    for ms in 1...33 {
        #expect(cadence.deadline(now: start + .milliseconds(ms), hz: 60) == start + .nanoseconds(33_333_333))
    }
    #expect(cadence.deadline(now: start + .milliseconds(17), hz: 120) == nil)
    #expect(cadence.deadline(now: start + .milliseconds(4), hz: 90) == start + .nanoseconds(22_222_222))
    #expect(cadence.deadline(now: start + .milliseconds(4), hz: 120) == start + .nanoseconds(16_666_666))
    #expect(cadence.deadline(now: start + .milliseconds(4), hz: 240) == start + .nanoseconds(16_666_666))
    #expect(cadence.deadline(now: start + .milliseconds(4), hz: 0) == start + .nanoseconds(33_333_333))
    cadence.record(at: start + .milliseconds(80))
    #expect(cadence.deadline(now: start + .milliseconds(81), hz: 60) == start + .nanoseconds(113_333_333))
}
