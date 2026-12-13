import OpenTodoDesignSystem
import SwiftUI

#if os(iOS)
import UIKit
#endif

/// The label of a bar button that used to show only its title (Cancel, Close, Add, Save,
/// Done). On iOS it is a `Label` whose icon is an SF Symbol image: where iPhone Duo stands
/// a screen's or a sheet's bars vertically, the system draws only items whose icon is an
/// image there, and an item with a title alone or a custom view is missing or invisible
/// (issues #187, #291). The top bar shows the symbol; VoiceOver, UI tests and an overflow
/// menu use the title. On the Mac the title alone, as before: its sheets show these
/// buttons as push buttons with their title.
///
/// A function rather than a view type, so the button's label is the `Label` itself, as
/// in the bar items written out inline.
@ViewBuilder
func barButtonLabel(_ title: Text, systemImage: String) -> some View {
    #if os(iOS)
    Label {
        title
    } icon: {
        Image(systemName: systemImage)
    }
    #else
    title
    #endif
}

/// A confirming bar action uses a pre-coloured symbol image. UIKit's bar ignores a
/// SwiftUI foreground style on the label, and the Duo vertical bar needs a real Image.
struct ConfirmingBarButton: View {
    let title: Text
    var systemImage = "checkmark"
    let action: () -> Void

    @Environment(\.accentColorChoice) private var accent
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            #if os(iOS)
            Label {
                title
            } icon: {
                icon
            }
            #else
            title
            #endif
        }
    }

    #if os(iOS)
    private var icon: Image {
        let appearance = AccentAppearance(isDark: colorScheme == .dark, increasedContrast: contrast == .increased)
        guard isEnabled, let symbol = UIImage(systemName: systemImage) else {
            return Image(systemName: systemImage)
        }
        let foreground = accent.confirmingForeground(appearance)
        let tint = UIColor(red: foreground.red, green: foreground.green, blue: foreground.blue, alpha: 1)
        return Image(uiImage: symbol.withTintColor(tint, renderingMode: .alwaysOriginal))
    }
    #endif
}
