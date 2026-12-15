import CoreImage
import ImageIO
import UIKit
import XCTest

final class LedgerTests: XCTestCase {
    private let zone = TimeZone(identifier: "America/New_York")!
    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    func testLedgerNoteRoundTripsAndLimitsUnicodeCharacters() throws {
        let start = date("2026-11-19T09:07:00-05:00")
        var ledger = Ledger(at: start)
        var shift = Shift(job: ledger.job, start: start, zone: zone)
        let prefix = "补打卡 \"确认\"\n"
        let note = prefix + String(repeating: "👩🏽‍🔧", count: 500 - prefix.count)
        shift.setNote(note + "overflow")
        ledger.put(shift)

        let data = try JSONEncoder().encode(ledger)
        let restored = try JSONDecoder().decode(Ledger.self, from: data)
        XCTAssertEqual(restored.shifts.first?.note, note)
        shift.setNote("")
        XCTAssertNil(shift.note)
    }

    func testLegacyLedgerDecodesShiftsWithNoNoteKey() throws {
        let start = date("2026-11-19T09:07:00-05:00")
        var ledger = Ledger(at: start)
        let shift = Shift(job: ledger.job, start: start, zone: zone)
        ledger.put(shift)
        let data = try JSONEncoder().encode(ledger)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rawShifts = try XCTUnwrap(payload["shifts"] as? [[String: Any]])
        XCTAssertNil(rawShifts.first?["note"])

        let restored = try JSONDecoder().decode(Ledger.self, from: data)
        XCTAssertEqual(restored.shifts, [shift])
        XCTAssertNil(restored.shifts.first?.note)
    }

    func testCrossingMidnightAndRepeatedDSTHour() throws {
        let start = date("2026-11-01T00:30:00-04:00")
        let end = date("2026-11-01T02:30:00-05:00")
        let job = Job()
        var shift = Shift(job: job, start: start, end: end, zone: zone)
        shift.breaks = [BreakInterval(start: date("2026-11-01T01:10:00-04:00"),
                                      end: date("2026-11-01T01:10:00-05:00"))]
        try shift.validate(against: [])
        XCTAssertEqual(shift.net, 7200)
        let crossNight = Shift(job: job, start: date("2026-11-18T22:30:00-05:00"),
                               end: date("2026-11-19T05:30:00-05:00"), zone: zone)
        XCTAssertEqual(crossNight.net, 7 * 3600)
        XCTAssertEqual(PayPeriod.dayKey(PayPeriod.accountingDay(for: crossNight, zone: .gmt), zone: .gmt), "2026-11-18")
    }

    func testUnpaidAndPaidBreaksAndBounds() throws {
        let start = date("2026-11-19T09:07:00-05:00")
        var shift = Shift(job: Job(), start: start, end: start.addingTimeInterval(4800), zone: zone)
        shift.breaks = [
            BreakInterval(start: start, end: start.addingTimeInterval(300), paid: true),
            BreakInterval(start: start.addingTimeInterval(1000), end: start.addingTimeInterval(1900)),
            BreakInterval(start: start.addingTimeInterval(1900), end: shift.end)
        ]
        try shift.validate(against: [])
        XCTAssertEqual(shift.net, 1000)
        shift.breaks[2].start = start.addingTimeInterval(1899)
        XCTAssertThrowsError(try shift.validate(against: []))
    }

    func testPunchesAreIdempotentAndUndoClosesOpenBreak() throws {
        let start = date("2026-11-19T09:07:00-05:00")
        var ledger = Ledger(at: start)
        let token = UUID()
        try ledger.punch(.clockIn, at: start, token: token, expected: nil, jobID: nil, paid: false)
        try ledger.punch(.clockIn, at: start, token: token, expected: nil, jobID: nil, paid: false)
        let id = try XCTUnwrap(ledger.active?.id)
        XCTAssertThrowsError(try ledger.punch(.clockIn, at: start, token: UUID(), expected: nil, jobID: nil, paid: false))
        let lunch = start.addingTimeInterval(3600)
        try ledger.punch(.startBreak, at: lunch, token: UUID(), expected: id, jobID: nil, paid: false)
        XCTAssertThrowsError(try ledger.punch(.clockOut, at: start, token: UUID(), expected: id, jobID: nil, paid: false))
        let end = lunch.addingTimeInterval(900)
        try ledger.punch(.clockOut, at: end, token: UUID(), expected: id, jobID: nil, paid: false)
        XCTAssertNil(ledger.active)
        XCTAssertEqual(ledger.shifts.first?.breaks.first?.end, end)
        XCTAssertEqual(ledger.shifts.first?.net, 3600)
        ledger.shifts[0].setNote("Kept after undo")
        try ledger.undoPunch(id, generation: ledger.lastPunchToken, at: end.addingTimeInterval(4))
        XCTAssertEqual(ledger.active?.onBreak, true)
        XCTAssertEqual(ledger.active?.note, "Kept after undo")
    }

    func testSameDayShiftAndDayModesAndZero() throws {
        let now = date("2026-11-19T09:00:00-05:00")
        let job = Job()
        let period = PayPeriod.current(now, job: job, zone: zone)
        let a = Shift(job: job, start: now, end: now.addingTimeInterval(3600), zone: zone)
        let b = Shift(job: job, start: now.addingTimeInterval(3600), end: now.addingTimeInterval(7200), zone: zone)
        try b.validate(against: [a])
        var entries = PeriodEntries()
        entries.mode = .shift
        let day = "2026-11-19"
        entries.setShift(a.id, day: day, entry: EmployerEntry(seconds: 0))
        XCTAssertEqual(Comparison(shifts: [a,b], entries: entries, period: period).coverage, 1)
        entries.setDay(day, shifts: [a.id, b.id], entry: EmployerEntry(seconds: 5400))
        XCTAssertTrue(entries.shifts.isEmpty)
        XCTAssertEqual(Comparison(shifts: [a,b], entries: entries, period: period).delta, -1800)
        entries.setShift(b.id, day: day, entry: EmployerEntry(seconds: 3000))
        XCTAssertTrue(entries.days.isEmpty)
        entries.total = EmployerEntry(seconds: 7200)
        entries.mode = .total
        XCTAssertEqual(Comparison(shifts: [a,b], entries: entries, period: period).delta, 0)
        XCTAssertEqual(entries.shifts[b.id.uuidString]?.seconds, 3000)
        XCTAssertNil(try Format.employerSeconds(""))
        XCTAssertEqual(try Format.employerSeconds("0"), 0)
        XCTAssertEqual(try Format.employerSeconds("7:30"), 27000)
        XCTAssertEqual(try Format.employerSeconds("7.5"), 27000)
        XCTAssertThrowsError(try Format.employerSeconds("7:60"))
    }

    func testComparisonSeparatesShortAndExtraAndUsesSavedRate() throws {
        let now = date("2026-11-19T09:00:00-05:00")
        var job = Job()
        job.rates = [Rate(amount: 15, currency: "USD", effective: .distantPast)]
        let a = Shift(job: job, start: now, end: now.addingTimeInterval(3600), zone: zone)
        job.rates.append(Rate(amount: 21, currency: "USD", effective: now.addingTimeInterval(10)))
        let b = Shift(job: job, start: now.addingTimeInterval(7200), end: now.addingTimeInterval(10800), zone: zone)
        let period = PayPeriod.current(now, job: job, zone: zone)
        var entries = PeriodEntries()
        entries.mode = .shift
        entries.shifts[a.id.uuidString] = EmployerEntry(seconds: 3000)
        entries.shifts[b.id.uuidString] = EmployerEntry(seconds: 3900)
        let result = Comparison(shifts: [a,b], entries: entries, period: period)
        XCTAssertEqual(result.short, -600)
        XCTAssertEqual(result.extra, 300)
        XCTAssertEqual(result.delta, -300)
        XCTAssertEqual(result.estimate?.amount, Decimal(string: "-0.75"))
        entries.total = EmployerEntry(seconds: 6900)
        entries.mode = .total
        XCTAssertNil(Comparison(shifts: [a,b], entries: entries, period: period).estimate)
        var foreign = b
        foreign.rate?.currency = "CAD"
        entries.mode = .shift
        XCTAssertNil(Comparison(shifts: [a,foreign], entries: entries, period: period).estimate)
        var ledger = Ledger(at: now)
        ledger.jobs.append(job)
        ledger.shifts = [a]
        XCTAssertTrue(ledger.completed(period, jobID: ledger.job.id).isEmpty)
    }

    func testRoundingAndOvertimeLeaveOriginalPunchesIntact() throws {
        let start = date("2026-11-19T09:07:00-05:00")
        let end = date("2026-11-19T17:27:00-05:00")
        let lunch = date("2026-11-19T12:00:00-05:00")
        var shift = Shift(job: Job(), start: start, end: end, zone: zone)
        shift.breaks = [BreakInterval(start: lunch, end: lunch.addingTimeInterval(1800))]
        let original = shift
        let rule = RoundingRule()
        let preview = try XCTUnwrap(rule.preview(shift))
        XCTAssertEqual(preview.start, date("2026-11-19T09:15:00-05:00"))
        XCTAssertEqual(preview.end, date("2026-11-19T17:15:00-05:00"))
        XCTAssertEqual(preview.net - shift.net, -1200)
        XCTAssertEqual(shift, original)
        XCTAssertEqual(rule.round(date("2026-11-19T09:07:30-05:00"), direction: .nearest, zone: zone), preview.start)
        let overtime = OvertimeRule()
        XCTAssertEqual(overtime.pay(seconds: 7200, dailyBefore: 7 * 3600, weeklyBefore: 39 * 3600, rate: 20), 50)
    }

    func testNoTrialOnlyPurchaseUnlocks() throws {
        let first = date("2026-11-19T15:00:00Z")
        var local = Entitlement(at: first)
        XCTAssertFalse(local.hasPro(at: first, free: false))
        local.trialClaimedAt = first
        XCTAssertFalse(local.hasPro(at: first, free: false))
        local.purchasedPro = true
        let restored = try JSONDecoder().decode(Entitlement.self, from: JSONEncoder().encode(local))
        XCTAssertTrue(restored.hasPro(at: .distantFuture, free: false))
    }

    func testClockChangeMarksShiftSuspicious() throws {
        var ledger = Ledger(at: date("2026-11-19T08:00:00Z"))
        let start = date("2026-11-19T09:00:00Z")
        try ledger.punch(.clockIn, at: start, token: UUID(), expected: nil, jobID: nil, paid: false,
                         clock: ClockAnchor(wall: start, monotonic: 1000, boot: "A"))
        let id = try XCTUnwrap(ledger.active?.id)
        XCTAssertNil(ledger.active?.suspicious)
        let end = start.addingTimeInterval(8 * 3600)
        try ledger.punch(.clockOut, at: end, token: UUID(), expected: id, jobID: nil, paid: false,
                         clock: ClockAnchor(wall: end, monotonic: 1000 + 7 * 3600, boot: "A"))
        XCTAssertEqual(ledger.shifts.first { $0.id == id }?.suspicious, true)
        let closed = try XCTUnwrap(ledger.shifts.first)
        XCTAssertEqual(closed.originalEnd, end)
        XCTAssertEqual(closed.net, 7 * 3600)
        XCTAssertEqual(closed.end, start.addingTimeInterval(7 * 3600))
        XCTAssertEqual(closed.net(at: end), 7 * 3600)
        let next = start.addingTimeInterval(7 * 3600 + 300)
        try ledger.punch(.clockIn, at: next, token: UUID(), expected: nil, jobID: nil, paid: false,
                         clock: ClockAnchor(wall: next, monotonic: 1000 + 7 * 3600 + 300, boot: "A"))
        XCTAssertEqual(ledger.active?.start, next)
        XCTAssertNil(ledger.active?.suspicious)
        let honest = ClockAnchor(wall: end, monotonic: 5000, boot: "A")
        XCTAssertFalse(honest.disagrees(with: ClockAnchor(wall: end.addingTimeInterval(600), monotonic: 5600, boot: "A")))
        XCTAssertFalse(honest.disagrees(with: ClockAnchor(wall: end.addingTimeInterval(86_400), monotonic: 10, boot: "B")))
        XCTAssertFalse(honest.disagrees(with: ClockAnchor(wall: end.addingTimeInterval(86_400), monotonic: 9000, boot: "B")))
    }

    func testOvernightBreaksAndSpringDSTBelongOnlyToOpeningPeriod() throws {
        let start = date("2026-03-07T22:15:00-05:00")
        let end = date("2026-03-08T06:15:00-04:00")
        var ledger = Ledger(at: start)
        ledger.jobs[0].zone = zone.identifier
        ledger.jobs[0].anchor = date("2026-03-01T00:00:00-05:00")
        let job = ledger.job
        var shift = Shift(job: job, start: start, end: end, zone: zone)
        shift.breaks = [
            BreakInterval(start: date("2026-03-07T23:45:00-05:00"), end: date("2026-03-08T00:15:00-05:00")),
            BreakInterval(start: date("2026-03-08T01:45:00-05:00"), end: date("2026-03-08T03:15:00-04:00"), paid: true)
        ]
        try shift.validate(against: [])
        ledger.put(shift)
        let opening = PayPeriod.current(start, job: job)
        let closing = PayPeriod.current(end, job: job)
        XCTAssertEqual(opening.end, closing.start)
        XCTAssertEqual(shift.net, 23_400)
        XCTAssertEqual(ledger.completed(opening, jobID: job.id), [shift])
        XCTAssertTrue(ledger.completed(closing, jobID: job.id).isEmpty)
        let report = try EmployerEntry.detailed(start: start, end: end, breakMinutes: 30)
        XCTAssertEqual(report.seconds, shift.net)
    }

    func testFortnightWithNoAnchorDoesNotSlideOnSecondMonday() {
        var job = Job()
        job.zone = zone.identifier
        job.period = .fortnight
        let period = PayPeriod.current(date("2026-03-08T12:00:00-04:00"), job: job)
        let cal = PayPeriod.calendar(zone)
        XCTAssertEqual(cal.dateComponents([.day], from: period.start, to: period.end).day, 14)
        XCTAssertEqual(PayPeriod.current(period.end.addingTimeInterval(-1), job: job), period)
        XCTAssertEqual(PayPeriod.current(period.end, job: job).start, period.end)
        XCTAssertEqual(PayPeriod.current(period.start.addingTimeInterval(-1), job: job).end, period.start)
    }

    func testChangingAccountingDayMovesOnlyShiftPayrollAndPreservesTotals() throws {
        let start = date("2026-11-22T22:00:00-05:00")
        let end = start.addingTimeInterval(8 * 3600)
        var ledger = Ledger(at: start)
        ledger.jobs[0].zone = TimeZone.gmt.identifier
        let job = ledger.job
        var shift = Shift(job: job, start: start, end: end, zone: zone)
        ledger.put(shift)
        let oldPeriod = PayPeriod.current(PayPeriod.accountingDay(for: shift, zone: .gmt), job: job)
        let newPeriod = PayPeriod.current(end, job: job)
        let oldKey = ledger.entryKey(oldPeriod, jobID: job.id)
        let newKey = ledger.entryKey(newPeriod, jobID: job.id)
        let id = shift.id.uuidString
        let payroll = EmployerEntry(seconds: 27_900)
        ledger.entries[oldKey] = PeriodEntries(shifts: [id: payroll], total: EmployerEntry(seconds: 30_000), mode: .shift)
        ledger.entries[newKey] = PeriodEntries(total: EmployerEntry(seconds: 0), mode: .shift)
        XCTAssertEqual(ledger.completed(oldPeriod, jobID: job.id), [shift])
        shift.assignedDay = newPeriod.start
        ledger.put(shift)
        XCTAssertTrue(ledger.completed(oldPeriod, jobID: job.id).isEmpty)
        XCTAssertNil(ledger.entries[oldKey]?.shifts[id])
        XCTAssertEqual(ledger.entries[oldKey]?.total?.seconds, 30_000)
        let restored = try JSONDecoder().decode(Ledger.self, from: JSONEncoder().encode(ledger))
        let updated = try XCTUnwrap(restored.entries[newKey])
        XCTAssertEqual(updated.shifts[id], payroll)
        XCTAssertEqual(updated.total?.seconds, 0)
        let shifts = restored.completed(newPeriod, jobID: job.id)
        XCTAssertEqual(Comparison(shifts: shifts, entries: updated, period: newPeriod).delta, -900)

        let day = "2026-11-22"
        ledger.entries[oldKey]?.days[day] = EmployerEntry(seconds: 15_000)
        shift.assignedDay = nil
        ledger.put(shift)
        XCTAssertEqual(ledger.entries[oldKey]?.days[day]?.seconds, 15_000)
        XCTAssertEqual(ledger.entries[newKey]?.shifts[id], payroll)
    }

    func testClockRollbackDuringBreakAndUndoUseSameBootElapsed() throws {
        let start = date("2026-11-19T09:00:00Z")
        func sample(_ wall: Int, _ elapsed: Int) -> ClockAnchor {
            ClockAnchor(wall: start.addingTimeInterval(Double(wall)), monotonic: 10_000 + Double(elapsed), boot: "A")
        }
        var ledger = Ledger(at: start)
        try ledger.punch(.clockIn, at: start, token: UUID(), expected: nil, jobID: nil, paid: false, clock: sample(0, 0))
        let id = try XCTUnwrap(ledger.active?.id)
        let lunch = sample(1800, 1800)
        try ledger.punch(.startBreak, at: lunch.wall, token: UUID(), expected: id, jobID: nil, paid: false, clock: lunch)
        let resume = sample(-1200, 2400)
        try ledger.punch(.endBreak, at: resume.wall, token: UUID(), expected: id, jobID: nil, paid: false, clock: resume)
        let current = try XCTUnwrap(ledger.active)
        XCTAssertEqual(current.unpaid(at: resume.wall), 600)
        XCTAssertEqual(current.net(at: resume.wall), 1800)
        XCTAssertEqual(current.suspicious, true)
        let restoredClock = sample(3600, 3600)
        XCTAssertEqual(ledger.liveNet(at: restoredClock.wall, clock: restoredClock), 3000)
        let token = UUID()
        try ledger.punch(.clockOut, at: restoredClock.wall, token: token, expected: id, jobID: nil, paid: false, clock: restoredClock)
        XCTAssertEqual(ledger.shifts[0].net, 3000)
        var restored = try JSONDecoder().decode(Ledger.self, from: JSONEncoder().encode(ledger))
        try restored.undoPunch(id, generation: restored.lastPunchToken, at: restoredClock.wall.addingTimeInterval(2))
        XCTAssertEqual(restored.clockAnchor, resume)
        XCTAssertEqual(restored.active, current)
        XCTAssertEqual(restored.liveNet(at: restoredClock.wall, clock: restoredClock), 3000)
        let later = sample(3660, 3660)
        try restored.punch(.clockOut, at: later.wall, token: UUID(), expected: id, jobID: nil, paid: false, clock: later)
        XCTAssertEqual(restored.shifts[0].net, 3060)
    }

    func testClockChangeBetweenShiftsAndUnknownBootDoNotRewriteElapsedTime() throws {
        let start = date("2026-11-19T09:00:00Z")
        var ledger = Ledger(at: start)
        let samples = [
            ClockAnchor(wall: start, monotonic: 20, boot: "A"),
            ClockAnchor(wall: start.addingTimeInterval(3600), monotonic: 3620, boot: "A"),
            ClockAnchor(wall: start.addingTimeInterval(7200), monotonic: 3900, boot: "A"),
            ClockAnchor(wall: start.addingTimeInterval(9000), monotonic: 4100, boot: nil)
        ]
        for sample in samples {
            let id = ledger.active?.id
            try ledger.punch(id == nil ? .clockIn : .clockOut, at: sample.wall, token: UUID(),
                             expected: id, jobID: nil, paid: false, clock: sample)
        }
        XCTAssertEqual(ledger.shifts.map(\.net), [3600, 1800])
        XCTAssertTrue(ledger.shifts.allSatisfy { $0.suspicious != true && $0.clockAdjustment == nil })
    }

    func testUndoDoesNotDeleteNotesOrOrphanProofs() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var base = Ledger(at: start)
        try base.punch(.clockIn, at: start, token: UUID(), expected: nil, jobID: nil, paid: false)
        let id = try XCTUnwrap(base.active?.id)
        let now = start.addingTimeInterval(2)
        for addingProof in [true, false] {
            var edited = base
            if addingProof { edited.shifts[0].attachments.append(Attachment()) }
            else { edited.shifts[0].setNote("Staff meeting") }
            let saved = edited.active
            XCTAssertThrowsError(try edited.undoPunch(id, generation: base.lastPunchToken, at: now))
            edited.protectEditedShift()
            XCTAssertNil(edited.undo)
            XCTAssertEqual(edited.active, saved)
        }
        var onBreak = base
        try onBreak.punch(.startBreak, at: now, token: UUID(), expected: id, jobID: nil, paid: false)
        onBreak.shifts[0].setNote("Staff meeting")
        onBreak.protectEditedShift()
        let token = onBreak.lastPunchToken
        try onBreak.undoPunch(id, generation: token, at: now.addingTimeInterval(1))
        XCTAssertEqual(onBreak.active?.note, "Staff meeting")
        XCTAssertEqual(onBreak.active?.onBreak, false)
    }

    func testUndoRejectsAnEarlierButtonOnSameShift() throws {
        let start = date("2026-11-19T09:00:00Z")
        var ledger = Ledger(at: start)
        try ledger.punch(.clockIn, at: start, token: UUID(), expected: nil, jobID: nil, paid: false)
        let id = try XCTUnwrap(ledger.active?.id)
        let lunch = start.addingTimeInterval(1800)
        try ledger.punch(.startBreak, at: lunch, token: UUID(), expected: id, jobID: nil, paid: false)
        let oldButton = ledger.lastPunchToken
        let stop = lunch.addingTimeInterval(4)
        try ledger.punch(.endBreak, at: stop, token: UUID(), expected: id, jobID: nil, paid: false)
        let latest = ledger.lastPunchToken
        XCTAssertThrowsError(try ledger.undoPunch(id, generation: oldButton, at: stop.addingTimeInterval(1))) {
            XCTAssertEqual($0 as? LedgerError, .stale)
        }
        XCTAssertEqual(ledger.active?.onBreak, false)
        XCTAssertEqual(ledger.lastPunchToken, latest)
        var expired = ledger
        XCTAssertThrowsError(try expired.undoPunch(id, generation: latest, at: stop.addingTimeInterval(10.1)))
        try ledger.undoPunch(id, generation: latest, at: stop.addingTimeInterval(9))
        XCTAssertEqual(ledger.active?.onBreak, true)
        XCTAssertThrowsError(try ledger.undoPunch(id, generation: latest, at: stop.addingTimeInterval(9)))
    }

    func testLegacyUndoRecordWithoutClockKeysKeepsOriginalShift() throws {
        let start = date("2026-11-19T09:00:00Z")
        var ledger = Ledger(at: start)
        try ledger.punch(.clockIn, at: start, token: UUID(), expected: nil, jobID: nil, paid: false)
        let original = try XCTUnwrap(ledger.active)
        let end = start.addingTimeInterval(3600)
        try ledger.punch(.clockOut, at: end, token: UUID(), expected: original.id, jobID: nil, paid: false)
        let payload = try JSONEncoder().encode(ledger)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        var undo = try XCTUnwrap(object["undo"] as? [String: Any])
        undo.removeValue(forKey: "previousClock")
        undo.removeValue(forKey: "previousPunchAt")
        object["undo"] = undo
        let legacy = try JSONSerialization.data(withJSONObject: object)
        var decoded = try JSONDecoder().decode(Ledger.self, from: legacy)
        try decoded.undoPunch(original.id, generation: decoded.lastPunchToken, at: end.addingTimeInterval(1))
        XCTAssertEqual(decoded.active, original)
        XCTAssertNil(decoded.clockAnchor)
        XCTAssertNil(decoded.active?.clockAdjustment)
    }

    func testEmployerEntryDefaultsToPeriodTotal() {
        XCTAssertEqual(PeriodEntries().mode, .total)
    }

    func testJobCodeWhitelistAndRoundingValidation() throws {
        let code = JobCode(alias: "Coffee", rate: Rate(amount: 25, currency: "USD", effective: Date()),
                           period: .fortnight, rounding: RoundingRule())
        let encoded = try code.encode()
        XCTAssertEqual(try JobCode.decode(encoded).alias, "Coffee")
        XCTAssertEqual(try JobCode.decode(encoded).period, .fortnight)
        XCTAssertThrowsError(try JobCode.decode(encoded.replacingOccurrences(of: "TC1:", with: "TC2:")))
        XCTAssertThrowsError(try JobCode.decode("TC1:" + String(repeating: "A", count: 2048)))
        var bad = code
        bad.rounding?.interval = 7
        XCTAssertThrowsError(try bad.encode())
    }

    func testStoreQRRoundTrip() throws {
        XCTAssertNil(ImageFiles.storeURL(id: ""))
        XCTAssertNil(ImageFiles.storeURL(id: "0"))
        XCTAssertNil(ImageFiles.storeURL(id: "0012"))
        let url = try XCTUnwrap(ImageFiles.storeURL(id: "6833913293"))
        let rendered = try XCTUnwrap(ImageFiles.qr(for: url))
        let input = try XCTUnwrap(CIImage(image: rendered))
        let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: CIContext(),
                                                 options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let codes = detector.features(in: input).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        XCTAssertEqual(codes, [url.absoluteString])
    }

    func testCleanImageDropsPrivateMetadata() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 60), format: format).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 60, height: 60))
        }
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(image.cgImage), [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 32, kCGImagePropertyGPSLatitudeRef: "N"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:11:19 10:20:00",
                                              kCGImagePropertyExifLensModel: "Test lens"]
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let clean = try XCTUnwrap(ImageFiles.cleanJPEG(data as Data))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(clean as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary as String])
        XCTAssertNil(properties[kCGImagePropertyIPTCDictionary as String])
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
        XCTAssertNil(exif?[kCGImagePropertyExifDateTimeOriginal as String])
        XCTAssertNil(exif?[kCGImagePropertyExifLensModel as String])
    }
}
