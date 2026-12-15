import OpenTodoModel

/// Where each row of the day order is, for one state of Today's or Upcoming's list: the
/// rows it moves among and its place there. Every visible row asks for its Move Up and
/// Move Down, so a lookup must not walk the list again (issue #5).
struct DayOrderIndex {
    /// What splits and filters the rows besides the list itself. An index is good only
    /// while these are as they were when it was built.
    struct Conditions: Equatable {
        /// Whose others' tasks are left out (``TeamModel/hidesOthersTasksFor``).
        var hidesOthersTasksFor: UserID?
        /// The zone due times are placed in a part of the day in, `nil` without day parts.
        var dayPartTimeZone: String?
    }

    private struct Place {
        var run: Int
        var offset: Int
    }

    let conditions: Conditions
    private let runs: [[TaskItem]]
    private let places: [TaskID: Place]

    /// - Parameter runs: The rows as shown, split where a task stops moving (a group of
    ///   Today, a day of Upcoming, or a part of one). A task listed twice counts at its
    ///   first place.
    init(runs: [[TaskItem]], conditions: Conditions) {
        self.conditions = conditions
        self.runs = runs
        var places: [TaskID: Place] = [:]
        places.reserveCapacity(runs.reduce(0) { $0 + $1.count })
        for (run, rows) in runs.enumerated() {
            for (offset, task) in rows.enumerated() where places[task.id] == nil {
                places[task.id] = Place(run: run, offset: offset)
            }
        }
        self.places = places
    }

    /// The rows the task moves among, itself included; `nil` when none of them is it.
    func group(of id: TaskID) -> [TaskItem]? {
        places[id].map { runs[$0.run] }
    }

    /// The place a step takes the task to (``DayOrder/placement(of:in:_:)``).
    func placement(of id: TaskID, _ step: ManualOrder.Step) -> DayOrder.Placement? {
        guard let place = places[id] else { return nil }
        let rows = runs[place.run]
        return DayOrder.placement(at: place.offset, count: rows.count, step) { rows[$0].id.rawValue }
    }
}
