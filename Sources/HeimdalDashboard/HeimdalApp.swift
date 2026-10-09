import AppKit
import SwiftUI

@main
struct HeimdalApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Heimdal", id: "main") {
            ContentView(model: model)
                .tint(model.accent.color)
                .preferredColorScheme(model.colorScheme)
        }
        .defaultSize(width: 1120, height: 800)
        .windowResizability(.contentMinSize)
        .commands {
            CommandMenu("Monitor") {
                Button("Overview") { model.page = .overview }.keyboardShortcut("1")
                Button("Services") { model.page = .services }.keyboardShortcut("2")
                Divider()
                Button("Refresh") { Task { await model.refresh() } }.keyboardShortcut("r")
                    .disabled(model.isRefreshing)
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
            Label("Heimdal · \(model.health.rawValue)", systemImage: model.health.symbol)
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
                Section("Heimdal") {
                    ForEach([Page.overview, .services]) { page in
                        Label(page.rawValue, systemImage: page.symbol).tag(page)
                    }
                }
                Section {
                    Label("Settings", systemImage: "gearshape").tag(Page.settings)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 260)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Label(model.health.rawValue, systemImage: model.health.symbol)
                        .foregroundStyle(model.health.color).font(.caption.weight(.medium))
                    Text(model.host).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
        } detail: {
            Group {
                switch model.page {
                case .overview: OverviewView(model: model)
                case .services: ServicesView(model: model)
                case .settings:
                    ScrollView {
                        PreferencesView(model: model).padding(32)
                            .frame(maxWidth: 640).frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationTitle(model.page.rawValue)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await model.refresh() } } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(model.isRefreshing).help("Refresh metrics (⌘R)")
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
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Label("Heimdal", systemImage: "server.rack").font(.title3.weight(.semibold))
                Spacer()
                Image(systemName: model.health.symbol).foregroundStyle(model.health.color)
            }
            Text(model.health.rawValue).foregroundStyle(model.health.color)
            Text(model.statusDetail).font(.caption).foregroundStyle(.secondary)
            if model.lastUpdated != nil {
                HStack {
                    trayMetric("CPU", DisplayFormat.percent(model.metrics.cpu))
                    Spacer()
                    trayMetric("Memory", DisplayFormat.percent(model.metrics.memoryPercent))
                    Spacer()
                    trayMetric("Disk", DisplayFormat.percent(model.metrics.diskPercent))
                }
                Text(model.nodeIsFresh ? "Live host metrics" : "Last known host metrics")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if model.health != .good {
                ForEach(Array(model.alerts.prefix(3)), id: \.self) { alert in
                    Label(alert, systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(model.health.color)
                }
            }
            ForEach([Page.overview, .services]) { page in
                Button {
                    model.page = page; openWindow(id: "main"); NSApp.activate()
                } label: {
                    Label(page.rawValue, systemImage: page.symbol)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.glass)
            }
            Divider()
            HStack {
                Button("Refresh") { Task { await model.refresh() } }.disabled(model.isRefreshing)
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
