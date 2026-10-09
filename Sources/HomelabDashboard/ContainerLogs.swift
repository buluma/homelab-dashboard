import SwiftUI

@MainActor @Observable
final class ContainerLogSession {
    enum State: Equatable { case connecting, streaming, ended, failed(String) }

    let hostName: String
    let container: String
    private(set) var buffer = LogBuffer()
    private(set) var state: State = .connecting
    @ObservationIgnored private let docker: DockerSSH
    @ObservationIgnored private var task: Task<Void, Never>?

    init(hostName: String, container: String, docker: DockerSSH) {
        self.hostName = hostName
        self.container = container
        self.docker = docker
    }

    var isActive: Bool { state == .connecting || state == .streaming }

    /// Starts, or resumes after a drop from the last timestamp seen.
    func start() {
        task?.cancel()
        state = .connecting
        let since = buffer.lastTimestamp
        // `docker logs --since` is inclusive, so the boundary line arrives again; drop one repeat of it.
        var boundary = since == nil ? nil : buffer.lines.last?.text
        let stream = docker.logs(container, tail: 500, since: since)
        task = Task { [weak self] in
            do {
                for try await line in stream {
                    guard let self, !Task.isCancelled else { return }
                    if let repeated = boundary {
                        boundary = nil
                        if LogBuffer.clean(line) == repeated { continue }
                    }
                    state = .streaming
                    buffer.append(line)
                }
                if !Task.isCancelled { self?.state = .ended }
            } catch {
                if !Task.isCancelled { self?.state = .failed(error.localizedDescription) }
            }
        }
    }
    func stop() {
        task?.cancel()
        task = nil
    }
    func clear() { buffer.clear() }

    /// For tests: waits for the current stream to finish.
    func waitUntilIdle() async throws {
        await task?.value
    }
}

struct LogTarget: Identifiable { let id: String }

struct ContainerLogView: View {
    @State var session: ContainerLogSession
    var close: () -> Void
    @State private var follow = true
    @State private var filter = ""

    private var shown: [LogLine] {
        filter.isEmpty ? session.buffer.lines : session.buffer.lines.filter { $0.text.localizedCaseInsensitiveContains(filter) }
    }
    private var statusText: String {
        switch session.state {
        case .connecting: "Connecting…"
        case .streaming: "Live"
        case .ended: "Stream ended"
        case .failed(let message): message
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.container).font(.title2.weight(.semibold))
                    Text("\(session.hostName) · \(statusText)").font(.caption)
                        .foregroundStyle(session.state.isFailure ? Color.red : Color.secondary)
                }
                Spacer()
                Toggle("Follow", isOn: $follow).toggleStyle(.switch)
                Button("Clear", systemImage: "trash") { session.clear() }
                Button("Close") { close() }.keyboardShortcut(.cancelAction)
            }
            TextField("Filter lines", text: $filter).textFieldStyle(.roundedBorder)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if session.buffer.droppedCount > 0 {
                            Text("\(session.buffer.droppedCount) older lines dropped").font(.caption2).foregroundStyle(.secondary)
                        }
                        ForEach(shown) { line in
                            Text(line.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading).id(line.id)
                        }
                    }
                    .padding(10)
                }
                .background(.background.secondary, in: .rect(cornerRadius: 10))
                .onChange(of: shown.last?.id) { _, last in
                    if follow, let last { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
            if !session.isActive {
                Button("Reconnect", systemImage: "arrow.clockwise") { session.start() }
            }
        }
        .padding(20)
        .frame(minWidth: 720, minHeight: 480)
        .task { session.start() }
        .onDisappear { session.stop() }
    }
}

private extension ContainerLogSession.State {
    var isFailure: Bool { if case .failed = self { true } else { false } }
}
