import Foundation
import Testing
@testable import HomelabDashboard

struct ContainerSortTests {
    private let now = Date(timeIntervalSince1970: 1_000)

    private func row(_ name: String, cpu: Double? = nil, memory: Double? = nil,
                     state: String? = "running", age: Double = 0) -> ContainerRow {
        ContainerRow(name: name, image: nil, state: state, status: nil, cpu: cpu, memory: memory,
                     lastSeen: now.addingTimeInterval(-age))
    }

    @Test func cpuUsesNumericReadingsAndKeepsMissingValuesLastInBothDirections() {
        let rows = [row("missing"), row("low", cpu: 2), row("high", cpu: 100), row("invalid", cpu: .nan)]
        var sort = ContainerSort(column: .cpu)
        #expect(sort.sorted(rows, at: now, sourceLive: true).map(\.name) == ["high", "low", "invalid", "missing"])
        sort.ascending.toggle()
        #expect(sort.sorted(rows, at: now, sourceLive: true).map(\.name) == ["low", "high", "invalid", "missing"])
    }

    @Test func memorySortsBytesAndUsesStableNameTies() {
        let rows = [row("z", memory: 1024), row("big", memory: 1_000_000), row("a", memory: 1024)]
        var sort = ContainerSort(column: .memory)
        #expect(sort.sorted(rows, at: now, sourceLive: true).map(\.name) == ["big", "a", "z"])
        sort.ascending.toggle()
        #expect(sort.sorted(rows.reversed(), at: now, sourceLive: true).map(\.name) == ["a", "z", "big"])
    }

    @Test func stateGroupsStoppedAndStaleFirstAndReverses() {
        let rows = [row("running"), row("stale", state: nil, age: 90),
                    row("observed", state: nil), row("exited", state: "exited"), row("paused", state: "paused")]
        var sort = ContainerSort(column: .state)
        #expect(sort.sorted(rows, at: now, sourceLive: true).map(\.name) == ["exited", "paused", "stale", "observed", "running"])
        sort.ascending.toggle()
        #expect(sort.sorted(rows, at: now, sourceLive: true).map(\.name) == ["running", "observed", "stale", "paused", "exited"])
        #expect(rows[2].stateLabel(at: now, sourceLive: false) == "Stale")
        #expect(rows[0].stateLabel(at: now, sourceLive: false) == "Running")
    }

    @Test func nameCanRestoreAlphabeticalOrder() {
        let rows = [row("z"), row("a", state: "exited")]
        var sort = ContainerSort(column: .name)
        #expect(sort.sorted(rows, at: now, sourceLive: true).map(\.name) == ["a", "z"])
        sort.ascending.toggle()
        #expect(sort.sorted(rows, at: now, sourceLive: true).map(\.name) == ["z", "a"])
    }
}
