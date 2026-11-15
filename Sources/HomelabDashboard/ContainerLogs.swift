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
    // Lines wait here and reach `buffer` in batches, so a chatty container redraws the view about ten times a second
    // instead of once per line.
    @ObservationIgnored private var pending: [String] = []
    @ObservationIgnored private var pendingBytes = 0
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private(set) var flushCount = 0

    init(hostName: String, container: String, docker: DockerSSH) {
        self.hostName = hostName
        self.container = container
        self.docker = docker
    }

    var isActive: Bool { state == .connecting || state == .streaming }

    /// Starts, or resumes after a drop from the last timestamp seen.
    func start() {
        task?.cancel()
        flush()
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
                    enqueue(line)
                }
                if !Task.isCancelled { self?.flush(); self?.state = .ended }
            } catch {
                if !Task.isCancelled { self?.flush(); self?.state = .failed(error.localizedDescription) }
            }
        }
    }
    func stop() {
        task?.cancel()
        task = nil
        flush()
    }
    func clear() {
        pending.removeAll()
        pendingBytes = 0
        buffer.clear()
    }

    private func enqueue(_ line: String) {
        pending.append(line)
        pendingBytes += line.utf8.count
        if pending.count >= 8192 || pendingBytes >= 4 * 1024 * 1024 { flush(); return }
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            self?.flush()
        }
    }
    private func flush() {
        flushTask?.cancel()
        flushTask = nil
        guard !pending.isEmpty else { return }
        buffer.append(contentsOf: pending)
        pending.removeAll(keepingCapacity: true)
        pendingBytes = 0
        flushCount += 1
    }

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
        filter.isEmpty ? session.buffer.lines : session.buffer.lines.filter { $0.text.range(of: filter, options: .caseInsensitive) != nil }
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
