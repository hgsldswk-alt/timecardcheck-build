import StoreKit
import SwiftUI

struct PaywallPage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Page {
            EditorHeader(title: L.t("Lifetime unlock"))
            VStack(alignment: .leading, spacing: 9) {
                Text(L.t("One purchase. Keep your records.")).font(.title2.bold())
                Text(L.t("Free forever. One purchase unlocks Pro. No subscription or automatic charge."))
                    .font(.subheadline)
                if model.ledger?.entitlement.purchasedPro == true {
                    Text(L.t("Pro is unlocked.")).font(.headline)
                }
            }.panel(tinted: true)
            VStack(alignment: .leading, spacing: 9) {
                Text(L.t("Included with Pro")).font(.headline)
                Text(L.t("Shift-by-shift comparison, past periods, PDF and CSV with change history, rounding loss, overtime, screenshots and multiple jobs."))
                    .font(.subheadline)
                Divider()
                Text(L.t("Always available")).font(.headline)
                Text(L.t("Unlimited punches, breaks, manual shifts, the punch widget, change history, this period's total difference and access to saved records."))
                    .font(.subheadline)
            }.panel()
            if model.ledger?.entitlement.purchasedPro != true {
                if let pro = model.products.first(where: { $0.id == Launch.proID }) {
                    Action(title: L.f("Unlock for %@", pro.displayPrice), id: "paywall.buy", primary: true) { Task { await model.buy(pro) } }
                        .disabled(model.storeBusy)
                } else if Launch.uiTesting {
                    Action(title: L.f("Unlock for %@", "$3.99"), id: "paywall.buy", primary: true) {}
                } else {
                    Action(title: L.t("Load App Store price"), id: "paywall.price", primary: true) { Task { await model.loadProducts() } }
                }
                if model.storeBusy { ProgressView() }
            }
            Action(title: L.t("Restore purchases"), id: "paywall.restore") { Task { await model.restore() } }
                .disabled(model.storeBusy)
            Link(destination: Launch.support) {
                Text(L.t("Terms and privacy")).frame(minHeight: 44).contentShape(Rectangle())
            }.accessibilityIdentifier("paywall.terms")
            if let error = model.error { ErrorBanner(message: error) }
        }.task { await model.loadProducts() }
    }
}
