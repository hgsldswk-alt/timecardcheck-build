import ActivityKit
import Foundation

struct ShiftAttributes: ActivityAttributes {
    let shiftID: UUID

    struct ContentState: Codable, Hashable {
        let generation: UUID?
        let started: Date
        let zone: String
        let timerStart: Date
        let onBreak: Bool

        init(shift: Shift, ledger: Ledger, at now: Date) {
            generation = ledger.lastPunchToken
            started = shift.start
            zone = shift.zone
            onBreak = shift.onBreak
            let clock = ClockAnchor.now(now)
            if shift.onBreak, let currentBreak = shift.breaks.last {
                let adjustment = ledger.clockAnchor?.wall == ledger.lastPunchAt
                    ? ledger.clockAnchor?.correction(to: clock) : nil
                timerStart = min(now, currentBreak.start.addingTimeInterval(
                    -(shift.clockAdjustment ?? 0) - (adjustment ?? 0)))
            } else {
                timerStart = now.addingTimeInterval(-ledger.liveNet(at: now, clock: clock))
            }
        }
    }
}
