import Testing
@testable import OpenTodoFeatures

@Suite("Transient UI duration (issue #181)")
struct TransientUIDurationTests {
    @Test("The standard durations: six seconds for undo, two for an acknowledgement")
    func standardDurations() {
        #expect(TransientUIDuration.undo == .seconds(6))
        #expect(TransientUIDuration.acknowledgement == .seconds(2))
    }

    @Test("--transient-ui-seconds=<n> sets the duration; the last one counts")
    func fromArguments() {
        #expect(TransientUIDuration.from(arguments: ["--fixtures", "--transient-ui-seconds=60"]) == .seconds(60))
        #expect(TransientUIDuration.from(arguments: ["--transient-ui-seconds=1.5"]) == .milliseconds(1_500))
        #expect(TransientUIDuration.from(arguments: ["--transient-ui-seconds=3600"]) == .seconds(3_600))
        #expect(
            TransientUIDuration.from(arguments: ["--transient-ui-seconds=10", "--transient-ui-seconds=20"])
                == .seconds(20))
    }

    @Test("Without the argument, or with a value that is not a usable number, nothing changes")
    func noOverride() {
        #expect(TransientUIDuration.from(arguments: []) == nil)
        #expect(TransientUIDuration.from(arguments: ["--fixtures", "-OpenTodoResetNavigation", "YES"]) == nil)
        for value in ["", "0", "-5", "abc", "nan", "inf", "3601", "60s", " 60"] {
            #expect(TransientUIDuration.from(arguments: ["--transient-ui-seconds=\(value)"]) == nil, "\(value)")
        }
        // The value has to be in the same argument, as with --sign-in-scenario=.
        #expect(TransientUIDuration.from(arguments: ["--transient-ui-seconds", "60"]) == nil)
    }
}
