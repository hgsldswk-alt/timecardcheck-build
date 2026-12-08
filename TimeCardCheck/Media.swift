import CoreText
import UIKit

enum Media {
    static func sanitize(_ data: Data) -> Data? { ImageFiles.cleanJPEG(data) }

    static func sampleProof() -> Data? {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 196), format: imageFormat())
        return renderer.jpegData(withCompressionQuality: 0.9) { context in
            UIColor(red: 0.93, green: 0.95, blue: 0.97, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 196))
            text(L.t("Time clock confirmation"), in: CGRect(x: 22, y: 22, width: 550, height: 64), size: 28, bold: true)
            text(L.t("Clock out recorded") + "   17:27", in: CGRect(x: 22, y: 91, width: 550, height: 42), size: 25)
            text(L.t("Sample screenshot"), in: CGRect(x: 22, y: 151, width: 550, height: 34), size: 19)
        }
    }

    static func imageFormat() -> UIGraphicsImageRendererFormat {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return format
    }

    static let ink = UIColor(red: 22/255, green: 38/255, blue: 53/255, alpha: 1)
    static let blue = UIColor(red: 35/255, green: 92/255, blue: 134/255, alpha: 1)
    static let paper = UIColor(red: 250/255, green: 250/255, blue: 247/255, alpha: 1)

    static func text(_ value: String, in bounds: CGRect, size: CGFloat, bold: Bool = false,
                     color: UIColor = ink, alignment: NSTextAlignment = .left) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        (value as NSString).draw(in: bounds, withAttributes: [
            .font: UIFont.systemFont(ofSize: size, weight: bold ? .bold : .regular),
            .foregroundColor: color, .paragraphStyle: style
        ])
    }

    static func folder() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TimeCardExports", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return folder
    }

    static func cleanAbandonedExports() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TimeCardExports", isDirectory: true)
        if let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey]) {
            let cutoff = Date().addingTimeInterval(-86_400)
            for file in files {
                if let created = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate, created < cutoff {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }
}

struct ReportSnapshot {
    let period: PayPeriod
    let comparison: Comparison
    let jobName: String?
    let includeAttachments: Bool
    var includeNotes = false

    var heading: String { L.t("Time card comparison") }
    var coverage: String { L.f("%@ of %@", String(comparison.coverage), String(comparison.totalShifts)) }

    var periodLabel: String {
        let fmt = DateFormatter()
        fmt.timeZone = period.zoneValue
        fmt.dateStyle = .medium
        return fmt.string(from: period.start) + " – " + fmt.string(from: period.lastDay)
    }

    var header: [String] {
        [L.t("Shift"), L.t("Your log"), L.t("Employer"), L.t("Difference"), L.t("Hourly rate"), L.t("Screenshots")]
    }

    var detailHeader: [String] {
        [L.t("Shift"), L.t("Time zone"), L.t("Clock in"), L.t("Clock out"), L.t("Actual unpaid break"),
         L.t("Net time"), L.t("Hourly rate"), L.t("Screenshots")]
    }

    var payrollHeader: [String] {
        [L.t("Shift"), L.t("Clock in"), L.t("Clock out"), L.t("Break deduction"), L.t("Net time")]
    }

    var explanation: String {
        L.t("Employer reported minus personal log. Estimated gross difference uses the saved rates for comparable shifts.")
    }

    var rows: [[String]] {
        comparison.rows.enumerated().map { index, row in
            let title: String
            if comparison.mode == .total {
                title = L.t("Period total")
            } else if let shift = row.shifts.first {
                title = "\(index + 1). " + Format.day(PayPeriod.accountingDay(for: shift, zone: period.zoneValue), period.zoneValue)
            } else {
                title = "—"
            }
            return [title, Format.duration(row.personal),
                    row.employer.map { Format.duration($0.seconds) } ?? L.t("Not entered"),
                    row.delta.map { Format.duration($0, signed: true) } ?? "—",
                    rateLabel(row.shifts),
                    String(row.shifts.reduce(0) { $0 + $1.attachments.count })]
        }
    }

    var totals: [String] {
        [L.t("Compared total"), Format.duration(comparison.personal), Format.duration(comparison.employer),
         comparison.compared.isEmpty ? "—" : Format.duration(comparison.delta, signed: true), "", ""]
    }

    struct ShiftRow: Identifiable {
        var label: String
        var shift: Shift
        var id: UUID { shift.id }
    }

    var shiftRows: [ShiftRow] {
        comparison.rows.enumerated().flatMap { index, row in
            row.shifts.enumerated().map { sub, shift in
                let groupNumber = comparison.mode == .total ? "" : "\(index + 1)."
                let day = Format.day(PayPeriod.accountingDay(for: shift, zone: period.zoneValue), period.zoneValue)
                return ShiftRow(label: "\(groupNumber)\(sub + 1)  " + day, shift: shift)
            }
        }
    }

    var noteRows: [ShiftRow] {
        includeNotes ? shiftRows.filter { $0.shift.note != nil } : []
    }

    var payrollRows: [[String]] {
        zip(rows, comparison.rows).compactMap { labels, row in
            guard let entry = row.employer, let start = entry.start, let end = entry.end,
                  let deduction = entry.breakMinutes, let shift = row.shifts.first else { return nil }
            return [labels[0], stamp(start, shift.timeZone), stamp(end, shift.timeZone),
                    L.f("%@ min", String(deduction)), Format.duration(entry.seconds)]
        }
    }

    var details: [[String]] { shiftRows.map(detail) }

    private func detail(for row: ShiftRow) -> [String] {
        let shift = row.shift
        return [row.label, shift.zone, stamp(shift.start, shift.timeZone),
                stamp(shift.end ?? shift.start, shift.timeZone),
                L.f("%@ min", String(Int(shift.unpaid(at: shift.end ?? shift.start) / 60))),
                Format.duration(shift.net), rateLabel([shift]), String(shift.attachments.count)]
    }

    private func stamp(_ date: Date, _ zone: TimeZone) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = zone
        return formatter.string(from: date)
    }

    private func rateLabel(_ shifts: [Shift]) -> String {
        guard let rate = shifts.first?.rate else { return L.t("Unavailable") }
        guard shifts.allSatisfy({ $0.rate?.amount == rate.amount && $0.rate?.currency == rate.currency })
        else { return L.t("Mixed") }
        return Format.money(rate.amount, rate.currency) + " " + rate.currency
    }

    func csv() -> Data {
        var output: [[String]] = [[heading], [L.t("Period"), periodLabel], [L.t("Time zone"), period.zone],
                                  [L.t("Compared shifts"), coverage], [L.t("Est. gross difference"), comparison.estimateText],
                                  [L.t("Short subtotal"), Format.duration(comparison.short, signed: true)],
                                  [L.t("Extra subtotal"), Format.duration(comparison.extra, signed: true)], [explanation]]
        if let jobName { output.insert([L.t("Job name"), jobName], at: 1) }
        let columns = includeNotes ? detailHeader + [L.t("Note")] : detailHeader
        output += [header] + rows + [totals, [], columns]
        output += shiftRows.map { row in
            let fields = detail(for: row)
            return includeNotes ? fields + [row.shift.note ?? ""] : fields
        }
        if !payrollRows.isEmpty { output += [[], [L.t("Employer entry")], payrollHeader] + payrollRows }
        let body = output.map { $0.map(Self.csvField).joined(separator: ",") }.joined(separator: "\r\n")
        return Data(("\u{FEFF}" + body + "\r\n").utf8)
    }

    static func csvField(_ value: String) -> String {
        let initial = value.drop(while: { $0.isWhitespace || $0.isNewline }).first
        let dangerous = initial.map { "=+-@".contains($0) } ?? false
        let leadingControl = value.utf8.first.map { [0, 9, 10, 13].contains($0) } ?? false
        let safe = dangerous || leadingControl ? "'" + value : value
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    func pdf(pictures: [UUID: Data] = [:]) -> Data {
        let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        return UIGraphicsPDFRenderer(bounds: bounds).pdfData { ctx in
            var y: CGFloat = 0
            func page(_ title: String) {
                ctx.beginPage()
                Media.text(title, in: CGRect(x: 36, y: 32, width: 540, height: 27), size: 20, bold: true)
                Media.text(periodLabel + " · " + period.zone, in: CGRect(x: 36, y: 65, width: 540, height: 23), size: 11)
                let caption = L.t("Compared shifts") + " " + coverage
                Media.text(caption, in: CGRect(x: 36, y: 90, width: 540, height: 24), size: 11)
                if let jobName {
                    Media.text(jobName, in: CGRect(x: 36, y: 115, width: 540, height: 24), size: 11)
                }
                y = 142
            }

            func drawRow(_ values: [String], widths: [CGFloat], bold: Bool = false) {
                var x: CGFloat = 36
                for (index, value) in values.enumerated() {
                    Media.text(value, in: CGRect(x: x + 4, y: y + 3, width: widths[index] - 8, height: 36),
                               size: 9.5, bold: bold, alignment: index == 0 ? .left : .right)
                    x += widths[index]
                }
                let cg = ctx.cgContext
                cg.setStrokeColor(UIColor(white: 0.84, alpha: 1).cgColor)
                cg.move(to: CGPoint(x: 36, y: y + 42))
                cg.addLine(to: CGPoint(x: 576, y: y + 42))
                cg.strokePath()
                y += 43
            }

            func section(_ title: String, columns: [String], values: [[String]], widths: [CGFloat]) {
                page(title)
                drawRow(columns, widths: widths, bold: true)
                for row in values {
                    if y > 686 {
                        page(title)
                        drawRow(columns, widths: widths, bold: true)
                    }
                    drawRow(row, widths: widths)
                }
            }

            func drawNotes(_ notes: [ShiftRow]) {
                let title = L.t("Shift notes")
                page(title)
                for row in notes {
                    guard let note = row.shift.note else { continue }
                    let style = NSMutableParagraphStyle()
                    style.lineBreakMode = .byCharWrapping
                    let text = NSAttributedString(string: note, attributes: [
                        .font: UIFont.systemFont(ofSize: 11), .foregroundColor: Media.ink, .paragraphStyle: style
                    ])
                    let setter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
                    var offset = 0
                    while offset < text.length {
                        if y > 686 { page(title) }
                        Media.text(row.label, in: CGRect(x: 36, y: y, width: 540, height: 18), size: 11, bold: true)
                        y += 20
                        let remaining = CFRange(location: offset, length: 0)
                        let size = CTFramesetterSuggestFrameSizeWithConstraints(
                            setter, remaining, nil, CGSize(width: 540, height: CGFloat.greatestFiniteMagnitude), nil
                        )
                        let height = min(750 - y, ceil(size.height) + 6)
                        let path = CGPath(rect: CGRect(x: 0, y: 0, width: 540, height: height), transform: nil)
                        let frame = CTFramesetterCreateFrame(setter, remaining, path, nil)
                        let visible = CTFrameGetVisibleStringRange(frame)
                        guard visible.length > 0 else { break }
                        let cg = ctx.cgContext
                        cg.saveGState()
                        cg.translateBy(x: 36, y: y + height)
                        cg.scaleBy(x: 1, y: -1)
                        cg.textMatrix = .identity
                        CTFrameDraw(frame, cg)
                        cg.restoreGState()
                        y += height + 12
                        offset = visible.location + visible.length
                        if offset < text.length { page(title) }
                    }
                }
            }

            let compareWidths: [CGFloat] = [104, 81, 81, 82, 109, 83]
            section(heading, columns: header, values: rows + [totals], widths: compareWidths)
            if y > 635 {
                page(heading)
                drawRow(header, widths: compareWidths, bold: true)
                drawRow(totals, widths: compareWidths, bold: true)
            }
            Media.text(L.t("Est. gross difference") + "  " + comparison.estimateText,
                       in: CGRect(x: 36, y: y + 12, width: 540, height: 18), size: 12, bold: true)
            Media.text(explanation, in: CGRect(x: 36, y: y + 36, width: 540, height: 45), size: 10)
            if comparison.mode == .shift {
                let subtotals = L.t("Short subtotal") + " " + Format.duration(comparison.short, signed: true) +
                    "   ·   " + L.t("Extra subtotal") + " " + Format.duration(comparison.extra, signed: true)
                Media.text(subtotals, in: CGRect(x: 36, y: y + 70, width: 540, height: 25), size: 10)
            }
            if !details.isEmpty {
                section(L.t("Your log"), columns: detailHeader, values: details, widths: [67, 93, 57, 57, 70, 54, 89, 53])
            }
            if !payrollRows.isEmpty {
                section(L.t("Employer entry"), columns: payrollHeader, values: payrollRows, widths: [122, 100, 100, 109, 109])
            }
            let notes = noteRows
            if !notes.isEmpty { drawNotes(notes) }
            if includeAttachments {
                for row in shiftRows {
                    for (index, attachment) in row.shift.attachments.enumerated() {
                        guard let data = pictures[attachment.id], let image = UIImage(data: data) else { continue }
                        page(L.t("Screenshot appendix"))
                        Media.text(row.label + " · " + L.f("Screenshot %@", String(index + 1)),
                                   in: CGRect(x: 36, y: 142, width: 540, height: 25), size: 12, bold: true)
                        let scale = min(540 / image.size.width, 560 / image.size.height)
                        image.draw(in: CGRect(x: 36, y: 177, width: image.size.width * scale, height: image.size.height * scale))
                    }
                }
            }
        }
    }
}

struct AnonymousCard {
    enum Content {
        case recovered(minutes: Int, amount: Decimal, currency: String)
        case milestone(weeks: Int)
    }

    let content: Content
    let storeURL: URL?
    static let tags = "#timecard #wagetheft"

    static func monthlyRecoveries(in ledger: Ledger, at date: Date) -> [Recovery] {
        let calendar = Calendar.current
        return ledger.shifts.compactMap(\.recovery).filter {
            calendar.isDate($0.confirmedAt, equalTo: date, toGranularity: .month)
        }
    }

    static func recovered(from recoveries: [Recovery], currency: String, storeURL: URL?) -> AnonymousCard {
        let filtered = recoveries.filter { $0.currency == currency }
        return AnonymousCard(content: .recovered(minutes: filtered.reduce(0) { $0 + $1.minutes },
                                                 amount: filtered.reduce(0) { $0 + $1.amount }, currency: currency),
                             storeURL: storeURL)
    }

    var headline: String {
        switch content {
        case .recovered: L.t("I got back")
        case .milestone: L.t("Keep your own record")
        }
    }

    var value: String {
        switch content {
        case .recovered(let minutes, let amount, let currency):
            let hours = (Decimal(minutes) / 60).formatted(.number.precision(.fractionLength(0...2)))
            return L.f("%@ hours", hours) + "\n= " + Format.money(amount, currency) + " " + currency
        case .milestone(let weeks): return L.f("%@ weeks logged", String(weeks))
        }
    }

    var caption: String {
        switch content {
        case .recovered(let minutes, let amount, let currency):
            let hours = (Decimal(minutes) / 60).formatted(.number.precision(.fractionLength(0...2)))
            return L.f("I kept my own time card. This month I got back %@ hours and %@. %@", hours,
                       Format.money(amount, currency) + " " + currency, Self.tags)
        case .milestone(let weeks):
            return L.f("I kept my own time card for %@ weeks. %@", String(weeks), Self.tags)
        }
    }

    func png() -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1080, height: 1350), format: Media.imageFormat())
        return renderer.pngData { ctx in
            Media.paper.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1080, height: 1350))
            UIColor(red: 233/255, green: 243/255, blue: 251/255, alpha: 1).setFill()
            ctx.cgContext.addPath(CGPath(roundedRect: CGRect(x: 54, y: 54, width: 972, height: 1242),
                                         cornerWidth: 44, cornerHeight: 44, transform: nil))
            ctx.cgContext.fillPath()
            Media.text(L.t("Time Card Check"), in: CGRect(x: 102, y: 110, width: 850, height: 120), size: 48, bold: true, color: Media.blue)
            Media.text(headline, in: CGRect(x: 102, y: 310, width: 865, height: 150), size: 72, bold: true)
            Media.text(value, in: CGRect(x: 102, y: 491, width: 865, height: 360), size: 86, bold: true)
            if case .recovered = content {
                Media.text(L.t("This month"), in: CGRect(x: 102, y: 870, width: 865, height: 56), size: 36)
            }
            Media.blue.withAlphaComponent(0.25).setFill()
            ctx.fill(CGRect(x: 102, y: 984, width: 876, height: 2))
            Media.text(Self.tags, in: CGRect(x: 102, y: 1155, width: 595, height: 75), size: 40, bold: true, color: Media.blue)
            let box = CGRect(x: 768, y: 1025, width: 210, height: 210)
            if let storeURL, let qr = ImageFiles.qr(for: storeURL) {
                ctx.cgContext.interpolationQuality = .none
                qr.draw(in: box)
            } else {
                UIColor.white.setFill()
                ctx.fill(box)
                Media.text(L.t("Download QR placeholder"), in: box.insetBy(dx: 14, dy: 46), size: 31, alignment: .center)
            }
        }
    }
}
