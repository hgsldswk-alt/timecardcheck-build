import SwiftUI

struct ReconcilePage: View {
    @EnvironmentObject private var model: AppModel
    let ledger: Ledger
    let period: PayPeriod
    var choosePeriod: () -> Void
    var open: (Route) -> Void
    @Binding var editingHours: Bool
    @State private var session: EmployerEdit?
    @State private var confirmation: Confirmation?
    @State private var committing = false
    @State private var draftError = false
    private var editing: EntryTarget? { session?.target }

    private struct Confirmation: Identifiable {
        let id = UUID()
        let removing: Bool
        let perform: () -> Void
    }
    @State private var detail: Shift?
    @State private var group: ComparisonRow?
    @FocusState private var focused: Bool
    @State private var input = ""
    @State private var invalid = false
    @State private var pendingMode: EntryMode?

    private var key: String { ledger.entryKey(period, jobID: ledger.job.id) }
    private var entries: PeriodEntries { ledger.entries[key] ?? PeriodEntries() }
    private var shifts: [Shift] { ledger.completed(period, jobID: ledger.job.id) }
    private var comparison: Comparison {
        var displayed = entries
        displayed.mode = mode
        return Comparison(shifts: shifts, entries: displayed, period: period)
    }
    private var editable: Bool { model.hasPro || period == PayPeriod.current(model.now, job: ledger.job) }
    private var mode: EntryMode { model.hasPro ? (pendingMode ?? entries.mode) : .total }

    var body: some View {
        ScrollViewReader { proxy in
            Page {
                Heading(title: L.t("Reconcile"), subtitle: period.label,
                        trailing: AnyView(Action(title: L.t("Period"), id: "reconcile.period", compact: true, run: { if !draftError { leaveEditor(); choosePeriod() } })))
                HStack {
                    segment(L.t("By shift"), id: "mode.shift", selected: mode == .shift) {
                        if model.hasPro { changeMode(.shift) } else { model.paywall = true }
                    }
                    segment(L.t("Period total"), id: "mode.total", selected: mode == .total) {
                        if editable { start(.total, switchMode: true) } else { model.paywall = true }
                    }
                }
                .padding(4).background(Theme.tint, in: RoundedRectangle(cornerRadius: 11))
                .id("mode.switch")
                if editing == .total { editor(.total) }
                if mode == .total && entries.total == nil && editing == nil {
                    VStack(spacing: 10) {
                        Image("fill").resizable().scaledToFit().frame(height: 112).accessibilityHidden(true)
                        Text(L.t("Enter the hours on your pay slip.")).font(.headline).multilineTextAlignment(.center)
                        Action(title: L.t("Employer total"), id: "entry.total", primary: true) { start(.total, switchMode: true) }
                    }.timeSlip()
                } else {
                    ComparisonSummary(comparison: comparison)
                }
                if mode == .shift { table }
                if mode == .total && editing == nil && entries.total != nil {
                    let value = entries.total.map { Format.duration($0.seconds) } ?? L.t("Not entered")
                    Action(title: L.t("Employer total") + " · " + value, id: "entry.total") { start(.total) }
                }
                if !editable {
                    Action(title: L.t("Unlock historical editing"), id: "reconcile.historyPro") { model.paywall = true }
                }
                Text(L.t("Estimates use saved rates. Missing rates, mixed currencies or uncertain overtime can prevent an estimate."))
                    .font(.caption).foregroundStyle(Theme.muted)
            }
            .clipped()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if editing != nil {
                    HStack(spacing: 12) {
                        Action(title: L.t("Cancel"), id: "entry.cancel", compact: true) {
                            discardAndClose()
                        }
                        if let session, session.original != nil,
                           input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button(role: .destructive) {
                                confirmation = Confirmation(removing: true) { submit(session, .remove) }
                            } label: {
                                Text(L.t("Remove")).font(.subheadline.bold()).frame(minWidth: 44, minHeight: 44)
                            }
                            .accessibilityIdentifier("entry.remove")
                        }
                        if nextEntry != nil {
                            Action(title: L.t("Next"), id: "entry.next", compact: true) {
                                let next = nextEntry
                                finishEditing { if let next { start(next) } }
                            }
                        }
                        Spacer()
                        Action(title: L.t("Done"), id: "entry.done", compact: true) { finishEditing() }
                    }
                    .frame(maxWidth: 540).padding(.horizontal, 20).padding(.vertical, 3)
                    .frame(maxWidth: .infinity).background(Theme.paper)
                    .overlay(alignment: .top) { Divider() }
                } else {
                    HStack {
                        Action(title: L.t("Export"), id: "reconcile.export", primary: true) {
                            model.unlock { open(.export) }
                        }
                        Action(title: L.t("Share card"), id: "reconcile.share") { open(.share(false)) }
                    }
                    .frame(maxWidth: 540).padding(.horizontal, 20).padding(.vertical, 7)
                    .frame(maxWidth: .infinity).background(Theme.paper)
                }
            }
            .onChange(of: editing) { _, new in
                if let new {
                    Task { @MainActor in
                        await Task.yield()
                        focused = true
                        withAnimation { proxy.scrollTo(new, anchor: .center) }
                    }
                } else {
                    focused = false
                    Task { @MainActor in
                        await Task.yield()
                        guard editing == nil else { return }
                        withAnimation { proxy.scrollTo("mode.switch", anchor: .top) }
                    }
                }
            }
        }
        .onChange(of: editing != nil, initial: true) { _, editingNow in
            editingHours = editingNow
        }
        .onDisappear { editingHours = false }
        .disabled(committing)
        .onChange(of: key) { _, _ in leaveEditor(); pendingMode = nil }
        .alert(item: $confirmation) { question in
            let day = session?.replacesShiftRows == true
            let title = question.removing ? "Remove employer entry?" :
                (day ? "Use a day total?" : "Replace with hours only?")
            let message = question.removing ? "Your own time log will stay unchanged." :
                (day ? "The separate entries will be set aside. Remove the day total to restore them." :
                     "This will remove the saved start, end and break details.")
            return Alert(title: Text(L.t(title)), message: Text(L.t(message)),
                  primaryButton: .destructive(Text(L.t(question.removing ? "Remove" : "Replace"))) {
                      question.perform()
                  },
                  secondaryButton: .cancel(Text(L.t("Cancel"))))
        }
        .sheet(item: $detail) { shift in
            EmployerDetails(shift: shift, period: period, entry: entries.shifts[shift.id.uuidString])
        }
        .sheet(item: $group) { row in
            Page {
                EditorHeader(title: L.t("Shifts"))
                ForEach(row.shifts) { shift in
                    Action(title: shiftTimes(shift), id: "group.shift." + shift.id.uuidString) {
                        group = nil
                        open(.shift(shift.id))
                    }
                }
            }
        }
    }

    private var nextEntry: EntryTarget? {
        guard let editing, let index = comparison.rows.firstIndex(where: { target($0) == editing }),
              comparison.rows.indices.contains(index + 1) else { return nil }
        return target(comparison.rows[index + 1])
    }

    private var table: some View {
        VStack(spacing: 3) {
            Grid(alignment: .trailing, horizontalSpacing: 5, verticalSpacing: 5) {
                GridRow {
                    Text(L.t("Shift")).frame(maxWidth: .infinity, alignment: .leading).gridColumnAlignment(.leading)
                    Text(L.t("Your log"))
                    Text(L.t("Employer"))
                    Text(L.t("Difference"))
                }
                .font(.caption2.bold()).foregroundStyle(Theme.muted)
                ForEach(Array(comparison.rows.enumerated()), id: \.element.id) { index, row in
                    Divider().gridCellUnsizedAxes(.horizontal)
                    ledgerRow(row, index: index)
                    if let first = row.shifts.first, let editing, editing == target(row) ||
                        (editing == .day(dayKey(first)) && lastOfDay(row)) {
                        editor(editing).gridCellColumns(4)
                    }
                    if let first = row.shifts.first, lastOfDay(row) {
                        let sameDay = shifts.filter { dayKey($0) == dayKey(first) }
                        if sameDay.count > 1 && row.id != dayKey(first) {
                            Action(title: L.t("Enter day total"), id: "entry.day.\(index)", compact: true) { start(.day(dayKey(first))) }
                                .gridCellColumns(4)
                        }
                    }
                }
                if comparison.rows.isEmpty {
                    Text(L.t("No shifts in this period.")).gridCellColumns(4)
                }
            }
        }
        .panel(padding: 8)
    }

    private func ledgerRow(_ row: ComparisonRow, index: Int) -> some View {
        GridRow {
            Action(title: row.shifts.first.map { Format.day(PayPeriod.accountingDay(for: $0, zone: period.zoneValue), period.zoneValue) } ?? "—",
                   id: "entry.detail.\(index)", compact: true) {
                guard !draftError else { return }
                leaveEditor()
                if row.shifts.count > 1 { group = row }
                else if let shift = row.shifts.first { open(.shift(shift.id)) }
            }
            Text(Format.duration(row.personal)).font(.caption.monospacedDigit())
            Button { start(target(row)) } label: {
                Text(row.employer.map { Format.duration($0.seconds) } ?? "—")
                    .font(.caption.monospacedDigit().bold())
                    .frame(minWidth: 44, minHeight: 44)
                    .background(Theme.tint, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(Theme.link)
            .accessibilityLabel(L.t("Employer hours"))
            .accessibilityValue(row.employer.map { Format.duration($0.seconds) } ?? L.t("Not entered"))
            .accessibilityIdentifier("entry.shift.\(index)")
            DeltaCell(seconds: row.delta)
        }
    }

    private func dayKey(_ shift: Shift) -> String {
        PayPeriod.dayKey(PayPeriod.accountingDay(for: shift, zone: period.zoneValue), zone: period.zoneValue)
    }

    private func lastOfDay(_ row: ComparisonRow) -> Bool {
        guard let last = row.shifts.last else { return false }
        return shifts.last(where: { dayKey($0) == dayKey(last) })?.id == last.id
    }

    private func target(_ row: ComparisonRow) -> EntryTarget {
        if row.id == "total" { return .total }
        if let id = UUID(uuidString: row.id) { return .shift(id) }
        return .day(row.id)
    }

    private func editor(_ target: EntryTarget) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L.t(target == .total ? "Employer total" : "Employer hours")).font(.caption.bold())
            TextField(L.t("Hours:minutes or decimal hours"), text: Binding(get: { input }, set: { editText($0) }))
                .textFieldStyle(.roundedBorder).keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($focused).submitLabel(.done)
                .accessibilityIdentifier("entry.input")
                .onSubmit { finishEditing() }
            if draftError {
                Text(L.t("Draft could not be saved. Keep this page open and retry.")).font(.caption)
                    .accessibilityIdentifier("entry.draftError")
            } else if let session, input != session.initialText, !input.isEmpty {
                Text(L.t("Draft · not included in totals")).font(.caption).foregroundStyle(Theme.muted)
                    .accessibilityIdentifier("entry.draft")
            }
            if invalid {
                Text(L.t("Enter hours:minutes or decimal hours.")).font(.caption)
            } else if let value = try? Format.employerSeconds(input) {
                Text(Format.duration(value)).font(.caption.monospacedDigit())
            }
            if case .shift(let id) = target, let shift = shifts.first(where: { $0.id == id }) {
                Action(title: L.t("Enter start and end"), id: "entry.advanced", compact: true) {
                    guard !draftError else { return }
                    leaveEditor()
                    detail = shift
                }
            }
        }
        .padding(5).id(target)
    }

    private func start(_ target: EntryTarget, switchMode: Bool = false) {
        guard editable, target == .total || model.hasPro else { model.paywall = true; return }
        guard !committing, !draftError else { return }
        if editing == target { focused = true; return }
        if switchMode { changeMode(.total, keepEditor: true) }
        let edit = EmployerEdit(target, ledger: model.ledger ?? ledger, period: period)
        do {
            input = try EmployerDraftStore.local.read(edit) ?? edit.initialText
        } catch {
            input = edit.initialText
            model.error = LedgerError.storage.message
        }
        invalid = false
        session = edit
    }

    private func segment(_ title: String, id: String, selected: Bool, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(title).font(.subheadline.weight(.semibold))
                .foregroundStyle(selected ? Color.white : Theme.ink)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(selected ? Theme.accent : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func changeMode(_ new: EntryMode, keepEditor: Bool = false) {
        guard mode != new else { return }
        guard !committing, !draftError else { return }
        if !keepEditor { leaveEditor() }
        pendingMode = new
        let storageKey = key
        Task { @MainActor in
            while model.busy { try? await Task.sleep(for: .milliseconds(30)) }
            if editable {
                _ = await model.save {
                    var old = $0.entries[storageKey] ?? PeriodEntries()
                    old.mode = new
                    $0.entries[storageKey] = old
                }
            }
            pendingMode = nil
        }
    }

    private func editText(_ text: String) {
        guard let session, !committing else { return }
        input = text
        invalid = false
        do {
            try EmployerDraftStore.local.save(text, for: session)
            draftError = false
        } catch {
            draftError = true
        }
    }

    private func leaveEditor() {
        confirmation = nil
        session = nil
        invalid = false
        draftError = false
    }

    private func discardAndClose() {
        guard let session, !committing else { return }
        do {
            try EmployerDraftStore.local.discard(session)
            leaveEditor()
        } catch {
            draftError = true
        }
    }

    private func finishEditing(then: (() -> Void)? = nil) {
        guard let session, !committing, confirmation == nil else { return }
        let text = input
        do {
            let proposed = try session.proposed(text)
            if proposed == session.original {
                discardAndClose()
                if self.session == nil { then?() }
            } else if session.hasDetails || session.replacesShiftRows {
                confirmation = Confirmation(removing: false) {
                    submit(session, .replaceDetails(text), then: then)
                }
            } else {
                submit(session, .hours(text), then: then)
            }
        } catch {
            invalid = true
            focused = true
        }
    }

    private func submit(_ edit: EmployerEdit, _ action: EmployerEdit.Change, then: (() -> Void)? = nil) {
        guard !committing, session?.storageKey == edit.storageKey else { return }
        committing = true
        Task { @MainActor in
            defer { committing = false }
            while model.busy {
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
            }
            guard session?.storageKey == edit.storageKey, !Task.isCancelled else { return }
            let now = model.now
            guard await model.save({ ledger in
                try edit.commit(action, to: &ledger, at: now)
            }) else {
                focused = true
                return
            }
            do { try EmployerDraftStore.local.discard(edit) }
            catch { model.error = LedgerError.storage.message }
            guard session?.storageKey == edit.storageKey else { return }
            leaveEditor()
            committing = false
            then?()
        }
    }
}

struct ComparisonSummary: View {
    let comparison: Comparison
    var body: some View {
        VStack(spacing: 9) {
            if !comparison.compared.isEmpty && comparison.coverage == comparison.totalShifts && comparison.delta == 0 {
                Image("match").resizable().scaledToFit().frame(height: 100).accessibilityHidden(true)
                Text(L.t("Matched")).font(.title.bold()).foregroundStyle(Theme.link)
            }
            HStack(alignment: .top) {
                Stat(label: L.t("Net time difference"), value: comparison.compared.isEmpty ? "—" : Format.duration(comparison.delta, signed: true),
                     color: comparison.delta < 0 ? Theme.short : Theme.ink)
                Divider()
                Stat(label: L.t("Est. gross difference"), value: comparison.estimateText,
                     color: (comparison.estimate?.amount ?? 0) < 0 ? Theme.short : Theme.ink)
            }
            Divider()
            LineItem(label: L.t("Compared shifts"), value: L.f("%@ of %@", String(comparison.coverage), String(comparison.totalShifts)))
            let personal = comparison.mode == .total ? comparison.rows.first?.personal :
                (comparison.compared.isEmpty ? nil : comparison.personal)
            let employer = comparison.compared.isEmpty ? "—" : Format.duration(comparison.employer)
            LineItem(label: L.t("Your log") + " / " + L.t("Employer"),
                     value: (personal.map { Format.duration($0) } ?? "—") + " / " + employer)
            if comparison.mode == .shift {
                LineItem(label: L.t("Short subtotal"), value: Format.duration(comparison.short, signed: true),
                         color: comparison.short < 0 ? Theme.short : Theme.ink)
                LineItem(label: L.t("Extra subtotal"), value: Format.duration(comparison.extra, signed: true))
            }
        }
        .timeSlip()
    }
}

struct DeltaCell: View {
    let seconds: TimeInterval?
    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(seconds.map { Format.duration($0, signed: true) } ?? "—")
                .font(.subheadline.monospacedDigit().bold())
                .foregroundStyle(seconds == 0 ? Theme.accent : (seconds ?? 0) < 0 ? Theme.short : Theme.ink)
            Text(L.t(seconds == nil ? "Not entered" : seconds == 0 ? "Matched" : (seconds ?? 0) < 0 ? "Short" : "Extra"))
                .font(.caption2).foregroundStyle(Theme.muted)
        }
        .accessibilityElement(children: .combine)
    }
}

struct EmployerDetails: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let shift: Shift
    let period: PayPeriod
    @State private var original: EmployerEntry?
    @State private var start: Date
    @State private var end: Date
    @State private var deduction: Int
    @State private var issue: String?

    init(shift: Shift, period: PayPeriod, entry: EmployerEntry?) {
        self.shift = shift
        self.period = period
        _original = State(initialValue: entry)
        _start = State(initialValue: entry?.start ?? shift.start)
        _end = State(initialValue: entry?.end ?? shift.end ?? shift.start)
        _deduction = State(initialValue: entry?.breakMinutes ?? 0)
    }

    var body: some View {
        Page {
            EditorHeader(title: L.t("Employer entry"))
            DatePicker(L.t("Clock in"), selection: $start).accessibilityIdentifier("employer.start")
            DatePicker(L.t("Clock out"), selection: $end).accessibilityIdentifier("employer.end")
            NumberInput(title: L.t("Break deduction"), value: $deduction, id: "employer.break")
            if let issue { Text(issue).font(.caption) }
            if let estimate = try? EmployerEntry.detailed(start: start, end: end, breakMinutes: deduction) {
                LineItem(label: L.t("Net time"), value: Format.duration(estimate.seconds))
            }
            Action(title: L.t("Save"), id: "employer.save", primary: true) { Task { await save() } }
        }
        .environment(\.timeZone, shift.timeZone)
        .keyboardDone()
    }

    private func save() async {
        do {
            let entry = try EmployerEntry.detailed(start: start, end: end, breakMinutes: deduction)
            let target = EntryTarget.shift(shift.id)
            let now = model.now
            if await model.save({
                guard let job = $0.job(shift.jobID), $0.entitlement.hasPro(at: now) || period == PayPeriod.current(now, job: job) else {
                    throw LedgerError.locked
                }
                let current = EmployerEdit(target, ledger: $0, period: period)
                guard current.jobID == shift.jobID, current.original == original, current.related.dayTotal == nil
                else { throw LedgerError.stale }
                try target.apply(entry, in: &$0, period: period, jobID: shift.jobID)
            }) { dismiss() }
            else { issue = model.error }
        } catch { issue = (error as? LedgerError ?? .input).message }
    }
}
