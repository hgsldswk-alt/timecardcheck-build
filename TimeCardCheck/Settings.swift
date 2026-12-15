import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import UIKit

struct CurrencyPicker: View {
    @Binding var value: String
    let id: String
    var body: some View {
        Picker(L.t("Currency"), selection: $value) {
            ForEach(Currency.codes.sorted(), id: \.self) { Text($0).tag($0) }
        }.accessibilityIdentifier(id)
    }
}

struct SettingsPage: View {
    @EnvironmentObject private var model: AppModel
    let ledger: Ledger
    let close: () -> Void
    @State private var editing: Job?
    @State private var adding = false
    @State private var sending = false
    @State private var code: PreviewCode?
    @State private var importing = false
    @State private var reminder = false

    var body: some View {
        Page {
            Heading(title: L.t("Settings"), trailing: AnyView(Action(title: L.t("Back"), id: "settings.back", compact: true, run: close)))
            VStack(alignment: .leading, spacing: 7) {
                Text(L.t("Jobs, rates and periods")).font(.headline)
                ForEach(ledger.jobs) { job in
                    Action(title: job.name, id: "settings.job." + job.id.uuidString) { editing = job }
                }
                Action(title: L.t("Add job"), id: "settings.addJob") { model.unlock { adding = true } }
            }.panel()
            VStack(alignment: .leading, spacing: 7) {
                Text(L.t("Share job setup")).font(.headline)
                Action(title: L.t("Copy job setup"), id: "settings.copyCode") { sending = true }
                Action(title: L.t("Paste code"), id: "settings.paste") {
                    let value = Launch.uiTesting ? ProcessInfo.processInfo.environment["TC_TEST_CODE"] : UIPasteboard.general.string
                    parse(value ?? "")
                }
                Action(title: L.t("Import setup file"), id: "settings.file") { importing = true }
            }.panel()
            Action(title: L.t("Local reminder"), id: "settings.reminder") { reminder = true }
            if model.canPurchase {
                Action(title: L.t("Lifetime unlock"), id: "settings.pro") { model.paywall = true }
            }
            RelatedTools(expanded: true)
            Link(destination: Launch.support) {
                Text(L.t("Help and privacy")).frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("settings.help")
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
            Link(destination: URL(string: "mailto:2522855586@qq.com?subject=Time%20Card%20Check%20\(version)%20Feedback")!) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(L.t("Contact Us"), systemImage: "envelope").font(.headline)
                    Text(verbatim: L.t("Feedback:") + " 2522855586@qq.com")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.multilineTextAlignment(.leading).frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("settings.feedback")
        }
        .sheet(item: $editing) { JobEditor(job: $0) }
        .sheet(isPresented: $adding) { JobEditor(job: Job(), new: true) }
        .sheet(isPresented: $sending) { SendCodePage(job: ledger.job) }
        .sheet(item: $code) { ImportCodePage(code: $0.code, current: ledger.job) }
        .sheet(isPresented: $reminder) { ReminderPage() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText]) { result in
            do {
                let url = try result.get()
                Task {
                    do {
                        let value = try await Task.detached(priority: .utility) {
                            let allowed = url.startAccessingSecurityScopedResource()
                            defer { if allowed { url.stopAccessingSecurityScopedResource() } }
                            let file = try FileHandle(forReadingFrom: url)
                            defer { try? file.close() }
                            let data = try file.read(upToCount: JobCode.maximumLength + 1) ?? Data()
                            guard let text = String(data: data, encoding: .utf8) else { throw LedgerError.input }
                            return text
                        }.value
                        parse(value)
                    } catch { model.error = L.t("This setup code is invalid.") }
                }
            } catch { model.error = L.t("Could not read the setup file.") }
        }
    }

    private func parse(_ value: String) {
        do { code = PreviewCode(code: try JobCode.decode(value)) }
        catch { model.error = L.t("This setup code is invalid.") }
    }

    private struct PreviewCode: Identifiable {
        let id = UUID()
        let code: JobCode
    }
}

struct JobSelector: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let ledger: Ledger
    @State private var issue: String?

    var body: some View {
        Page {
            EditorHeader(title: L.t("Change job"))
            ForEach(ledger.jobs) { job in
                Action(title: job.name, id: "job.select." + job.id.uuidString) {
                    let id = job.id
                    Task {
                        if await model.save({ $0.selectedJob = id }) { dismiss() }
                        else { issue = model.error }
                    }
                }
            }
            if ledger.active != nil {
                Text(L.t("The active shift stays with its original job.")).font(.caption)
            }
            if let issue { Text(issue).font(.caption) }
        }
    }
}

struct JobEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let job: Job
    let new: Bool
    let quickRate: Bool

    @State private var alias: String
    @State private var rateText: String
    @State private var currency: String
    @State private var effective: Date
    @State private var rateChanged = false
    @State private var breakMinutes: Int
    @State private var period: PeriodLength
    @State private var anchor: Date
    @State private var roundingEnabled: Bool
    @State private var rounding: RoundingRule
    @State private var overtimeEnabled: Bool
    @State private var overtime: OvertimeRule
    @State private var multiplier: String
    @State private var issue: String?

    init(job: Job, new: Bool = false, quickRate: Bool = false) {
        self.job = job
        self.new = new
        self.quickRate = quickRate
        let rate = job.rate(at: Date()) ?? job.rates.max { $0.effective < $1.effective }
        _alias = State(initialValue: job.alias ?? "")
        _rateText = State(initialValue: rate?.amount.formatted(.number.grouping(.never)) ?? "")
        _currency = State(initialValue: rate?.currency ?? Locale.current.currency?.identifier ?? "USD")
        _effective = State(initialValue: Date())
        _breakMinutes = State(initialValue: job.suggestedBreak)
        _period = State(initialValue: job.period)
        _anchor = State(initialValue: job.anchor ?? PayPeriod.current(Date(), job: job).start)
        _roundingEnabled = State(initialValue: job.rounding != nil)
        _rounding = State(initialValue: job.rounding ?? RoundingRule())
        _overtimeEnabled = State(initialValue: job.overtime != nil)
        _overtime = State(initialValue: job.overtime ?? OvertimeRule())
        _multiplier = State(initialValue: (job.overtime?.multiplier ?? 1.5).formatted(.number))
    }

    var body: some View {
        Page {
            EditorHeader(title: L.t(quickRate ? "Set hourly rate" : new ? "Add job" : "Job settings"))
            if !quickRate {
                TextField(L.t("Job name"), text: $alias).textFieldStyle(.roundedBorder).accessibilityIdentifier("job.name")
            }
            ratePanel
            if !quickRate { rulesPanel }
            if let issue { Text(issue).font(.caption) }
            Action(title: L.t("Save"), id: "job.save", primary: true) { Task { await save() } }
                .disabled(model.busy)
        }
        .keyboardDone()
    }

    private var ratePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(L.t("Hourly rate"), text: $rateText).textFieldStyle(.roundedBorder)
                .keyboardType(.decimalPad).accessibilityIdentifier("job.rate")
                .onChange(of: rateText) { _, _ in rateChanged = true }
            CurrencyPicker(value: $currency, id: "job.currency")
                .onChange(of: currency) { _, _ in rateChanged = true }
            DatePicker(L.t("Rate effective date"), selection: $effective, displayedComponents: .date)
                .accessibilityIdentifier("job.effective")
                .onChange(of: effective) { _, _ in rateChanged = true }
            if model.hasPro && !quickRate {
                ForEach(job.rates.sorted { $0.effective > $1.effective }, id: \.self) { rate in
                    LineItem(label: Format.day(rate.effective), value: Format.money(rate.amount, rate.currency))
                }
            }
        }.panel()
    }

    private var rulesPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(L.t("Pay cycle"), selection: $period) {
                ForEach(PeriodLength.allCases) { Text($0.label).tag($0) }
            }.accessibilityIdentifier("job.period")
            DatePicker(L.t("First day of a pay period"), selection: $anchor, displayedComponents: .date)
                .accessibilityIdentifier("job.anchor")
            NumberInput(title: L.t("Suggested break"), value: $breakMinutes, id: "job.break")
            if model.hasPro {
                Divider()
                Toggle(L.t("Rounding rule"), isOn: $roundingEnabled).accessibilityIdentifier("job.rounding")
                if roundingEnabled { RoundingControls(rule: $rounding) }
                Toggle(L.t("Overtime rule"), isOn: $overtimeEnabled).accessibilityIdentifier("job.overtime")
                if overtimeEnabled {
                    NumberInput(title: L.t("Daily hours threshold"), value: $overtime.dailyHours, id: "job.overtime.day")
                    NumberInput(title: L.t("Weekly hours threshold"), value: $overtime.weeklyHours, id: "job.overtime.week")
                    TextField(L.t("Overtime multiplier"), text: $multiplier).textFieldStyle(.roundedBorder)
                        .keyboardType(.decimalPad).accessibilityIdentifier("job.overtime.multiplier")
                    Text(L.t("Use 0 to disable a threshold. Overtime applies once when either threshold is passed.")).font(.caption)
                }
            }
        }.panel()
    }

    private func save() async {
        let name = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count <= 60, !name.contains(where: \.isNewline), (0...1440).contains(breakMinutes) else {
            issue = LedgerError.input.message
            return
        }
        var draft = job
        let pro = model.hasPro
        let now = model.now
        if !quickRate {
            draft.alias = name.isEmpty ? nil : name
            draft.suggestedBreak = breakMinutes
            draft.period = period
            draft.anchor = PayPeriod.calendar(job.timeZone).startOfDay(for: anchor)
            if pro {
                draft.rounding = roundingEnabled ? rounding : nil
                var rule = overtime
                rule.multiplier = Format.decimal(multiplier) ?? 0
                guard !overtimeEnabled || rule.valid else { issue = LedgerError.input.message; return }
                draft.overtime = overtimeEnabled ? rule : nil
            }
        }
        if rateChanged || new {
            if rateText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                draft.rates = []
            } else {
                let date = PayPeriod.calendar(job.timeZone).startOfDay(for: effective)
                let newRate = Rate(amount: Format.decimal(rateText) ?? -1, currency: currency, effective: date)
                guard newRate.valid else { issue = LedgerError.input.message; return }
                if !pro { draft.rates = [] }
                draft.rates.removeAll { $0.effective == date }
                draft.rates.append(newRate)
            }
        }
        let quickRate = quickRate
        let isNew = new
        if await model.save({ ledger in
            if isNew {
                guard ledger.entitlement.hasPro(at: now) else { throw LedgerError.locked }
                ledger.jobs.append(draft)
                ledger.selectedJob = draft.id
            } else {
                guard let index = ledger.jobs.firstIndex(where: { $0.id == draft.id }) else { throw LedgerError.stale }
                guard index == 0 || ledger.entitlement.hasPro(at: now) else { throw LedgerError.locked }
                ledger.jobs[index] = draft
                if quickRate {
                    let candidate = ledger.shifts.indices.filter { ledger.shifts[$0].jobID == draft.id }
                        .max { ledger.shifts[$0].start < ledger.shifts[$1].start }
                    if let candidate, ledger.shifts[candidate].rate == nil,
                       let savedRate = draft.rate(at: ledger.shifts[candidate].start) {
                        ledger.shifts[candidate].rate = savedRate
                    }
                }
            }
        }) { dismiss() }
        else { issue = model.error }
    }
}

struct RelatedTools: View {
    @State var expanded = false
    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 4) {
                tool("Shift calendar", "See your next shift", url: "https://apps.apple.com/app/id6833913293", id: "related.calendar")
                tool("Tip log", "Log tips by shift", url: "https://apps.apple.com/app/id6836238653", id: "related.tips")
            }
        } label: {
            Text(L.t("More tools for shift work")).font(.subheadline.bold()).frame(minHeight: 44)
        }
        .accessibilityIdentifier("related.tools").panel(padding: 9)
    }

    private func tool(_ title: String, _ subtitle: String, url: String, id: String) -> some View {
        Link(destination: URL(string: url)!) {
            VStack(alignment: .leading) {
                Text(L.t(title)).font(.subheadline.bold())
                Text(L.t(subtitle)).font(.caption)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.accessibilityIdentifier(id)
    }
}

struct ReminderPage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var enabled = false
    @State private var time = Date()
    @State private var issue: String?
    private let identifier = "shift-reminder"

    var body: some View {
        Page {
            EditorHeader(title: L.t("Local reminder"))
            Toggle(L.t("Daily shift reminder"), isOn: $enabled).accessibilityIdentifier("reminder.enabled")
            if enabled {
                DatePicker(L.t("Reminder time"), selection: $time, displayedComponents: .hourAndMinute).accessibilityIdentifier("reminder.time")
            }
            if let issue { Text(issue).font(.caption) }
            Action(title: L.t("Save"), id: "reminder.save", primary: true) { Task { await save() } }
        }
        .task {
            let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
            if let trigger = requests.first(where: { $0.identifier == identifier })?.trigger as? UNCalendarNotificationTrigger {
                enabled = true
                time = Calendar.current.date(from: trigger.dateComponents) ?? Date()
            }
        }
    }

    private func save() async {
        let center = UNUserNotificationCenter.current()
        if !enabled {
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            dismiss()
            return
        }
        do {
            guard try await center.requestAuthorization(options: [.alert, .sound]) else {
                issue = L.t("Notifications are disabled in system settings.")
                return
            }
            let content = UNMutableNotificationContent()
            content.title = L.t("Time Card Check")
            content.body = L.t("Remember to record your shift.")
            content.sound = .default
            let trigger = UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents([.hour, .minute], from: time), repeats: true)
            try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
            dismiss()
        } catch { issue = L.t("Could not schedule the reminder.") }
    }
}
