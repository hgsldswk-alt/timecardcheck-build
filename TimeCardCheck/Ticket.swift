import SwiftUI

private struct TimeSlip: Shape {
    func path(in r: CGRect) -> Path {
        let notch: CGFloat = 21
        let curve: CGFloat = 18
        var p = Path()
        p.move(to: CGPoint(x: 0, y: notch))
        p.addLine(to: CGPoint(x: notch, y: 0))
        p.addLine(to: CGPoint(x: r.width - curve, y: 0))
        p.addQuadCurve(to: CGPoint(x: r.width, y: curve), control: CGPoint(x: r.width, y: 0))
        p.addLine(to: CGPoint(x: r.width, y: r.height - curve))
        p.addQuadCurve(to: CGPoint(x: r.width - curve, y: r.height), control: CGPoint(x: r.width, y: r.height))
        p.addLine(to: CGPoint(x: curve, y: r.height))
        p.addQuadCurve(to: CGPoint(x: 0, y: r.height - curve), control: CGPoint(x: 0, y: r.height))
        p.closeSubpath()
        return p
    }
}

extension View {
    func timeSlip() -> some View {
        padding(17)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                TimeSlip().fill(Color(red: 1, green: 0.973, blue: 0.906))
                    .shadow(color: Theme.ink.opacity(0.11), radius: 7, y: 4)
                    .overlay(alignment: .topTrailing) {
                        Circle().fill(Theme.paper)
                            .overlay(Circle().stroke(.black.opacity(0.08), lineWidth: 1))
                            .frame(width: 14, height: 14).padding(14)
                    }
                    .allowsHitTesting(false)
            }
    }
}

struct PunchRow: View {
    var label: String
    var value: String
    var body: some View {
        HStack {
            Text(label).font(.subheadline)
            Spacer()
            Text(value).font(.system(.subheadline, design: .monospaced).weight(.semibold))
                .foregroundStyle(Theme.link)
                .padding(.vertical, 2).padding(.horizontal, 7)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.link.opacity(0.7)))
                .rotationEffect(.degrees(-2))
        }
        .accessibilityElement(children: .combine)
    }
}

struct PeriodBars: View {
    let shifts: [Shift]
    let period: PayPeriod
    private var days: [Date] {
        let cal = PayPeriod.calendar(period.zoneValue)
        let count = cal.dateComponents([.day], from: period.start, to: period.end).day ?? 0
        guard (1...14).contains(count) else { return [] }
        return (0..<count).compactMap { cal.date(byAdding: .day, value: $0, to: period.start) }
    }
    var body: some View {
        let totals = Dictionary(grouping: shifts) {
            PayPeriod.accountingDay(for: $0, zone: period.zoneValue)
        }.mapValues { $0.reduce(0.0) { $0 + $1.net } }
        let peak = max(1.0, totals.values.max() ?? 0)
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(days, id: \.self) { date in
                let value = totals[date] ?? 0
                VStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 5).fill(value > 0 ? Theme.accent : Theme.line)
                        .frame(maxWidth: 36).frame(height: max(4, CGFloat(38 * value / peak)))
                    Text(date, format: .dateTime.weekday(.narrow))
                        .font(.caption2).foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Format.day(date, period.zoneValue, weekday: true))
                .accessibilityValue(Format.duration(value))
            }
        }.environment(\.timeZone, period.zoneValue)
    }
}

struct OvernightBar: View {
    let shift: Shift
    let end: Date
    var body: some View {
        let midnight = PayPeriod.calendar(shift.timeZone).startOfDay(for: end)
        let total = max(1, end.timeIntervalSince(shift.start))
        let ratio = max(0, min(1, midnight.timeIntervalSince(shift.start) / total))
        VStack(spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.accent.opacity(0.38))
                    Capsule().fill(Theme.link).frame(width: geo.size.width * CGFloat(ratio))
                    Rectangle().fill(.white).frame(width: 2).offset(x: geo.size.width * CGFloat(ratio))
                }
            }.frame(height: 9)
            HStack {
                Text(Format.time(shift.start, shift.timeZone))
                Spacer()
                Text(Format.day(midnight, shift.timeZone))
                Spacer()
                Text(Format.time(end, shift.timeZone))
            }.font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
        }.accessibilityIdentifier("week.overnight")
    }
}
