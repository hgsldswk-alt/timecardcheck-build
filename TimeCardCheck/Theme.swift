import SwiftUI

enum Theme {
    static let paper = Color(red: 245/255, green: 248/255, blue: 250/255)
    static let accent = Color(red: 36/255, green: 110/255, blue: 173/255)
    static let link = Color(red: 35/255, green: 92/255, blue: 134/255)
    static let ink = Color(red: 22/255, green: 38/255, blue: 53/255)
    static let muted = Color(red: 75/255, green: 91/255, blue: 105/255)
    static let line = Color(red: 217/255, green: 224/255, blue: 228/255)
    static let tint = Color(red: 233/255, green: 243/255, blue: 251/255)
    static let short = Color(red: 214/255, green: 69/255, blue: 69/255)
}

extension View {
    func panel(tinted: Bool = false, padding: CGFloat = 14) -> some View {
        self.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background(tinted ? Theme.tint : .white, in: RoundedRectangle(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.line, lineWidth: 1).allowsHitTesting(false) }
    }
}

struct Action: View {
    let title: String
    let id: String
    var primary = false
    var compact = false
    var run: () -> Void

    var body: some View {
        let base = id == "clock.out" ? Theme.ink : id == "break.end" ? Color(red: 0.98, green: 0.74, blue: 0.26) : Theme.accent
        Button(action: run) {
            Text(title)
                .font(primary ? .title3.bold() : .subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .frame(minWidth: 44, maxWidth: compact ? nil : .infinity, minHeight: primary ? 54 : 44)
                .padding(.horizontal, compact ? 3 : 10)
                .contentShape(Rectangle())
                .background {
                    if !compact {
                        RoundedRectangle(cornerRadius: 11).fill(primary ? base : Color.white)
                        RoundedRectangle(cornerRadius: 11).strokeBorder(primary ? base : Theme.line)
                    }
                }
                .foregroundStyle(primary ? (id == "break.end" ? Theme.ink : Color.white) : Theme.link)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

struct Heading: View {
    var title: String
    var subtitle: String?
    var trailing: AnyView? = nil

    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(Theme.muted) }
            }
            Spacer(minLength: 8)
            trailing
        }
    }
}

struct Stat: View {
    let label: String
    let value: String
    var color = Theme.ink

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption).foregroundStyle(Theme.muted)
            Text(value).font(.title2.monospacedDigit().bold()).foregroundStyle(color)
                .minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct LineItem: View {
    let label: String
    let value: String
    var color = Theme.ink

    var body: some View {
        ViewThatFits {
            HStack(alignment: .firstTextBaseline) {
                Text(label).foregroundStyle(Theme.muted)
                Spacer()
                Text(value).fontWeight(.semibold).monospacedDigit().foregroundStyle(color)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(label).foregroundStyle(Theme.muted)
                Text(value).fontWeight(.semibold).monospacedDigit().foregroundStyle(color)
            }
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

struct Page<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) { content }
                .frame(maxWidth: 540)
                .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 24)
                .frame(maxWidth: .infinity)
        }
        .background(Theme.paper)
        .foregroundStyle(Theme.ink)
        .scrollDismissesKeyboard(.interactively)
    }
}

struct EditorHeader: View {
    let title: String
    var saveTitle: String? = nil
    var saveID = "editor.save"
    var save: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Heading(title: title, trailing: AnyView(
            HStack(spacing: 5) {
                Action(title: L.t("Close"), id: "editor.close", compact: true) { dismiss() }
                if let save { Action(title: saveTitle ?? L.t("Save"), id: saveID, compact: true, run: save) }
            }
        ))
    }
}
