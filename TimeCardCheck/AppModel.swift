import Foundation
import StoreKit
import SwiftUI
import WidgetKit

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var ledger: Ledger?
    @Published private(set) var busy = false
    @Published var error: String?
    @Published var paywall = false
    @Published var products: [Product] = []
    @Published var storeBusy = false
    @Published var reviewReady = false

    let disk = LedgerDisk(test: Launch.uiTesting)
    private let marker = TrialMarker()
    private var updates: Task<Void, Never>?
    private var started = false
    private var punchedOutThisSession = false
    private var completedShareThisSession = false
    private var failNextPunch = Launch.testFlag("-fail-punch")
    private let clock = Date()

    var now: Date {
        if Launch.testFlag("-fixture") {
            return Fixture.now.addingTimeInterval(Date().timeIntervalSince(clock))
        }
        return Date()
    }

    var hasPro: Bool { ledger?.entitlement.hasPro(at: now) ?? false }
    var canPurchase: Bool { !Launch.freePeriod }

    func start() async {
        guard !started else { return }
        started = true
        self.error = nil
        do {
            if Launch.testFlag("-reset") {
                try await disk.resetTestData()
                let folder = EmployerDraftStore.local.directory
                if FileManager.default.fileExists(atPath: folder.path) {
                    try FileManager.default.removeItem(at: folder)
                }
            }
            let seed = Launch.uiTesting ? nil : await marker.read()
            let current = now
            var initial = try await disk.access(at: current, seed: seed)
            if !Launch.uiTesting { Task.detached(priority: .utility) { Media.cleanAbandonedExports() } }
            if Launch.testFlag("-fixture") || Launch.testFlag("-expired") || Launch.testFlag("-pro") {
                let populate = Launch.testFlag("-fixture") && initial.shifts.isEmpty
                let sample = populate ? await Task.detached(priority: .utility) { Media.sampleProof() }.value : nil
                let proof = sample.map { _ in Attachment() }
                let pictures: [UUID: Data]
                if let proof, let sample { pictures = [proof.id: sample] } else { pictures = [:] }
                initial = try await disk.access(at: current, addingProofs: pictures) { ledger in
                    if populate { Fixture.populate(&ledger, sample: proof) }
                    if Launch.testFlag("-pro") { ledger.entitlement.purchasedPro = true }
                    if Launch.testFlag("-expired") {
                        ledger.entitlement = Entitlement(at: current.addingTimeInterval(-31 * 86_400))
                        ledger.entitlement.observe(current)
                    }
                }
            }
            ledger = initial
            if Launch.testFlag("-paywall") { paywall = true }
            if !Launch.uiTesting {
                if let entitlement = ledger?.entitlement { await marker.save(entitlement) }
                await ShiftActivitySync.refresh()
                updates = Task { [weak self] in
                    for await update in StoreKit.Transaction.updates {
                        guard let self else { break }
                        if case .verified(let transaction) = update {
                            if await self.refreshStoreEntitlements(revoked: transaction.productID == Launch.proID && transaction.revocationDate != nil) {
                                await transaction.finish()
                            }
                        }
                    }
                }
                Task { await refreshStoreEntitlements() }
            }
        } catch {
            self.error = (error as? LedgerError ?? .unavailable).message
            started = false
        }
    }

    func refresh() async {
        guard ledger != nil, !busy else { return }
        let current = now
        busy = true
        defer { busy = false }
        do {
            let latest = try await disk.access(at: current)
            ledger = latest
            if !Launch.uiTesting {
                await marker.save(latest.entitlement)
                await ShiftActivitySync.refresh()
            }
        } catch {
            self.error = (error as? LedgerError ?? .storage).message
        }
    }

    @discardableResult
    func save(addingProofs: [UUID: Data] = [:], removingProofs: Set<UUID> = [],
              _ edit: @escaping (inout Ledger) throws -> Void) async -> Bool {
        guard !busy else { return false }
        busy = true
        defer { busy = false }
        do {
            let result = try await disk.access(at: now, addingProofs: addingProofs, removingProofs: removingProofs, write: edit)
            ledger = result
            if !Launch.uiTesting {
                await marker.save(result.entitlement)
                await ShiftActivitySync.refresh()
            }
            return true
        } catch {
            self.error = (error as? LedgerError ?? .storage).message
            if let issue = error as? LedgerError, issue == .stale {
                ledger = (try? await disk.access(at: now)) ?? ledger
            }
            return false
        }
    }

    func punch(_ action: Punch, paid: Bool = false) async {
        guard !busy, let ledger else { return }
        if failNextPunch {
            failNextPunch = false
            error = LedgerError.storage.message
            return
        }
        let expected = ledger.active?.id
        let time = now
        let job = ledger.clockJob(at: time).id
        let generation = ledger.lastPunchToken
        let token = UUID()
        let clock = Launch.uiTesting ? nil : ClockAnchor.now(time)
        if await save({
            guard $0.lastPunchToken == generation else { throw LedgerError.stale }
            try $0.punch(action, at: time, token: token, expected: expected, jobID: job, paid: paid, clock: clock)
        }),
           action == .clockOut {
            punchedOutThisSession = true
        }
    }

    func unlock(_ action: () -> Void) {
        if hasPro { action() } else { paywall = true }
    }

    func loadProducts() async {
        guard !Launch.uiTesting, canPurchase else { return }
        do {
            products = try await Product.products(for: [Launch.proID])
                .filter { $0.type == .nonConsumable }
        } catch {
            self.error = L.t("The App Store is unavailable. Try again.")
        }
    }

    func buy(_ product: Product) async {
        guard !storeBusy else { return }
        storeBusy = true
        defer { storeBusy = false }
        do {
            switch try await product.purchase() {
            case .success(let verification):
                guard case .verified(let transaction) = verification else {
                    self.error = L.t("The purchase could not be verified.")
                    return
                }
                if await refreshStoreEntitlements() { await transaction.finish() }
            case .pending: self.error = L.t("The purchase is pending approval.")
            case .userCancelled: break
            @unknown default: break
            }
        } catch {
            self.error = L.t("The App Store is unavailable. Try again.")
        }
    }

    func restore() async {
        guard !storeBusy, !Launch.uiTesting else { return }
        storeBusy = true
        defer { storeBusy = false }
        do {
            try await AppStore.sync()
            if await refreshStoreEntitlements(restored: true) {
                self.error = ledger?.entitlement.purchasedPro == true
                    ? L.t("Purchases restored.") : L.t("No purchases to restore.")
            }
        } catch {
            self.error = L.t("The App Store is unavailable. Try again.")
        }
    }

    @discardableResult
    private func refreshStoreEntitlements(revoked: Bool = false, restored: Bool = false) async -> Bool {
        var bought = false
        var claimed: Date?
        for await result in StoreKit.Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            if transaction.productID == Launch.proID { bought = true }
            if transaction.productID == Launch.trialID {
                claimed = min(claimed ?? transaction.originalPurchaseDate, transaction.originalPurchaseDate)
            }
        }
        guard let ledger else { return false }
        let entitlement = ledger.entitlement
        var explicitlyRevoked = revoked
        if !bought, !explicitlyRevoked, let latest = await StoreKit.Transaction.latest(for: Launch.proID),
           case .verified(let transaction) = latest {
            explicitlyRevoked = transaction.revocationDate != nil
        }
        let purchased = bought || (!explicitlyRevoked && !restored && entitlement.purchasedPro)
        let oldest = [entitlement.trialClaimedAt, claimed].compactMap { $0 }.min()
        guard purchased != entitlement.purchasedPro || oldest != entitlement.trialClaimedAt else { return true }
        while busy {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return false }
        }
        return await save {
            $0.entitlement.purchasedPro = purchased
            $0.entitlement.trialClaimedAt = [$0.entitlement.trialClaimedAt, oldest].compactMap { $0 }.min()
        }
    }

    func sharingCompleted() { completedShareThisSession = true }

    func attemptReviewIfIdle() async {
        guard let ledger, !Launch.uiTesting, !busy, !paywall, error == nil, !storeBusy else { return }
        let current = now
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        guard ledger.reviewVersion != version, ledger.lastReview.map({ current.timeIntervalSince($0) >= 90 * 86_400 }) ?? true else { return }
        guard punchedOutThisSession || completedShareThisSession,
              ledger.useDays.count >= 2, ledger.active == nil else { return }
        if await save({ $0.lastReview = current; $0.reviewVersion = version }) {
            punchedOutThisSession = false
            completedShareThisSession = false
            reviewReady = true
        }
    }
}

enum Fixture {
    static let zone = TimeZone.current
    static let now = PayPeriod.calendar(zone).date(from: DateComponents(year: 2026, month: 11, day: 22, hour: 9, minute: 41))!

    static func populate(_ ledger: inout Ledger, sample: Attachment?) {
        let cal = PayPeriod.calendar(zone)
        ledger.jobs[0].rates = [Rate(amount: 15, currency: "USD", effective: .distantPast)]
        let job = ledger.job
        let period = PayPeriod.current(now, job: job)
        if Launch.testFlag("-overnight") {
            let start = cal.date(from: DateComponents(year: 2026, month: 11, day: 21, hour: 22, minute: 4))!
            var shift = Shift(job: job, start: start, end: start.addingTimeInterval(478 * 60), zone: zone)
            shift.breaks = [BreakInterval(start: start.addingTimeInterval(7200), end: start.addingTimeInterval(9000))]
            ledger.shifts = [shift]
            return
        }
        var entries = PeriodEntries()
        entries.mode = .shift
        for (day, firstMinute, lastMinute, reported) in [(16, 0, 30, 480), (17, 0, 42, 480), (19, 7, 27, 450), (21, 0, 48, 480)] {
            let start = cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: 9, minute: firstMinute))!
            let end = cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: 17, minute: lastMinute))!
            var shift = Shift(job: job, start: start, end: end, zone: zone)
            let lunch = cal.date(bySettingHour: 12, minute: 0, second: 0, of: start)!
            shift.breaks = [BreakInterval(start: lunch, end: lunch.addingTimeInterval(1800))]
            if day == 19 {
                if let sample { shift.attachments = [sample] }
                shift.recovery = Recovery(confirmedAt: now, minutes: 20, amount: 5, currency: "USD")
            }
            ledger.shifts.append(shift)
            if day == 16 && Launch.testFlag("-employer-detail") {
                entries.shifts[shift.id.uuidString] = try? EmployerEntry.detailed(start: start, end: end, breakMinutes: 35)
            } else {
                entries.shifts[shift.id.uuidString] = EmployerEntry(seconds: Double(reported * 60))
            }
        }
        for offset in [7, 14, 21] {
            let start = cal.date(byAdding: .day, value: -offset, to: period.start)!
            ledger.shifts.append(Shift(job: job, start: start, end: start.addingTimeInterval(8 * 3600), zone: zone))
        }
        ledger.entries[ledger.entryKey(period, jobID: job.id)] = entries
    }
}
