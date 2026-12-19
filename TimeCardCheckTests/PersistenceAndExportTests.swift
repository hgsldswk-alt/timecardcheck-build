import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import XCTest

final class PersistenceAndExportTests: XCTestCase {
    func testTwoWritersShareOneActiveShiftAndFailedCommitRollsBack() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = LedgerDisk(test: true, directory: root)
        let widget = LedgerDisk(test: true, directory: root)
        let now = Date()
        _ = try await app.access(at: now)

        async let a = clockIn(app, at: now)
        async let b = clockIn(widget, at: now)
        let results = await [a, b]
        XCTAssertEqual(results.filter { $0 }.count, 1)
        let read = try await app.access(at: now)
        let id = try XCTUnwrap(read.active?.id)
        XCTAssertEqual(read.shifts.count, 1)
        let proof = Attachment()
        let image = try XCTUnwrap(Media.sampleProof())
        do {
            _ = try await widget.access(at: now, addingProofs: [proof.id: image]) { ledger in
                ledger.shifts[0].attachments = [proof]
                throw LedgerError.storage
            }
            XCTFail("Expected failure")
        } catch LedgerError.storage {}
        let afterFailure = try await app.access(at: now)
        XCTAssertEqual(afterFailure.active?.id, id)
        XCTAssertEqual(afterFailure.active?.attachments, [])

        _ = try await app.access(at: now, addingProofs: [proof.id: image]) { $0.shifts[0].attachments.append(proof) }
        let readProof = try await widget.pictures([proof.id])
        XCTAssertEqual(readProof[proof.id], image)
        _ = try await widget.access(at: now, removingProofs: [proof.id]) { $0.shifts[0].attachments.removeAll() }
        let afterDeletion = try await app.access(at: now)
        XCTAssertEqual(afterDeletion.active?.attachments, [])
        do {
            _ = try await app.pictures([proof.id])
            XCTFail("Deleted proof is still readable")
        } catch LedgerError.storage {}
    }

    func testLockScreenClockOutReadsLatestBreakAndRejectsStaleGeneration() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = LedgerDisk(test: true, directory: root)
        let widget = LedgerDisk(test: true, directory: root)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let old = try await app.access(at: start) {
            try $0.punch(.clockIn, at: start, token: UUID(), expected: nil, jobID: nil, paid: false)
        }
        let id = try XCTUnwrap(old.active?.id)
        let pause = start.addingTimeInterval(3600)
        let live = try await app.access(at: pause) {
            try $0.punch(.startBreak, at: pause, token: UUID(), expected: id, jobID: nil, paid: false)
        }
        let end = pause.addingTimeInterval(1200)
        func close(generation: UUID?) async throws -> Ledger {
            try await widget.access(at: end, initialize: false) { ledger in
                try ledger.widgetPunch(.clockOut, at: end, expected: id, generation: generation)
            }
        }
        do {
            _ = try await close(generation: old.lastPunchToken)
            XCTFail("Outdated widget must not clock out after a newer break punch")
        } catch LedgerError.stale {}
        let read = try await widget.access(at: end, initialize: false)
        XCTAssertEqual(read.active?.onBreak, true)
        let closed = try await close(generation: live.lastPunchToken)
        let refreshed = try await app.access(at: end)
        XCTAssertEqual(refreshed.shifts, closed.shifts)
        XCTAssertNil(refreshed.active)
        XCTAssertEqual(refreshed.shifts.first?.net, 3600)
        XCTAssertEqual(refreshed.shifts.first?.breaks.last?.end, end)
        XCTAssertEqual(refreshed.shifts.first?.originalEnd, end)
    }

    func testWidgetStartsOvernightShiftAndAppSeesExactlyOneSevenHourTwentyEightMinuteRow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = LedgerDisk(test: true, directory: root)
        let widget = LedgerDisk(test: true, directory: root)
        let calendar = Calendar(identifier: .gregorian)
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 17, hour: 22, minute: 4)))
        let pause = start.addingTimeInterval(106 * 60)
        let back = pause.addingTimeInterval(30 * 60)
        let end = start.addingTimeInterval(478 * 60)
        XCTAssertFalse(calendar.isDate(start, inSameDayAs: end))
        let initial = try await app.access(at: start)
        let opened = try await widget.access(at: start, initialize: false) {
            try $0.widgetPunch(.clockIn, at: start, expected: nil, generation: initial.lastPunchToken)
        }
        let id = try XCTUnwrap(opened.active?.id)
        let paused = try await widget.access(at: pause, initialize: false) {
            try $0.widgetPunch(.startBreak, at: pause, expected: id, generation: opened.lastPunchToken)
        }
        let resting = ShiftAttributes.ContentState(shift: try XCTUnwrap(paused.active), ledger: paused, at: back)
        XCTAssertTrue(resting.onBreak)
        XCTAssertEqual(resting.timerStart, pause)
        let resumed = try await app.access(at: back) {
            try $0.widgetPunch(.endBreak, at: back, expected: id, generation: resting.generation)
        }
        let running = ShiftAttributes.ContentState(shift: try XCTUnwrap(resumed.active), ledger: resumed, at: end)
        XCTAssertFalse(running.onBreak)
        XCTAssertEqual(end.timeIntervalSince(running.timerStart), 26_880)
        _ = try await widget.access(at: end, initialize: false) {
            try $0.widgetPunch(.clockOut, at: end, expected: id, generation: running.generation)
        }
        let loaded = try await app.access(at: end)
        XCTAssertNil(loaded.active)
        XCTAssertEqual(loaded.shifts.count, 1)
        let row = try XCTUnwrap(loaded.shifts.first)
        XCTAssertEqual(row.originalEnd, end)
        XCTAssertEqual(row.breaks.count, 1)
        XCTAssertEqual(row.net, 26_880)
        XCTAssertTrue(calendar.isDate(PayPeriod.accountingDay(for: row, zone: .current), inSameDayAs: start))
    }

    func testUndoInvalidatesLockScreenButtonsAndKeepsRequestIdempotent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = LedgerDisk(test: true, directory: root)
        let widget = LedgerDisk(test: true, directory: root)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let current = try await app.access(at: start) {
            try $0.punch(.clockIn, at: start, token: UUID(), expected: nil, jobID: nil, paid: false)
        }
        let id = try XCTUnwrap(current.active?.id)
        let pause = start.addingTimeInterval(300)
        let token = UUID()
        let paused = try await app.access(at: pause) {
            try $0.punch(.startBreak, at: pause, token: token, expected: id, jobID: nil, paid: false)
        }
        let now = pause.addingTimeInterval(2)
        let restored = try await app.access(at: now) {
            try $0.undoPunch(id, generation: paused.lastPunchToken, at: now)
        }
        XCTAssertNotEqual(restored.lastPunchToken, paused.lastPunchToken)
        do {
            _ = try await widget.access(at: now, initialize: false) {
                try $0.widgetPunch(.clockOut, at: now, expected: id, generation: paused.lastPunchToken)
            }
            XCTFail("A button rendered on break should expire after undo")
        } catch LedgerError.stale {}
        let replay = try await app.access(at: now) {
            try $0.punch(.startBreak, at: pause, token: token, expected: id, jobID: nil, paid: false)
        }
        XCTAssertEqual(replay.active, current.active)
        let ended = try await widget.access(at: now, initialize: false) {
            try $0.widgetPunch(.clockOut, at: now, expected: id, generation: restored.lastPunchToken)
        }
        XCTAssertNil(ended.active)
        XCTAssertEqual(ended.shifts.count, 1)
        XCTAssertEqual(ended.shifts.first?.net, 302)
    }

    private func clockIn(_ disk: LedgerDisk, at time: Date) async -> Bool {
        do {
            _ = try await disk.access(at: time) {
                try $0.punch(.clockIn, at: time, token: UUID(), expected: nil, jobID: nil, paid: false)
            }
            return true
        } catch { return false }
    }

    func testPdfPaginationAttachmentOptInAndCsvEscaping() throws {
        let zone = TimeZone.gmt
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let job = Job()
        let cal = PayPeriod.calendar(zone)
        let start = cal.startOfDay(for: now)
        let period = PayPeriod(start: start, end: start.addingTimeInterval(7 * 86_400), zone: zone)
        let proof = Attachment()
        var shifts: [Shift] = []
        var entries = PeriodEntries(mode: .shift)
        for index in 0..<22 {
            let clockIn = start.addingTimeInterval(Double(index * 3600 * 4))
            var shift = Shift(job: job, start: clockIn, end: clockIn.addingTimeInterval(3600), zone: zone)
            if index == 0 { shift.attachments = [proof] }
            entries.shifts[shift.id.uuidString] = EmployerEntry(seconds: 3600)
            shifts.append(shift)
        }

        let comparison = Comparison(shifts: shifts, entries: entries, period: period)
        let csv = ReportSnapshot(period: period, comparison: comparison, jobName: " =123, \"night\"\ncrew",
                                 includeAttachments: false)
        let text = try XCTUnwrap(String(data: csv.csv(), encoding: .utf8))
        XCTAssertTrue(text.contains(#""' =123, ""night"""#))
        XCTAssertTrue(text.contains("\ncrew\""))
        XCTAssertFalse(text.contains(proof.id.uuidString))
        let pages = try pageCount(csv.pdf())
        XCTAssertGreaterThanOrEqual(pages, 3)

        let withImage = ReportSnapshot(period: period, comparison: comparison, jobName: nil, includeAttachments: true)
        let jpeg = try XCTUnwrap(Media.sampleProof())
        XCTAssertEqual(try pageCount(withImage.pdf(pictures: [proof.id: jpeg])), pages + 1)
    }

    private func pageCount(_ data: Data) throws -> Int {
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        return try XCTUnwrap(CGPDFDocument(provider)).numberOfPages
    }

    func testCsvNoteIsOptInAndEscapedAsOneCell() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let job = Job()
        let period = PayPeriod.current(start, job: job, zone: .gmt)
        var shift = Shift(job: job, start: start, end: start.addingTimeInterval(3600), zone: .gmt)
        let note = " =SUM(1,2), \"private\"\r\nsecond line"
        shift.setNote(note)
        let next = Shift(job: job, start: start.addingTimeInterval(3600), end: start.addingTimeInterval(7200), zone: .gmt)
        let comparison = Comparison(shifts: [shift, next], entries: PeriodEntries(mode: .total), period: period)
        var report = ReportSnapshot(period: period, comparison: comparison, jobName: nil, includeAttachments: false)
        let heading = report.detailHeader.map(ReportSnapshot.csvField).joined(separator: ",")
        let noteHeading = ReportSnapshot.csvField(L.t("Note"))

        let without = try XCTUnwrap(String(data: report.csv(), encoding: .utf8))
        XCTAssertTrue(without.contains(heading + "\r\n"))
        XCTAssertFalse(without.contains("private"))
        report.includeNotes = true
        let with = try XCTUnwrap(String(data: report.csv(), encoding: .utf8))
        XCTAssertTrue(with.contains(heading + "," + noteHeading + "\r\n"))
        XCTAssertTrue(with.contains("\"' =SUM(1,2), \"\"private\"\"\r\nsecond line\"\r\n"))
        XCTAssertTrue(with.hasSuffix(",\"\"\r\n"))
        XCTAssertEqual(ReportSnapshot.csvField("\r\nordinary text"), "\"'\r\nordinary text\"")
    }

    func testPdfNotesAreOptInAndContinueAcrossPages() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let job = Job()
        let period = PayPeriod.current(start, job: job, zone: .gmt)
        var shift = Shift(job: job, start: start, end: start.addingTimeInterval(3600), zone: .gmt)
        shift.setNote("PrivateNoteStart" + String(repeating: "\nline", count: 90) + "\nPrivateNoteEnd")
        let comparison = Comparison(shifts: [shift], entries: PeriodEntries(), period: period)
        var report = ReportSnapshot(period: period, comparison: comparison, jobName: nil, includeAttachments: false)

        let without = try XCTUnwrap(PDFDocument(data: report.pdf()))
        XCTAssertFalse(try XCTUnwrap(without.string).contains("PrivateNoteStart"))
        report.includeNotes = true
        let with = try XCTUnwrap(PDFDocument(data: report.pdf()))
        let text = try XCTUnwrap(with.string)
        XCTAssertTrue(text.contains("PrivateNoteStart"))
        XCTAssertTrue(text.contains("PrivateNoteEnd"))
        XCTAssertGreaterThanOrEqual(with.pageCount, without.pageCount + 2)
    }

    func testShiftNoteDoesNotChangeAnonymousShareContent() throws {
        let now = Date()
        var ledger = Ledger(at: now)
        var shift = Shift(job: ledger.job, start: now.addingTimeInterval(-3600), end: now, zone: .gmt)
        shift.recovery = Recovery(confirmedAt: now, minutes: 30, amount: 20, currency: "USD")
        ledger.put(shift)
        func card(from ledger: Ledger) -> AnonymousCard {
            AnonymousCard.recovered(from: AnonymousCard.monthlyRecoveries(in: ledger, at: now), currency: "USD", storeURL: nil)
        }
        let without = card(from: ledger)
        let privateText = "Private shift note"
        shift.setNote(privateText)
        ledger.put(shift)
        let with = card(from: ledger)
        XCTAssertEqual(with.headline, without.headline)
        XCTAssertEqual(with.value, without.value)
        XCTAssertEqual(with.caption, without.caption)
        XCTAssertFalse(with.caption.contains(privateText))
        XCTAssertEqual(with.png(), without.png())
    }

    func testAnonymousCardHasExactDimensionsAndNoMetadataInputs() throws {
        let card = AnonymousCard(content: .recovered(minutes: 210, amount: 52, currency: "USD"), storeURL: nil)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(card.png() as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth as String] as? Int, 1080)
        XCTAssertEqual(properties[kCGImagePropertyPixelHeight as String] as? Int, 1350)
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary as String])
        XCTAssertTrue(card.caption.contains(AnonymousCard.tags))
    }
}
