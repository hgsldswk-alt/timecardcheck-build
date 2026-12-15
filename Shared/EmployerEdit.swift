import Foundation
import CryptoKit

enum EntryTarget: Hashable, Identifiable {
    case total, shift(UUID), day(String)
    var id: Self { self }

    func entry(in entries: PeriodEntries) -> EmployerEntry? {
        switch self {
        case .total: entries.total
        case .shift(let id): entries.shifts[id.uuidString]
        case .day(let key): entries.days[key]
        }
    }

    func apply(_ entry: EmployerEntry?, in ledger: inout Ledger, period: PayPeriod, jobID: UUID) throws {
        let shifts = ledger.completed(period, jobID: jobID)
        let key = ledger.entryKey(period, jobID: jobID)
        var entries = ledger.entries[key] ?? PeriodEntries()
        let dayKey: (Shift) -> String = {
            PayPeriod.dayKey(PayPeriod.accountingDay(for: $0, zone: period.zoneValue), zone: period.zoneValue)
        }
        switch self {
        case .total:
            entries.total = entry
        case .shift(let id):
            guard let shift = shifts.first(where: { $0.id == id }) else { throw LedgerError.stale }
            entries.setShift(id, day: dayKey(shift), entry: entry)
        case .day(let day):
            entries.setDay(day, shifts: shifts.filter { dayKey($0) == day }.map(\.id), entry: entry)
        }
        ledger.entries[key] = entries
        let result = Comparison(shifts: shifts, entries: entries, period: period)
        if result.coverage == result.totalShifts && result.coverage > 0 {
            ledger.recentlyCompared.insert(key)
        } else {
            ledger.recentlyCompared.remove(key)
        }
    }
}

struct EmployerEdit {
    let target: EntryTarget
    let period: PayPeriod
    let jobID: UUID
    let original: EmployerEntry?
    let storageKey: String
    struct RelatedRows: Codable, Equatable {
        var ids: [String] = []
        var saved: [String: EmployerEntry] = [:]
        var dayTotal: EmployerEntry?
        var day: String?
    }
    let related: RelatedRows
    var replacesShiftRows: Bool { !related.saved.isEmpty }

    init(_ target: EntryTarget, ledger: Ledger, period: PayPeriod) {
        let key = ledger.entryKey(period, jobID: ledger.job.id)
        self.target = target
        self.period = period
        self.jobID = ledger.job.id
        let entries = ledger.entries[key] ?? PeriodEntries()
        original = target.entry(in: entries)
        func dayOf(_ shift: Shift) -> String {
            PayPeriod.dayKey(PayPeriod.accountingDay(for: shift, zone: period.zoneValue), zone: period.zoneValue)
        }
        var rows = RelatedRows()
        let suffix: String
        switch target {
        case .shift(let id):
            suffix = "shift/" + id.uuidString
            if let shift = ledger.completed(period, jobID: ledger.job.id).first(where: { $0.id == id }) {
                let day = dayOf(shift)
                rows.day = day
                rows.dayTotal = entries.days[day]
            }
        case .day(let day):
            suffix = "day/" + day
            rows.day = day
            let shifts = ledger.completed(period, jobID: ledger.job.id).filter { dayOf($0) == day }
            rows.ids = shifts.map { $0.id.uuidString }.sorted()
            let idSet = Set(rows.ids)
            rows.saved = entries.shifts.filter { idSet.contains($0.key) }
        case .total: suffix = "total"
        }
        related = rows
        storageKey = key + "/" + suffix
    }

    var initialText: String {
        guard let original else { return "" }
        if original.seconds.truncatingRemainder(dividingBy: 60) != 0 {
            return (original.seconds / 3600).formatted(.number.precision(.fractionLength(6)).grouping(.never))
        }
        return Format.duration(original.seconds)
    }

    func proposed(_ text: String) throws -> EmployerEntry? {
        if text == initialText { return original }
        guard let seconds = try Format.employerSeconds(text) else { return original }
        let limit: TimeInterval
        switch target {
        case .shift: limit = 7 * 86_400
        case .day: limit = 25 * 3600
        case .total: limit = period.end.timeIntervalSince(period.start)
        }
        guard seconds >= 0, seconds <= limit else { throw LedgerError.input }
        if original?.seconds == seconds { return original }
        return EmployerEntry(seconds: seconds)
    }

    var hasDetails: Bool {
        original?.start != nil || original?.end != nil || original?.breakMinutes != nil
    }

    enum Change { case hours(String), replaceDetails(String), remove }

    func commit(_ change: Change, to ledger: inout Ledger, at now: Date) throws {
        guard let job = ledger.job(jobID), ledger.job.id == jobID else { throw LedgerError.stale }
        guard ledger.entitlement.hasPro(at: now) || (period == PayPeriod.current(now, job: job) && target == .total)
        else { throw LedgerError.locked }
        let current = EmployerEdit(target, ledger: ledger, period: period)
        guard current.original == original, current.related == related else { throw LedgerError.stale }
        if case .shift = target, related.dayTotal != nil { throw LedgerError.stale }
        if case .day = target, related.ids.isEmpty { throw LedgerError.stale }
        let updated: EmployerEntry?
        switch change {
        case .hours(let text):
            updated = try proposed(text)
            guard updated == original || (!hasDetails && !replacesShiftRows) else { throw LedgerError.input }
        case .replaceDetails(let text):
            updated = try proposed(text)
        case .remove:
            updated = nil
        }
        guard updated != original else { return }
        try target.apply(updated, in: &ledger, period: period, jobID: jobID)
    }
}

struct EmployerDraftStore {
    let directory: URL
    static var local: Self {
        let name = Launch.uiTesting ? "EmployerDraftsUITest" : "EmployerDrafts"
        return Self(directory: URL.applicationSupportDirectory.appendingPathComponent(name, isDirectory: true))
    }

    private struct Draft: Codable {
        let original: EmployerEntry?
        let related: EmployerEdit.RelatedRows
        let text: String
    }

    private func file(_ edit: EmployerEdit) -> URL {
        let digest = SHA256.hash(data: Data(edit.storageKey.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest + ".json")
    }

    func read(_ edit: EmployerEdit) throws -> String? {
        let url = file(edit)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let draft = try JSONDecoder().decode(Draft.self, from: Data(contentsOf: url))
        guard draft.original == edit.original, draft.related == edit.related else {
            try discard(edit)
            return nil
        }
        return draft.text
    }

    func save(_ text: String, for edit: EmployerEdit) throws {
        if text == edit.initialText || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try discard(edit)
            return
        }
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let data = try JSONEncoder().encode(Draft(original: edit.original, related: edit.related, text: text))
        try data.write(to: file(edit), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func discard(_ edit: EmployerEdit) throws {
        let url = file(edit)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}
