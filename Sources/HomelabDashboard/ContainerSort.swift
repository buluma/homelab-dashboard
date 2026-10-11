import Foundation

extension ContainerRow {
    func stateIsNormal(at now: Date, sourceLive: Bool) -> Bool {
        if let isRunning { return isRunning && health != .unhealthy }
        return sourceLive && lastSeen.map { now.timeIntervalSince($0) < 90 } == true
    }

    func stateLabel(at now: Date, sourceLive: Bool) -> String {
        if isRunning == true, let health, health != .healthy { return health == .unhealthy ? "Unhealthy" : "Starting" }
        return state?.capitalized ?? (stateIsNormal(at: now, sourceLive: sourceLive) ? "Observed" : "Stale")
    }
}

struct ContainerSort {
    enum Column: String { case name = "NAME", cpu = "CPU", memory = "MEMORY", state = "STATE" }
    let column: Column
    var ascending: Bool

    init(column: Column) {
        self.column = column
        ascending = column == .name || column == .state
    }

    func sorted(_ rows: [ContainerRow], at now: Date, sourceLive: Bool) -> [ContainerRow] {
        rows.sorted { lhs, rhs in
            let comparison: ComparisonResult
            switch column {
            case .name:
                comparison = lhs.name.compare(rhs.name)
            case .cpu, .memory:
                let left = column == .cpu ? lhs.cpu : lhs.memory
                let right = column == .cpu ? rhs.cpu : rhs.memory
                // Missing/non-finite readings stay last in either direction.
                let leftValid = left?.isFinite == true
                let rightValid = right?.isFinite == true
                if leftValid != rightValid { return leftValid }
                if let left, let right, leftValid, rightValid, left != right {
                    comparison = left < right ? .orderedAscending : .orderedDescending
                } else { comparison = .orderedSame }
            case .state:
                let leftNormal = lhs.stateIsNormal(at: now, sourceLive: sourceLive)
                let rightNormal = rhs.stateIsNormal(at: now, sourceLive: sourceLive)
                if leftNormal != rightNormal { return ascending ? !leftNormal : leftNormal }
                comparison = lhs.stateLabel(at: now, sourceLive: sourceLive)
                    .compare(rhs.stateLabel(at: now, sourceLive: sourceLive))
            }
            // Stable name ordering for equal readings prevents rows jumping between polls.
            if comparison == .orderedSame { return lhs.name < rhs.name }
            return comparison == (ascending ? .orderedAscending : .orderedDescending)
        }
    }
}
