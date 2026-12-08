import Foundation

struct Entitlement: Codable, Equatable {
    static let trialDuration: TimeInterval = 30 * 86_400
    var firstOpen: Date
    var proStartedAt: Date?
    var trialClaimedAt: Date?
    var purchasedPro = false
    var lastSeen: Date

    init(at date: Date) {
        firstOpen = date
        lastSeen = date
        proStartedAt = Launch.freePeriod ? nil : date
    }

    var trialStart: Date {
        let local = proStartedAt ?? firstOpen
        return min(local, trialClaimedAt ?? local)
    }

    var trialEnd: Date { trialStart.addingTimeInterval(Self.trialDuration) }

    func hasPro(at now: Date, free: Bool = Launch.freePeriod) -> Bool {
        free || purchasedPro
    }

    mutating func observe(_ now: Date) {
        lastSeen = max(lastSeen, now)
        if !Launch.freePeriod && proStartedAt == nil {
            proStartedAt = now
        }
    }
}
