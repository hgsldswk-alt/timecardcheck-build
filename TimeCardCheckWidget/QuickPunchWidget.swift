import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct TimeCardWidgets: WidgetBundle {
    var body: some Widget {
        QuickPunchWidget()
        WeeklyHoursWidget()
        ShiftLiveActivity()
    }
}

private enum Ink {
    static let navy = Color(red: 0.09, green: 0.20, blue: 0.30)
    static let blue = Color(red: 0.13, green: 0.43, blue: 0.66)
    static let amber = Color(red: 0.98, green: 0.74, blue: 0.27)
    static let paper = Color(red: 1.0, green: 0.97, blue: 0.91)
}

private struct PunchEntry: TimelineEntry {
    let date: Date
    var initialized = false
    var activeID: UUID?
    var generation: UUID?
    var state: ShiftAttributes.ContentState?
    var weekSeconds: TimeInterval = 0
    var weekCount = 0
    var weekRunning = false
    var weekEnd: Date?

    init(date: Date, ledger: Ledger? = nil) {
        self.date = date
        guard let ledger else { return }
        initialized = true
        generation = ledger.lastPunchToken
        let active = ledger.active
        activeID = active?.id
        if let active {
            state = .init(shift: active, ledger: ledger, at: date)
        }

        let job = ledger.job
        let calendar = PayPeriod.calendar(job.timeZone)
        guard let interval = calendar.dateInterval(of: .weekOfYear, for: date) else { return }
        weekEnd = interval.end
        let period = PayPeriod(start: interval.start, end: interval.end, zone: job.timeZone)
        let completed = ledger.completed(period, jobID: job.id)
        weekSeconds = completed.reduce(0) { $0 + $1.net }
        weekCount = completed.count
        if let active, active.jobID == job.id {
            let day = PayPeriod.accountingDay(for: active, zone: job.timeZone)
            if day >= period.start, day < period.end {
                weekCount += 1
                weekSeconds += ledger.liveNet(at: date, clock: .now(date))
                weekRunning = !active.onBreak || active.breaks.last?.paid == true
            }
        }
    }

    var punch: QuickPunchIntent {
        QuickPunchIntent(expected: activeID, generation: generation, action: activeID == nil ? .clockIn : .clockOut)
    }
    var punchTitle: String { L.t(activeID == nil ? "Clock in" : "Clock out") }
    var symbol: String { activeID == nil ? "arrow.right.to.line" : "rectangle.portrait.and.arrow.right" }
}

private struct PunchProvider: TimelineProvider {
    func placeholder(in context: Context) -> PunchEntry {
        let now = Date()
        var sample = PunchEntry(date: now, ledger: Ledger(at: now))
        sample.weekCount = 3
        sample.weekSeconds = 19 * 3600 + 54 * 60
        return sample
    }

    func getSnapshot(in context: Context, completion: @escaping (PunchEntry) -> Void) {
        if context.isPreview { completion(placeholder(in: context)); return }
        Task { completion(await entry()) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PunchEntry>) -> Void) {
        Task {
            let current = await entry()
            let retry = current.date.addingTimeInterval(current.initialized ? 900 : 300)
            completion(Timeline(entries: [current], policy: .after(min(retry, current.weekEnd ?? retry))))
        }
    }

    private func entry() async -> PunchEntry {
        let now = Date()
        let ledger = try? await LedgerDisk().access(at: now, initialize: false)
        return PunchEntry(date: now, ledger: ledger)
    }
}

private struct RunningTime: View {
    let start: Date
    var body: some View {
        Text(timerInterval: start...start.addingTimeInterval(14 * 86_400), countsDown: false)
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
    }
}

private struct PunchTile: View {
    @Environment(\.widgetFamily) private var family
    let entry: PunchEntry

    var body: some View {
        Group {
            if !entry.initialized {
                if family == .accessoryCircular {
                    Image(systemName: "clock").accessibilityLabel(L.t("Open the app first"))
                } else {
                    Label(L.t("Open the app first"), systemImage: "clock")
                        .font(.subheadline).foregroundStyle(family == .systemSmall ? Ink.navy : Color.primary)
                }
            } else if family == .systemSmall {
                home
            } else {
                accessory
            }
        }
        .containerBackground(for: .widget) {
            if family == .systemSmall { Ink.paper } else { Color.clear }
        }
    }

    private var home: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let state = entry.state {
                Text(L.t("Today") + " · " + L.t(state.onBreak ? "On break" : "Clocked in"))
                    .font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7)
                RunningTime(start: state.timerStart).font(.system(size: 30, weight: .bold))
            } else {
                Label(L.t("Today"), systemImage: "clock").font(.caption.bold())
                Text(L.t("Ready to clock in")).font(.headline).lineLimit(2).minimumScaleFactor(0.72)
            }
            Spacer(minLength: 0)
            Button(intent: entry.punch) {
                Label(entry.punchTitle, systemImage: entry.symbol)
                    .font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(.white).background(entry.activeID == nil ? Ink.blue : Ink.navy,
                                                        in: RoundedRectangle(cornerRadius: 14))
            }
            .accessibilityIdentifier("widget.punch")
            .buttonStyle(.plain)
        }
        .foregroundStyle(Ink.navy)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var accessory: some View {
        Button(intent: entry.punch) {
            if family == .accessoryCircular {
                VStack(spacing: 1) {
                    Image(systemName: entry.symbol).font(.headline)
                    Text(entry.punchTitle).font(.caption2.bold()).lineLimit(1).minimumScaleFactor(0.6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AccessoryWidgetBackground()).contentShape(Circle())
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Label(entry.punchTitle, systemImage: entry.symbol).font(.headline)
                    if let state = entry.state {
                        HStack(spacing: 4) {
                            if state.onBreak { Image(systemName: "cup.and.saucer.fill") }
                            RunningTime(start: state.timerStart)
                        }.font(.caption)
                    } else {
                        Text(L.t("Time Card Check")).font(.caption)
                    }
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
        }
        .accessibilityLabel(entry.punchTitle)
        .accessibilityIdentifier("widget.lock.punch")
        .buttonStyle(.plain)
    }
}

private struct QuickPunchWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "QuickPunch", provider: PunchProvider()) { entry in
            PunchTile(entry: entry)
        }
        .configurationDisplayName(L.t("Quick punch"))
        .description(L.t("Clock in / clock out"))
        .supportedFamilies([.systemSmall, .accessoryRectangular, .accessoryCircular])
    }
}

private struct WeeklyHoursWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "WeeklyHours", provider: PunchProvider()) { entry in
            VStack(alignment: .leading, spacing: 4) {
                Text(L.t("This week")).font(.caption.bold())
                if entry.initialized {
                    Group {
                        if entry.weekRunning {
                            RunningTime(start: entry.date.addingTimeInterval(-entry.weekSeconds))
                        } else {
                            Text(Format.duration(entry.weekSeconds)).monospacedDigit()
                        }
                    }.font(.system(size: 30, weight: .bold)).lineLimit(1).minimumScaleFactor(0.55)
                    Spacer(minLength: 0)
                    HStack(spacing: 3) {
                        Text(String(entry.weekCount) + " " + L.t(entry.weekCount == 1 ? "Shift" : "Shifts"))
                        Text("·")
                        Text(L.t("Reconcile"))
                        Image(systemName: "chevron.forward")
                    }.font(.caption).lineLimit(1).minimumScaleFactor(0.7)
                } else {
                    Text(L.t("Open the app first")).font(.subheadline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(Ink.navy)
            .widgetURL(URL(string: "timecardcheck://reconcile"))
            .containerBackground(Color.white, for: .widget)
        }
        .configurationDisplayName(L.t("This week"))
        .description(L.t("Hours logged"))
        .supportedFamilies([.systemSmall])
    }
}

private struct ShiftControls: View {
    let id: UUID
    let state: ShiftAttributes.ContentState

    var body: some View {
        HStack(spacing: 10) {
            Button(intent: QuickPunchIntent(expected: id, generation: state.generation,
                                             action: state.onBreak ? .endBreak : .startBreak)) {
                Image(systemName: state.onBreak ? "play.fill" : "cup.and.saucer.fill")
                    .frame(width: 48, height: 48)
                    .foregroundStyle(state.onBreak ? Ink.navy : Color.white)
                    .background(state.onBreak ? Ink.amber : Color.white.opacity(0.2), in: Circle())
            }
            .accessibilityLabel(L.t(state.onBreak ? "End break" : "Start break"))
            .accessibilityIdentifier("activity.break")
            Button(intent: QuickPunchIntent(expected: id, generation: state.generation, action: .clockOut)) {
                Image(systemName: "rectangle.portrait.and.arrow.right")
                    .frame(width: 48, height: 48)
                    .foregroundStyle(Ink.navy)
                    .background(Color.white, in: Circle())
            }
            .accessibilityLabel(L.t("Clock out"))
            .accessibilityIdentifier("activity.out")
        }
        .font(.title3.weight(.semibold))
        .buttonStyle(.plain)
    }
}

private struct ShiftLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ShiftAttributes.self) { context in
            let state = context.state
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    let start = Format.time(state.started, TimeZone(identifier: state.zone) ?? .current)
                    Text(L.t(state.onBreak ? "On break" : "Clocked in") + " · " + start)
                        .font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
                    RunningTime(start: state.timerStart)
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(state.onBreak ? Ink.amber : Color.white)
                    Text(L.t(state.onBreak ? "End break" : "Start break") + " · " + L.t("Clock out"))
                        .font(.caption2).lineLimit(1).minimumScaleFactor(0.75)
                }.frame(maxWidth: .infinity, alignment: .leading)
                ShiftControls(id: context.attributes.shiftID, state: state)
            }
            .padding(16).foregroundStyle(.white)
            .activityBackgroundTint(Color(red: 0.16, green: 0.29, blue: 0.42))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            let tint = state.onBreak ? Ink.amber : Color.cyan
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(L.t(state.onBreak ? "On break" : "Clocked in"),
                          systemImage: state.onBreak ? "cup.and.saucer.fill" : "clock.fill")
                        .font(.caption.bold()).foregroundStyle(tint)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(Format.time(state.started, TimeZone(identifier: state.zone) ?? .current))
                        .font(.caption.monospacedDigit())
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 8) {
                        RunningTime(start: state.timerStart).font(.title.bold())
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ShiftControls(id: context.attributes.shiftID, state: state)
                    }.padding(.horizontal, 4)
                }
            } compactLeading: {
                Image(systemName: state.onBreak ? "cup.and.saucer.fill" : "clock.fill").foregroundStyle(tint)
            } compactTrailing: {
                RunningTime(start: state.timerStart).font(.caption).frame(width: 54)
            } minimal: {
                Image(systemName: state.onBreak ? "cup.and.saucer.fill" : "clock.fill").foregroundStyle(tint)
            }.keylineTint(tint)
        }
    }
}
