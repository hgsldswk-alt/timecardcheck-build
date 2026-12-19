import SwiftUI
import UIKit

struct SharePayload: Identifiable {
    let id = UUID()
    let url: URL
    let caption: String?
}

struct ActivitySheet: UIViewControllerRepresentable {
    let payload: SharePayload
    var completion: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        var items: [Any] = [payload.url]
        if let caption = payload.caption { items.append(caption) }
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in
            DispatchQueue.main.async { completion(completed) }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

@MainActor
final class ShareSession: ObservableObject {
    @Published var payload: SharePayload?
    @Published var requested = false
    @Published var busy = false
    private var folder: URL?

    func prepare(fileName: String, caption: String? = nil, generate: @escaping @Sendable () async throws -> Data) async throws {
        guard !busy, payload == nil else { return }
        busy = true
        requested = false
        defer { busy = false }
        let file = try await Task.detached(priority: .utility) {
            Media.cleanAbandonedExports()
            let folder = try Media.folder()
            let file = folder.appendingPathComponent(fileName)
            do {
                let data = try await generate()
                guard !data.isEmpty else { throw LedgerError.storage }
                try data.write(to: file, options: .atomic)
                return file
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        }.value
        folder = file.deletingLastPathComponent()
        if Launch.uiTesting {
            requested = true
            clear()
        } else {
            payload = SharePayload(url: file, caption: caption)
        }
    }

    func clear() {
        payload = nil
        guard let folder else { return }
        self.folder = nil
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) }
    }
}

struct ShareStatus: View {
    @ObservedObject var session: ShareSession
    var body: some View {
        if session.busy { ProgressView() }
        if session.requested {
            Text(L.t("Share content ready")).font(.caption).accessibilityIdentifier("share.requested")
        }
    }
}

struct ExportPage: View {
    @EnvironmentObject private var model: AppModel
    let ledger: Ledger
    let period: PayPeriod
    let close: () -> Void
    @StateObject private var session = ShareSession()
    @State private var includeAttachments = false
    @State private var includeName = false
    @State private var includeNotes = false
    @State private var photo: Attachment?

    private var snapshot: ReportSnapshot {
        let key = ledger.entryKey(period, jobID: ledger.job.id)
        return ReportSnapshot(period: period,
                              comparison: Comparison(shifts: ledger.completed(period, jobID: ledger.job.id),
                                                     entries: ledger.entries[key] ?? PeriodEntries(), period: period),
                              jobName: includeName ? ledger.job.name : nil,
                              includeAttachments: includeAttachments, includeNotes: includeNotes)
    }

    var body: some View {
        Page {
            Heading(title: L.t("Export comparison"), subtitle: L.t("Review before sharing"),
                    trailing: AnyView(Action(title: L.t("Close"), id: "export.close", compact: true, run: close)))
            preview
            HStack {
                Action(title: L.t("Share PDF"), id: "export.pdf", primary: true) { share(pdf: true) }
                Action(title: L.t("Share CSV"), id: "export.csv") { share(pdf: false) }
            }.disabled(session.busy)
            ShareStatus(session: session)
            Toggle(L.t("Include job name"), isOn: $includeName).accessibilityIdentifier("export.name")
            Toggle(L.t("Include notes"), isOn: $includeNotes).accessibilityIdentifier("export.notes")
            Toggle(L.t("Include screenshots in PDF"), isOn: $includeAttachments).accessibilityIdentifier("export.attachments")
                .disabled(snapshot.shiftRows.allSatisfy { $0.shift.attachments.isEmpty })
            let notes = snapshot.noteRows
            if !notes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L.t("Shift notes")).font(.headline)
                    ForEach(notes) { row in
                        if let note = row.shift.note {
                            Text(row.label).font(.caption.bold())
                            Text(verbatim: note).font(.subheadline)
                        }
                    }
                }.panel(padding: 10)
            }
            if includeAttachments {
                ForEach(snapshot.shiftRows) { row in
                    ForEach(row.shift.attachments) { attachment in
                        Button { photo = attachment } label: {
                            VStack(alignment: .leading) {
                                Text(row.label).font(.caption)
                                ProofImage(attachment: attachment, maximumHeight: 105)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("export.screenshot." + attachment.id.uuidString)
                    }
                }
            }
        }
        .sheet(item: $session.payload, onDismiss: { session.clear() }) { payload in
            ActivitySheet(payload: payload) { completed in
                if completed { model.sharingCompleted() }
                session.clear()
            }
        }
        .sheet(item: $photo) { attachment in
            Page {
                EditorHeader(title: L.t("Screenshot"))
                ProofImage(attachment: attachment, maximumHeight: 600)
            }
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(snapshot.heading).font(.headline)
            Text(snapshot.periodLabel + " · " + snapshot.period.zone).font(.caption)
            if let name = snapshot.jobName { Text(name).font(.subheadline) }
            Grid(alignment: .trailing, horizontalSpacing: 6, verticalSpacing: 6) {
                GridRow {
                    ForEach(Array(snapshot.header.prefix(4).enumerated()), id: \.offset) { index, label in
                        Text(label).font(.caption2.bold())
                            .frame(maxWidth: index == 0 ? .infinity : nil, alignment: .leading)
                            .gridColumnAlignment(index == 0 ? .leading : .trailing)
                    }
                }
                ForEach(Array(snapshot.rows.enumerated()), id: \.offset) { _, fields in
                    Divider().gridCellUnsizedAxes(.horizontal)
                    reportRow(fields)
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                reportRow(snapshot.totals)
            }
            Divider()
            LineItem(label: L.t("Compared shifts"), value: snapshot.coverage)
            LineItem(label: L.t("Est. gross difference"), value: snapshot.comparison.estimateText)
            Text(snapshot.explanation).font(.caption2).foregroundStyle(Theme.muted)
        }.panel(padding: 10)
    }

    private func reportRow(_ fields: [String]) -> some View {
        GridRow {
            ForEach(Array(fields.prefix(4).enumerated()), id: \.offset) { index, value in
                Text(value).font(.caption.monospacedDigit())
                    .foregroundStyle(index == 3 && value.hasPrefix("−") ? Theme.short : Theme.ink)
            }
        }
    }

    private func share(pdf: Bool) {
        guard model.hasPro else { model.paywall = true; return }
        let data = snapshot
        let disk = model.disk
        Task {
            do {
                try await session.prepare(fileName: pdf ? "time-card-comparison.pdf" : "time-card-comparison.csv") {
                    guard pdf else { return data.csv() }
                    let ids = data.includeAttachments ? data.shiftRows.flatMap { $0.shift.attachments.map(\.id) } : []
                    let pictures = ids.isEmpty ? [:] : try await disk.pictures(ids)
                    return data.pdf(pictures: pictures)
                }
            } catch { model.error = L.t("Could not create the export.") }
        }
    }
}

struct ShareCardPage: View {
    @EnvironmentObject private var model: AppModel
    let ledger: Ledger
    let milestone: Bool
    let close: () -> Void
    @StateObject private var session = ShareSession()
    @State private var currency: String?
    @State private var image: UIImage?
    @State private var setup = false
    @State private var showMilestone = false
    @State private var copied = false

    private var recoveries: [Recovery] {
        AnonymousCard.monthlyRecoveries(in: ledger, at: model.now)
    }

    private var currencies: [String] { Set(recoveries.map(\.currency)).sorted() }
    private var weeks: Int { ledger.streak(ending: model.now) }
    private var card: AnonymousCard? {
        let url = ImageFiles.storeURL(id: Bundle.main.object(forInfoDictionaryKey: "APP_STORE_ID") as? String)
        if milestone || showMilestone {
            return weeks >= 4 ? AnonymousCard(content: .milestone(weeks: weeks), storeURL: url) : nil
        }
        guard let currency = currency ?? (currencies.count == 1 ? currencies.first : nil) else { return nil }
        return AnonymousCard.recovered(from: recoveries, currency: currency, storeURL: url)
    }

    var body: some View {
        Page {
            Heading(title: L.t("Share card"), subtitle: L.t("Anonymous preview"),
                    trailing: AnyView(Action(title: L.t("Close"), id: "card.close", compact: true, run: close)))
            if !milestone && !showMilestone && currencies.count > 1 {
                Picker(L.t("Currency"), selection: $currency) {
                    Text(L.t("Choose a currency")).tag(String?.none)
                    ForEach(currencies, id: \.self) { Text($0).tag(Optional($0)) }
                }.accessibilityIdentifier("card.currency")
            }
            if let image, let card {
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 310)
                    .frame(maxWidth: .infinity).accessibilityLabel(card.headline + " " + card.value)
            } else if card != nil {
                ProgressView().frame(maxWidth: .infinity, minHeight: 150)
            } else if recoveries.isEmpty {
                Text(L.t("No confirmed corrections this month.")).font(.subheadline).panel()
            }
            if let card {
                Action(title: L.t("Share image"), id: "card.share", primary: true) {
                    Task {
                        do { try await session.prepare(fileName: "time-card-check.png", caption: card.caption) { card.png() } }
                        catch { model.error = L.t("Could not create the share image.") }
                    }
                }.disabled(session.busy || image == nil)
                Action(title: L.t("Copy caption"), id: "card.caption") {
                    if !Launch.uiTesting { UIPasteboard.general.string = card.caption }
                    copied = true
                }
                if copied { Text(L.t("Copied")).font(.caption).accessibilityIdentifier("card.copied") }
            }
            ShareStatus(session: session)
            HStack {
                Action(title: L.t("Copy job setup"), id: "card.setup") { setup = true }
                if !milestone && weeks >= 4 {
                    Action(title: L.t(showMilestone ? "Confirmed correction" : "4-week card"), id: "card.milestone") {
                        showMilestone.toggle()
                    }
                }
            }
            RelatedTools()
        }
        .sheet(isPresented: $setup) { SendCodePage(job: ledger.job) }
        .sheet(item: $session.payload, onDismiss: { session.clear() }) { payload in
            ActivitySheet(payload: payload) { completed in
                if completed { model.sharingCompleted() }
                session.clear()
            }
        }
        .task(id: card?.caption) {
            image = nil
            guard let card else { return }
            let output = await Task.detached(priority: .utility) { UIImage(data: card.png())?.preparingForDisplay() }.value
            if !Task.isCancelled { image = output }
        }
    }
}

struct SendCodePage: View {
    let job: Job
    @State private var includeName = false
    @State private var includeRate = false
    @State private var copied = false
    @StateObject private var session = ShareSession()

    private var code: JobCode {
        JobCode(alias: includeName ? job.name : nil, rate: includeRate ? job.rate(at: Date()) : nil,
                period: job.period, anchor: job.anchor, rounding: job.rounding)
    }

    var body: some View {
        Page {
            EditorHeader(title: L.t("Copy job setup"))
            Toggle(L.t("Include job name"), isOn: $includeName).accessibilityIdentifier("code.name")
            Toggle(L.t("Include hourly rate"), isOn: $includeRate).accessibilityIdentifier("code.rate")
                .disabled(job.rate(at: Date()) == nil)
            CodePreview(code: code)
            if let value = try? code.encode() {
                Action(title: L.t("Copy code"), id: "code.copy", primary: true) {
                    if !Launch.uiTesting { UIPasteboard.general.string = value }
                    copied = true
                }
                Action(title: L.t("Share setup file"), id: "code.file") {
                    Task {
                        try? await session.prepare(fileName: "time-card-job.txt") { Data(value.utf8) }
                    }
                }.disabled(session.busy)
                if copied { Text(L.t("Copied")).font(.caption).accessibilityIdentifier("code.copied") }
                ShareStatus(session: session)
            }
        }
        .sheet(item: $session.payload, onDismiss: { session.clear() }) { payload in
            ActivitySheet(payload: payload) { _ in session.clear() }
        }
    }
}

struct ImportCodePage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let code: JobCode
    let current: Job
    @State private var newJob = false
    @State private var issue: String?

    var body: some View {
        Page {
            EditorHeader(title: L.t("Import job setup"))
            CodePreview(code: code)
            Picker(L.t("Import into"), selection: $newJob) {
                Text(L.t("Update selected job") + " · " + current.name).tag(false)
                Text(L.t("Create a new job")).tag(true)
            }.accessibilityIdentifier("import.target")
            if let issue { Text(issue).font(.subheadline) }
            Action(title: L.t("Import"), id: "code.import", primary: true) { Task { await save() } }
        }
    }

    private func save() async {
        let new = newJob
        let now = model.now
        let code = code
        if await model.save({ ledger in
            let pro = ledger.entitlement.hasPro(at: now)
            guard !new || pro else { throw LedgerError.locked }
            let index = ledger.jobs.firstIndex { $0.id == current.id }
            guard new || index != nil else { throw LedgerError.stale }
            if !new && index != 0 && !pro { throw LedgerError.locked }
            var job = new ? Job() : ledger.jobs[index!]
            if let alias = code.alias { job.alias = alias }
            if let rate = code.rate {
                if !pro { job.rates = [] }
                job.rates.removeAll { $0.effective == rate.effective }
                job.rates.append(rate)
            }
            job.period = code.period
            job.anchor = code.anchor
            if pro { job.rounding = code.rounding }
            if new { ledger.jobs.append(job) } else if let index { ledger.jobs[index] = job }
            ledger.selectedJob = job.id
        }) { dismiss() } else { issue = model.error }
    }
}

struct CodePreview: View {
    let code: JobCode
    var body: some View {
        VStack(spacing: 8) {
            if let name = code.alias { LineItem(label: L.t("Job name"), value: name) }
            if let rate = code.rate {
                LineItem(label: L.t("Hourly rate"), value: Format.money(rate.amount, rate.currency) + " " + rate.currency)
                LineItem(label: L.t("Rate effective date"), value: Format.day(rate.effective))
            }
            LineItem(label: L.t("Pay cycle"), value: code.period.label)
            if let anchor = code.anchor {
                LineItem(label: L.t("First day of a pay period"), value: Format.day(anchor))
            }
            if let rule = code.rounding {
                LineItem(label: L.t("Rounding rule"), value: L.f("%@ min", String(rule.interval)))
                LineItem(label: L.t("Clock in"), value: rule.start.label)
                LineItem(label: L.t("Clock out"), value: rule.end.label)
            }
        }.panel()
    }
}
