import Foundation
import Testing
@testable import HomelabDashboard

struct ContainerHealthTests {
    private let now = Date(timeIntervalSince1970: 1_000)

    @Test func healthIsReadFromDockersStatusText() {
        #expect(ContainerHealth(status: "Up 2 days (healthy)") == .healthy)
        #expect(ContainerHealth(status: "Up 3 minutes (unhealthy)") == .unhealthy)
        #expect(ContainerHealth(status: "Up 5 seconds (health: starting)") == .starting)
        #expect(ContainerHealth(status: "Up 2 days") == nil, "no health check configured")
        #expect(ContainerHealth(status: "Up 2 days (Paused)") == nil)
        #expect(ContainerHealth(status: "Exited (0) 9 days ago") == nil)
        #expect(ContainerHealth(status: "") == nil)
    }

    @Test func anUnhealthyContainerIsNotNormalAndSortsWithTheStoppedOnes() {
        func row(_ name: String, _ status: String) -> ContainerRow {
            ContainerRow(name: name, image: nil, state: "running", status: status, cpu: nil, memory: nil, lastSeen: now)
        }
        let unhealthy = row("sick", "Up 1 hour (unhealthy)")
        let healthy = row("fine", "Up 1 hour (healthy)")
        #expect(unhealthy.stateLabel(at: now, sourceLive: true) == "Unhealthy")
        #expect(!unhealthy.stateIsNormal(at: now, sourceLive: true))
        #expect(healthy.stateLabel(at: now, sourceLive: true) == "Running")
        #expect(row("new", "Up 4 seconds (health: starting)").stateLabel(at: now, sourceLive: true) == "Starting")
        #expect(row("new", "Up 4 seconds (health: starting)").stateIsNormal(at: now, sourceLive: true))
        let sorted = ContainerSort(column: .state).sorted([healthy, unhealthy], at: now, sourceLive: true)
        #expect(sorted.map(\.name) == ["sick", "fine"])
    }

    @Test func rowsKeepDockersStatusWhenJoinedWithCadvisor() {
        let inventory = [DockerContainer(name: "grafana", image: "grafana/grafana", state: "running", status: "Up 2 days (unhealthy)")]
        let rows = ContainerRow.merge(inventory: inventory, observed: [ContainerObservation(name: "grafana", lastSeen: now, cpu: 1, memory: 2)])
        #expect(rows.first?.health == .unhealthy)
    }

    @Test func startTimeIsDecodedFromCadvisorAndMissingStaysNil() throws {
        let json = #"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"dashboard_metric":"seen","name":"a"},"value":[1,"100"]},{"metric":{"dashboard_metric":"started","name":"a"},"value":[1,"40"]},{"metric":{"dashboard_metric":"seen","name":"b"},"value":[1,"100"]}]}}"#
        let series = try JSONDecoder().decode(Envelope<QueryResult>.self, from: Data(json.utf8)).checked().result
        let containers = MetricsQueries.decodeContainers(series)
        #expect(containers.first { $0.name == "a" }?.started == Date(timeIntervalSince1970: 40))
        #expect(containers.first { $0.name == "b" }?.started == nil)
    }

    @Test func containerQueryAsksForStartTimeWithTheSameExactSelector() {
        let query = MetricsQueries.containers(instance: "controller:8080", job: "ctrl-cadvisor")
        #expect(query.contains(#"container_start_time_seconds{job="ctrl-cadvisor",instance="controller:8080",name!=""}"#))
    }

    @Test func rowsCarryStartTimeForUptime() {
        let observation = ContainerObservation(name: "a", lastSeen: now, cpu: nil, memory: nil, started: now - 3_700)
        let rows = ContainerRow.merge(inventory: [], observed: [observation])
        #expect(rows.first?.started == now - 3_700)
    }
}
