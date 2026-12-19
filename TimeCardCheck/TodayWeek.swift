import SwiftUI
import UserNotifications
import UIKit

struct TodayPage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scene
    @Environment(\.openURL) private var openURL
    let ledger: Ledger
    var selectTab: (MainTab) -> Void
    var open: (Route) -> Void
    @State private var jobs = false
    @State private var wage = false
    @State private var paidBreak = false
    @State private var remindersDenied = false
    @ScaledMetric(relativeTo: .largeTitle) private var clockSize = 54

    private var clockJob: Job { ledger.clockJob(at: model.now) }
    private var firstOpen: Bool { ledger.active == nil && ledger.shifts.isEmpty && clockJob.rate(at: model.now) == nil }

    var body: some View {
        let latest = ledger.active == nil ? latestCompletedToday : nil
        Page {
            Heading(title: L.t("Today"), subtitle: Format.day(model.now, weekday: true),
                    trailing: AnyView(Button { open(.settings) } label: {
                        Image(systemName: "gearshape").font(.title3).frame(width: 44, height: 44)
                            .background(.white, in: Circle())
                    }.accessibilityLabel(L.t("Settings")).accessibilityIdentifier("today.settings")))
            if remindersDenied {
                HStack {
                    Image(systemName: "bell.slash")
                    Text(L.t("Reminders are off. You can still clock in.")).font(.footnote)
                    Spacer()
                    Action(title: L.t("Settings"), id: "today.notificationSettings", compact: true) {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }.panel(tinted: true, padding: 8)
            }
            TimelineView(.periodic(from: Date(), by: 1)) { _ in
                clock(at: model.now, latest: latest)
            }
            if ledger.active?.onBreak == true {
                Image("break").resizable().scaledToFit().frame(height: 105)
                    .frame(maxWidth: .infinity).panel(padding: 8).accessibilityHidden(true)
            }
            if firstOpen {
                rateButton
            } else {
                jobPanel
                if ledger.active == nil { weekPanel }
                if clockJob.rate(at: model.now) == nil { rateButton }
            }
            if model.canPurchase && !ledger.entitlement.purchasedPro {
                HStack {
                    Text(L.t("Free: see this period's total difference.")).font(.caption).foregroundStyle(Theme.muted)
                    Action(title: L.t("See Pro"), id: "today.trial", compact: true) { model.paywall = true }
                }
            }
        }
        .task(id: scene) {
            guard scene == .active else { return }
            if Launch.uiTesting { remindersDenied = Launch.testFlag("-notifications-denied") }
            else {
                let status = await UNUserNotificationCenter.current().notificationSettings()
                remindersDenied = status.authorizationStatus == .denied
            }
        }
        .sheet(isPresented: $jobs) { JobSelector(ledger: ledger) }
        .sheet(isPresented: $wage) { JobEditor(job: clockJob, quickRate: true) }
    }

    private var rateButton: some View {
        Button { wage = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "briefcase.fill").foregroundStyle(.orange)
                Text(L.t("Set hourly rate")).font(.headline)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(Theme.muted)
            }.panel()
        }.buttonStyle(.plain).accessibilityIdentifier("today.rate")
    }

    private var latestCompletedToday: Shift? {
        ledger.shifts.filter { shift in
            shift.jobID == clockJob.id && !shift.manual &&
            shift.end.map { PayPeriod.calendar(shift.timeZone).isDate($0, inSameDayAs: model.now) } == true
        }.max { ($0.end ?? $0.start) < ($1.end ?? $1.start) }
    }

    private func clock(at time: Date, latest: Shift?) -> some View {
        let active = ledger.active
        let undo = ledger.undo.flatMap { $0.deadline >= time && $0.deadline.timeIntervalSince(time) <= Ledger.undoInterval ? $0 : nil }
        let last = undo.flatMap { marker in ledger.shifts.first { $0.id == marker.resultingID } }
        let displayed = active ?? last ?? latest
        return VStack(spacing: 10) {
            if let undo, let last {
                HStack {
                    if undo.action == .clockOut {
                        Action(title: L.f("Clocked out at %@", Format.time(last.end ?? time, last.timeZone)),
                               id: "clock.lastShift", compact: true) { open(.shift(last.id)) }
                    } else {
                        Text(L.t(last.onBreak ? "On break" : "Clocked in")).font(.subheadline)
                    }
                    Spacer()
                    Action(title: L.t("Undo") + " " + String(Int(ceil(undo.deadline.timeIntervalSince(time)))),
                           id: "clock.undo", compact: true) {
                        let instant = model.now
                        let generation = ledger.lastPunchToken
                        Task { await model.save { try $0.undoPunch(undo.resultingID, generation: generation, at: instant) } }
                    }
                }.panel(tinted: true, padding: 5)
            }
            VStack(alignment: .leading, spacing: 12) {
                if firstOpen {
                    Image("start").resizable().scaledToFit().frame(height: 165)
                        .frame(maxWidth: .infinity).accessibilityHidden(true)
                    Text(L.t("Clock in with one tap.")).font(.title3.bold()).frame(maxWidth: .infinity)
                    Text(L.t("Saved on this phone, even offline.")).font(.subheadline)
                        .foregroundStyle(Theme.muted).frame(maxWidth: .infinity)
                } else {
                    readout(at: time, active: active, displayed: displayed)
                }
                if let active, active.onBreak {
                    Action(title: L.t("End break"), id: "break.end", primary: true) {
                        Task { await model.punch(.endBreak) }
                    }.disabled(model.busy)
                }
                Action(title: L.t(active == nil ? "Clock in" : "Clock out"),
                       id: active == nil ? "clock.in" : "clock.out",
                       primary: active?.onBreak != true && (active != nil || displayed == nil)) {
                    Task { await model.punch(active == nil ? .clockIn : .clockOut) }
                }.disabled(model.busy)
                if let active, !active.onBreak {
                    Action(title: L.t("Start break"), id: "break.start") {
                        Task { await model.punch(.startBreak, paid: paidBreak) }
                    }.disabled(model.busy)
                    Toggle(L.t("Paid break"), isOn: $paidBreak).font(.subheadline)
                        .accessibilityIdentifier("break.paid")
                }
                if let latest, undo == nil {
                    Action(title: L.f("Clocked out at %@", Format.time(latest.end ?? time, latest.timeZone)),
                           id: "today.completed", compact: true) { open(.shift(latest.id)) }
                }
            }.timeSlip()
        }
    }

    private func readout(at time: Date, active: Shift?, displayed: Shift?) -> some View {
        let live = ledger.liveNet(at: time, clock: Launch.uiTesting ? nil : ClockAnchor.now(time))
        let resting = active?.onBreak == true
        let accumulated = active != nil ? live : (displayed?.net ?? 0)
        let elapsed = active.map { shift in
            max(0, time.timeIntervalSince(ShiftAttributes.ContentState(shift: shift, ledger: ledger, at: time).timerStart))
        } ?? 0
        let state = resting ? "On break" : (active != nil ? "Clocked in" : (displayed == nil ? "Ready to clock in" : "Clocked out"))
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Circle().fill(resting ? Color.orange : Theme.accent).frame(width: 8, height: 8)
                Text(L.t(state)).font(.subheadline.bold())
            }
            Text(displayed == nil ? Format.time(time) : Format.duration(resting ? elapsed : accumulated, padded: true))
                .font(.system(size: clockSize, weight: .bold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.42).accessibilityIdentifier("clock.elapsed")
            Text(displayed == nil ? L.t("Local time") : L.t("Net time this shift") + " · " + Format.duration(accumulated))
                .font(.caption).foregroundStyle(Theme.muted)
            Divider().overlay(Theme.accent)
            if let shift = displayed {
                PunchRow(label: L.t("Clock in"), value: Format.time(shift.start, shift.timeZone))
                if resting, let pause = shift.breaks.last {
                    PunchRow(label: L.t("Start break"), value: Format.time(pause.start, shift.timeZone))
                } else {
                    PunchRow(label: L.t("Unpaid break"), value: Format.duration(shift.unpaid(at: shift.end ?? time)))
                    if let end = shift.end { PunchRow(label: L.t("Clock out"), value: Format.time(end, shift.timeZone)) }
                }
            }
        }
    }

    private var jobPanel: some View {
        HStack(spacing: 12) {
            Image(systemName: "briefcase.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text(clockJob.name).font(.headline)
                if let rate = clockJob.rate(at: model.now) {
                    Text(Format.money(rate.amount, rate.currency)).font(.caption).foregroundStyle(Theme.muted)
                }
            }
            Spacer()
            if let shift = ledger.active {
                Action(title: L.t("Edit shift"), id: "today.edit", compact: true) { open(.shift(shift.id)) }
            }
            Action(title: L.t("Change job"), id: "today.jobs", compact: true) { jobs = true }
        }.panel(padding: 10)
    }

    private var weekPanel: some View {
        let period = PayPeriod.current(model.now, job: clockJob)
        let shifts = ledger.completed(period, jobID: clockJob.id)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Stat(label: L.t(clockJob.period == .week ? "This week" : "Period total"), value: Format.duration(shifts.reduce(0) { $0 + $1.net }))
                Action(title: L.t("Reconcile"), id: "today.reconcile", compact: true) { selectTab(.reconcile) }
            }
            PeriodBars(shifts: shifts, period: period)
        }.panel()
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
            if !shifts.isEmpty { PeriodBars(shifts: shifts, period: period).panel(padding: 10) }
            if shifts.contains(where: { $0.suspicious == true }) {
                Label(L.t("The phone clock was changed around this punch."), systemImage: "exclamationmark.triangle")
                    .font(.footnote).panel(tinted: true, padding: 9)
            }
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
                        if let end = shift.end, !PayPeriod.calendar(shift.timeZone).isDate(shift.start, inSameDayAs: end) {
                            Label(L.t("Overnight shift"), systemImage: "moon.stars").font(.caption.bold()).foregroundStyle(Theme.link)
                            OvernightBar(shift: shift, end: end)
                        }
                        if shift.suspicious == true {
                            Text(L.t("Time suspicious")).font(.caption.bold()).foregroundStyle(Theme.short)
                        }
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
    let first = Format.time(shift.start, shift.timeZone)
    guard let end = shift.end else { return first + " – " + L.t("In progress") }
    let next = !PayPeriod.calendar(shift.timeZone).isDate(shift.start, inSameDayAs: end)
    let date = next ? Format.day(end, shift.timeZone, weekday: true) + " " : ""
    return first + " – " + date + Format.time(end, shift.timeZone)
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
