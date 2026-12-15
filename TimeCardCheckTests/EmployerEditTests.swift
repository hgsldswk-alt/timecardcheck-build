import Foundation
import XCTest

final class EmployerEditTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_426_200)

    private func sample() throws -> (Ledger, EmployerEdit, EmployerEntry) {
        var ledger = Ledger(at: now)
        ledger.entitlement.purchasedPro = true
        let period = PayPeriod.current(now, job: ledger.job)
        let start = period.start.addingTimeInterval(9 * 3600)
        let end = start.addingTimeInterval(510 * 60)
        let shift = Shift(job: ledger.job, start: start, end: end, zone: period.zoneValue)
        ledger.shifts = [shift]
        let detail = try EmployerEntry.detailed(start: start, end: end, breakMinutes: 35)
        let target = EntryTarget.shift(shift.id)
        let jobID = ledger.job.id
        try target.apply(detail, in: &ledger, period: period, jobID: jobID)
        return (ledger, EmployerEdit(target, ledger: ledger, period: period), detail)
    }

    private func entry(_ edit: EmployerEdit, _ ledger: Ledger) -> EmployerEntry? {
        let key = ledger.entryKey(edit.period, jobID: edit.jobID)
        return edit.target.entry(in: ledger.entries[key] ?? PeriodEntries())
    }

    func testReproduceOldDelayedWriteLosesDetailsOnClearAndRetype() throws {
        var (ledger, edit, detail) = try sample()
        XCTAssertEqual(detail.seconds, 475 * 60)
        for text in ["", "7:55"] {
            let value = try Format.employerSeconds(text).map { EmployerEntry(seconds: $0) }
            try edit.target.apply(value, in: &ledger, period: edit.period, jobID: edit.jobID)
            if text.isEmpty { XCTAssertNil(entry(edit, ledger)) }
        }
        XCTAssertEqual(entry(edit, ledger)?.seconds, detail.seconds)
        XCTAssertNil(entry(edit, ledger)?.start)
        XCTAssertNil(entry(edit, ledger)?.end)
        XCTAssertNil(entry(edit, ledger)?.breakMinutes)
    }

    func testEmptyAndRetypedHoursKeepOriginalDatesDeductionAndTotals() throws {
        var (ledger, edit, detail) = try sample()
        let entries = ledger.entries
        let compared = ledger.recentlyCompared
        for text in ["", "   ", "7:55", "07:55"] {
            try edit.commit(.hours(text), to: &ledger, at: now)
            XCTAssertEqual(entry(edit, ledger), detail)
            XCTAssertEqual(ledger.entries, entries)
            XCTAssertEqual(ledger.recentlyCompared, compared)
        }
        XCTAssertThrowsError(try edit.commit(.hours("7:"), to: &ledger, at: now))
        XCTAssertThrowsError(try edit.commit(.hours("7:56"), to: &ledger, at: now))
        XCTAssertEqual(entry(edit, ledger), detail)
        try edit.commit(.replaceDetails("7:56"), to: &ledger, at: now)
        XCTAssertEqual(entry(edit, ledger), EmployerEntry(seconds: 476 * 60))
    }

    func testDraftRelaunchIsolatedFromOtherJobsPeriodsRowsAndReports() throws {
        let (ledger, edit, detail) = try sample()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EmployerDraftStore(directory: root)
        try store.save("7:", for: edit)
        let reopened = EmployerDraftStore(directory: root)
        XCTAssertEqual(try reopened.read(edit), "7:")
        XCTAssertNil(try reopened.read(EmployerEdit(.total, ledger: ledger, period: edit.period)))
        XCTAssertNil(try reopened.read(EmployerEdit(.day("2026-11-16"), ledger: ledger, period: edit.period)))
        let next = PayPeriod.current(edit.period.end.addingTimeInterval(60), job: ledger.job)
        XCTAssertNil(try reopened.read(EmployerEdit(edit.target, ledger: ledger, period: next)))
        let other = Ledger(at: now)
        XCTAssertNil(try reopened.read(EmployerEdit(edit.target, ledger: other, period: edit.period)))
        try reopened.save("", for: edit)
        XCTAssertNil(try store.read(edit))
        XCTAssertEqual(entry(edit, ledger), detail)
        try reopened.save("7:56", for: edit)
        var changed = ledger
        try edit.commit(.replaceDetails("7:57"), to: &changed, at: now)
        let current = EmployerEdit(edit.target, ledger: changed, period: edit.period)
        XCTAssertNil(try store.read(current))
        XCTAssertThrowsError(try edit.commit(.remove, to: &changed, at: now))
        XCTAssertEqual(entry(edit, changed)?.seconds, 477 * 60)
    }

    func testExplicitRemovalIsNotZeroAndKeepsPersonalLog() throws {
        var (ledger, edit, _) = try sample()
        let shifts = ledger.shifts
        try edit.commit(.remove, to: &ledger, at: now)
        XCTAssertNil(entry(edit, ledger))
        XCTAssertEqual(ledger.shifts, shifts)
        let empty = EmployerEdit(edit.target, ledger: ledger, period: edit.period)
        try empty.commit(.hours("0"), to: &ledger, at: now)
        XCTAssertEqual(entry(edit, ledger)?.seconds, 0)
        let total = EmployerEdit(.total, ledger: ledger, period: edit.period)
        try total.commit(.hours("31.5"), to: &ledger, at: now)
        let saved = EmployerEdit(.total, ledger: ledger, period: edit.period)
        try saved.commit(.hours(""), to: &ledger, at: now)
        XCTAssertEqual(entry(total, ledger)?.seconds, 31.5 * 3600)
        try saved.commit(.remove, to: &ledger, at: now)
        XCTAssertNil(entry(total, ledger))
        XCTAssertEqual(entry(edit, ledger)?.seconds, 0)
    }

    func testFailedSaveThenReopenKeepsDetailAndDraftUntilExplicitRetry() async throws {
        let (ledger, edit, detail) = try sample()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let disk = LedgerDisk(test: true, directory: folder.appendingPathComponent("ledger"))
        let drafts = EmployerDraftStore(directory: folder.appendingPathComponent("drafts"))
        let instant = now
        _ = try await disk.access(at: instant) { $0 = ledger }
        try drafts.save("8:15", for: edit)
        do {
            _ = try await disk.access(at: instant) {
                try edit.commit(.replaceDetails("8:15"), to: &$0, at: instant)
                throw LedgerError.storage
            }
            XCTFail("Injected error must abort the transaction")
        } catch LedgerError.storage {}
        let reopened = LedgerDisk(test: true, directory: folder.appendingPathComponent("ledger"))
        let prior = try await reopened.access(at: instant)
        XCTAssertEqual(entry(edit, prior), detail)
        XCTAssertEqual(try drafts.read(edit), "8:15")
        _ = try await reopened.access(at: instant) {
            try edit.commit(.replaceDetails("8:15"), to: &$0, at: instant)
        }
        try drafts.discard(edit)
        let retry = try await disk.access(at: instant)
        XCTAssertEqual(entry(edit, retry)?.seconds, 495 * 60)
        XCTAssertNil(try drafts.read(edit))
    }

    func testDayTotalCancelConfirmRestoreAndRejectStaleDraft() throws {
        var (ledger, shiftEdit, first) = try sample()
        let period = shiftEdit.period
        let start = period.start.addingTimeInterval(18 * 3600)
        let end = start.addingTimeInterval(2 * 3600)
        let day = PayPeriod.dayKey(start, zone: period.zoneValue)
        let other = Shift(job: ledger.job, start: start, end: end, zone: period.zoneValue)
        ledger.shifts.append(other)
        let second = try EmployerEntry.detailed(start: start, end: end, breakMinutes: 15)
        let jobID = ledger.job.id
        try EntryTarget.shift(other.id).apply(second, in: &ledger, period: period, jobID: jobID)
        let edit = EmployerEdit(.day(day), ledger: ledger, period: period)
        XCTAssertTrue(edit.replacesShiftRows)
        let original = ledger.entries
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EmployerDraftStore(directory: root)
        try store.save("9:40", for: edit)
        try store.discard(edit)
        XCTAssertEqual(ledger.entries, original)
        XCTAssertThrowsError(try edit.commit(.hours("9:40"), to: &ledger, at: now))
        XCTAssertEqual(ledger.entries, original)
        try store.save("9:40", for: edit)
        var concurrent = ledger
        try shiftEdit.commit(.replaceDetails("7:50"), to: &concurrent, at: now)
        XCTAssertNil(try store.read(EmployerEdit(.day(day), ledger: concurrent, period: period)))
        XCTAssertThrowsError(try edit.commit(.replaceDetails("9:40"), to: &concurrent, at: now))
        XCTAssertEqual(entry(shiftEdit, concurrent)?.seconds, 470 * 60)
        try edit.commit(.replaceDetails("9:40"), to: &ledger, at: now)
        let key = ledger.entryKey(period, jobID: jobID)
        XCTAssertEqual(ledger.entries[key]?.shifts.count, 0)
        XCTAssertEqual(ledger.entries[key]?.days[day]?.seconds, 580 * 60)
        XCTAssertThrowsError(try shiftEdit.commit(.hours("7:55"), to: &ledger, at: now))
        var reopened = try JSONDecoder().decode(Ledger.self, from: JSONEncoder().encode(ledger))
        let total = EmployerEdit(.day(day), ledger: reopened, period: period)
        try total.commit(.remove, to: &reopened, at: now)
        XCTAssertNil(reopened.entries[key]?.days[day])
        XCTAssertEqual(entry(shiftEdit, reopened), first)
        XCTAssertEqual(reopened.entries[key]?.shifts[other.id.uuidString], second)
    }
}
