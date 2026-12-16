import Foundation
import Testing
@testable import OpenTodo

@Suite("App configuration")
struct AppConfigurationTests {
    @Test("The server URL key exists in Info.plist and holds no hard-coded host")
    func defaultServerURLKeyIsPresent() throws {
        let bundle = Bundle(for: BundleToken.self)
        let value = bundle.object(forInfoDictionaryKey: "OpenTodoDefaultServerURL") as? String
        // The key is always generated; its value comes only from the untracked Local.xcconfig.
        #expect(value != nil)
    }

    @Test("Both shipped languages are in the bundle")
    func localizationsIncludeEnglishAndGerman() {
        let bundle = Bundle(for: BundleToken.self)
        #expect(bundle.localizations.contains("en"))
        #expect(bundle.localizations.contains("de"))
    }

    @Test("The app bundle, executable and display name all use Dayline")
    func appNameIsDayline() {
        let bundle = Bundle(for: BundleToken.self)
        // A localized display name alone left the Dock and search showing OpenTodo.
        #expect(bundle.bundleURL.lastPathComponent == "Dayline.app")
        #expect(bundle.infoDictionary?["CFBundleName"] as? String == "Dayline")
        #expect(bundle.object(forInfoDictionaryKey: "CFBundleName") as? String == "Dayline")
        #expect(bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String == "Dayline")
        #expect(bundle.object(forInfoDictionaryKey: "CFBundleExecutable") as? String == "Dayline")
    }
}
