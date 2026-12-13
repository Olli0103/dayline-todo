import OpenTodoModel
import SwiftUI

// The visual language of docs/ux-concept.md §3, as the prototype uses it.

/// The prototype's string table (EN + DE): DesignLab/DesignLab.xcstrings.
enum LabStrings {
    static let table = "DesignLab"
}

extension Text {
    /// A string from the DesignLab table.
    init(lab key: LocalizedStringKey) {
        self.init(key, tableName: LabStrings.table)
    }
}

extension ShapeStyle where Self == Color {
    /// Iris, the one accent colour (AccentColor in the asset catalog): light #4A4BD8,
    /// dark #7577FA, with higher-contrast variants. Text on white 6.4:1, on the dark
    /// grouped background 4.7:1.
    static var iris: Color { Color("AccentColor") }
}

/// The 4-pt spacing grid. Everything else comes from the system (list insets,
/// toolbar and sheet layout).
enum Spacing {
    static let hairline: CGFloat = 2
    static let tight: CGFloat = 4
    static let small: CGFloat = 8
    static let medium: CGFloat = 12
    static let regular: CGFloat = 16
    static let large: CGFloat = 24
    static let extraLarge: CGFloat = 32
}

/// Priority as the row shows it: P1 system red, P2 system orange, P3/P4 neutral
/// (owner decision, docs/design.md). Colour is never alone: the metadata line says
/// "P1"/"P2" with Differentiate Without Color, and VoiceOver reads it.
enum PriorityStyle {
    static func tint(_ priority: Int) -> Color? {
        switch priority {
        case 1: .red
        case 2: .orange
        default: nil
        }
    }

    static func symbol(_ priority: Int) -> String {
        priority < 4 ? "flag.fill" : "flag"
    }
}

/// A project's or label's colour from the server's string. The format is unknown for
/// projects (server-contract.md §3; sections document `#rrggbb`), so this accepts
/// `#rrggbb` and `#rgb` and returns `nil` otherwise; the UI then shows a neutral dot.
enum UserColor {
    static func color(_ string: String?) -> Color? {
        guard var hex = string?.trimmingCharacters(in: .whitespaces), hex.hasPrefix("#") else { return nil }
        hex.removeFirst()
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        return Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255)
    }
}

/// A project's glyph: a ring in the project's colour that fills with progress (done ÷
/// all), or a plain dot when there is nothing to measure. Never the only carrier of
/// meaning: the name and count are always next to it.
struct ProjectGlyph: View {
    let color: String?
    var progress: Double?

    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 16

    var body: some View {
        let tint = UserColor.color(color) ?? Color.secondary
        ZStack {
            if let progress {
                Circle()
                    .strokeBorder(tint, lineWidth: max(1.5, size / 9))
                // The pie: a trimmed stroke as wide as the inner radius.
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(tint, style: StrokeStyle(lineWidth: size * 0.28))
                    .rotationEffect(.degrees(-90))
                    .padding(size * 0.36)
            } else {
                Circle()
                    .fill(tint)
                    .padding(size * 0.2)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A small colour dot for metadata lines (project, label).
struct ColorDot: View {
    let color: String?
    @ScaledMetric(relativeTo: .subheadline) private var size: CGFloat = 7

    var body: some View {
        Circle()
            .fill(UserColor.color(color) ?? Color.secondary)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// The account button's avatar: the account's initial on Iris. A sync problem adds a
/// small orange badge (and the button's label says so).
struct AccountAvatar: View {
    var initial = "S"
    var needsAttention = false
    @ScaledMetric private var size: CGFloat

    init(initial: String = "S", needsAttention: Bool = false, diameter: CGFloat = 30) {
        self.initial = initial
        self.needsAttention = needsAttention
        _size = ScaledMetric(wrappedValue: diameter, relativeTo: .body)
    }

    var body: some View {
        Text(verbatim: initial)
            .font(.system(size: size * 0.46, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(Color.iris.gradient))
            .overlay(alignment: .topTrailing) {
                if needsAttention {
                    Circle()
                        .fill(.orange)
                        .overlay(Circle().stroke(.background, lineWidth: 2))
                        .frame(width: size * 0.36, height: size * 0.36)
                        .offset(x: 2, y: -2)
                }
            }
    }
}

/// The rounded-square symbol tile of a settings row, as in the system Settings app.
struct SettingsIcon: View {
    let systemName: String
    let color: Color
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 29

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.55, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).fill(color.gradient))
            .accessibilityHidden(true)
    }
}

/// Destination symbols (docs/ux-concept.md §3 "Iconography"). One place, so tab bar,
/// sidebar, empty states and settings agree.
enum Symbol {
    static let inbox = "tray"
    static let today = "sun.max"
    static let evening = "moon.stars"
    static let upcoming = "calendar"
    static let projects = "rectangle.stack"
    static let labels = "tag"
    static let search = "magnifyingglass"
    static let someday = "archivebox"
    static let deadline = "flag.checkered"
    static let completed = "checkmark.circle"
    static let notes = "text.alignleft"
    static let subtasks = "checklist"
    static let add = "plus"
    static let ramble = "waveform"
}

extension View {
    /// A section header in a plain list: title-case headline, never upper-cased.
    func labSectionHeader() -> some View {
        self
            .font(.headline)
            .foregroundStyle(.primary)
            .textCase(nil)
    }
}

/// "Tomorrow  Thu 12 Mar" / weekday names: the day in words first, the date quieter.
struct DayHeader: View {
    let day: CalendarDay
    let today: CalendarDay

    @Environment(\.calendar) private var calendar

    var body: some View {
        let date = day.start(in: calendar) ?? LabStore.now
        HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
            if today.days(until: day) == 1 {
                Text(lab: "Tomorrow")
            } else {
                Text(date, format: .dateTime.weekday(.wide))
            }
            Text(date, format: .dateTime.day().month(.abbreviated))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .labSectionHeader()
        .accessibilityAddTraits(.isHeader)
    }
}
