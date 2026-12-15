import ActivityKit
import AppIntents
import Foundation
import WidgetKit

struct QuickPunchIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Quick punch"
    static let openAppWhenRun = false
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Active shift") var expected: String
    @Parameter(title: "Action") var action: String
    @Parameter(title: "Last punch") var generation: String

    init() {}
    init(expected: UUID?, generation: UUID?, action: Punch) {
        self.expected = expected?.uuidString ?? "-"
        self.generation = generation?.uuidString ?? "-"
        self.action = action.rawValue
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let punch = Punch(rawValue: action) else {
            return .result(dialog: "Open the app to try again.")
        }
        let expectedID = UUID(uuidString: expected)
        let generationID = UUID(uuidString: generation)
        guard expected.isEmpty || expected == "-" || expectedID != nil,
              generation.isEmpty || generation == "-" || generationID != nil,
              (punch == .clockIn) == (expectedID == nil) else {
            return .result(dialog: "Open the app to try again.")
        }
        let now = Date()
        do {
            _ = try await LedgerDisk().access(at: now, initialize: false) { ledger in
                try ledger.widgetPunch(punch, at: now, expected: expectedID, generation: generationID, clock: .now(now))
            }
            await ShiftActivitySync.refresh()
            return .result(dialog: "Punch saved.")
        } catch {
            await ShiftActivitySync.refresh()
            return .result(dialog: "Open the app to try again.")
        }
    }
}

@MainActor
enum ShiftActivitySync {
    static func refresh() async {
        WidgetCenter.shared.reloadAllTimelines()
        #if TIME_CARD_HOST
        let previous = pending
        let next = Task {
            await previous?.value
            await reconcile()
        }
        pending = next
        await next.value
        #endif
    }

    #if TIME_CARD_HOST
    private static var pending: Task<Void, Never>?
    private static let startedKey = "lastPresentedShiftActivity"

    private static func reconcile() async {
        let now = Date()
        guard let ledger = try? await LedgerDisk().access(at: now, initialize: false) else { return }
        let activities = Activity<ShiftAttributes>.activities
        let shift = ledger.active
        let current = activities.first { $0.attributes.shiftID == shift?.id }
        for old in activities where old.id != current?.id {
            await old.end(nil, dismissalPolicy: .immediate)
        }
        guard let shift else {
            UserDefaults.standard.removeObject(forKey: startedKey)
            return
        }
        let state = ShiftAttributes.ContentState(shift: shift, ledger: ledger, at: now)
        let content = ActivityContent(state: state, staleDate: nil)
        if let current {
            if current.content.state != state { await current.update(content) }
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled,
              UserDefaults.standard.string(forKey: startedKey) != shift.id.uuidString else { return }
        let attributes = ShiftAttributes(shiftID: shift.id)
        if (try? Activity.request(attributes: attributes, content: content, pushType: nil)) != nil {
            UserDefaults.standard.set(shift.id.uuidString, forKey: startedKey)
        }
    }
    #endif
}
