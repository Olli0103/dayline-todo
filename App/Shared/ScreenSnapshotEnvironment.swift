import Foundation
import OpenTodoModel
import SwiftUI

// Settings for the app's screen snapshot tests (issue #252, Tests/OpenTodoSnapshotTests).
// The app never sets them: their defaults are what it shows.

extension EnvironmentValues {
    /// The time the screens name their days from, instead of the clock: the When picker's
    /// and the Deadline sheet's choices and calendar, the task detail's rows, the list
    /// rows' due labels and the day under the Today title. Set only by the snapshot tests
    /// (to the fixtures' reference date), so a reference shows the same days on whatever
    /// day it is recorded or compared; `nil` (the clock) everywhere in the app.
    @Entry var fixedNow: Date? = nil

    /// Whether Quick Add puts the insertion point in its title as it opens. `false` only
    /// in the snapshot tests: a focused title brings up the keyboard and a blinking
    /// insertion point, which a reference image cannot hold.
    @Entry var quickAddFocusesTitle = true

    /// Whether the project and label editor and Add to Note put the insertion point in
    /// their text field as they open (issues #320 and #321). `false` only in the snapshot
    /// tests, for the same reason as ``quickAddFocusesTitle``.
    @Entry var sheetFocusesField = true
    /// Whether the sign-in flow puts the insertion point in its step's field. `false`
    /// only in the snapshot tests, for the same reason (issue #291).
    @Entry var signInFocusesFields = true

    /// A time the When picker starts with as if the user had just set it, so its Done
    /// (✓), shown only while a changed time waits for its day, is in the image (issue
    /// #307: the confirming button's tint in dark mode). `nil` everywhere in the app.
    @Entry var whenPickerChangedTime: WallTime? = nil
}
