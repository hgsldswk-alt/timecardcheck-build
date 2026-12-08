import SwiftUI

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

struct ReconcilePage: View {
    @EnvironmentObject private var model: AppModel
    let ledger: Ledger
    let period: PayPeriod
    var choosePeriod: () -> Void
    var open: (Route) -> Void
    @State private var editing: EntryTarget?
    @State private var detail: Shift?
    @State private var group: ComparisonRow?
    @FocusState private var focused: Bool
    @State private var input = ""
    @State private var invalid = false
    @State private var pendingMode: EntryMode?

    private var key: String { ledger.entryKey(period, jobID: ledger.job.id) }
    private var entries: PeriodEntries { ledger.entries[key] ?? PeriodEntries() }
    private var shifts: [Shift] { ledger.completed(period, jobID: ledger.job.id) }
    private var comparison: Comparison { Comparison(shifts: shifts, entries: entries, period: period) }
    private var editable: Bool { model.hasPro || period == PayPeriod.current(model.now, job: ledger.job) }
    private var mode: EntryMode { pendingMode ?? entries.mode }

    var body: some View {
        ScrollViewReader { proxy in
            Page {
                Heading(title: L.t("Reconcile"), subtitle: period.label,
                        trailing: AnyView(Action(title: L.t("Period"), id: "reconcile.period", compact: true, run: choosePeriod)))
                HStack {
                    segment(L.t("By shift"), id: "mode.shift", selected: mode == .shift) {
                        if model.hasPro { changeMode(.shift) } else { model.paywall = true }
                    }
                    segment(L.t("Period total"), id: "mode.total", selected: mode == .total) {
                        if editable { start(.total, switchMode: true) } else { model.paywall = true }
                    }
                }
                .padding(4).background(Theme.tint, in: RoundedRectangle(cornerRadius: 11))
                if editing == .total { editor(.total) }
                ComparisonSummary(comparison: comparison)
                if mode == .shift { table }
                if mode == .total && editing == nil {
                    let value = entries.total.map { Format.duration($0.seconds) } ?? L.t("Not entered")
                    Action(title: L.t("Employer total") + " · " + value, id: "entry.total") { start(.total) }
                }
                if !editable {
                    Action(title: L.t("Unlock historical editing"), id: "reconcile.historyPro") { model.paywall = true }
                }
                Text(L.t("Estimates use saved rates. Missing rates, mixed currencies or uncertain overtime can prevent an estimate."))
                    .font(.caption).foregroundStyle(Theme.muted)
                HStack {
                    Action(title: L.t("Export"), id: "reconcile.export", primary: true) {
                        finishEditing { model.unlock { open(.export) } }
                    }
                    Action(title: L.t("Share card"), id: "reconcile.share") { finishEditing { open(.share(false)) } }
                }
            }
            .onChange(of: editing) { _, new in
                if let new {
                    Task { @MainActor in
                        await Task.yield()
                        focused = true
                        withAnimation { proxy.scrollTo(new, anchor: .center) }
                    }
                } else { focused = false }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                if editing != nil {
                    if nextEntry != nil {
                        Action(title: L.t("Next"), id: "entry.next", compact: true) {
                            let next = nextEntry
                            finishEditing { if let next { start(next) } }
                        }
                    }
                    Spacer()
                    Action(title: L.t("Done"), id: "entry.done", compact: true) { finishEditing() }
                }
            }
        }
        .task(id: Draft(input: input, target: editing, period: period.key)) {
            guard let editing else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            _ = await persist(editing, text: input)
        }
        .onChange(of: period) { _, _ in editing = nil; pendingMode = nil }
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
                finishEditing {
                    if row.shifts.count > 1 { group = row }
                    else if let shift = row.shifts.first { open(.shift(shift.id)) }
                }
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
            TextField(L.t("Hours:minutes or decimal hours"), text: $input)
                .textFieldStyle(.roundedBorder).keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($focused).submitLabel(.done)
                .accessibilityIdentifier("entry.input")
                .onSubmit { finishEditing() }
            if invalid {
                Text(L.t("Enter hours:minutes or decimal hours.")).font(.caption)
            } else if let value = try? Format.employerSeconds(input) {
                Text(Format.duration(value)).font(.caption.monospacedDigit())
            }
            if case .shift(let id) = target, let shift = shifts.first(where: { $0.id == id }) {
                Action(title: L.t("Enter start and end"), id: "entry.advanced", compact: true) {
                    finishEditing { detail = shift }
                }
            }
        }
        .padding(5).id(target)
    }

    private func start(_ target: EntryTarget, switchMode: Bool = false) {
        guard editable, target == .total || model.hasPro else { model.paywall = true; return }
        if editing != nil, editing != target {
            finishEditing { start(target, switchMode: switchMode) }
            return
        }
        if editing == target { focused = true; return }
        if switchMode { changeMode(.total, keepEditor: true) }
        let entry = target.entry(in: entries)
        if let entry, entry.seconds.truncatingRemainder(dividingBy: 60) != 0 {
            input = (entry.seconds / 3600).formatted(.number.precision(.fractionLength(6)).grouping(.never))
        } else {
            input = entry.map { Format.duration($0.seconds) } ?? ""
        }
        invalid = false
        editing = target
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
        if !keepEditor, editing != nil {
            finishEditing { changeMode(new) }
            return
        }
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

    private func finishEditing(then: (() -> Void)? = nil) {
        guard let editing else { then?(); return }
        Task { @MainActor in
            if await persist(editing, text: input) {
                self.editing = nil
                then?()
            } else {
                focused = true
            }
        }
    }

    private func persist(_ target: EntryTarget, text: String) async -> Bool {
        do {
            let seconds = try Format.employerSeconds(text)
            let durationLimit: TimeInterval
            switch target {
            case .shift: durationLimit = 7 * 86_400
            case .day: durationLimit = 25 * 3600
            case .total: durationLimit = period.end.timeIntervalSince(period.start)
            }
            guard (seconds ?? 0) <= durationLimit else { throw LedgerError.input }
            invalid = false
            while model.busy {
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return false }
            }
            guard !Task.isCancelled else { return false }
            let latest = model.ledger?.entries[key] ?? entries
            if target.entry(in: latest)?.seconds == seconds { return true }
            let jobID = ledger.job.id
            let snapshot = period
            let now = model.now
            return await model.save {
                guard let job = $0.job(jobID), $0.entitlement.hasPro(at: now) || (snapshot == PayPeriod.current(now, job: job) && target == .total) else {
                    throw LedgerError.locked
                }
                try target.apply(seconds.map { EmployerEntry(seconds: $0) }, in: &$0, period: snapshot, jobID: jobID)
            }
        } catch {
            invalid = true
            return false
        }
    }

    private struct Draft: Hashable {
        let input: String
        let target: EntryTarget?
        let period: String
    }
}

struct ComparisonSummary: View {
    let comparison: Comparison
    var body: some View {
        VStack(spacing: 9) {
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
        .panel()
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
    @State private var start: Date
    @State private var end: Date
    @State private var deduction: Int
    @State private var issue: String?

    init(shift: Shift, period: PayPeriod, entry: EmployerEntry?) {
        self.shift = shift
        self.period = period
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
                try target.apply(entry, in: &$0, period: period, jobID: shift.jobID)
            }) { dismiss() }
            else { issue = model.error }
        } catch { issue = (error as? LedgerError ?? .input).message }
    }
}
