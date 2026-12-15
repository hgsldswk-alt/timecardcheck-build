import PhotosUI
import SwiftUI
import UIKit

struct NumberInput: View {
    let title: String
    @Binding var value: Int
    let id: String

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, value: $value, format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder).keyboardType(.numberPad)
                .multilineTextAlignment(.trailing).frame(maxWidth: 100)
                .accessibilityIdentifier(id)
        }
    }
}

extension View {
    func keyboardDone() -> some View {
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Action(title: L.t("Done"), id: "keyboard.done", compact: true) {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
        }
    }
}

struct ShiftPage: View {
    @EnvironmentObject private var model: AppModel
    let shift: Shift
    let job: Job?
    let period: PayPeriod
    let close: () -> Void
    let open: (Route) -> Void

    @State private var edit = false
    @State private var recover = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var picking = false
    @State private var fullImage: Attachment?
    @State private var removing: Attachment?
    @State private var importing = false
    @State private var noteDraft: String?
    @State private var noteSave: Task<Bool, Never>?
    @FocusState private var noteFocused: Bool

    private var employer: EmployerEntry? {
        var accountingPeriod = period
        let assigned = PayPeriod.accountingDay(for: shift, zone: period.zoneValue)
        if (assigned < period.start || assigned >= period.end), let job {
            accountingPeriod = PayPeriod.current(PayPeriod.accountingDay(for: shift, zone: job.timeZone), job: job)
        }
        let key = model.ledger?.entryKey(accountingPeriod, jobID: shift.jobID) ?? ""
        return model.ledger?.entries[key]?.shifts[shift.id.uuidString]
    }

    var body: some View {
        Page {
            personalPanel
            employerPanel
            attachmentsPanel
            if shift.end != nil {
                Action(title: L.t("Rounding preview"), id: "shift.rounding", primary: true) {
                    afterSavingNote { model.unlock { open(.rounding(shift.id)) } }
                }
                Action(title: L.t("Record correction"), id: "shift.recovery") { afterSavingNote { recover = true } }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            Heading(title: L.t("Shift details"),
                    subtitle: Format.day(shift.start, shift.timeZone, weekday: true) + " · " + (job?.name ?? L.t("Main job")),
                    trailing: AnyView(Action(title: L.t("Back"), id: "shift.back", compact: true) { afterSavingNote(close) }))
                .frame(maxWidth: 540).padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 8)
                .frame(maxWidth: .infinity).foregroundStyle(Theme.ink).background(Theme.paper)
        }
        .keyboardDone()
        .onChange(of: noteFocused) { _, focused in
            if !focused { Task { _ = await saveNote() } }
        }
        .sheet(isPresented: $edit) {
            if let job { ShiftEditor(job: job, period: period, existing: shift, now: model.now) }
        }
        .sheet(isPresented: $recover) { RecoveryEditor(shift: shift) }
        .sheet(item: $fullImage) { attachment in
            Page {
                EditorHeader(title: L.t("Screenshot"))
                ProofImage(attachment: attachment, maximumHeight: 600)
                Action(title: L.t("Remove screenshot"), id: "proof.remove") { removing = attachment }
            }
            .confirmationDialog(L.t("Remove screenshot"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
                Button(L.t("Remove"), role: .destructive) {
                    let attachmentID = attachment.id
                    let shiftID = shift.id
                    Task {
                        if await model.save(removingProofs: [attachmentID], { ledger in
                            guard let index = ledger.shifts.firstIndex(where: { $0.id == shiftID }) else { throw LedgerError.stale }
                            ledger.shifts[index].attachments.removeAll { $0.id == attachmentID }
                        }) { fullImage = nil }
                    }
                }
            }
        }
        .photosPicker(isPresented: $picking, selection: $selectedPhoto, matching: .images, preferredItemEncoding: .current)
        .onChange(of: selectedPhoto) { _, item in
            guard let item else { return }
            Task { await importPhoto(item) }
        }
    }

    private var personalPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L.t("Your log")).font(.headline)
                Spacer()
                Action(title: L.t("Edit"), id: "shift.edit", compact: true) { afterSavingNote { edit = true } }
            }
            LineItem(label: L.t("Clock in / clock out"), value: shiftTimes(shift))
            if let end = shift.end, !PayPeriod.calendar(shift.timeZone).isDate(shift.start, inSameDayAs: end) {
                Label(L.t("Overnight shift"), systemImage: "moon.stars").font(.caption.bold())
                    .accessibilityIdentifier("shift.overnight")
                OvernightBar(shift: shift, end: end)
                Text(Format.duration(shift.net)).font(.headline.monospacedDigit())
                    .accessibilityIdentifier("shift.overnightNet")
            }
            Divider()
            LineItem(label: L.t("Actual unpaid break"), value: L.f("%@ min", String(Int(shift.unpaid(at: shift.end ?? model.now) / 60))))
            Divider()
            LineItem(label: L.t("Net time"), value: Format.duration(shift.net(at: shift.end ?? model.now)))
            LineItem(label: L.t("Time zone"), value: shift.zone)
            LineItem(label: L.t("Accounting day"), value: Format.day(PayPeriod.accountingDay(for: shift, zone: period.zoneValue), period.zoneValue))
            HStack(alignment: .firstTextBaseline) {
                Text(L.t("Note")).font(.subheadline).foregroundStyle(Theme.muted).accessibilityHidden(true)
                TextField("", text: Binding(
                    get: { noteDraft ?? shift.note ?? "" },
                    set: { noteDraft = String($0.prefix(Shift.noteLimit)) }
                ), axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
                .focused($noteFocused)
                .disabled(noteSave != nil)
                .accessibilityLabel(L.t("Note"))
                .accessibilityIdentifier("shift.note")
            }
            if shift.suspicious == true {
                Divider()
                LineItem(label: L.t("Time suspicious"), value: L.t("The phone clock was changed around this punch."))
                    .accessibilityIdentifier("shift.suspicious")
            }
            if shift.manual || !shift.revisions.isEmpty || shift.suspicious == true {
                Divider()
                LineItem(label: L.t(shift.manual ? "Manually entered" : "Original punches"),
                         value: Format.time(shift.originalStart, shift.timeZone) + " – " +
                         (shift.originalEnd.map { Format.time($0, shift.timeZone) } ?? "—"))
                ForEach(shift.revisions) { item in
                    LineItem(label: Format.day(item.madeAt, shift.timeZone) + " · " + L.t("Previous times"),
                             value: Format.time(item.previousStart, shift.timeZone) + " – " +
                             (item.previousEnd.map { Format.time($0, shift.timeZone) } ?? "—"))
                    ForEach(item.previousBreaks) { interval in
                        LineItem(label: L.t(interval.paid ? "Paid break" : "Unpaid break"),
                                 value: Format.time(interval.start, shift.timeZone) + " – " +
                                 (interval.end.map { Format.time($0, shift.timeZone) } ?? "—"))
                    }
                    if let day = item.previousDay {
                        LineItem(label: L.t("Accounting day"), value: Format.day(day, period.zoneValue))
                    }
                    if let reason = item.reason {
                        LineItem(label: L.t("Reason"), value: reason)
                    }
                }
            }
        }.panel()
    }

    private var employerPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L.t("Employer entry")).font(.headline)
            LineItem(label: L.t("Net time entered"), value: employer.map { Format.duration($0.seconds) } ?? L.t("Not entered"))
            LineItem(label: L.t("Break deduction"), value: employer?.breakMinutes.map { L.f("%@ min", String($0)) } ?? L.t("Not entered"))
            if let employer {
                HStack {
                    Text(L.t("Difference")).font(.subheadline)
                    Spacer()
                    DeltaCell(seconds: employer.seconds - shift.net)
                }
            }
            if let recovery = shift.recovery {
                LineItem(label: L.t("Confirmed correction"),
                         value: Format.duration(Double(recovery.minutes * 60)) + " · " + Format.money(recovery.amount, recovery.currency))
            }
        }.panel()
    }

    private var attachmentsPanel: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(L.t("Screenshots") + " " + String(shift.attachments.count)).font(.headline)
                Spacer()
                Action(title: L.t("Add screenshot"), id: "shift.photo", compact: true) {
                    afterSavingNote { model.unlock { picking = true } }
                }
                .disabled(importing)
            }
            ForEach(Array(shift.attachments.enumerated()), id: \.element.id) { index, attachment in
                Button { afterSavingNote { fullImage = attachment } } label: {
                    ProofImage(attachment: attachment, maximumHeight: 112)
                        .frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel(L.t("Screenshot"))
                .accessibilityIdentifier("shift.attachment.\(index)")
            }
            if importing { ProgressView() }
            Text(L.t("Stored on this device.")).font(.caption).foregroundStyle(Theme.muted)
        }.panel()
    }

    private func afterSavingNote(_ action: @escaping () -> Void) {
        guard noteFocused || noteDraft != nil || noteSave != nil else {
            action()
            return
        }
        noteFocused = false
        Task {
            if await saveNote() { action() }
        }
    }

    @MainActor
    private func saveNote() async -> Bool {
        if let noteSave { return await noteSave.value }
        guard let draft = noteDraft else { return true }
        guard draft != (shift.note ?? "") else {
            noteDraft = nil
            return true
        }

        let id = shift.id
        let write = Task { @MainActor in
            while model.busy { try? await Task.sleep(for: .milliseconds(50)) }
            let saved = await model.save { ledger in
                guard let index = ledger.shifts.firstIndex(where: { $0.id == id }) else { throw LedgerError.stale }
                ledger.shifts[index].setNote(draft)
            }
            if saved { noteDraft = nil }
            noteSave = nil
            return saved
        }
        noteSave = write
        return await write.value
    }

    private func importPhoto(_ item: PhotosPickerItem) async {
        importing = true
        defer { importing = false; selectedPhoto = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let jpeg = await Task.detached(priority: .utility, operation: { Media.sanitize(data) }).value else {
                throw LedgerError.input
            }
            let id = shift.id
            let proof = Attachment()
            let time = model.now
            await model.save(addingProofs: [proof.id: jpeg]) { ledger in
                guard ledger.entitlement.hasPro(at: time) else { throw LedgerError.locked }
                guard let index = ledger.shifts.firstIndex(where: { $0.id == id }) else { throw LedgerError.stale }
                ledger.shifts[index].attachments.append(proof)
            }
        } catch { model.error = L.t("Could not save the screenshot.") }
    }
}

struct ProofImage: View {
    @EnvironmentObject private var model: AppModel
    let attachment: Attachment
    let maximumHeight: CGFloat
    @State private var image: UIImage?
    @State private var missing = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: maximumHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 8)).accessibilityHidden(true)
            } else if missing {
                Text(L.t("Could not load the screenshot.")).font(.caption).frame(minHeight: 48)
            } else {
                ProgressView().frame(minHeight: 48)
            }
        }
        .task(id: attachment.id) {
            let id = attachment.id
            let pictures = try? await model.disk.pictures([id])
            if let data = pictures?[id] {
                image = await Task.detached(priority: .utility) { UIImage(data: data)?.preparingForDisplay() }.value
            }
            missing = image == nil
        }
    }
}

struct ShiftEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let job: Job
    let period: PayPeriod
    let existing: Shift?
    @State private var start: Date
    @State private var end: Date
    @State private var breaks: [BreakInterval]
    @State private var manualDay: Bool
    @State private var day: Date
    @State private var issue: String?
    @State private var reason = ""

    init(job: Job, period: PayPeriod, existing: Shift? = nil, now: Date) {
        self.job = job
        self.period = period
        self.existing = existing
        let proposed = now.clamped(to: period.start...period.end.addingTimeInterval(-60))
        let start = existing?.start ?? proposed.addingTimeInterval(-8 * 3600).clamped(to: period.start...proposed)
        _start = State(initialValue: start)
        _end = State(initialValue: existing?.end ?? proposed)
        _breaks = State(initialValue: existing?.breaks ?? [])
        _manualDay = State(initialValue: existing?.assignedDay != nil)
        _day = State(initialValue: existing?.assignedDay ?? start)
    }

    private var active: Bool { existing != nil && existing?.end == nil }

    var body: some View {
        Page {
            EditorHeader(title: L.t(existing == nil ? "Add shift" : "Edit shift"))
            VStack(spacing: 8) {
                DatePicker(L.t("Clock in"), selection: $start).accessibilityIdentifier("shiftEditor.start")
                if !active { DatePicker(L.t("Clock out"), selection: $end).accessibilityIdentifier("shiftEditor.end") }
                LineItem(label: L.t("Time zone"), value: existing?.zone ?? period.zone)
            }
            .environment(\.timeZone, existing?.timeZone ?? period.zoneValue)
            .panel()
            breaksPanel
            VStack {
                Toggle(L.t("Choose accounting day"), isOn: $manualDay).accessibilityIdentifier("shiftEditor.assign")
                if manualDay { DatePicker(L.t("Accounting day"), selection: $day, displayedComponents: .date).accessibilityIdentifier("shiftEditor.day") }
            }
            .environment(\.timeZone, period.zoneValue).panel()
            if existing != nil {
                TextField(L.t("Reason for change (optional)"), text: $reason)
                    .frame(minHeight: 44).accessibilityIdentifier("shiftEditor.reason").panel()
            }
            if let issue { Text(issue).font(.caption) }
            Action(title: L.t("Save"), id: "shiftEditor.save", primary: true) { Task { await save() } }
                .disabled(model.busy)
        }
    }

    private var breaksPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L.t("Breaks")).font(.headline)
            ForEach($breaks) { $item in
                VStack {
                    DatePicker(L.t("Break start"), selection: $item.start).accessibilityIdentifier("shiftEditor.break.start")
                    if item.end != nil {
                        DatePicker(L.t("Break end"), selection: Binding(get: { item.end ?? item.start }, set: { item.end = $0 }))
                            .accessibilityIdentifier("shiftEditor.break.end")
                    }
                    Toggle(L.t("Paid break"), isOn: $item.paid).accessibilityIdentifier("shiftEditor.break.paid")
                    Action(title: L.t("Remove"), id: "shiftEditor.break.remove", compact: true) {
                        let id = item.id
                        breaks.removeAll { $0.id == id }
                    }
                    Divider()
                }
            }
            if breaks.last?.end != nil || breaks.isEmpty {
                Action(title: L.t("Add break"), id: "shiftEditor.break.add", compact: true) { appendBreak(minutes: 0) }
                if job.suggestedBreak > 0, breaks.isEmpty, existing == nil {
                    Action(title: L.f("Use %@ min break", String(job.suggestedBreak)), id: "shiftEditor.break.suggested", compact: true) {
                        appendBreak(minutes: job.suggestedBreak)
                    }
                }
            }
        }
        .environment(\.timeZone, existing?.timeZone ?? period.zoneValue)
        .panel()
    }

    private func appendBreak(minutes: Int) {
        let after = breaks.last?.end ?? start.addingTimeInterval(max(0, min(3 * 3600, end.timeIntervalSince(start) - Double(minutes * 60))))
        breaks.append(BreakInterval(start: after, end: after.addingTimeInterval(Double(minutes * 60))))
    }

    private func save() async {
        let now = model.now
        guard start <= now, active || end <= now, breaks.allSatisfy({ $0.start <= now && ($0.end ?? now) <= now }) else {
            issue = LedgerError.date.message
            return
        }
        var draft = existing ?? Shift(job: job, start: start, end: end, zone: period.zoneValue, manual: true)
        if let existing {
            draft.revisions.append(Revision(madeAt: now, previousStart: existing.start, previousEnd: existing.end,
                                            previousBreaks: existing.breaks, previousDay: existing.assignedDay,
                                            reason: reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : String(reason.prefix(200))))
        }
        draft.start = start
        draft.end = active ? nil : end
        draft.breaks = breaks
        draft.assignedDay = manualDay ? PayPeriod.calendar(period.zoneValue).startOfDay(for: day) : nil
        let previous = existing
        if await model.save({ ledger in
            if let previous {
                guard ledger.shifts.first(where: { $0.id == previous.id }) == previous else { throw LedgerError.stale }
            }
            try draft.validate(against: ledger.shifts)
            ledger.put(draft)
            if ledger.undo?.resultingID == draft.id { ledger.undo = nil }
        }) { dismiss() }
        else { issue = model.error }
    }
}

private extension Date {
    func clamped(to range: ClosedRange<Date>) -> Date { min(max(self, range.lowerBound), range.upperBound) }
}

struct RecoveryEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let shift: Shift
    @State private var minutes: Int
    @State private var amount: String
    @State private var currency: String
    @State private var issue: String?

    init(shift: Shift) {
        self.shift = shift
        _minutes = State(initialValue: shift.recovery?.minutes ?? 0)
        _amount = State(initialValue: shift.recovery?.amount.formatted(.number.grouping(.never)) ?? "0")
        _currency = State(initialValue: shift.recovery?.currency ?? shift.rate?.currency ?? Locale.current.currency?.identifier ?? "USD")
    }

    var body: some View {
        Page {
            EditorHeader(title: L.t("Record correction"))
            Text(L.t("Enter only the time and gross pay your employer actually corrected. One correction is saved per shift."))
                .font(.subheadline)
            NumberInput(title: L.t("Minutes recovered"), value: $minutes, id: "recovery.minutes")
            TextField(L.t("Amount recovered"), text: $amount).textFieldStyle(.roundedBorder)
                .keyboardType(.decimalPad).accessibilityIdentifier("recovery.amount")
            CurrencyPicker(value: $currency, id: "recovery.currency")
            if let issue { Text(issue).font(.caption) }
            Action(title: L.t("Save"), id: "recovery.save", primary: true) { Task { await save() } }
            if shift.recovery != nil {
                Action(title: L.t("Remove correction"), id: "recovery.remove") { Task { await store(nil) } }
            }
        }
        .keyboardDone()
    }

    private func save() async {
        guard (0...10_080).contains(minutes), let value = Format.decimal(amount), value <= 1_000_000,
              value > 0 || minutes > 0 else { issue = LedgerError.input.message; return }
        let previous = shift.recovery
        await store(Recovery(confirmedAt: previous?.confirmedAt ?? model.now, minutes: minutes,
                             amount: Format.cents(value), currency: currency))
    }

    private func store(_ recovery: Recovery?) async {
        let id = shift.id
        let previous = shift.recovery
        if await model.save({ ledger in
            guard let index = ledger.shifts.firstIndex(where: { $0.id == id && $0.recovery == previous }) else { throw LedgerError.stale }
            ledger.shifts[index].recovery = recovery
        }) { dismiss() }
        else { issue = model.error }
    }
}

struct RoundingControls: View {
    @Binding var rule: RoundingRule
    var body: some View {
        Picker(L.t("Interval"), selection: $rule.interval) {
            ForEach([5, 10, 15], id: \.self) { Text(L.f("%@ min", String($0))).tag($0) }
        }.accessibilityIdentifier("round.interval")
        Picker(L.t("Clock in"), selection: $rule.start) {
            ForEach(RoundDirection.allCases) { Text($0.label).tag($0) }
        }.accessibilityIdentifier("round.start")
        Picker(L.t("Clock out"), selection: $rule.end) {
            ForEach(RoundDirection.allCases) { Text($0.label).tag($0) }
        }.accessibilityIdentifier("round.end")
    }
}

struct RoundingPage: View {
    let shift: Shift
    let job: Job?
    let allShifts: [Shift]
    let close: () -> Void
    @State private var rule: RoundingRule
    @State private var custom = false
    @State private var deduction: Int
    @State private var options = false

    init(shift: Shift, job: Job?, allShifts: [Shift], close: @escaping () -> Void) {
        self.shift = shift
        self.job = job
        self.allShifts = allShifts
        self.close = close
        _rule = State(initialValue: job?.rounding ?? RoundingRule())
        _deduction = State(initialValue: Int(shift.unpaid(at: shift.end ?? shift.start) / 60))
    }

    var body: some View {
        Page {
            Heading(title: L.t("Rounding preview"), subtitle: Format.day(shift.start, shift.timeZone),
                    trailing: AnyView(Action(title: L.t("Back"), id: "round.back", compact: true, run: close)))
            VStack(alignment: .leading, spacing: 8) {
                Text(L.t(job?.rounding == nil && !options ? "Example rounding rule" : "Rounding rule")).font(.headline)
                LineItem(label: L.t("Interval"), value: L.f("%@ min", String(rule.interval)))
                LineItem(label: L.t("Clock in"), value: rule.start.label)
                LineItem(label: L.t("Clock out"), value: rule.end.label)
                Action(title: L.t("Change rule"), id: "round.edit") { options.toggle() }
                if options {
                    RoundingControls(rule: $rule)
                    Toggle(L.t("Use a different break deduction"), isOn: $custom).accessibilityIdentifier("round.customBreak")
                    if custom { NumberInput(title: L.t("Break deduction"), value: $deduction, id: "round.break") }
                }
            }.panel()
            if let adjusted = rule.preview(shift, deduction: custom ? Double(min(10_080, max(0, deduction))) * 60 : nil) {
                ViewThatFits {
                    HStack(alignment: .top) {
                        times(L.t("Your punches"), shift.start, shift.end ?? shift.start, shift.net)
                        times(L.t("If rounded"), adjusted.start, adjusted.end, adjusted.net, tinted: true)
                    }
                    VStack {
                        times(L.t("Your punches"), shift.start, shift.end ?? shift.start, shift.net)
                        times(L.t("If rounded"), adjusted.start, adjusted.end, adjusted.net, tinted: true)
                    }
                }
                VStack(spacing: 8) {
                    let delta = adjusted.net - shift.net
                    LineItem(label: L.t("Time difference"), value: Format.duration(delta, signed: true),
                             color: delta < 0 ? Theme.short : Theme.ink)
                    LineItem(label: L.t("Est. gross difference"), value: payChange(adjusted.net),
                             color: delta < 0 ? Theme.short : Theme.ink)
                }.panel()
            }
            Text(L.t("This preview keeps your saved punches and employer entry as recorded.")).font(.caption)
            Action(title: L.t("Done"), id: "round.done", primary: true, run: close)
        }.keyboardDone()
    }

    private func times(_ title: String, _ start: Date, _ end: Date, _ net: TimeInterval, tinted: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            LineItem(label: L.t("In"), value: Format.time(start, shift.timeZone))
            LineItem(label: L.t("Out"), value: Format.time(end, shift.timeZone))
            LineItem(label: L.t("Net"), value: Format.duration(net))
        }.panel(tinted: tinted, padding: 9)
    }

    private func payChange(_ simulated: TimeInterval) -> String {
        guard let rate = shift.rate else { return L.t("Unavailable") }
        let difference: Decimal
        if let policy = job?.overtime ?? shift.overtime {
            let calendar = PayPeriod.calendar(shift.timeZone)
            let day = calendar.startOfDay(for: shift.day)
            let week = calendar.dateInterval(of: .weekOfYear, for: day)!.start
            let previous = allShifts.filter { $0.id != shift.id && $0.jobID == shift.jobID && $0.end != nil && $0.start < shift.start }
            let daily = previous.filter { calendar.isDate($0.day, inSameDayAs: day) }.reduce(0) { $0 + $1.net }
            let weekly = previous.filter { $0.day >= week && $0.day <= shift.day }.reduce(0) { $0 + $1.net }
            difference = policy.pay(seconds: simulated, dailyBefore: daily, weeklyBefore: weekly, rate: rate.amount)
                - policy.pay(seconds: shift.net, dailyBefore: daily, weeklyBefore: weekly, rate: rate.amount)
        } else {
            difference = Decimal(simulated - shift.net) * rate.amount / 3600
        }
        return Format.money(Format.cents(difference), rate.currency)
    }
}
