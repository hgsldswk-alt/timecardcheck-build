import AppIntents
import SwiftUI
import WidgetKit

struct QuickPunchIntent: AppIntent {
    static let title: LocalizedStringResource = "Quick punch"
    static let openAppWhenRun = false

    @Parameter(title: "Active shift") var expected: String
    @Parameter(title: "Action") var action: String
    @Parameter(title: "Last punch") var generation: String

    init() {}
    init(expected: UUID?, generation: UUID?, action: Punch) {
        self.expected = expected?.uuidString ?? ""
        self.action = action.rawValue
        self.generation = generation?.uuidString ?? ""
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let punch = Punch(rawValue: action), punch == .clockIn || punch == .clockOut else {
            return .result(dialog: "Open the app to try again.")
        }
        let time = Date()
        let expectedID = UUID(uuidString: expected)
        let generationID = UUID(uuidString: generation)
        guard expected.isEmpty || expectedID != nil, generation.isEmpty || generationID != nil else {
            return .result(dialog: "Open the app to try again.")
        }
        do {
            _ = try await LedgerDisk().access(at: time, initialize: false) {
                guard $0.lastPunchToken == generationID else { throw LedgerError.stale }
                try $0.punch(punch, at: time, token: UUID(), expected: expectedID, jobID: nil, paid: false, clock: .now(time))
            }
            WidgetCenter.shared.reloadAllTimelines()
            return .result(dialog: "Punch saved.")
        } catch {
            WidgetCenter.shared.reloadAllTimelines()
            return .result(dialog: "Open the app to try again.")
        }
    }
}

struct PunchEntry: TimelineEntry {
    var date: Date
    var activeID: UUID?
    var generation: UUID?
    var hasPro = false
    var expires: Date?
    var initialized = false
}

struct PunchProvider: TimelineProvider {
    func placeholder(in context: Context) -> PunchEntry { PunchEntry(date: Date(), hasPro: true, initialized: true) }

    func getSnapshot(in context: Context, completion: @escaping (PunchEntry) -> Void) {
        if context.isPreview { completion(placeholder(in: context)); return }
        Task { completion(await entry()) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PunchEntry>) -> Void) {
        Task {
            let current = await entry()
            var entries = [current]
            if let expiry = current.expires, expiry > current.date {
                entries.append(PunchEntry(date: expiry, initialized: true))
            }
            completion(Timeline(entries: entries, policy: .after(Date().addingTimeInterval(900))))
        }
    }

    private func entry() async -> PunchEntry {
        let now = Date()
        guard let ledger = try? await LedgerDisk().access(at: now, initialize: false)
        else { return PunchEntry(date: now) }
        return PunchEntry(date: now, activeID: ledger.active?.id, generation: ledger.lastPunchToken, hasPro: ledger.entitlement.hasPro(at: now),
                          expires: nil,
                          initialized: true)
    }
}

@main
struct QuickPunchWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "QuickPunch", provider: PunchProvider()) { entry in
            VStack(alignment: .leading, spacing: 8) {
                Label(L.t("Quick punch"), systemImage: "clock").font(.headline)
                Spacer()
                if entry.initialized {
                    Button(intent: QuickPunchIntent(expected: entry.activeID, generation: entry.generation, action: entry.activeID == nil ? .clockIn : .clockOut)) {
                        Text(L.t(entry.activeID == nil ? "Clock in" : "Clock out"))
                            .font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .accessibilityIdentifier("widget.punch")
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.16, green: 0.42, blue: 0.64))
                } else {
                    Text(L.t("Open the app first")).font(.subheadline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .containerBackground(Color(red: 0.98, green: 0.98, blue: 0.97), for: .widget)
        }
        .configurationDisplayName(L.t("Quick punch"))
        .description(L.t("Clock in or out from the Home Screen."))
        .supportedFamilies([.systemSmall])
    }
}
