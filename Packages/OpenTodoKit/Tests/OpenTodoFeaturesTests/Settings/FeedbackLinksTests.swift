import Foundation
import Testing
@testable import OpenTodoFeatures

/// Settings › About › Feedback: the prefilled issue forms of the public tracker. The link
/// carries versions and one of four device names, and nothing else.
@Suite("Feedback links")
struct FeedbackLinksTests {
    static let app = SettingsDiagnostics.AppInfo(version: "1.0", build: "20261211.1345", system: "iOS 27.2.0")

    @Test("Report a Problem opens the bug form with build, device and system, URL-encoded")
    func reportProblem() {
        #expect(
            FeedbackLinks.reportProblem(app: Self.app, device: .iPhone)?.absoluteString
                == "https://github.com/Olli0103/dayline-feedback/issues/new?template=bug.yml"
                + "&build=1.0%20%2820261211.1345%29&device=iPhone&os=iOS%2027.2.0")
        let mac = SettingsDiagnostics.AppInfo(version: "1.0", build: "7", system: "macOS 27.1.0")
        #expect(
            FeedbackLinks.reportProblem(app: mac, device: .mac)?.absoluteString
                == "https://github.com/Olli0103/dayline-feedback/issues/new?template=bug.yml"
                + "&build=1.0%20%287%29&device=Mac&os=macOS%2027.1.0")
    }

    @Test("Suggest a Feature opens the feature form with the device only")
    func suggestFeature() {
        #expect(
            FeedbackLinks.suggestFeature(device: .iPhoneDuo)?.absoluteString
                == "https://github.com/Olli0103/dayline-feedback/issues/new?template=feature.yml&devices=iPhone%20Duo")
        #expect(
            FeedbackLinks.suggestFeature(device: .appleWatch)?.absoluteString
                == "https://github.com/Olli0103/dayline-feedback/issues/new?template=feature.yml&devices=Apple%20Watch")
    }

    @Test("The device is exactly one of the four the forms list")
    func devices() {
        #expect(FeedbackLinks.Device.allCases.map(\.rawValue) == ["iPhone", "iPhone Duo", "Mac", "Apple Watch"])
    }

    @Test("Both links stay on the tracker, whatever the values hold", arguments: FeedbackLinks.Device.allCases)
    func staysOnTracker(_ device: FeedbackLinks.Device) throws {
        // Values that try to add a parameter, a fragment or another host.
        let hostile = SettingsDiagnostics.AppInfo(
            version: "1.0&title=x#frag", build: "42)/../../evil?x=1", system: "iOS 27 & more=1 @example.net")
        for url in [
            try #require(FeedbackLinks.reportProblem(app: hostile, device: device)),
            try #require(FeedbackLinks.suggestFeature(device: device)),
        ] {
            let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
            #expect(components.scheme == "https")
            #expect(components.host == "github.com")
            #expect(components.path == "/Olli0103/dayline-feedback/issues/new")
            #expect(components.fragment == nil)
            #expect(components.user == nil)
            let names = (components.queryItems ?? []).map(\.name)
            #expect(names == ["template", "build", "device", "os"] || names == ["template", "devices"])
            #expect(components.queryItems?.first { $0.name == "device" || $0.name == "devices" }?.value == device.rawValue)
        }
        let report = try #require(FeedbackLinks.reportProblem(app: hostile, device: device))
        let items = try #require(URLComponents(url: report, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.first { $0.name == "build" }?.value == "1.0&title=x#frag (42)/../../evil?x=1)")
        #expect(items.first { $0.name == "os" }?.value == "iOS 27 & more=1 @example.net")
    }

    @Test("The links carry no parameter beyond the template, the versions and the device")
    func nothingElse() throws {
        let report = try #require(FeedbackLinks.reportProblem(app: Self.app, device: .mac))
        let feature = try #require(FeedbackLinks.suggestFeature(device: .mac))
        // The inputs hold no account or server, and no parameter name could carry one.
        for forbidden in ["server", "host", "account", "user", "email", "token", "title", "body"] {
            #expect(!report.absoluteString.lowercased().contains(forbidden + "="))
            #expect(!feature.absoluteString.lowercased().contains(forbidden + "="))
        }
    }
}
