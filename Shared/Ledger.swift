import Foundation
import Darwin

enum LedgerError: Error {
    case unavailable, stale, date, overlap, input, locked, storage
    var message: String {
        switch self {
        case .unavailable: L.t("Local storage is unavailable.")
        case .stale: L.t("The shift changed. Check its state and try again.")
        case .date: L.t("Check the start, end and break times.")
        case .overlap: L.t("These times overlap another shift or break.")
        case .input: L.t("Check the values you entered.")
        case .locked: L.t("This action requires Pro.")
        case .storage: L.t("Could not save. Try again.")
        }
    }
}

struct Rate: Codable, Hashable {
    var amount: Decimal
    var currency: String
    var effective: Date

    var valid: Bool {
        amount >= 0 && amount <= 100_000 && Currency.codes.contains(currency)
    }
}

enum Currency {
    static let codes = Set(Locale.commonISOCurrencyCodes)
}

enum PeriodLength: Int, Codable, CaseIterable, Identifiable {
    case week = 7, fortnight = 14
    var id: Int { rawValue }
    var label: String { L.t(self == .week ? "Weekly" : "Every two weeks") }
}

struct Job: Codable, Identifiable, Equatable {
    var id = UUID()
    var alias: String?
    var rates: [Rate] = []
    var period: PeriodLength = .week
    var anchor: Date?
    var zone = TimeZone.current.identifier
    var suggestedBreak = 0
    var rounding: RoundingRule?
    var overtime: OvertimeRule?

    var name: String { alias ?? L.t("Main job") }
    var timeZone: TimeZone { TimeZone(identifier: zone) ?? .gmt }

    func rate(at date: Date) -> Rate? {
        rates.sorted { $0.effective > $1.effective }.first { $0.effective <= date }
    }
}

struct BreakInterval: Codable, Equatable, Identifiable {
    var id = UUID()
    var start: Date
    var end: Date?
    var paid = false
}

struct Revision: Codable, Equatable, Identifiable {
    var id = UUID()
    var madeAt: Date
    var previousStart: Date
    var previousEnd: Date?
    var previousBreaks: [BreakInterval]
    var previousDay: Date?
    var reason: String?
}

struct ClockAnchor: Codable, Equatable {
    var wall: Date
    var monotonic: TimeInterval
    var boot: String?

    private static let session = bootSession() ?? UUID().uuidString

    static func now(_ wall: Date) -> ClockAnchor {
        ClockAnchor(wall: wall, monotonic: Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9, boot: session)
    }

    static func bootSession() -> String? {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    func elapsed(to later: ClockAnchor) -> TimeInterval? {
        guard let boot, !boot.isEmpty, later.boot == boot, later.monotonic >= monotonic else { return nil }
        return later.monotonic - monotonic
    }

    func correction(to later: ClockAnchor) -> TimeInterval? {
        guard let elapsed = elapsed(to: later) else { return nil }
        let correction = elapsed - later.wall.timeIntervalSince(wall)
        return abs(correction) > 120 ? correction : nil
    }

    func disagrees(with later: ClockAnchor) -> Bool { correction(to: later) != nil }
}

struct Attachment: Codable, Equatable, Identifiable {
    var id = UUID()
}

struct Recovery: Codable, Equatable {
    var confirmedAt: Date
    var minutes: Int
    var amount: Decimal
    var currency: String
}

struct Shift: Codable, Identifiable, Equatable {
    static let noteLimit = 500

    var id = UUID()
    var jobID: UUID
    var start: Date
    var end: Date?
    var zone: String
    var breaks: [BreakInterval] = []
    var originalStart: Date
    var originalEnd: Date?
    var manual: Bool
    var assignedDay: Date?
    var rate: Rate?
    var overtime: OvertimeRule?
    var revisions: [Revision] = []
    var attachments: [Attachment] = []
    var recovery: Recovery?
    var suspicious: Bool?
    var clockAdjustment: TimeInterval?
    private(set) var note: String?

    init(job: Job, start: Date, end: Date? = nil, zone: TimeZone, manual: Bool = false) {
        jobID = job.id
        self.start = start
        self.end = end
        self.zone = zone.identifier
        originalStart = start
        originalEnd = end
        rate = job.rate(at: start)
        overtime = job.overtime
        self.manual = manual
    }

    var timeZone: TimeZone { TimeZone(identifier: zone) ?? .gmt }
    var day: Date { assignedDay ?? start }
    var onBreak: Bool { breaks.last.map { $0.end == nil } ?? false }
    var net: TimeInterval { end.map { net(at: $0) } ?? 0 }

    mutating func setNote(_ text: String) {
        note = text.isEmpty ? nil : String(text.prefix(Self.noteLimit))
    }

    private func through(_ time: Date) -> Date {
        if let end { return min(time, end) }
        return time.addingTimeInterval(clockAdjustment ?? 0)
    }

    func unpaid(at time: Date) -> TimeInterval {
        let time = through(time)
        return breaks.filter { !$0.paid }.reduce(0) { total, interval in
            total + max(0, min(interval.end ?? time, time).timeIntervalSince(interval.start))
        }
    }

    func net(at time: Date) -> TimeInterval {
        max(0, through(time).timeIntervalSince(start) - unpaid(at: time))
    }

    func validate(against shifts: [Shift]) throws {
        let limit = end ?? .distantFuture
        guard TimeZone(identifier: zone) != nil, limit >= start,
              end.map({ $0.timeIntervalSince(start) <= 7 * 86_400 }) ?? true else { throw LedgerError.date }

        var cursor = start
        for interval in breaks {
            guard interval.start >= cursor, interval.start <= limit,
                  interval.end.map({ $0 >= interval.start && $0 <= limit }) ?? (end == nil)
            else { throw LedgerError.date }
            cursor = interval.end ?? .distantFuture
        }
        guard !shifts.contains(where: { $0.id != id && $0.start < limit && ($0.end ?? .distantFuture) > start })
        else { throw LedgerError.overlap }
    }
}

struct PayPeriod: Codable, Equatable {
    var start: Date
    var end: Date
    var zone: String

    init(start: Date, end: Date, zone: TimeZone) {
        let calendar = Self.calendar(zone)
        self.start = calendar.startOfDay(for: start)
        self.end = calendar.startOfDay(for: end)
        self.zone = zone.identifier
    }

    static func calendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = zone
        return calendar
    }

    static func current(_ date: Date, job: Job, zone: TimeZone? = nil) -> PayPeriod {
        let zone = zone ?? job.timeZone
        let cal = calendar(zone)
        let monday = cal.date(from: DateComponents(year: 2001, month: 1, day: 1))!
        let anchor = job.anchor.map { cal.startOfDay(for: $0) } ?? monday
        let offset = cal.dateComponents([.day], from: anchor, to: cal.startOfDay(for: date)).day ?? 0
        let length = job.period.rawValue
        let start = cal.date(byAdding: .day, value: offset - ((offset % length + length) % length), to: anchor)!
        return PayPeriod(start: start, end: cal.date(byAdding: .day, value: length, to: start)!, zone: zone)
    }

    var zoneValue: TimeZone { TimeZone(identifier: zone) ?? .gmt }
    var lastDay: Date { Self.calendar(zoneValue).date(byAdding: .day, value: -1, to: end) ?? end }

    var label: String {
        "\(Format.day(start, zoneValue)) – \(Format.day(lastDay, zoneValue, year: true))"
    }

    var key: String { "\(start.timeIntervalSince1970)/\(end.timeIntervalSince1970)/\(zone)" }

    static func dayKey(_ date: Date, zone: TimeZone) -> String {
        let parts = calendar(zone).dateComponents([.year, .month, .day], from: date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }

    static func accountingDay(for shift: Shift, zone: TimeZone) -> Date {
        if let assigned = shift.assignedDay { return calendar(zone).startOfDay(for: assigned) }
        let components = calendar(shift.timeZone).dateComponents([.year, .month, .day], from: shift.start)
        return calendar(zone).date(from: components) ?? shift.start
    }
}

struct EmployerEntry: Codable, Equatable {
    var seconds: TimeInterval
    var start: Date?
    var end: Date?
    var breakMinutes: Int?

    static func detailed(start: Date, end: Date, breakMinutes: Int) throws -> Self {
        let gross = end.timeIntervalSince(start)
        guard gross >= 0, gross <= 7 * 86_400, breakMinutes >= 0, Double(breakMinutes) * 60 <= gross
        else { throw LedgerError.date }
        return Self(seconds: gross - Double(breakMinutes) * 60, start: start, end: end, breakMinutes: breakMinutes)
    }
}

enum EntryMode: String, Codable {
    case shift, total
}

struct PeriodEntries: Codable, Equatable {
    var shifts: [String: EmployerEntry] = [:]
    var days: [String: EmployerEntry] = [:]
    var archivedDayShifts: [String: [String: EmployerEntry]]?
    var total: EmployerEntry?
    var mode: EntryMode = .total

    mutating func setShift(_ id: UUID, day: String, entry: EmployerEntry?) {
        if entry != nil {
            days.removeValue(forKey: day)
            archivedDayShifts?[day] = nil
        }
        shifts[id.uuidString] = entry
    }

    mutating func setDay(_ day: String, shifts ids: [UUID], entry: EmployerEntry?) {
        let valid = Set(ids.map { $0.uuidString })
        if entry != nil {
            let backup = shifts.filter { valid.contains($0.key) }
            if !backup.isEmpty {
                if archivedDayShifts == nil { archivedDayShifts = [:] }
                archivedDayShifts?[day] = backup
            }
            for id in valid { shifts.removeValue(forKey: id) }
        } else if let saved = archivedDayShifts?[day] {
            for (id, value) in saved where valid.contains(id) && shifts[id] == nil {
                shifts[id] = value
            }
            archivedDayShifts?[day] = nil
        }
        days[day] = entry
    }
}

enum Punch: String, Codable {
    case clockIn, clockOut, startBreak, endBreak
}

struct PunchUndo: Codable {
    var previous: Shift?
    var resultingID: UUID
    var deadline: Date
    var action: Punch
    var previousClock: ClockAnchor?
    var previousPunchAt: Date?
}

struct Ledger: Codable {
    var jobs: [Job] = [Job()]
    var selectedJob: UUID?
    var shifts: [Shift] = []
    var entries: [String: PeriodEntries] = [:]
    var recentlyCompared: Set<String> = []
    var useDays: Set<String> = []
    var reviewVersion: String?
    var lastReview: Date?
    var undo: PunchUndo?
    var lastPunchToken: UUID?
    var undoneRequest: UUID?
    var lastPunchAt: Date?
    var clockAnchor: ClockAnchor?
    var entitlement: Entitlement

    init(at date: Date = Date()) { entitlement = Entitlement(at: date) }

    var job: Job { jobs.first { $0.id == selectedJob } ?? jobs[0] }
    var active: Shift? { shifts.first { $0.end == nil } }
    func clockJob(at time: Date) -> Job { entitlement.hasPro(at: time) ? job : jobs[0] }
    func job(_ id: UUID) -> Job? { jobs.first { $0.id == id } }

    func completed(_ period: PayPeriod, jobID: UUID) -> [Shift] {
        shifts.filter {
            let date = PayPeriod.accountingDay(for: $0, zone: period.zoneValue)
            return $0.jobID == jobID && $0.end != nil && date >= period.start && date < period.end
        }.sorted { $0.start < $1.start }
    }

    func entryKey(_ period: PayPeriod, jobID: UUID) -> String { "\(jobID)/\(period.key)" }

    func liveNet(at now: Date, clock: ClockAnchor? = nil) -> TimeInterval {
        guard let shift = active else { return 0 }
        guard let clock, clockAnchor?.wall == lastPunchAt, let delta = clockAnchor?.correction(to: clock)
        else { return shift.net(at: now) }
        return shift.net(at: now.addingTimeInterval(delta))
    }

    mutating func widgetPunch(_ action: Punch, at now: Date, expected: UUID?, generation: UUID?,
                              clock: ClockAnchor? = nil) throws {
        guard generation == lastPunchToken else { throw LedgerError.stale }
        try punch(action, at: now, token: UUID(), expected: expected, jobID: nil, paid: false, clock: clock)
    }

    mutating func punch(_ action: Punch, at now: Date, token: UUID, expected: UUID?, jobID: UUID?, paid: Bool,
                        clock: ClockAnchor? = nil) throws {
        if token == lastPunchToken || token == undoneRequest { return }
        let previous = active
        guard previous?.id == expected else { throw LedgerError.stale }
        let prior = previous != nil && clockAnchor?.wall == lastPunchAt ? clockAnchor : nil
        let elapsed = clock.flatMap { prior?.elapsed(to: $0) }
        let correction = clock.flatMap { prior?.correction(to: $0) }
        if previous != nil, let lastPunchAt {
            guard now >= lastPunchAt || correction != nil else { throw LedgerError.date }
            if action == .clockOut, undo?.action == .clockIn,
               (elapsed ?? now.timeIntervalSince(lastPunchAt)) < 0.6 {
                throw LedgerError.stale
            }
        }
        var shift: Shift
        switch action {
        case .clockIn:
            guard previous == nil else { throw LedgerError.stale }
            guard let selected = job(jobID ?? clockJob(at: now).id) else { throw LedgerError.stale }
            guard selected.id == jobs[0].id || entitlement.hasPro(at: now) else { throw LedgerError.locked }
            shift = Shift(job: selected, start: now, zone: .current)
        case .clockOut, .startBreak, .endBreak:
            guard var current = previous else { throw LedgerError.stale }
            if let correction {
                current.suspicious = true
                current.clockAdjustment = (current.clockAdjustment ?? 0) + correction
            }
            let effective = now.addingTimeInterval(current.clockAdjustment ?? 0)
            guard effective >= current.start,
                  effective >= (current.breaks.last.map { $0.end ?? $0.start } ?? current.start)
            else { throw LedgerError.date }
            switch action {
            case .clockOut:
                current.end = effective
                current.originalEnd = now
                if current.onBreak { current.breaks[current.breaks.count - 1].end = effective }
            case .startBreak:
                guard !current.onBreak else { throw LedgerError.stale }
                current.breaks.append(BreakInterval(start: effective, paid: paid))
            case .endBreak:
                guard current.onBreak else { throw LedgerError.stale }
                current.breaks[current.breaks.count - 1].end = effective
            case .clockIn: break
            }
            shift = current
        }
        try shift.validate(against: shifts)
        put(shift)
        undo = PunchUndo(previous: previous, resultingID: shift.id, deadline: now.addingTimeInterval(Self.undoInterval), action: action,
                         previousClock: clockAnchor, previousPunchAt: lastPunchAt)
        clockAnchor = clock
        lastPunchToken = token
        lastPunchAt = now
        if let end = shift.end { useDays.insert(PayPeriod.dayKey(end, zone: shift.timeZone)) }
    }

    mutating func put(_ shift: Shift) {
        if let index = shifts.firstIndex(where: { $0.id == shift.id }) {
            let old = shifts[index]
            shifts[index] = shift
            if old.end != nil, shift.end != nil, old.start != shift.start || old.assignedDay != shift.assignedDay {
                moveEmployerEntry(from: old, to: shift)
            }
        } else {
            shifts.append(shift)
        }
    }

    private mutating func moveEmployerEntry(from old: Shift, to shift: Shift) {
        guard old.jobID == shift.jobID, let job = job(shift.jobID) else { return }
        let oldDay = PayPeriod.accountingDay(for: old, zone: job.timeZone)
        let newDay = PayPeriod.accountingDay(for: shift, zone: job.timeZone)
        let source = entryKey(.current(oldDay, job: job), jobID: job.id)
        let target = entryKey(.current(newDay, job: job), jobID: job.id)
        let id = shift.id.uuidString
        guard source != target, let existing = entries[source], let entry = existing.shifts[id],
              entries[target]?.shifts[id] == nil else { return }
        let day = PayPeriod.dayKey(newDay, zone: job.timeZone)
        guard entries[target]?.days[day] == nil else { return }
        var destination = entries[target] ?? PeriodEntries(mode: existing.mode)
        destination.shifts[id] = entry
        entries[target] = destination
        entries[source]?.shifts[id] = nil
        recentlyCompared.remove(source)
        recentlyCompared.remove(target)
    }

    private func canRemoveNewShift(_ id: UUID) -> Bool {
        guard let shift = active, shift.id == id else { return false }
        return (shift.note ?? "").isEmpty && shift.attachments.isEmpty && shift.breaks.isEmpty
    }

    mutating func protectEditedShift() {
        if let undo, undo.action == .clockIn, !canRemoveNewShift(undo.resultingID) {
            self.undo = nil
        }
    }

    static let undoInterval: TimeInterval = 10

    mutating func undoPunch(_ id: UUID, generation: UUID?, at now: Date) throws {
        guard generation == lastPunchToken else { throw LedgerError.stale }
        guard let undo, undo.resultingID == id, undo.deadline >= now, now >= undo.deadline.addingTimeInterval(-Self.undoInterval)
        else { throw LedgerError.stale }
        if undo.action == .clockOut, let shift = shifts.first(where: { $0.id == id }), let end = shift.end {
            let key = PayPeriod.dayKey(end, zone: shift.timeZone)
            let other = shifts.contains { item in
                item.id != id && !item.manual && item.end.map { PayPeriod.dayKey($0, zone: item.timeZone) == key } == true
            }
            if !other { useDays.remove(key) }
        }
        if var previous = undo.previous {
            if let current = shifts.first(where: { $0.id == id }) {
                previous.setNote(current.note ?? "")
                previous.attachments = current.attachments
                previous.recovery = current.recovery
            }
            try previous.validate(against: shifts)
            put(previous)
        } else {
            guard undo.action == .clockIn, canRemoveNewShift(id) else { throw LedgerError.stale }
            shifts.removeAll { $0.id == id }
        }
        clockAnchor = undo.previousClock
        lastPunchAt = undo.previousPunchAt
        undoneRequest = lastPunchToken
        lastPunchToken = UUID()
        self.undo = nil
    }

    func streak(ending now: Date, zone: TimeZone = .current) -> Int {
        let cal = PayPeriod.calendar(zone)
        let weeks = Set(shifts.filter { $0.end != nil }.compactMap {
            cal.dateInterval(of: .weekOfYear, for: PayPeriod.accountingDay(for: $0, zone: zone))?.start
        })
        guard var cursor = cal.dateInterval(of: .weekOfYear, for: now)?.start else { return 0 }
        if !weeks.contains(cursor) { cursor = cal.date(byAdding: .day, value: -7, to: cursor) ?? cursor }
        var count = 0
        while weeks.contains(cursor) {
            count += 1
            guard let previous = cal.date(byAdding: .day, value: -7, to: cursor) else { break }
            cursor = previous
        }
        return count
    }
}
