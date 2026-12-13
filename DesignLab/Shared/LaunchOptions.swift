import OpenTodoFixtures
import SwiftUI

/// The screens DesignLab can open on, by `--screen=<name>`.
///
/// iPhone screens run on iOS, Mac screens on macOS. A name for the other platform falls
/// back to that platform's main screen (iPhone Today, Mac main window).
enum LabScreen: String, CaseIterable, Sendable {
    case iphoneToday = "iphone-today"
    case iphoneInbox = "iphone-inbox"
    case iphoneUpcoming = "iphone-upcoming"
    case iphoneProjects = "iphone-projects"
    case iphoneProject = "iphone-project"
    case iphoneDetail = "iphone-detail"
    case iphoneWhen = "iphone-when"
    case iphoneQuickAdd = "iphone-quickadd"
    case iphoneSearch = "iphone-search"
    case iphoneSettings = "iphone-settings"
    case iphoneEmpty = "iphone-empty"
    case macMain = "mac-main"
    case macProject = "mac-project"
    case macUpcoming = "mac-upcoming"
    case macSettings = "mac-settings"
    case macQuickEntry = "mac-quickentry"

    var isMac: Bool { rawValue.hasPrefix("mac-") }
}

/// What the launch arguments ask for. Read once at launch.
struct LaunchOptions: Sendable {
    var screen: LabScreen
    var colorScheme: ColorScheme?
    var dynamicTypeSize: DynamicTypeSize
    var increasedContrast: Bool
    var language: FixtureLanguage

    static let current = LaunchOptions(arguments: ProcessInfo.processInfo.arguments)

    init(arguments: [String]) {
        // Short iPhone names work too: --screen=inbox opens iphone-inbox.
        let requested = arguments
            .first { $0.hasPrefix("--screen=") }
            .map { String($0.dropFirst("--screen=".count)) }
            .flatMap { LabScreen(rawValue: $0) ?? LabScreen(rawValue: "iphone-" + $0) }
        #if os(iOS)
        screen = requested.flatMap { $0.isMac ? nil : $0 } ?? .iphoneToday
        #else
        screen = requested.flatMap { $0.isMac ? $0 : nil } ?? .macMain
        #endif
        colorScheme = arguments.contains("--dark") ? .dark : (arguments.contains("--light") ? .light : nil)
        dynamicTypeSize = arguments.contains("--ax5") ? .accessibility5 : .large
        increasedContrast = arguments.contains("--contrast")
        let languageCode = Locale.preferredLanguages.first.flatMap { Locale(identifier: $0).language.languageCode }
        language = languageCode == Locale.LanguageCode.german ? .german : .english
    }
}
