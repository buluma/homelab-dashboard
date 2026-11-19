import Charts
import SwiftUI

struct PageIntro: View {
    var eyebrow: String
    var title: String
    var subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(eyebrow.uppercased()).font(.caption.weight(.semibold)).tracking(2).foregroundStyle(.secondary)
            Text(title).font(.system(size: 30, weight: .semibold, design: .rounded))
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Panel<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .dashboardSurface()
    }
}

struct ConnectionBanner: View {
    var model: HostMonitor
    var body: some View {
        if model.error != nil || (model.lastUpdated != nil && model.isStale) {
            HStack(alignment: .top) {
                Image(systemName: "wifi.slash").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.error ?? "The last snapshot is stale.").font(.subheadline.weight(.medium))
                    Text(model.lastUpdated == nil ? "Connect to your tailnet, then retry." : "Showing the last successful snapshot. These values are not live.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Retry") { Task { await model.refreshAll() } }.buttonStyle(.glass)
                    .disabled(model.isRefreshing)
            }
            .padding(16).background(.orange.opacity(0.1), in: .rect(cornerRadius: 14))
        }
    }
}

struct OverviewView: View {
    var model: HostMonitor
    @State private var showQuickLinks = false
    @Namespace private var glassNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageIntro(eyebrow: "Your homelab, at a glance", title: model.profile.name,
                          subtitle: "Private monitoring over Tailscale · \(model.host)")
                ConnectionBanner(model: model)
                hero
                if model.lastUpdated == nil && model.error == nil {
                    HStack { ProgressView().controlSize(.small); Text("Fetching the first snapshot…").foregroundStyle(.secondary) }
                }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 16) {
                    MetricCard(title: "CPU", symbol: "cpu", value: DisplayFormat.percent(model.metrics.cpu),
                               detail: "5-minute average · \(model.nodeIsFresh ? "live" : "last known")", fraction: model.metrics.cpu, color: model.accent.color)
                    MetricCard(title: "Memory", symbol: "memorychip", value: DisplayFormat.percent(model.metrics.memoryPercent),
                               detail: "\(DisplayFormat.bytes(model.metrics.memoryUsed)) / \(DisplayFormat.bytes(model.metrics.memoryTotal))",
                               fraction: model.metrics.memoryPercent, color: .purple)
                    MetricCard(title: "Root disk", symbol: "internaldrive", value: DisplayFormat.percent(model.metrics.diskPercent),
                               detail: "\(DisplayFormat.bytes(model.metrics.diskAvailable)) available · \(Int(model.diskThreshold))% alert",
                               fraction: model.metrics.diskPercent, color: (model.metrics.diskPercent ?? 0) >= model.diskThreshold ? .orange : .teal)
                    MetricCard(title: "Network", symbol: "network", value: "↓ \(DisplayFormat.bytes(model.metrics.receive))/s",
                               detail: "↑ \(DisplayFormat.bytes(model.metrics.transmit))/s · physical + tailnet", fraction: nil, color: .teal)
                    MetricCard(title: "CPU temperature", symbol: "thermometer.medium", value: DisplayFormat.temperature(model.metrics.cpuTemperature),
                               detail: model.metrics.cpuTemperature == nil ? "No thermal sensor reported by this host's exporter"
                                   : "\(Int(HostMonitor.cpuTemperatureLimit))°C alert · \(model.nodeIsFresh ? "live" : "last known")",
                               fraction: model.metrics.cpuTemperature,
                               color: (model.metrics.cpuTemperature ?? 0) >= HostMonitor.cpuTemperatureLimit ? .orange : .mint)
                    if !model.driveTemperatures.isEmpty || model.driveTemperatureError != nil {
                        MetricCard(title: "Drive temperature", symbol: "internaldrive.fill",
                                   value: DisplayFormat.temperature(model.driveTemperatures.map(\.celsius).max()),
                                   detail: model.driveTemperatureError
                                       ?? model.driveTemperatures.map { "\($0.name) \(DisplayFormat.temperature($0.celsius))" }.joined(separator: " · "),
                                   fraction: model.driveTemperatures.map(\.celsius).max(), color: .mint)
                    }
                }
                HStack {
                    Label("Uptime \(DisplayFormat.uptime(boot: model.metrics.bootTime, now: model.now))", systemImage: "clock")
                    Spacer()
                    updateStamp
                }
                .font(.caption).foregroundStyle(.secondary)

                Panel {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text("The last hour").font(.headline)
                            Spacer()
                            Label("CPU", systemImage: "circle.fill").foregroundStyle(model.accent.color)
                            Label("Memory", systemImage: "circle.fill").foregroundStyle(.purple)
                        }
                        .font(.caption)
                        if let message = model.historyError {
                            Text(message).font(.caption).foregroundStyle(.secondary)
                        }
                        if model.history.isEmpty {
                            ContentUnavailableView("No history yet", systemImage: "chart.xyaxis.line",
                                                   description: Text("History appears when Prometheus has samples for this host."))
                                .frame(height: 180)
                        } else {
                            Chart(model.history) { point in
                                LineMark(x: .value("Time", point.date), y: .value("Usage", point.value),
                                         series: .value("Metric", point.metric))
                                    .foregroundStyle(point.metric == "cpu" ? model.accent.color : .purple)
                            }
                            .chartYScale(domain: 0...100)
                            .chartYAxis { AxisMarks(values: [0, 50, 100]) }
                            .chartXAxis { AxisMarks(values: .stride(by: .minute, count: 15)) }
                            .frame(height: 180)
                            .accessibilityLabel("CPU and memory usage over the last hour")
                        }
                    }
                }
                DiskTrendView(model: model)
                if model.piHoleConfigured { PiHoleStatsView(model: model) }
                Panel {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Attention").font(.headline)
                        if model.alerts.isEmpty {
                            Label("No active alerts", systemImage: "checkmark.circle").foregroundStyle(.green)
                        } else {
                            ForEach(model.activeAlerts) { alert in
                                HStack {
                                    Label("\(alert.kind.rawValue) · \(alert.message)", systemImage: "exclamationmark.circle").font(.subheadline)
                                        .foregroundStyle(model.health == .waiting ? Color.secondary : Color.orange)
                                    Spacer()
                                    DismissContainerStopButton(model: model, alert: alert)
                                }
                            }
                        }
                    }
                }
                Panel {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("Recent activity").font(.headline)
                            Spacer()
                            Text("This session").font(.caption).foregroundStyle(.secondary)
                        }
                        if model.activity.isEmpty { Text("Connection and alert changes appear here.").foregroundStyle(.secondary) }
                        ForEach(model.activity.prefix(6)) { event in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: event.warning ? "exclamationmark.circle" : "checkmark.circle")
                                    .foregroundStyle(event.warning ? .orange : .green)
                                Text(event.text).frame(maxWidth: .infinity, alignment: .leading)
                                Text(event.date, style: .time).foregroundStyle(.secondary).monospacedDigit()
                            }
                            .font(.caption)
                        }
                    }
                }
            }
            .padding(30).frame(maxWidth: 1100).frame(maxWidth: .infinity)
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    Label(model.health.rawValue, systemImage: model.health.symbol)
                        .font(.title2.weight(.semibold)).foregroundStyle(model.health.color)
                    Text(model.statusDetail).font(.subheadline)
                }
                Spacer()
                Image(systemName: "server.rack").font(.system(size: 38, weight: .light)).foregroundStyle(.secondary)
            }
            GlassEffectContainer(spacing: 18) {
                HStack(spacing: 12) {
                    Button { Task { await model.refreshAll() } } label: {
                        Label(model.isRefreshing ? "Refreshing…" : "Refresh", systemImage: "arrow.clockwise").padding(6)
                    }
                    .buttonStyle(.glass).disabled(model.isRefreshing)
                    .glassEffectID("refresh", in: glassNamespace)
                    if !model.dashboardLinks.isEmpty { Button {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.4)) { showQuickLinks.toggle() }
                    } label: {
                        Label("Dashboards", systemImage: showQuickLinks ? "minus" : "plus").padding(6)
                    }
                    .buttonStyle(.glass).glassEffectID("links", in: glassNamespace) }
                    if showQuickLinks, let shortcut = model.dashboardLinks.first, let destination = shortcut.url {
                        Link(destination: destination) { Label(shortcut.title, systemImage: "arrow.up.right").padding(12) }
                            .glassEffect(model.glass.interactive(), in: .capsule)
                            .glassEffectID("grafana", in: glassNamespace)
                            .glassEffectTransition(.matchedGeometry)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(24)
        .dashboardSurface(cornerRadius: 22)
        .background {
            ZStack {
                LinearGradient(colors: [model.accent.color.opacity(0.18), .teal.opacity(0.08), .clear],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .clipShape(.rect(cornerRadius: 22))
        }
    }
    private var updateStamp: some View {
        HStack(spacing: 4) {
            if let date = model.lastUpdated {
                Text(model.isStale ? "Last snapshot" : "Updated")
                Text(date, style: .relative)
                Text("ago")
            } else if model.lastSeen != nil {
                Text(model.lastSeenText)
            } else { Text("Not connected") }
        }
    }
}

struct MetricCard: View {
    var title: String
    var symbol: String
    var value: String
    var detail: String
    var fraction: Double?
    var color: Color
    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 12) {
                Label(title, systemImage: symbol).font(.subheadline).foregroundStyle(.secondary)
                Text(value).font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                if let fraction {
                    ProgressView(value: min(100, max(0, fraction)), total: 100).tint(color)
                } else { Color.clear.frame(height: 4) }
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

struct ServicesView: View {
    var model: HostMonitor
    @State private var search = ""
    @State private var pendingRestart: String?
    @State private var logTarget: LogTarget?
    @State private var containerSort: ContainerSort?
    @State private var targetsExpanded = false
    @State private var containersExpanded = false
    private var filteredTargets: [MonitoredTarget] {
        model.targets.filter { search.isEmpty || ServiceLinks.title(for: $0.job).localizedCaseInsensitiveContains(search) || $0.instance.localizedCaseInsensitiveContains(search) }
    }
    private var filteredContainers: [ContainerRow] {
        let rows = model.containerRows
            .filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        return containerSort?.sorted(rows, at: model.now, sourceLive: containerSourceLive) ?? rows
    }
    private var serviceSummary: String {
        let results = model.dashboardLinks.compactMap { model.probeResults[$0.id] }
        guard !results.isEmpty else { return "Checking…" }
        return "\(results.filter(\.isUp).count)/\(results.count) responding"
    }
    private var containerSourceLive: Bool {
        model.containerIsFresh
    }
    // Docker's state wins when known; otherwise fall back to whether cAdvisor saw the container recently.
    private func stateLabel(_ row: ContainerRow) -> String {
        row.stateLabel(at: model.now, sourceLive: containerSourceLive)
    }
    private func restartMessage(for name: String) -> String {
        let stopped = model.inventory.first { $0.name == name }.map { $0.state != "running" } == true
        let base = stopped ? "This container is not running; restarting starts it."
                           : "The container stops and starts again. Anything using it may drop connections."
        return [RestartWarning.message(for: name), base].compactMap { $0 }.joined(separator: " ")
    }
    private func stateIsNormal(_ row: ContainerRow) -> Bool {
        row.stateIsNormal(at: model.now, sourceLive: containerSourceLive)
    }

    private func sortHeader(_ column: ContainerSort.Column) -> some View {
        Button {
            if containerSort?.column == column { containerSort?.ascending.toggle() }
            else { containerSort = ContainerSort(column: column) }
        } label: {
            HStack(spacing: 4) {
                Text(column.rawValue)
                if containerSort?.column == column {
                    Image(systemName: containerSort?.ascending == true ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(containerSort?.column == column ? Color.primary : Color.secondary)
        .accessibilityLabel("Sort by \(column.rawValue.lowercased())")
        .accessibilityValue(containerSort?.column == column ? (containerSort?.ascending == true ? "Ascending" : "Descending") : "Not sorted")
        .help("Sort by \(column.rawValue.lowercased()); click again to reverse")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageIntro(eyebrow: "Behind the scenes", title: "Services",
                          subtitle: "Scrape health and container observations from the selected host’s monitoring stack.")
                ConnectionBanner(model: model)
                if !model.dashboardLinks.isEmpty { Panel {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Open a dashboard").font(.headline)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170))], alignment: .leading, spacing: 12) {
                            ForEach(model.dashboardLinks) { destination in
                                if let url = destination.url {
                                    Link(destination: url) {
                                        Label(destination.title, systemImage: "arrow.up.right")
                                            .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                                    }.buttonStyle(.glass)
                                }
                            }
                        }
                        Text("Quick links open the configured dashboards. Each address is also checked over HTTP below.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Panel {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text("Service checks").font(.headline)
                            Spacer()
                            Text(serviceSummary).font(.caption).foregroundStyle(.secondary)
                        }
                        Text("A service is up when it answers over HTTP with anything below 500, including a login page. It is down after two failed checks in a row. This tests that something is listening, not that every feature works.")
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(model.dashboardLinks) { link in
                            let result = model.probeResults[link.id]
                            HStack(spacing: 14) {
                                Circle().fill(result.map { $0.isUp ? Color.green : Color.red } ?? Color.gray).frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(link.title).font(.subheadline.weight(.medium))
                                    Text(link.address).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                                Spacer()
                                if let latency = result?.latency {
                                    Text("\(Int((latency * 1000).rounded())) ms").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                }
                                Text(result.map { $0.isUp ? "HTTP \($0.statusCode ?? 0)" : ($0.detail ?? "Down") } ?? "Checking…")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(result?.isUp == false ? Color.red : Color.primary)
                                    .frame(width: 150, alignment: .trailing)
                            }
                            if link.id != model.dashboardLinks.last?.id { Divider() }
                        }
                    }
                }
                }
                Panel {
                    DisclosureGroup(isExpanded: $targetsExpanded.animation(.easeInOut(duration: 0.2))) {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Up means the metrics scrape succeeded; it does not guarantee every application feature is working.")
                                .font(.caption).foregroundStyle(.secondary)
                            if filteredTargets.isEmpty {
                                Text(search.isEmpty ? "No targets received yet." : "No matching targets.").foregroundStyle(.secondary)
                            }
                            ForEach(filteredTargets) { target in
                                HStack(spacing: 14) {
                                    let state = model.isStale ? TargetState.unknown : target.state(at: model.now)
                                    Circle().fill(state == .up ? .green : state == .down ? .red : .gray).frame(width: 8, height: 8)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(ServiceLinks.title(for: target.job)).font(.subheadline.weight(.medium))
                                        Text(target.instance).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                    }
                                    Spacer()
                                    Text("\(Int((target.lastScrapeDuration * 1000).rounded())) ms")
                                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                    Text(state.rawValue).font(.caption.weight(.medium)).frame(width: 64, alignment: .trailing)
                                }
                                if target.id != filteredTargets.last?.id { Divider() }
                            }
                        }.padding(.top, 16)
                    } label: {
                        HStack {
                            Text("Prometheus targets").font(.headline)
                            Spacer()
                            Text(model.isStale ? "Last known snapshot" : "\(model.upCount)/\(model.targets.count) up")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Panel {
                    DisclosureGroup(isExpanded: $containersExpanded.animation(.easeInOut(duration: 0.2))) {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("cAdvisor reports activity, resource use and start time. Docker health checks appear for containers that define one when this host has an SSH target. CPU is measured as a percentage of one core.")
                                .font(.caption).foregroundStyle(.secondary)
                            if filteredContainers.isEmpty {
                                Text(search.isEmpty ? (model.profile.containerInstance.isEmpty ? "Container monitoring is not configured for this host." : "No container observations available.") : "No matching containers.").foregroundStyle(.secondary)
                            }
                            if let inventoryError = model.inventoryError {
                                Text("Docker state unavailable, showing cAdvisor only: \(inventoryError)").font(.caption).foregroundStyle(.orange)
                            }
                            if let actionError = model.actionError {
                                Text(actionError).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                            }
                            HStack {
                                sortHeader(.name).frame(maxWidth: .infinity, alignment: .leading)
                                sortHeader(.cpu).frame(width: 70, alignment: .trailing)
                                sortHeader(.memory).frame(width: 95, alignment: .trailing)
                                Text("UPTIME").frame(width: 70, alignment: .trailing)
                                sortHeader(.state).frame(width: 80, alignment: .trailing)
                                Color.clear.frame(width: 190, height: 1)
                            }.font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                            ForEach(filteredContainers) { container in
                                HStack {
                                    Text(container.name).font(.subheadline).textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text(DisplayFormat.percent(container.cpu)).frame(width: 70, alignment: .trailing)
                                    Text(DisplayFormat.bytes(container.memory)).frame(width: 95, alignment: .trailing)
                                    Text(DisplayFormat.uptime(boot: container.isRunning == false ? nil : container.started?.timeIntervalSince1970, now: model.now))
                                        .frame(width: 70, alignment: .trailing)
                                    Text(stateLabel(container))
                                        .foregroundStyle(stateIsNormal(container) ? Color.secondary : Color.orange)
                                        .help(container.status ?? "")
                                        .frame(width: 80, alignment: .trailing)
                                    HStack(spacing: 6) {
                                        ContainerAlertMuteMenu(model: model, name: container.name)
                                        if model.docker != nil {
                                            HStack(spacing: 6) {
                                            Button("Logs", systemImage: "text.alignleft") { logTarget = LogTarget(id: container.name) }
                                            Button("Restart", systemImage: "arrow.clockwise") { pendingRestart = container.name }
                                                .disabled(model.restarting.contains(container.name))
                                                .overlay { if model.restarting.contains(container.name) { ProgressView().controlSize(.small) } }
                                            }.labelStyle(.iconOnly).buttonStyle(.bordered).controlSize(.small)
                                        }
                                    }
                                    .frame(width: 190, alignment: .trailing)
                                }.font(.caption).monospacedDigit()
                                if container.id != filteredContainers.last?.id { Divider() }
                            }
                        }.padding(.top, 16)
                    } label: {
                        HStack {
                            Text("Containers").font(.headline)
                            Spacer()
                            let stopped = model.inventory.filter { $0.state != "running" }.count
                            Text("\(model.observedCount) recently observed" + (stopped > 0 ? " · \(stopped) stopped" : ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(30).frame(maxWidth: 1100).frame(maxWidth: .infinity)
        }
        .searchable(text: $search, prompt: "Find a service or container")
        // Keyed on the monitor itself: saving a host can replace its monitor under the same profile id, and a task
        // keyed on that id would keep refreshing the replaced one. A new SSH target is read at once.
        .task(id: InventorySource(monitor: ObjectIdentifier(model), target: model.profile.sshTarget)) {
            // Docker state is fetched over SSH, so only while this page is on screen.
            while !Task.isCancelled {
                await model.refreshInventory()
                do { try await Task.sleep(for: .seconds(max(30, model.interval))) } catch { return }
            }
        }
        .confirmationDialog("Restart \(pendingRestart ?? "") on \(model.profile.name)?",
                            isPresented: Binding(get: { pendingRestart != nil }, set: { if !$0 { pendingRestart = nil } }),
                            presenting: pendingRestart) { name in
            Button("Restart \(name)", role: .destructive) { Task { await model.restartContainer(name) } }
            Button("Cancel", role: .cancel) {}
        } message: { name in
            Text(restartMessage(for: name))
        }
        .sheet(item: $logTarget) { target in
            if let docker = model.docker {
                ContainerLogView(session: ContainerLogSession(hostName: model.profile.name, container: target.id, docker: docker)) { logTarget = nil }
            }
        }
    }
}

private struct InventorySource: Hashable {
    let monitor: ObjectIdentifier
    let target: String?
}

struct DismissContainerStopButton: View {
    var model: HostMonitor
    var alert: MonitorAlert
    @State private var confirmingRetire = false

    var body: some View {
        if alert.kind == .service, alert.id.hasPrefix("service-"),
           let link = model.dashboardLinks.first(where: { "service-" + $0.id == alert.id }) {
            // Confirmed inline rather than with a dialog: this button also sits in the menu bar panel, which a modal
            // dialog can dismiss.
            if confirmingRetire {
                Button("Retire \(link.title)", role: .destructive) { confirmingRetire = false; model.retireService(link.id) }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help("Stops checking this service and hides its dashboard shortcut. You can restore it in Settings.")
                Button("Cancel") { confirmingRetire = false }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            } else {
                Button("Retire service") { confirmingRetire = true }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help("Stop checking this service and hide its dashboard shortcut. You can restore it in Settings.")
                    .accessibilityLabel("Retire \(link.title)")
            }
        }
        if let name = alert.stoppedContainerName {
            Button("Dismiss this stop") { model.dismissStoppedContainer(name) }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("Dismiss this occurrence. A new stop can alert after the container is observed running again.")
                .accessibilityLabel("Dismiss this stop for \(name)")
        }
    }
}

private struct ContainerAlertMuteMenu: View {
    var model: HostMonitor
    var name: String
    private var isMuted: Bool { model.isContainerAlertMuted(name) }

    var body: some View {
        HStack(spacing: 4) {
            Menu {
                if model.stoppedContainers.contains(where: { $0.name == name }) {
                    Button("Dismiss this stop") { model.dismissStoppedContainer(name) }
                    Divider()
                }
                if isMuted {
                    Button("Unmute alert") { model.unmuteContainerAlert(name) }
                } else {
                    Button("Mute for 1 hour") { model.muteContainerAlert(name, duration: .hour) }
                    Button("Mute until it runs again") { model.muteContainerAlert(name, duration: .untilRunning) }
                    Button("Mute indefinitely") { model.muteContainerAlert(name, duration: .forever) }
                }
            } label: {
                Image(systemName: isMuted ? "bell.slash.fill" : "bell.slash")
            }
            .help(isMuted ? "Container alert muted. Click to unmute." : "Mute this container's stopped alert")
            .menuStyle(.borderlessButton)
            .buttonStyle(.bordered)
            .controlSize(.small)
            if isMuted { Text("Muted").font(.caption2).foregroundStyle(.secondary) }
        }
    }
}

struct PreferencesView: View {
    @Bindable var model: AppModel
    @State private var editing: HostProfile?
    @State private var pendingRemoval: HostProfile?

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            PageIntro(eyebrow: "Your homelab", title: "Settings", subtitle: "Every host, one place.")
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Hosts").font(.headline)
                    Spacer()
                    Button("Add host", systemImage: "plus") {
                        editing = HostProfile(name: "", endpoint: model.selected.endpoint, nodeInstance: "")
                    }.buttonStyle(.glass)
                }
                ForEach(model.monitors, id: \.profile.id) { monitor in
                    HStack {
                        Image(systemName: monitor.health.symbol).foregroundStyle(monitor.health.color)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(monitor.profile.name).font(.headline)
                            Text(monitor.nodeInstance).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Edit") { editing = monitor.profile }
                        Button("Remove", role: .destructive) { pendingRemoval = monitor.profile }
                            .disabled(model.monitors.count == 1)
                    }
                }
                if model.savedProfilesWereUnreadable {
                    Label("Some saved hosts could not be read by this version. The original data is kept in this app's preferences under hostProfilesBackup.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                Text("Each host polls independently. Profiles may use separate Prometheus servers or distinct exporter instances on a shared server.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.monitors.contains(where: { !$0.retiredServices.isEmpty }) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Retired services").font(.headline)
                    ForEach(model.monitors, id: \.profile.id) { monitor in
                        ForEach(monitor.retiredServices) { link in
                            HStack {
                                Text("\(monitor.profile.name) · \(link.title)")
                                Spacer()
                                Button("Restore") { monitor.restoreService(link.id) }
                            }
                        }
                    }
                }
            }
            Form {
                Section("Updates & alerts") {
                    Picker("Refresh every", selection: $model.interval) {
                        ForEach([15.0, 30, 60, 120], id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                    }
                    Slider(value: $model.diskThreshold, in: 50...99, step: 1) {
                        Text("Disk alert at \(Int(model.diskThreshold))%")
                    }
                    HStack {
                        Toggle("Notify on alert changes", isOn: Binding(get: { model.notifications.enabled }, set: { enabled in
                            if enabled { Task { await model.notifications.requestPermission() } } else { model.notifications.enabled = false }
                        }))
                        Button("Allow notifications") { Task { await model.notifications.requestPermission() } }
                    }
                    Text(model.notifications.status).font(.caption).foregroundStyle(.secondary)
                    Text("CPU and memory alert at 90%; resource alerts clear 2 points below their threshold. Notifications report new and resolved alerts, without repeating changing readings.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Alerts appear in the window and menu bar. Polling continues while the app is running, including when its main window is closed.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Appearance") {
                    Picker("Theme", selection: $model.appearance) {
                        ForEach(["System", "Light", "Dark"], id: \.self) { Text($0).tag($0) }
                    }
                    Picker("Accent", selection: $model.accent) {
                        ForEach(Accent.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Clear glass for dashboard links", isOn: $model.clearGlass)
                    Toggle("Show menu bar tray", isOn: $model.showTray)
                }
            }
            .formStyle(.grouped).scrollContentBackground(.hidden).scrollDisabled(true).frame(height: 475)
            HStack {
                Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development")").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Link("Releases & updates", destination: URL(string: "https://github.com/buluma/homelab-dashboard/releases/latest")!)
            }
            Label("Native Liquid Glass · Swift 6 · Monitoring over Prometheus, optional container logs & restart over SSH", systemImage: "server.rack")
                .font(.caption).foregroundStyle(.secondary)
        }
        .sheet(item: $editing) { profile in
            HostEditor(profile: profile, isNew: !model.monitors.contains { $0.profile.id == profile.id }) { try model.save($0) }
        }
        .confirmationDialog("Remove \(pendingRemoval?.name ?? "")?",
                            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
                            presenting: pendingRemoval) { profile in
            Button("Remove \(profile.name)", role: .destructive) { try? model.remove(profile.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its profile, last seen time and muted container alerts are deleted. Nothing changes on the host itself.")
        }
    }
}

struct HostEditor: View {
    @State var profile: HostProfile
    var isNew = false
    var save: (HostProfile) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    private func linkText(_ index: Int, keyPath: WritableKeyPath<DashboardLink, String>) -> Binding<String> {
        Binding(get: {
            guard let links = profile.customLinks, links.indices.contains(index) else { return "" }
            return links[index][keyPath: keyPath]
        }, set: { value in
            guard let links = profile.customLinks, links.indices.contains(index) else { return }
            profile.customLinks?[index][keyPath: keyPath] = value
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isNew ? "Add a host" : "Edit host").font(.title2.weight(.semibold))
            Form {
                Section("Connection") {
                    TextField("Name", text: $profile.name, prompt: Text("Controller"))
                    TextField("Prometheus URL", text: $profile.endpoint)
                    Text("Use this host’s server, or a shared Prometheus server that scrapes it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Host exporter") {
                    TextField("Job", text: $profile.nodeJob)
                    TextField("Instance", text: $profile.nodeInstance, prompt: Text("controller:9100"))
                    Text("Use the exact job and instance labels shown in Prometheus targets.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Container exporter (optional)") {
                    TextField("Job", text: $profile.containerJob)
                    TextField("Instance", text: $profile.containerInstance)
                    Text("Leave the instance empty for a host without cAdvisor.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Pi-hole statistics (optional)") {
                    TextField("Pi-hole exporter job", text: Binding(get: { profile.piHoleJob ?? "" }, set: { profile.piHoleJob = $0 }))
                    TextField("Pi-hole exporter instance", text: Binding(get: { profile.piHoleInstance ?? "" }, set: { profile.piHoleInstance = $0 }))
                    Text("Aggregate exporter metrics. Leave both blank to disable.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Container logs & restart (optional)") {
                    TextField("SSH target", text: Binding(get: { profile.sshTarget ?? "" }, set: { profile.sshTarget = $0 }),
                              prompt: Text("pi@100.117.132.92"))
                    Text("host or user@host for your system ssh. Uses your ~/.ssh config and keys; the app stores no credentials. Leave blank for read-only monitoring.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Services") {
                    Toggle("Show all targets on this Prometheus server", isOn: $profile.showAllTargets)
                    ForEach(Array((profile.customLinks ?? []).indices), id: \.self) { index in
                        HStack {
                            TextField("Title", text: linkText(index, keyPath: \.title))
                            TextField("URL", text: linkText(index, keyPath: \.address))
                            Button("Remove link", systemImage: "minus.circle", role: .destructive) {
                                profile.customLinks?.remove(at: index)
                            }.labelStyle(.iconOnly)
                        }
                    }
                    Button("Add dashboard link", systemImage: "plus") {
                        if profile.customLinks == nil { profile.customLinks = [] }
                        profile.customLinks?.append(DashboardLink(title: "", address: ""))
                    }
                    Toggle("Use Heimdal service shortcuts", isOn: $profile.showServiceLinks)
                    if profile.showServiceLinks && profile.customLinks?.isEmpty == false {
                        Text("The dashboard links above are shown instead of the shortcuts while any are listed.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if profile.showServiceLinks {
                        TextField("Dashboard host", text: $profile.linkHost, prompt: Text("Defaults to Prometheus host"))
                        Text("Uses Heimdal’s application ports. Set a host address when using shared Prometheus.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
            HStack {
                Text("HTTP is supported for your tailnet; use HTTPS elsewhere.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save host") {
                    do { try save(profile); dismiss() } catch { self.error = error.localizedDescription }
                }
                .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 570, height: 780)
    }
}
