import Foundation

enum Format {
    static func time(_ date: Date, _ zone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = zone
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    static func day(_ date: Date, _ zone: TimeZone = .current, weekday: Bool = false, year: Bool = false) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = zone
        formatter.setLocalizedDateFormatFromTemplate(weekday ? "EEE MMM d" : year ? "y MMM d" : "MMM d")
        return formatter.string(from: date)
    }

    static func duration(_ seconds: TimeInterval, signed: Bool = false, padded: Bool = false) -> String {
        let minutes = Int(abs(seconds) / 60)
        let showSeconds = abs(seconds) > 0 && minutes == 0 && signed
        let remainder = showSeconds ? String(format: ":%02d", Int(abs(seconds))) : ""
        let sign = seconds < 0 ? "−" : signed && seconds > 0 ? "+" : ""
        let hours = padded ? String(format: "%02d", minutes / 60) : String(minutes / 60)
        return sign + hours + String(format: ":%02d", minutes % 60) + remainder
    }

    static func money(_ amount: Decimal, _ currency: String) -> String {
        amount.formatted(.currency(code: currency).precision(.fractionLength(2)))
    }

    static func decimal(_ input: String) -> Decimal? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = value.replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
        guard normalized.range(of: #"^[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil
        else { return nil }
        return Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX"))
    }

    static func employerSeconds(_ input: String) throws -> TimeInterval? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return nil }
        let maximumHours = 24 * 366
        if value.contains(":") {
            let parts = value.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
                  let hours = Int(parts[0]), (0...maximumHours).contains(hours),
                  let minutes = Int(parts[1]), (0..<60).contains(minutes),
                  hours < maximumHours || minutes == 0 else { throw LedgerError.input }
            return Double(hours * 3600 + minutes * 60)
        }
        guard let hours = decimal(value), hours <= Decimal(maximumHours) else { throw LedgerError.input }
        return NSDecimalNumber(decimal: hours * 3600).doubleValue
    }

    static func cents(_ amount: Decimal) -> Decimal {
        var value = amount
        var result = Decimal()
        NSDecimalRound(&result, &value, 2, .plain)
        return result
    }
}

enum RoundDirection: String, Codable, CaseIterable, Identifiable {
    case up, down, nearest
    var id: Self { self }
    var label: String {
        switch self {
        case .up: L.t("Round up")
        case .down: L.t("Round down")
        case .nearest: L.t("Nearest")
        }
    }
}

struct RoundingRule: Codable, Equatable {
    var interval = 15
    var start: RoundDirection = .up
    var end: RoundDirection = .down
    var valid: Bool { [5, 10, 15].contains(interval) }

    func round(_ date: Date, direction: RoundDirection, zone: TimeZone) -> Date {
        guard valid else { return date }
        let midnight = PayPeriod.calendar(zone).startOfDay(for: date)
        let step = Double(interval * 60)
        let ticks = date.timeIntervalSince(midnight) / step
        let rounded: Double
        switch direction {
        case .up: rounded = ceil(ticks)
        case .down: rounded = floor(ticks)
        case .nearest: rounded = floor(ticks + 0.5)
        }
        return midnight.addingTimeInterval(rounded * step)
    }

    func preview(_ shift: Shift, deduction: TimeInterval? = nil) -> (start: Date, end: Date, net: TimeInterval)? {
        guard let actualEnd = shift.end else { return nil }
        let roundedStart = round(shift.start, direction: start, zone: shift.timeZone)
        let roundedEnd = round(actualEnd, direction: end, zone: shift.timeZone)
        let unpaid = deduction ?? shift.unpaid(at: actualEnd)
        return (roundedStart, roundedEnd, max(0, roundedEnd.timeIntervalSince(roundedStart) - unpaid))
    }
}

struct OvertimeRule: Codable, Equatable {
    var dailyHours = 8
    var weeklyHours = 40
    var multiplier: Decimal = 1.5

    var valid: Bool {
        (0...24).contains(dailyHours) && (0...168).contains(weeklyHours) && multiplier >= 1 && multiplier <= 10
    }

    func pay(seconds: TimeInterval, dailyBefore: TimeInterval, weeklyBefore: TimeInterval, rate: Decimal) -> Decimal {
        let dailyRemaining = dailyHours > 0 ? max(0, Double(dailyHours * 3600) - dailyBefore) : seconds
        let weeklyRemaining = weeklyHours > 0 ? max(0, Double(weeklyHours * 3600) - weeklyBefore) : seconds
        let regular = min(seconds, dailyRemaining, weeklyRemaining)
        return (Decimal(regular) + Decimal(seconds - regular) * multiplier) * rate / 3600
    }
}

struct ComparisonRow: Identifiable {
    var id: String
    var shifts: [Shift]
    var employer: EmployerEntry?
    var personal: TimeInterval { shifts.reduce(0) { $0 + $1.net } }
    var delta: TimeInterval? { employer.map { $0.seconds - personal } }
}

struct Comparison {
    let rows: [ComparisonRow]
    let totalShifts: Int
    let mode: EntryMode

    init(shifts: [Shift], entries: PeriodEntries, period: PayPeriod) {
        totalShifts = shifts.count
        mode = entries.mode
        if mode == .total {
            rows = [ComparisonRow(id: "total", shifts: shifts, employer: entries.total)]
            return
        }
        let groups = Dictionary(grouping: shifts) {
            PayPeriod.dayKey(PayPeriod.accountingDay(for: $0, zone: period.zoneValue), zone: period.zoneValue)
        }
        rows = groups.values.sorted { $0[0].start < $1[0].start }.flatMap { group -> [ComparisonRow] in
            let day = PayPeriod.dayKey(PayPeriod.accountingDay(for: group[0], zone: period.zoneValue), zone: period.zoneValue)
            if let total = entries.days[day] {
                return [ComparisonRow(id: day, shifts: group, employer: total)]
            }
            return group.map { ComparisonRow(id: $0.id.uuidString, shifts: [$0], employer: entries.shifts[$0.id.uuidString]) }
        }
    }

    var compared: [ComparisonRow] { rows.filter { $0.employer != nil } }
    var coverage: Int { compared.reduce(0) { $0 + $1.shifts.count } }
    var personal: TimeInterval { compared.reduce(0) { $0 + $1.personal } }
    var employer: TimeInterval { compared.reduce(0) { $0 + ($1.employer?.seconds ?? 0) } }
    var delta: TimeInterval { employer - personal }
    var short: TimeInterval { compared.reduce(0) { $0 + min(0, $1.delta ?? 0) } }
    var extra: TimeInterval { compared.reduce(0) { $0 + max(0, $1.delta ?? 0) } }

    var estimate: (amount: Decimal, currency: String)? {
        let shifts = compared.flatMap(\.shifts)
        guard let currency = shifts.first?.rate?.currency,
              shifts.allSatisfy({ $0.rate?.currency == currency && $0.overtime == nil }) else { return nil }
        var amount = Decimal.zero
        for row in compared {
            guard let rate = row.shifts.first?.rate?.amount,
                  row.shifts.allSatisfy({ $0.rate?.amount == rate }), let delta = row.delta else { return nil }
            amount += Decimal(delta) * rate / 3600
        }
        return (Format.cents(amount), currency)
    }

    var estimateText: String {
        estimate.map { Format.money($0.amount, $0.currency) } ?? L.t("Unavailable")
    }
}

struct JobCode: Codable {
    var version = 1
    var alias: String?
    var rate: Rate?
    var period: PeriodLength
    var anchor: Date?
    var rounding: RoundingRule?

    static let maximumLength = 2048

    func validate() throws {
        guard version == 1, alias.map({ !$0.isEmpty && $0.count <= 60 && !$0.contains(where: \.isNewline) }) ?? true,
              rate?.valid ?? true, rounding?.valid ?? true,
              [anchor, rate?.effective].compactMap({ $0 }).allSatisfy({
                  abs($0.timeIntervalSince1970) <= 4_102_444_800
              }) else { throw LedgerError.input }
    }

    func encode() throws -> String {
        try validate()
        let body = try JSONEncoder().encode(self).base64EncodedString()
        return "TC1:" + body.replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ input: String) throws -> Self {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count <= maximumLength, value.hasPrefix("TC1:") else { throw LedgerError.input }
        let body = String(value.dropFirst(4))
        guard body.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil else { throw LedgerError.input }
        let base64 = body.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let data = Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4)),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).isSubset(of: ["version", "alias", "rate", "period", "anchor", "rounding"]),
              (object["rate"] as? [String: Any]).map({ Set($0.keys).isSubset(of: ["amount", "currency", "effective"]) }) ?? true,
              (object["rounding"] as? [String: Any]).map({ Set($0.keys).isSubset(of: ["interval", "start", "end"]) }) ?? true,
              let decoded = try? JSONDecoder().decode(Self.self, from: data) else { throw LedgerError.input }
        try decoded.validate()
        return decoded
    }
}
