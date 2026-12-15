import StoreKit
import SwiftUI
import UIKit

enum MainTab: String, CaseIterable {
    case today, week, reconcile
    var label: String {
        switch self {
        case .today: L.t("Today")
        case .week: L.t("This week")
        case .reconcile: L.t("Reconcile")
        }
    }
}

enum Route: Hashable {
    case settings, shift(UUID), rounding(UUID), export, share(Bool)
}

@main
struct TimeCardCheckApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(model)
                .preferredColorScheme(.light)
                .tint(Theme.link)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scene
    @Environment(\.requestReview) private var requestReview
    @State private var tab: MainTab = .today
    @State private var path: [Route] = []
    @State private var selectedPeriod: PayPeriod?
    @State private var choosePeriod = false
    @State private var editingHours = false

    private var period: PayPeriod? {
        model.ledger.map { selectedPeriod ?? PayPeriod.current(model.now, job: $0.job) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let ledger = model.ledger, let period {
                    switch tab {
                    case .today: TodayPage(ledger: ledger, selectTab: select, open: open)
                    case .week: WeekPage(ledger: ledger, period: period, choosePeriod: showPeriod, reconcile: { tab = .reconcile }, open: open)
                    case .reconcile: ReconcilePage(ledger: ledger, period: period, choosePeriod: showPeriod, open: open, editingHours: $editingHours)
                    }
                } else {
                    Page {
                        Heading(title: L.t("Today"))
                        if model.error == nil {
                            ProgressView().accessibilityLabel(L.t("Loading records"))
                        } else {
                            Action(title: L.t("Try again"), id: "storage.retry", primary: true) {
                                Task { await model.start() }
                            }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if tab != .reconcile || !editingHours { tabs }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in
                if let ledger = model.ledger, let period {
                    destination(route, ledger: ledger, period: period)
                        .navigationBarBackButtonHidden(true)
                        .toolbar(.hidden, for: .navigationBar)
                }
            }
        }
        .task { await model.start() }
        .onOpenURL { url in
            guard url.scheme?.lowercased() == "timecardcheck", url.host?.lowercased() == "reconcile" else { return }
            selectedPeriod = nil
            path.removeAll()
            tab = .reconcile
            Task { await model.refresh() }
        }
        .onChange(of: scene) { _, new in
            if new == .active { Task { await model.refresh() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            Task { await model.refresh() }
        }
        .onChange(of: model.ledger?.job.id) { _, _ in selectedPeriod = nil }
        .sheet(isPresented: $choosePeriod) {
            if let period { PeriodEditor(period: period) { selectedPeriod = $0 } }
        }
        .sheet(isPresented: $model.paywall) { PaywallPage() }
        .overlay(alignment: .top) {
            if let error = model.error, !model.paywall, !choosePeriod {
                ErrorBanner(message: error)
            }
        }
        .task(id: "\(path.isEmpty)-\(tab.rawValue)-\(model.ledger?.useDays.count ?? 0)-\(model.paywall)-\(model.busy)-\(choosePeriod)-\(model.error == nil)-\(scene)") {
            guard path.isEmpty, tab == .today, scene == .active, !choosePeriod else { return }
            do { try await Task.sleep(for: .seconds(13)) } catch { return }
            await model.attemptReviewIfIdle()
        }
        .onChange(of: model.reviewReady) { _, ready in
            guard ready else { return }
            model.reviewReady = false
            if path.isEmpty, tab == .today, scene == .active, !choosePeriod,
               !model.paywall, model.error == nil { requestReview() }
        }
    }

    @ViewBuilder private func destination(_ route: Route, ledger: Ledger, period: PayPeriod) -> some View {
        switch route {
        case .settings: SettingsPage(ledger: ledger, close: back)
        case .shift(let id):
            if let shift = ledger.shifts.first(where: { $0.id == id }) {
                ShiftPage(shift: shift, job: ledger.job(shift.jobID), period: period, close: back, open: open)
            }
        case .rounding(let id):
            if let shift = ledger.shifts.first(where: { $0.id == id }) {
                RoundingPage(shift: shift, job: ledger.job(shift.jobID), allShifts: ledger.shifts, close: back)
            }
        case .export: ExportPage(ledger: ledger, period: period, close: back)
        case .share(let milestone): ShareCardPage(ledger: ledger, milestone: milestone, close: back)
        }
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach(MainTab.allCases, id: \.self) { item in
                Button { select(item) } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item == .today ? "clock" : (item == .week ? "calendar" : "scalemass"))
                            .font(.system(size: 18, weight: tab == item ? .semibold : .regular))
                            .foregroundStyle(tab == item ? Theme.link : Theme.muted).accessibilityHidden(true)
                        Text(item.label).font(.footnote.bold()).foregroundStyle(tab == item ? Theme.link : Theme.muted)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("tab." + item.rawValue)
                .accessibilityAddTraits(tab == item ? [.isSelected] : [])
            }
        }
        .padding(.horizontal, 10).padding(.top, 5)
        .background(Theme.paper)
        .overlay(alignment: .top) { Divider() }
    }

    private func select(_ item: MainTab) {
        if item == .reconcile && tab == .today { selectedPeriod = nil }
        tab = item
    }

    private func showPeriod() { choosePeriod = true }
    private func open(_ route: Route) { path.append(route) }
    private func back() { if !path.isEmpty { path.removeLast() } }
}

struct ErrorBanner: View {
    @EnvironmentObject private var model: AppModel
    let message: String

    var body: some View {
        HStack(spacing: 10) {
            Text(message).font(.footnote)
            Spacer(minLength: 3)
            Action(title: L.t("Dismiss"), id: "message.dismiss", compact: true) { model.error = nil }
        }
        .panel(tinted: true, padding: 8).padding(.horizontal, 14)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("message.banner")
    }
}
