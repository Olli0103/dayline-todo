import OpenTodoFeatures
import SwiftUI

extension EnvironmentValues {
    /// The live account's live-updates stream (issue #159), for Settings › Sync's "Live
    /// updates" row; `nil` on fixture data, where nothing syncs.
    @Entry var liveUpdates: LiveUpdates? = nil
}
