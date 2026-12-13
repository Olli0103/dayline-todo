import Foundation

extension WhenWeekendDay {
    /// Every day, starting on `calendar`'s first weekday, for the Weekend picker in
    /// Settings (Monday first in Germany, Sunday first in the US).
    public static func ordered(for calendar: Calendar) -> [WhenWeekendDay] {
        let first = min(max(calendar.firstWeekday, 1), 7)
        return (0..<7).compactMap { offset in
            WhenWeekendDay(rawValue: (first - 1 + offset) % 7 + 1)
        }
    }

    /// The day's name in `calendar`'s locale, as it stands alone ("Saturday",
    /// "Samstag").
    public func name(in calendar: Calendar) -> String {
        let symbols = calendar.standaloneWeekdaySymbols
        let index = rawValue - 1
        return symbols.indices.contains(index) ? symbols[index] : String(rawValue)
    }
}
