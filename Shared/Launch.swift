import Foundation

enum Launch {
    static let freePeriod = false
    static let group = "group.com.hgsldswk.timecardcheck"
    static let proID = "com.hgsldswk.timecardcheck.pro"
    static let trialID = "com.hgsldswk.timecardcheck.trial"
    static let support = URL(string: "https://hgsldswk-alt.github.io/timecardcheck-support/")!
    static let uiTesting = ProcessInfo.processInfo.arguments.contains("-ui-testing")

    static func testFlag(_ flag: String) -> Bool {
        uiTesting && ProcessInfo.processInfo.arguments.contains(flag)
    }
}

private final class LocalizationAnchor: NSObject {}

enum L {
    static func t(_ key: String) -> String {
        NSLocalizedString(key, bundle: Bundle(for: LocalizationAnchor.self), comment: "")
    }

    static func f(_ key: String, _ values: CVarArg...) -> String {
        String(format: t(key), locale: .current, arguments: values)
    }
}
