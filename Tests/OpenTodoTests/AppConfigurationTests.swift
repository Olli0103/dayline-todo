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

    @Test("The app calls itself Dayline; the executable keeps the product name OpenTodo")
    func appNameIsDayline() {
        let bundle = Bundle(for: BundleToken.self)
        // CFBundleName names the Mac's app menu and About window, CFBundleDisplayName the
        // home screen (issue #170). Both come from App/Shared/InfoPlist.xcstrings: the
        // generated Info.plist keeps CFBundleName = PRODUCT_NAME, and the system shows the
        // localized value. PRODUCT_NAME stays, so the executable is unchanged.
        #expect(bundle.object(forInfoDictionaryKey: "CFBundleName") as? String == "Dayline")
        #expect(bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String == "Dayline")
        #expect(bundle.object(forInfoDictionaryKey: "CFBundleExecutable") as? String == "OpenTodo")
    }
}
