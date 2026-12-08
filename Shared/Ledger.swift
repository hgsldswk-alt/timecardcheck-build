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

    static func now(_ wall: Date) -> ClockAnchor {
        ClockAnchor(wall: wall, monotonic: Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9, boot: bootSession())
    }

    static func bootSession() -> String? {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    func disagrees(with later: ClockAnchor) -> Bool {
        if let boot, let other = later.boot, boot != other { return false }
        guard later.monotonic >= monotonic else { return false }
        return abs(later.wall.timeIntervalSince(wall) - (later.monotonic - monotonic)) > 120
    }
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

    func unpaid(at time: Date) -> TimeInterval {
        breaks.filter { !$0.paid }.reduce(0) { total, interval in
            total + max(0, min(interval.end ?? time, time).timeIntervalSince(interval.start))
        }
    }

    func net(at time: Date) -> TimeInterval {
        max(0, time.timeIntervalSince(start) - unpaid(at: time))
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
        let week = cal.dateInterval(of: .weekOfYear, for: date)!.start
        let anchor = job.anchor.map { cal.startOfDay(for: $0) } ?? week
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
    var total: EmployerEntry?
    var mode: EntryMode = .total

    mutating func setShift(_ id: UUID, day: String, entry: EmployerEntry?) {
        if entry != nil { days.removeValue(forKey: day) }
        shifts[id.uuidString] = entry
    }

    mutating func setDay(_ day: String, shifts ids: [UUID], entry: EmployerEntry?) {
        if entry != nil {
            for id in ids { shifts.removeValue(forKey: id.uuidString) }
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

    mutating func punch(_ action: Punch, at now: Date, token: UUID, expected: UUID?, jobID: UUID?, paid: Bool,
                        clock: ClockAnchor? = nil) throws {
        if token == lastPunchToken { return }
        if let lastPunchAt {
            guard now >= lastPunchAt else { throw LedgerError.date }
            if action == .clockOut, undo?.action == .clockIn, now.timeIntervalSince(lastPunchAt) < 0.6 {
                throw LedgerError.stale
            }
        }
        let previous = active
        guard previous?.id == expected else { throw LedgerError.stale }
        var shift: Shift
        switch action {
        case .clockIn:
            guard previous == nil else { throw LedgerError.stale }
            guard let selected = job(jobID ?? clockJob(at: now).id) else { throw LedgerError.stale }
            guard selected.id == jobs[0].id || entitlement.hasPro(at: now) else { throw LedgerError.locked }
            shift = Shift(job: selected, start: now, zone: .current)
        case .clockOut, .startBreak, .endBreak:
            guard var current = previous, now >= current.start,
                  now >= (current.breaks.last.map { $0.end ?? $0.start } ?? current.start)
            else { throw LedgerError.date }
            switch action {
            case .clockOut:
                current.end = now
                current.originalEnd = now
                if current.onBreak { current.breaks[current.breaks.count - 1].end = now }
            case .startBreak:
                guard !current.onBreak else { throw LedgerError.stale }
                current.breaks.append(BreakInterval(start: now, paid: paid))
            case .endBreak:
                guard current.onBreak else { throw LedgerError.stale }
                current.breaks[current.breaks.count - 1].end = now
            case .clockIn: break
            }
            shift = current
        }
        try shift.validate(against: shifts)
        if let clock {
            if clockAnchor?.disagrees(with: clock) == true { shift.suspicious = true }
            clockAnchor = clock
        }
        put(shift)
        undo = PunchUndo(previous: previous, resultingID: shift.id, deadline: now.addingTimeInterval(12), action: action)
        lastPunchToken = token
        lastPunchAt = now
        if action == .clockOut { useDays.insert(PayPeriod.dayKey(now, zone: shift.timeZone)) }
    }

    mutating func put(_ shift: Shift) {
        if let index = shifts.firstIndex(where: { $0.id == shift.id }) {
            shifts[index] = shift
        } else {
            shifts.append(shift)
        }
    }

    mutating func undoPunch(_ id: UUID, at now: Date) throws {
        guard let undo, undo.resultingID == id, undo.deadline >= now, now >= undo.deadline.addingTimeInterval(-12)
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
            }
            try previous.validate(against: shifts)
            put(previous)
        } else {
            shifts.removeAll { $0.id == id }
        }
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
