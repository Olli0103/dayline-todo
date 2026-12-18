# ShellTabSidebar: WP-20 spike (audit e8a3454, E-2 long term)

Can one `TabView` with `.tabViewStyle(.sidebarAdaptable)` replace the size-class branch between
`PhoneTabs` and `WideSidebarLayout` without losing anything? This throwaway iOS app answers the
plan's three questions (WP-20, step 0). It is not part of `OpenTodo.xcodeproj`, its schemes or CI.

**Recommendation: no-go.** A rebuild would lose things the app has today: the iPad's portrait
sidebar beside the list (issue #382) and dropping onto it there, the sidebar's width at
accessibility sizes, and the keyboard handling of the sidebar's headings from WP-09. The size-class
branch stays (see "DOCS" below).

## What it is

- `Sources/UnifiedShell.swift`: the candidate. One `TabView(selection:)` over the app's real
  `NavigationState`, `WideSidebarItem` and `WideSidebarVisibility` (OpenTodoFeatures). Five tabs for
  the tab bar (Inbox, Today, Upcoming, Projects, Search in the search role); Assigned to me,
  Filters, every project and sub-project, the labels, Archived, Completed and Trash are tabs that
  only the sidebar shows. Workspace switcher in `tabViewSidebarHeader`, Help in
  `tabViewSidebarBottomBar`, counts as `badge`, drops with `TabContent.dropDestination`.
- `Sources/ShellColumn.swift`: one tab's content. The list's `NavigationStack` and, at regular
  width, the task in an inspector `HStack` beside it (E-6), chosen by the size class.
- `Sources/SpikeSupport.swift`: the app, the state readout in every screenshot, the UIKit escape
  hatch (`UITabBarController.sidebar`) and the sheet above the container (WP-09's structure).
- `UITests/ShellSpikeUITests.swift`: the evidence that needs a running tab view (rotation, drag and
  drop, keyboard, VoiceOver, the sheet across the switch). The tests print `SPIKE:` notes and attach
  screenshots.

## Run it

```sh
cd Spikes/ShellTabSidebar
xcodegen generate
xcodebuild build -project ShellTabSidebar.xcodeproj -scheme ShellTabSidebar \
  -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)' -derivedDataPath ../../.build-xcode -jobs 4
./shoot.sh <udid> out.png light L -spike.select project:p-garden -spike.task t-p-garden-1
xcodebuild test ... -only-testing:ShellTabSidebarUITests/PadSidebarTests/testDropTaskOnSidebarProject
```

Launch arguments (`SpikeConfig`): `-spike.select inbox|today|project:<id>|label:<id>|…`,
`-spike.task <id>`, `-spike.iphoneSidebar off|regular|always` (iOS 27 `defaultTabBarPlacement`),
`-spike.sidebarOnly placement|visibility|conditional`, `-spike.nestedSections YES`,
`-spike.sidebarStyle clear|color`, `-spike.sidebarLayout tile`, `-spike.hideSidebarForInspector YES`,
`-spike.ipadStartsInTabBar YES`, `-spike.plainStyle YES`. On the iPhone Duo simulator use
`SHOT_DISPLAY=primary` (it cannot unfold; the iPhone 17 Pro Max in landscape stands in for an iPhone
at regular width).

## Findings (Xcode 27.2, iOS 27.2 simulators, 17 Dec 2026)

### 1. Sidebar coverage

| Today's sidebar | Tab sidebar | Result |
|---|---|---|
| Projects | `TabSection` + `ForEach` of `Tab(value: .project(id))` | works |
| Sub-projects, indented, hint "Sub-project of …" | A tab's label is text and an image drawn by UIKit: no indentation. A nested `TabSection` indents, but the parent becomes a header that is not selectable and must repeat as its own row. `accessibilityHint` works | partial |
| Labels with colour | `Image(uiImage:)` with `.alwaysOriginal` | works |
| Archived, Completed, Trash | sections and tabs | works |
| Help (a sheet, not a list) | button in `tabViewSidebarBottomBar`. The bar stays on top of the rows and covers the last ones when the window is short or the text is large | partial |
| Workspace switcher | `tabViewSidebarHeader` | works |
| Counts | `.badge(n)`; VoiceOver reads "Garden, 4" | works |
| Progress ring | only as a bitmap (`ImageRenderer`), which does not grow with Dynamic Type | partial |
| Drop a task on a project | `TabContent.dropDestination` works in landscape (`testDropTaskOnSidebarProject`). No `isEnabled`: a view-only project still highlights, and only the action can refuse. **In portrait the sidebar is an overlay: neither drop worked** (`testDropInPortrait`) | **loss** |
| Sidebar beside the list in portrait (`.balanced`, issue #382) | iPadOS shows the tab sidebar as an overlay over a dimmed list in portrait (iPad Pro 13, 1032 pt). Tapping the list turns it into the floating top tab bar. SwiftUI has no layout API. UIKit's `sidebar.preferredLayout = .tile`, set through the hosting controller, did not change it | **loss** |
| `SidebarStyle` (clear, colour, compact) | colour icons only as original-rendering images, which keep their colour on the selected row. Row height (compact's padding) is the system's | partial |
| Width at accessibility sizes (288 → 384 pt, icon above the name) | fixed system width, no API; at AX5 the names break inside words ("In-box", "To-day", "As-signed to Me") | **loss** |
| `WideSidebarVisibility` (sidebar away while a task is open in a narrow window, choice kept per window, `isDecided`) | no SwiftUI API for the tab sidebar's visibility. `UITabBarController.sidebar.isHidden` works through the hosting controller (not API), and a hidden sidebar becomes the top tab bar | partial, through UIKit only |
| Keyboard (WP-09: headings are rows; →/← open and close; Space and Return toggle) | UIKit's sidebar has its own focus: the first ↓ moved the selection, later ones did nothing in the simulator. `TabContent` has no `onKeyPress` and a `TabSection` header is not a selectable row, so WP-09's heading handling cannot be rebuilt | **loss** of WP-09's behaviour, device check open |
| VoiceOver | rows are cells with label, count, value (`accessibilityValue`) and Selected. A section without a header leaves an empty element. An SF Symbol icon can add a trait (`checkmark.circle` made Completed read "selected"), so icons must be decorative assets | works, with care |

On the iPhone the tabs that only the sidebar shows still count towards the tab bar: with
`.tabPlacement(.sidebarOnly)` or `.defaultVisibility(.hidden, for: .tabBar)` the bar shows **More**
and Projects moves into it. Only leaving those tabs out of the `TabView` without the sidebar
(`-spike.sidebarOnly conditional`) keeps Inbox · Today · Upcoming · Projects · Search.

### 2. iPhone Duo and iPhone at regular width

- Folded Duo (cover display): the tab bar, vertical on the right, as today, also with
  `defaultTabBarPlacement(.sidebar)`.
- Regular width (iPhone 17 Pro Max in landscape, `testPhoneAtRegularWidth`): without the modifier
  the tab bar stays (`isTabViewSidebarAvailable` false). The Projects tab still reaches projects,
  labels, Completed and Trash, and the list can have the inspector beside it. So nothing is lost,
  but it is not today's sidebar. With `defaultTabBarPlacement(.sidebar)` (iOS 27, behind
  `#available`) the sidebar shows at regular width and the tab bar comes back at compact width,
  live on rotation. `tabBarPlacement` in the environment still said `bottomBar` beside the
  sidebar; `isTabViewSidebarAvailable` was right.
- **Rotating from the sidebar back to the tab bar emptied the Projects path**: the Projects tab's
  `NavigationStack`, alive but unused beside the sidebar, wrote its empty path back
  (`writes: path projects=0`) and the open project and task were gone. Giving that stack a new
  identity per presentation did not stop it. `WideSidebarLayout` guards against the same write
  today ("a stack that is going away must not write its path into the list that replaced it"). In
  one `TabView` every tab's stack stays alive, so each needs that guard.

### 3. Inspector

Works: the `HStack` with the inspector (`@ScaledMetric`, capped) inside the tab's content, pushed
or inspected by the size class read in the column (`ShellColumn`). The list's stack is the first
child in both cases, so for Inbox, Today and Upcoming the stack keeps its identity across a
resize; only the detail moves, as today. WP-09's sheets above the switch keep working unchanged:
a task's sheet opened in the inspector beside the sidebar stayed open, with its text, after
rotating to the tab bar (`testDetailSheetOutlivesTheSwitch`).

### Unchanged on the iPhone

`.search` role, `tabViewBottomAccessory(isEnabled:)`, `tabBarMinimizeBehavior(.onScrollDown)`:
same modifiers, same bar (`testPhoneKeepsTabBarAccessoryAndSearch`, with the conditional tabs).
With five tabs the plain style and `.sidebarAdaptable` draw the same bar. `NavigationState` stays
the one source: the tab selection is a view of it (`wideSidebarItem` with the sidebar, `selection`
with the tab bar), as in today's two layouts.

### Not checked here

A real iPad resize (Slide Over, Stage Manager): a scene trait override does not reach the
`UITabBarController` (`testResizeKeepsNavigationState` stays in the sidebar), and the simulator
cannot resize the window. The open Duo: the simulator cannot unfold. VoiceOver itself and Full
Keyboard Access on a device.
