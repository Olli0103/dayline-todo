import Foundation
import OpenTodoModel
import OpenTodoRepository

/// Reads English and German Quick Add phrases using the device's clock and local projects.
public struct LocalQuickAddParser: QuickAddParsing {
    private let calendar: Calendar
    private let now: @Sendable () -> Date
    private let dayStartMinutes: @Sendable () -> Int
    private let projects: @Sendable () async -> [Project]

    /// Uses the current day start and visible projects from the local repository.
    public init(
        repository: any Repository, calendar: Calendar = .autoupdatingCurrent,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(
            calendar: calendar, now: now, dayStartMinutes: { repository.dayStartMinutes },
            // `#project` never names an archived project (issue #418).
            projects: { await ProjectDestinations.projects(in: currentValue(of: repository.projects()) ?? []) })
    }

    /// Supplies a clock and optional account context, for example on a device with no repository.
    public init(
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping @Sendable () -> Date = { Date() },
        dayStartMinutes: @escaping @Sendable () -> Int = { 0 },
        projects: @escaping @Sendable () async -> [Project] = { [] }
    ) {
        self.calendar = calendar
        self.now = now
        self.dayStartMinutes = dayStartMinutes
        self.projects = projects
    }

    public func parse(_ line: String) async throws -> QuickAddParseResult? {
        try Task.checkCancellation()
        // Due dates use Gregorian components. Keep the device's zone even if it displays another calendar.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = self.calendar.timeZone
        let now = now()
        let dayStart = DayStart(minutes: dayStartMinutes())
        let today = dayStart.day(of: now, in: calendar)
        let grammar = LocalQuickAddGrammar(line: line, today: today)
        guard let phrases = grammar.phrases() else { return nil }

        let date = phrases.dates.first
        let time = phrases.times.first
        let repeatPhrase = phrases.repeats.first
        let priority = phrases.priorities.first

        var tokens: [QuickAddToken] = []
        func add(_ value: QuickAddToken.Value, at range: Range<String.Index>) {
            let start = line.distance(from: line.startIndex, to: range.lowerBound)
            let end = line.distance(from: line.startIndex, to: range.upperBound)
            tokens.append(QuickAddToken(value: value, range: start..<end, text: String(line[range])))
        }

        let firstDay: CalendarDay
        if let date {
            firstDay = date.value
        } else if let time {
            // A standalone time means the next occurrence of that wall time.
            let earliest = LocalQuickAddGrammar.day(
                forTimeAlone: time.value, today: today, dayStart: dayStart, now: now, calendar: calendar)
            firstDay = repeatPhrase?.value.firstOccurrence(onOrAfter: earliest) ?? earliest
        } else {
            firstDay = repeatPhrase?.value.firstOccurrence(onOrAfter: today) ?? today
        }

        // Match the server's floating due values. The device zone decides which day to use.
        let due = Due(date: firstDay, time: time?.value)
        if let date { add(.due(due), at: date.range) }
        if let time { add(.due(due), at: time.range) }
        if let repeatPhrase {
            let rule = repeatPhrase.value
            if case let .until(lastDay) = rule.end, firstDay > lastDay { return nil }
            let firstDue = date == nil && time == nil ? due : nil
            add(.recurrence(rule.stored(due: firstDay), firstDue: firstDue), at: repeatPhrase.range)
        }
        if let priority { add(.priority(priority.value), at: priority.range) }
        if !phrases.projects.isEmpty {
            let visible = await projects().filter { !EncryptedValue.isEncrypted($0.name) }
            try Task.checkCancellation()
            var foundProject = false
            for phrase in phrases.projects {
                switch Self.project(matching: phrase.value, in: visible) {
                case .missing: continue
                case .ambiguous: return nil
                case let .matched(id):
                    guard !foundProject else { return nil }
                    add(.project(id), at: phrase.range)
                    foundProject = true
                }
            }
        }

        guard !tokens.isEmpty else { return nil }
        return QuickAddParseResult(tokens: tokens.sorted { $0.range.lowerBound < $1.range.lowerBound })
    }

    private enum ProjectMatch {
        case missing
        case ambiguous
        case matched(ProjectID)
    }

    private static func project(matching path: String, in projects: [Project]) -> ProjectMatch {
        var parent: ProjectID?
        for component in path.split(separator: "/", omittingEmptySubsequences: false) {
            let name = normalizedProjectName(component)
            guard !name.isEmpty else { return .missing }
            let names = projects.lazy
                .filter { parent == nil || $0.parentID == parent }
                .map { (id: $0.id, name: normalizedProjectName($0.name)) }
            let exact = Array(names.filter { $0.name == name })
            let matches = exact.isEmpty ? Array(names.filter { $0.name.hasPrefix(name) }) : exact
            guard !matches.isEmpty else { return .missing }
            guard matches.count == 1 else { return .ambiguous }
            parent = matches[0].id
        }
        return parent.map(ProjectMatch.matched) ?? .missing
    }

    private static func normalizedProjectName(_ name: some StringProtocol) -> String {
        name.lowercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
    }
}
