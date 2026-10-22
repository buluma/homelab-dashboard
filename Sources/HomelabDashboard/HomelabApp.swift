import AppKit
import SwiftUI

@main
struct HomelabApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        // A Window scene quits on close; a value-based group keeps the app alive
        // and reuses the dashboard instead of creating duplicate windows.
        WindowGroup("Homelab Dashboard", id: "main", for: String.self) { _ in
            ContentView(model: model)
                .modifier(FrostedWindowBackground())
                .tint(model.accent.color)
                .preferredColorScheme(model.colorScheme)
        }
        defaultValue: { "main" }
        .defaultSize(width: 1120, height: 800)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) { }
            CommandGroup(after: .sidebar) {
                Button("Back") { model.goBack() }
                    .keyboardShortcut("[", modifiers: .command).disabled(!model.canGoBack)
                Button("Forward") { model.goForward() }
                    .keyboardShortcut("]", modifiers: .command).disabled(!model.canGoForward)
            }
            CommandMenu("Monitor") {
                Button("Fleet") { model.page = .fleet }.keyboardShortcut("0")
                Button("Overview") { model.page = .overview }.keyboardShortcut("1")
                Button("Services") { model.page = .services }.keyboardShortcut("2")
                Divider()
                Button("Refresh") { Task { await model.refresh() } }.keyboardShortcut("r")
                    .disabled(model.selected.isRefreshing)
            }
        }
        Settings {
            ScrollView { PreferencesView(model: model).padding(28) }
                .frame(width: 540, height: 680)
                .tint(model.accent.color)
                .preferredColorScheme(model.colorScheme)
        }
        MenuBarExtra(isInserted: $model.showTray) {
            TrayView(model: model)
                .tint(model.accent.color)
                .preferredColorScheme(model.colorScheme)
        } label: {
            Label("Homelab · \(model.fleetHealth.rawValue)", systemImage: model.fleetHealth.symbol)
        }
        .menuBarExtraStyle(.window)
    }
}

struct ContentView: View {
    @Bindable var model: AppModel
    @State private var visibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            List(selection: $model.page) {
                Section("Navigate") {
                    ForEach([Page.fleet, .overview, .services]) { page in
                        Label(page.rawValue, systemImage: page.symbol).tag(page)
                    }
                }
                Section("Hosts") {
                    ForEach(model.monitors, id: \.profile.id) { monitor in
                        Button { model.navigate(to: model.page == .fleet ? .overview : model.page, hostID: monitor.profile.id) } label: {
                            HStack {
                                Circle().fill(monitor.health.color).frame(width: 7, height: 7)
                                Text(monitor.profile.name)
                                Spacer()
                                if model.selectedID == monitor.profile.id { Image(systemName: "checkmark").font(.caption) }
                            }
                        }.buttonStyle(.plain)
                    }
                }
                Section {
                    Label("Settings", systemImage: "gearshape").tag(Page.settings)
                }
            }
            .scrollContentBackground(.hidden)
            .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 260)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Label(model.fleetHealth.rawValue, systemImage: model.fleetHealth.symbol)
                        .foregroundStyle(model.fleetHealth.color).font(.caption.weight(.medium))
                    Text(model.fleetSummary).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
        } detail: {
            Group {
                switch model.page {
                case .fleet: FleetView(model: model)
                case .overview: OverviewView(model: model.selected).id(model.selectedID)
                case .services: ServicesView(model: model.selected).id(model.selectedID)
                case .settings:
                    ScrollView {
                        PreferencesView(model: model).padding(32)
                            .frame(maxWidth: 640).frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationTitle(model.page.rawValue)
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    Button { model.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                        .disabled(!model.canGoBack).help("Back (⌘[)")
                    Button { model.goForward() } label: { Label("Forward", systemImage: "chevron.right") }
                        .disabled(!model.canGoForward).help("Forward (⌘])")
                }
                ToolbarItem(placement: .navigation) {
                    Menu {
                        Picker("Host", selection: $model.selectedID) {
                            ForEach(model.monitors, id: \.profile.id) { monitor in
                                Text(monitor.profile.name).tag(monitor.profile.id)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Label(model.selected.profile.name, systemImage: "server.rack")
                            .labelStyle(.titleOnly)
                    }
                    .menuStyle(.borderlessButton)
                    .labelStyle(.titleOnly)
                    .padding(.horizontal, 10)
                    .fixedSize()
                    .accessibilityLabel("Host: \(model.selected.profile.name)")
                    .help("Select a host")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await model.refresh() } } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(model.selected.isRefreshing).help("Refresh metrics (⌘R)")
                }
                ToolbarItem(placement: .primaryAction) {
                    SettingsLink { Label("Settings", systemImage: "gearshape") }
                }
            }
        }
        .frame(minWidth: 820, minHeight: 650)
    }
}

struct TrayView: View {
    @Bindable var model: AppModel
    private var monitor: HostMonitor { model.selected }
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Label("Homelab · \(model.monitors.count) hosts", systemImage: "server.rack").font(.title3.weight(.semibold))
                Spacer()
                Image(systemName: model.fleetHealth.symbol).foregroundStyle(model.fleetHealth.color)
            }
            ForEach(model.monitors, id: \.profile.id) { host in
                Button { model.select(host.profile.id) } label: {
                    HStack {
                        Image(systemName: host.health.symbol).foregroundStyle(host.health.color)
                        Text(host.profile.name)
                        Spacer()
                        Text("\(host.health.rawValue) · \(host.lastSeenText)").font(.caption).foregroundStyle(.secondary)
                        if host.profile.id == model.selectedID { Image(systemName: "checkmark") }
                    }
                }.buttonStyle(.plain)
            }
            Divider()
            Text(monitor.profile.name).font(.headline)
            Text(monitor.health.rawValue).foregroundStyle(monitor.health.color)
            Text(monitor.statusDetail).font(.caption).foregroundStyle(.secondary)
            Text(monitor.lastSeenText).font(.caption).foregroundStyle(.secondary)
            if monitor.lastUpdated != nil {
                HStack {
                    trayMetric("CPU", DisplayFormat.percent(monitor.metrics.cpu))
                    Spacer()
                    trayMetric("Memory", DisplayFormat.percent(monitor.metrics.memoryPercent))
                    Spacer()
                    trayMetric("Disk", DisplayFormat.percent(monitor.metrics.diskPercent))
                    Spacer()
                    trayMetric("Temp", DisplayFormat.temperature(monitor.metrics.cpuTemperature))
                }
                Text(monitor.nodeIsFresh ? "Live host metrics" : "Last known host metrics")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if monitor.health != .good {
                if monitor.activeAlerts.isEmpty {
                    ForEach(Array(monitor.alerts.prefix(3)), id: \.self) { message in
                        Label(message, systemImage: "exclamationmark.circle")
                            .font(.caption).foregroundStyle(monitor.health.color)
                    }
                }
                ForEach(Array(monitor.activeAlerts.prefix(3))) { alert in
                    VStack(alignment: .leading, spacing: 4) {
                        Label(alert.message, systemImage: "exclamationmark.circle")
                            .font(.caption).foregroundStyle(monitor.health.color)
                        DismissContainerStopButton(model: monitor, alert: alert)
                    }
                }
            }
            ForEach([Page.fleet, .overview, .services]) { page in
                Button {
                    model.page = page; openWindow(id: "main", value: "main"); NSApp.activate()
                } label: {
                    Label(page.rawValue, systemImage: page.symbol)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.glass)
            }
            Divider()
            HStack {
                Button("Refresh") { Task { await model.refresh() } }.disabled(monitor.isRefreshing)
                Button("Settings…") { openSettings(); NSApp.activate() }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
        }
        .padding(22).frame(width: 340)
    }
    private func trayMetric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).monospacedDigit()
        }
    }
}
