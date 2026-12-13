import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The workspace switcher (issue #196): the current workspace's colour dot and name; its
/// menu lists the account's workspaces, the default first, each with its open Inbox and
/// Today counts and the current one checked, as the web app's control does (upstream
/// docs/workspaces.md v1.15.0, "Switch"). There is no "All": upstream has none.
///
/// Shows nothing while the account has fewer than two workspaces
/// (``WorkspaceSwitcherModel/isVisible``): every list shows everything then, as before.
/// A row at the top of the Mac sidebar and of the iPhone's Projects tab: a row, not a
/// toolbar item, so the name always shows (a toolbar shows a menu's icon only) and it
/// stays where it is on iPhone Duo, whose toolbars stand vertically.
struct WorkspaceSwitcher: View {
    let model: WorkspaceSwitcherModel
    /// Called after another workspace was chosen, so the caller can leave a list that is
    /// not in it (a project or a label of the previous workspace).
    var onChange: () -> Void = {}

    var body: some View {
        if model.isVisible, let current = model.currentWorkspace {
            Menu {
                ForEach(model.workspaces) { workspace in
                    Button {
                        if model.choose(workspace.id) { onChange() }
                    } label: {
                        if workspace.id == current.id {
                            Label {
                                WorkspaceText.name(of: workspace)
                            } icon: {
                                Image(systemName: "checkmark")
                            }
                        } else {
                            WorkspaceText.name(of: workspace)
                        }
                        WorkspaceText.counts(model.counts(for: workspace.id))
                    }
                    .accessibilityAddTraits(workspace.id == current.id ? .isSelected : [])
                    .accessibilityIdentifier("workspace-\(workspace.id.rawValue)")
                }
                Divider()
                WorkspaceText.managedInWebApp
            } label: {
                HStack(spacing: 8) {
                    ProjectColorDot(current.color)
                    // `Color.primary`: inside the menu's button the hierarchical `.primary`
                    // drew the name in the accent; the accent marks only the chevron, the
                    // control's affordance (design review P-5).
                    WorkspaceText.name(of: current)
                        .font(.headline)
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.accentText)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .accessibilityLabel(WorkspaceText.title)
            .accessibilityValue(WorkspaceText.name(of: current))
            // Voice Control: the workspace's name as shown, then "Workspace" (issue #413).
            .accessibilityInputLabels([WorkspaceText.name(of: current), WorkspaceText.title])
            .accessibilityHint(WorkspaceText.hint)
            .accessibilityIdentifier("workspace-switcher")
        }
    }
}
