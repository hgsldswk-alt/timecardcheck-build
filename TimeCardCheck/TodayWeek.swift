import SwiftUI

struct TodayPage: View {
    @EnvironmentObject private var model: AppModel
    let ledger: Ledger
    var selectTab: (MainTab) -> Void
    var open: (Route) -> Void
    @State private var jobs = false
    @State private var wage = false
    @State private var paidBreak = false
    @ScaledMetric(relativeTo: .largeTitle) private var clockSize = 55

    private var clockJob: Job { ledger.clockJob(at: model.now) }

    var body: some View {
        let latest = ledger.active == nil ? latestCompletedToday : nil
        Page {
            Heading(title: L.t("Today"), subtitle: Format.day(model.now, weekday: true),
                    trailing: AnyView(Action(title: L.t("Settings"), id: "today.settings", compact: true) { open(.settings) }))
            TimelineView(.periodic(from: Date(), by: 1)) { _ in
                clock(at: model.now, latest: latest)
            }
            if let active = ledger.active {
                activePanel(active)
            } else {
                jobPanel
                weekPanel
            }
            if clockJob.rate(at: model.now) == nil, !ledger.shifts.isEmpty {
                Action(title: L.t("Set hourly rate"), id: "today.rate") { wage = true }
            }
            if model.canPurchase && !ledger.entitlement.purchasedPro {
                HStack {
                    Text(L.t("Free: see this period's total difference.")).font(.caption).foregroundStyle(Theme.muted)
                    Action(title: L.t("See Pro"), id: "today.trial", compact: true) { model.paywall = true }
                }
            }
        }
        .sheet(isPresented: $jobs) { JobSelector(ledger: ledger) }
        .sheet(isPresented: $wage) { JobEditor(job: clockJob, quickRate: true) }
    }

    private var latestCompletedToday: Shift? {
        let now = model.now
        let calendar = PayPeriod.calendar(clockJob.timeZone)
        return ledger.shifts.filter { $0.jobID == clockJob.id && !$0.manual &&
            $0.end.map { calendar.isDate($0, inSameDayAs: now) } == true }
            .max { ($0.end ?? $0.start) < ($1.end ?? $1.start) }
    }

    private func clock(at time: Date, latest: Shift?) -> some View {
        let active = ledger.active
        let undo = ledger.undo.flatMap { $0.deadline >= time ? $0 : nil }
        let last = undo.flatMap { marker in ledger.shifts.first { $0.id == marker.resultingID } }
        let justEnded = active == nil && undo?.action == .clockOut
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Circle().fill(Theme.accent).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(L.t(active?.onBreak == true ? "On break" : active != nil ? "Clocked in" :
                            justEnded ? "Clocked out" : "Ready to clock in")).font(.subheadline.bold())
            }
            Text(active.map { Format.duration($0.net(at: time), padded: true) } ??
                 (justEnded ? Format.duration(last?.net ?? 0, padded: true) : Format.time(time)))
                .font(.system(size: clockSize, weight: .bold, design: .monospaced))
                .tracking(-2).lineLimit(1).minimumScaleFactor(0.4)
            Text(L.t(active != nil || justEnded ? "Net time this shift" : "Local time"))
                .font(.caption).foregroundStyle(Theme.muted)
            Action(title: L.t(active == nil ? "Clock in" : "Clock out"),
                   id: active == nil ? "clock.in" : "clock.out", primary: true) {
                Task { await model.punch(active == nil ? .clockIn : .clockOut) }
            }
            .disabled(model.busy)
            if let undo, let last {
                HStack {
                    if justEnded {
                        Action(title: L.f("Clocked out at %@", Format.time(last.end ?? time, last.timeZone)),
                               id: "clock.lastShift", compact: true) { open(.shift(last.id)) }
                    } else if undo.action == .clockIn {
                        Action(title: L.f("Clocked in at %@", Format.time(last.start, last.timeZone)),
                               id: "clock.feedback", compact: true) { open(.shift(last.id)) }
                    }
                    Spacer()
                    Action(title: L.t("Undo"), id: "clock.undo", compact: true) {
                        Task { await model.save { try $0.undoPunch(undo.resultingID, at: time) } }
                    }
                }
            } else if let latest {
                Action(title: L.f("Clocked out at %@", Format.time(latest.end ?? latest.start, latest.timeZone)),
                       id: "today.completed", compact: true) { open(.shift(latest.id)) }
            }
        }
        .panel(tinted: true, padding: 18)
    }

    private func activePanel(_ shift: Shift) -> some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(ledger.job(shift.jobID)?.name ?? L.t("Main job")).font(.headline)
                    Spacer()
                    Action(title: L.t("Edit shift"), id: "today.edit", compact: true) { open(.shift(shift.id)) }
                }
                LineItem(label: L.t("Clocked in"), value: Format.time(shift.start, shift.timeZone))
                Divider()
                TimelineView(.periodic(from: Date(), by: 15)) { _ in
                    LineItem(label: L.t("Unpaid break"), value: L.f("%@ min", String(Int(shift.unpaid(at: model.now) / 60))))
                }
            }
            .panel()
            if !shift.onBreak {
                Toggle(L.t("Paid break"), isOn: $paidBreak).font(.subheadline)
                    .accessibilityIdentifier("break.paid")
            }
            Action(title: L.t(shift.onBreak ? "End break" : "Start break"),
                   id: shift.onBreak ? "break.end" : "break.start") {
                Task { await model.punch(shift.onBreak ? .endBreak : .startBreak, paid: paidBreak) }
            }
            .disabled(model.busy)
            jobPanel
        }
    }

    private var jobPanel: some View {
        HStack {
            Text(clockJob.name).font(.headline)
            Spacer()
            Action(title: L.t("Change job"), id: "today.jobs", compact: true) { jobs = true }
        }
        .panel(padding: 9)
    }

    private var weekPanel: some View {
        let period = PayPeriod.current(model.now, job: clockJob)
        let shifts = ledger.completed(period, jobID: clockJob.id)
        return VStack(alignment: .leading, spacing: 10) {
            Text(L.t("This week")).font(.headline)
            HStack {
                Stat(label: L.t("Hours logged"), value: Format.duration(shifts.reduce(0) { $0 + $1.net }))
                Divider()
                Stat(label: L.t("Completed shifts"), value: String(shifts.count))
            }
            .panel()
            Action(title: L.t("Check employer hours"), id: "today.reconcile") { selectTab(.reconcile) }
        }
    }
}

struct WeekPage: View {
    @EnvironmentObject private var model: AppModel
    let ledger: Ledger
    let period: PayPeriod
    var choosePeriod: () -> Void
    var reconcile: () -> Void
    var open: (Route) -> Void
    @State private var adding = false

    var body: some View {
        let shifts = ledger.completed(period, jobID: ledger.job.id)
        Page {
            Heading(title: L.t("This week"), subtitle: period.label,
                    trailing: AnyView(Action(title: L.t("Period"), id: "week.period", compact: true, run: choosePeriod)))
            HStack {
                Stat(label: L.t("Your net hours"), value: Format.duration(shifts.reduce(0) { $0 + $1.net }))
                Divider()
                Stat(label: L.t("Shifts"), value: String(shifts.count))
            }
            .panel(tinted: true)
            HStack {
                Text(L.t("Completed shifts")).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Action(title: L.t("Add shift"), id: "week.add", compact: true) { adding = true }
            }
            if shifts.isEmpty { Text(L.t("No shifts in this period.")).foregroundStyle(Theme.muted).panel() }
            ForEach(Array(shifts.enumerated()), id: \.element.id) { index, shift in
                Button { open(.shift(shift.id)) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        LineItem(label: Format.day(PayPeriod.accountingDay(for: shift, zone: period.zoneValue), period.zoneValue, weekday: true),
                                 value: Format.duration(shift.net))
                        Text(shiftTimes(shift) + " · " + L.f("%@ min break", String(Int(shift.unpaid(at: shift.end ?? shift.start) / 60))))
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                    .frame(minHeight: 44).panel(padding: 9).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityIdentifier("week.shift.\(index)")
            }
            if ledger.streak(ending: model.now) >= 4 {
                HStack {
                    Text(L.t("4 weeks logged")).font(.headline)
                    Spacer()
                    Action(title: L.t("View card"), id: "week.milestone", compact: true) { open(.share(true)) }
                }.panel()
            }
            Action(title: L.t("Reconcile this period"), id: "week.reconcile", primary: true, run: reconcile)
        }
        .sheet(isPresented: $adding) {
            ShiftEditor(job: ledger.job, period: period, now: model.now)
        }
    }
}

func shiftTimes(_ shift: Shift) -> String {
    Format.time(shift.start, shift.timeZone) + " – " + (shift.end.map { Format.time($0, shift.timeZone) } ?? L.t("In progress"))
}

struct PeriodEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var start: Date
    @State private var end: Date
    private let zone: TimeZone
    let select: (PayPeriod) -> Void

    init(period: PayPeriod, select: @escaping (PayPeriod) -> Void) {
        _start = State(initialValue: period.start)
        _end = State(initialValue: period.lastDay)
        zone = period.zoneValue
        self.select = select
    }

    var body: some View {
        Page {
            EditorHeader(title: L.t("Period"))
            DatePicker(L.t("Start date"), selection: $start, displayedComponents: .date).accessibilityIdentifier("period.start")
            DatePicker(L.t("End date"), selection: $end, in: start..., displayedComponents: .date).accessibilityIdentifier("period.end")
            Action(title: L.t("Done"), id: "period.done", primary: true) {
                let limit = PayPeriod.calendar(zone).date(byAdding: .day, value: 1, to: max(start, end)) ?? end
                select(PayPeriod(start: start, end: limit, zone: zone))
                dismiss()
            }
        }
        .environment(\.timeZone, zone)
    }
}
