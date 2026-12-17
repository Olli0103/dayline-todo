import OpenTodoFeatures
import OpenTodoModel
import SwiftUI
import UIKit

@main
struct ShellTabSidebarApp: App {
    @State private var store = SpikeStore()
    @State private var model = NavigationModel(state: SpikeConfig.current.initialNavigation())

    var body: some Scene {
        WindowGroup {
            SpikeRoot(model: model)
                .environment(store)
                .environment(model)
        }
    }
}

private struct SpikeRoot: View {
    @Bindable var model: NavigationModel
    @State private var continuity = SpikeContinuity()

    var body: some View {
        UnifiedShell(navigation: $model.state, config: .current)
            // WP-09's structure: the task detail's sheet is presented by the shell, above the
            // container, from state the detail only sets (TaskDetailContinuity.sheet). The
            // detail moves between the inspector and a pushed screen; the sheet stays.
            .background {
                Color.clear.sheet(item: $continuity.sheet) { _ in
                    WhenSheet()
                }
            }
            .environment(continuity)
    }
}

/// The detail's sheet state above the container (TaskDetailContinuity in the app).
@MainActor @Observable
final class SpikeContinuity {
    var sheet: SpikeSheet?
}

enum SpikeSheet: String, Identifiable {
    case when
    var id: String { rawValue }
}

/// A sheet with text typed into it, to show that it outlives the container's switch.
private struct WhenSheet: View {
    @State private var text = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField(text: $text) { Text(verbatim: "When") }
                    .accessibilityIdentifier("when-field")
            }
            .navigationTitle(Text(verbatim: "When"))
        }
        .presentationDetents([.medium, .large])
    }
}

/// Holds the window's ``NavigationState`` (the app keeps it in `PhoneShell`'s state and scene
/// storage) and describes it for the screenshots.
@MainActor @Observable
final class NavigationModel {
    var state: NavigationState

    init(state: NavigationState) {
        self.state = state
    }

    var summary: String {
        let paths = Destination.allCases.compactMap { destination -> String? in
            let path = state.path(for: destination)
            return path.isEmpty ? nil : "\(destination.rawValue)=\(path.map(Self.describe).joined(separator: ","))"
        }
        let item = state.wideSidebarItem.map { "\($0)" } ?? "nil"
        return "tab=\(state.selection.rawValue) row=\(item) open=\(state.openTask?.rawValue ?? "-")\npaths: \(paths.joined(separator: " "))"
    }

    private static func describe(_ route: ListRoute) -> String {
        switch route {
        case let .project(id): "project:\(id.rawValue)"
        case let .task(id): "task:\(id.rawValue)"
        case let .label(id): "label:\(id.rawValue)"
        case .completed: "completed"
        case .trash: "trash"
        case .projectOverview: "overview"
        case .assigned: "assigned"
        case .filters: "filters"
        case .reporting: "reporting"
        }
    }
}

// MARK: - What the tab view reports, and the UIKit escape hatch

/// What a tab's content learns about the tab view (`tabBarPlacement`, iOS 18, and
/// `isTabViewSidebarAvailable`, iOS 27), and the `UITabBarController` that SwiftUI hosts
/// the tab view in, for the one thing SwiftUI has no API for: hiding the sidebar.
@MainActor @Observable
final class SidebarProbe {
    /// The app's sidebar width (WideSidebarLayout: 288 pt, 384 pt at accessibility sizes).
    /// The tab sidebar's width is the system's; nothing reports it.
    static let assumedSidebarWidth: Double = 320

    var placement = "?"
    var sidebarAvailable = "?"
    var sidebarHiddenByUIKit = "-"
    @ObservationIgnored weak var tabBarController: UITabBarController?
    @ObservationIgnored weak var windowScene: UIWindowScene?
    @ObservationIgnored private var appliedLaunchOverride = false

    /// The tab view's last writes to the selection binding.
    var selectionWrites: [String] = []

    var summary: String {
        "placement=\(placement) sidebarAvailable=\(sidebarAvailable) uikitHidden=\(sidebarHiddenByUIKit)\nwrites: "
            + selectionWrites.suffix(4).joined(separator: ", ")
    }

    func logSelectionWrite(_ item: String, sidebar: Bool) {
        selectionWrites.append("\(item)\(sidebar ? "(s)" : "(t)")")
    }

    func found(_ controller: UITabBarController?, scene: UIWindowScene?) {
        if let controller {
            tabBarController = controller
            if SpikeConfig.current.sidebarLayout == "tile", controller.sidebar.preferredLayout != .tile {
                controller.sidebar.preferredLayout = .tile
            }
            sidebarHiddenByUIKit = controller.sidebar.isHidden ? "yes" : "no"
        }
        if let scene { windowScene = scene }
        if !appliedLaunchOverride, let scene, let forced = SpikeConfig.current.forceSizeClass {
            appliedLaunchOverride = true
            scene.traitOverrides.horizontalSizeClass = forced == "compact" ? .compact : .regular
        }
    }

    /// `UITabBarController.Sidebar.isHidden` (UIKit, iOS 18) on the controller SwiftUI made.
    func setSidebarHidden(_ hidden: Bool) {
        guard let controller = tabBarController else {
            sidebarHiddenByUIKit = "no controller"
            return
        }
        guard controller.sidebar.isHidden != hidden else { return }
        controller.sidebar.isHidden = hidden
        sidebarHiddenByUIKit = hidden ? "yes" : "no"
    }

    func toggleSidebar() {
        guard let controller = tabBarController else {
            sidebarHiddenByUIKit = "no controller"
            return
        }
        controller.sidebar.isHidden.toggle()
        sidebarHiddenByUIKit = controller.sidebar.isHidden ? "yes" : "no"
    }

    /// Emulates a resize (Stage Manager, folding the Duo) with a scene trait override.
    func emulate(_ sizeClass: UIUserInterfaceSizeClass) {
        windowScene?.traitOverrides.horizontalSizeClass = sizeClass
    }

    func clearEmulation() {
        windowScene?.traitOverrides.remove(UITraitHorizontalSizeClass.self)
    }
}

extension View {
    /// Reports the tab view's placement to the ``SidebarProbe`` and finds its controller.
    func reportsTabPlacement() -> some View {
        modifier(TabPlacementReporter())
    }
}

private struct TabPlacementReporter: ViewModifier {
    @Environment(\.tabBarPlacement) private var placement
    @Environment(SidebarProbe.self) private var probe

    func body(content: Content) -> some View {
        content
            .background {
                ControllerFinder { controller, scene in probe.found(controller, scene: scene) }
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
            .onChange(of: placement.map { "\($0)" } ?? "nil", initial: true) { _, value in
                probe.placement = Self.short(value)
            }
            .modifier(SidebarAvailabilityReporter())
    }

    private static func short(_ description: String) -> String {
        // "TabBarPlacement(placement: topBar)" and the like.
        guard let range = description.range(of: "placement: ") else { return description }
        return String(description[range.upperBound...]).replacingOccurrences(of: ")", with: "")
    }
}

private struct SidebarAvailabilityReporter: ViewModifier {
    @Environment(SidebarProbe.self) private var probe

    func body(content: Content) -> some View {
        if #available(iOS 27.0, *) {
            content.modifier(SidebarAvailability27(probe: probe))
        } else {
            content
        }
    }
}

@available(iOS 27.0, *)
private struct SidebarAvailability27: ViewModifier {
    let probe: SidebarProbe
    @Environment(\.isTabViewSidebarAvailable) private var isAvailable

    func body(content: Content) -> some View {
        content.onChange(of: isAvailable, initial: true) { _, value in
            probe.sidebarAvailable = value ? "yes" : "no"
        }
    }
}

/// Walks up from a view controller in the tab's content to the `UITabBarController`.
private struct ControllerFinder: UIViewControllerRepresentable {
    let found: @MainActor (UITabBarController?, UIWindowScene?) -> Void

    func makeUIViewController(context: Context) -> FinderController {
        FinderController(found: found)
    }

    func updateUIViewController(_ controller: FinderController, context: Context) {
        controller.found = found
    }

    final class FinderController: UIViewController {
        var found: @MainActor (UITabBarController?, UIWindowScene?) -> Void

        init(found: @escaping @MainActor (UITabBarController?, UIWindowScene?) -> Void) {
            self.found = found
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            var current: UIViewController? = self
            while let controller = current, !(controller is UITabBarController) {
                current = controller.parent
            }
            found(current as? UITabBarController ?? tabBarController, view.window?.windowScene)
        }
    }
}

/// The spike's toolbar menu: emulate a resize, toggle the sidebar through UIKit.
struct SizeClassMenu: View {
    @Environment(SidebarProbe.self) private var probe

    var body: some View {
        Menu {
            Button("Emulate compact width") { probe.emulate(.compact) }
                .accessibilityIdentifier("spike-compact")
            Button("Emulate regular width") { probe.emulate(.regular) }
                .accessibilityIdentifier("spike-regular")
            Button("System width") { probe.clearEmulation() }
                .accessibilityIdentifier("spike-system")
            Button("Toggle sidebar (UIKit)") { probe.toggleSidebar() }
                .accessibilityIdentifier("spike-toggle-sidebar")
        } label: {
            Label { Text(verbatim: "Spike") } icon: { Image(systemName: "hammer") }
        }
        .accessibilityIdentifier("spike-menu")
    }
}

// MARK: - Sidebar icons

/// The sidebar's icons. A tab's label is drawn by UIKit from a text and an image: a
/// SwiftUI view as the icon (the app's `SidebarGlyph` with its frame and tint, the
/// `ProjectProgressRing`) is not drawn, so these are images.
enum SidebarIcon {
    enum Kind {
        case inbox, today, upcoming, filters, projects, completed, trash, help

        var symbol: String {
            switch self {
            case .inbox: "tray"
            case .today: "star"
            case .upcoming: "calendar"
            case .filters: "line.3.horizontal.decrease.circle"
            case .projects: "folder"
            case .completed: "checkmark.circle"
            case .trash: "trash"
            case .help: "questionmark.circle"
            }
        }

        /// `SidebarStyle.color`'s tints.
        var color: UIColor {
            switch self {
            case .inbox: .systemBlue
            case .today: .systemOrange
            case .upcoming: .systemRed
            case .filters: .systemPurple
            case .projects: .systemIndigo
            case .completed: .systemGreen
            case .trash, .help: .secondaryLabel
            }
        }
    }

    /// `clear` and `compact` leave the tint to the sidebar; `color` draws each icon in its
    /// own colour, which only an original-rendering image keeps.
    static func image(_ kind: Kind, style: String) -> Image {
        guard style == "color", let symbol = UIImage(systemName: kind.symbol) else {
            return Image(systemName: kind.symbol)
        }
        return Image(uiImage: symbol.withTintColor(kind.color, renderingMode: .alwaysOriginal))
    }

    static func label(_ label: SpikeLabel) -> Image {
        guard let symbol = UIImage(systemName: "tag.fill") else { return Image(systemName: "tag.fill") }
        let color = label.colorName.map(uiColor) ?? .secondaryLabel
        return Image(uiImage: symbol.withTintColor(color, renderingMode: .alwaysOriginal))
    }

    /// The project's progress ring, rendered to a bitmap.
    @MainActor
    static func progressRing(_ project: SpikeProject) -> Image {
        let ring = ZStack {
            Circle().stroke(Color(uiColor: uiColor(project.colorName)).opacity(0.3), lineWidth: 2.5)
            Circle().trim(from: 0, to: project.progress)
                .stroke(Color(uiColor: uiColor(project.colorName)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 18, height: 18)
        .padding(1)
        let renderer = ImageRenderer(content: ring)
        renderer.scale = 3
        guard let image = renderer.uiImage else { return Image(systemName: "circle") }
        return Image(uiImage: image.withRenderingMode(.alwaysOriginal))
    }

    static func uiColor(_ name: String) -> UIColor {
        switch name {
        case "orange": .systemOrange
        case "green": .systemGreen
        case "brown": .systemBrown
        case "blue": .systemBlue
        case "teal": .systemTeal
        case "purple": .systemPurple
        case "red": .systemRed
        default: .systemGray
        }
    }
}
