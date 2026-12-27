import Foundation
import Network

/// Command server: a UNIX socket, a JSON-lines protocol (one JSON request per line, one JSON
/// response per line), several clients at once.
///
/// WHY EVERYTHING RUNS ON THE MAIN QUEUE — the listener and the connections get their callbacks
/// on `DispatchQueue.main`. This is not laziness: every command has to run on the `@MainActor`
/// anyway (it touches the model and the engine), the useful throughput is a few messages per
/// second, and making that choice removes every question of a race on the receive buffer at a
/// stroke. The only real cost would be serialising a very large `project.get_state` — which,
/// reading the model, has to happen there in any case.
@MainActor
final class CommandServer {

    static let shared = CommandServer()

    /// `~/Library/Application Support/Objekat/objekat.sock`. The app is not sandboxed, so there is
    /// no app group and no container to plan for.
    ///
    /// `nonisolated` BECAUSE this is the default value of `start(socketPath:)`: a default value is
    /// evaluated at the call site, hence outside the class's `@MainActor`. These two members only
    /// read `FileManager` and no actor state — taking them out of the isolation costs nothing and
    /// saves anyone who only wants to know the path from having to hop queues.
    nonisolated static var defaultSocketPath: String {
        supportDirectory().appendingPathComponent("objekat.sock").path
    }

    nonisolated static func supportDirectory() -> URL { resolvedSupportDirectory }

    /// « Objekat », spelt as the folder ALREADY on disk spells it (an older build made it « objekat »): the volume is
    /// case-insensitive, so both reach it, but every path the app shows (custom_script.list, logs) then agrees with the
    /// Finder's.
    private nonisolated static let resolvedSupportDirectory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let onDisk = (try? FileManager.default.contentsOfDirectory(atPath: base.path))?
            .first { $0.caseInsensitiveCompare("Objekat") == .orderedSame }
        return base.appendingPathComponent(onDisk ?? "Objekat", isDirectory: true)
    }()

    /// The address this app takes when nobody asked for one: the usual one, or `objekat-<pid>.sock` beside it while
    /// another OBJEKAT answers on the usual one (M-APP-13). A script outside finds every open app by listing
    /// `objekat*.sock` in that folder (`tools/objekat_cli.py --list`).
    nonisolated static func freeSocketPath() -> String {
        let usual = defaultSocketPath
        guard isAnswering(usual) else { return usual }
        return supportDirectory().appendingPathComponent("objekat-\(getpid()).sock").path
    }

    /// Does a live process listen on `path`? The kernel accepts for the listener, so an app busy or frozen still counts;
    /// the file of an app that crashed refuses.
    nonisolated private static func isAnswering(_ path: String) -> Bool {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < capacity else { return false }
        withUnsafeMutablePointer(to: &address.sun_path) { p in
            p.withMemoryRebound(to: CChar.self, capacity: capacity) { _ = strlcpy($0, path, capacity) }
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return withUnsafePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
    }

    /// The files left by crashed apps, or they would pile up one per pid.
    nonisolated private static func sweepDeadSockets() {
        let folder = supportDirectory()
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasPrefix("objekat-") && name.hasSuffix(".sock") {
            guard let pid = pid_t(name.dropFirst("objekat-".count).dropLast(".sock".count)),
                  kill(pid, 0) != 0, errno == ESRCH else { continue }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    nonisolated private static func fileID(_ path: String) -> UInt64? {
        var s = stat()
        return lstat(path, &s) == 0 ? UInt64(s.st_ino) : nil
    }

    private var listener: NWListener?
    /// The socket file OUR listener created: another app may have put its own at the same path since.
    private var socketFileID: UInt64?
    private var connections: [ObjectIdentifier: Connection] = [:]
    private(set) var socketPath: String?

    var isRunning: Bool { listener != nil }

    private init() {}

    // MARK: - Lifecycle

    func start(socketPath path: String = CommandServer.freeSocketPath()) throws {
        guard listener == nil else { return }
        CommandRegistry.shared.bootstrap()

        // LENGTH GUARD — `sockaddr_un.sun_path` is 104 bytes on Darwin, terminator included. Beyond
        // that, `NWListener` throws NOTHING and never goes `.failed`: it declares itself ready, no
        // socket appears on disk, and the client fails with "file not found". Seen while trying to
        // serve from a session temp folder (~140 characters): the app announced "listening" and was
        // not listening. A silent limit has to become a loud error.
        let byteCount = path.utf8.count
        guard byteCount < 104 else {
            throw CommandError(code: .bad_params,
                               message: "socket path too long (\(byteCount) bytes, "
                                      + "maximum 103): \(path)")
        }

        let fm = FileManager.default
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        Self.sweepDeadSockets()
        guard !Self.isAnswering(path) else {
            throw CommandError(code: .invalid_state,
                               message: "another process already listens on \(path)")
        }
        // Nobody answers: a stale socket from a previous run (crash, kill -9), on which `bind` would fail.
        if fm.fileExists(atPath: path) { try? fm.removeItem(atPath: path) }

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = NWEndpoint.unix(path: path)

        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw CommandError(code: .engine_error,
                               message: "could not open the socket \(path): \(error)")
        }

        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor [weak self] in self?.accept(connection) }
        }
        listener.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                Task { @MainActor [weak self] in
                    guard let self, let bound = self.socketPath else { return }
                    self.socketFileID = Self.fileID(bound)
                }
                return
            }
            guard case .failed(let error) = state else { return }
            let text = String(describing: error)
            Task { @MainActor [weak self] in
                NSLog("[API] listener failed: %@", text)
                self?.stop()
            }
        }

        listener.start(queue: .main)
        self.listener = listener
        self.socketPath = path
        NSLog("[API] command server listening on %@", path)
    }

    func stop() {
        for connection in connections.values { connection.close() }
        connections.removeAll()
        listener?.cancel()
        listener = nil
        // The socket is a file: leaving it behind would make the next client believe a server is
        // listening. Only OURS goes: the path may carry another app's by now.
        if let socketPath, let socketFileID, Self.fileID(socketPath) == socketFileID {
            try? FileManager.default.removeItem(atPath: socketPath)
        }
        socketPath = nil
        socketFileID = nil
    }

    // MARK: - Connections

    private func accept(_ nwConnection: NWConnection) {
        let connection = Connection(nwConnection) { [weak self] finished in
            self?.connections.removeValue(forKey: ObjectIdentifier(finished))
            // Whatever a script showed through this connection goes with it (@see CommandCallContext).
            CommandContext.shared.viewModel?.scriptSessionEnded(finished.id)
        }
        connections[ObjectIdentifier(connection)] = connection
        connection.start()
    }

    /// The client behind it has been stopped: what it had sent and is still waiting is not run, what it sends is not read.
    func dropConnections(_ ids: Set<UUID>) {
        for connection in connections.values where ids.contains(connection.id) { connection.drop() }
    }

    // MARK: - One client connection

    /// A JSON-lines stream. The requests of one client are handled IN SERIES: without that, two
    /// lines arriving in the same packet would leave as two concurrent tasks and the responses
    /// could swap — a script that writes then reads would see the state from before.
    @MainActor
    private final class Connection {

        /// Names this connection for the commands that run on it (@see CommandCallContext).
        let id = UUID()
        private let connection: NWConnection
        private let onClose: @MainActor (Connection) -> Void
        private var buffer = Data()
        private var pending: [Data] = []
        private var isDraining = false
        private var closed = false
        private var dropped = false

        /// A safeguard: a line that never ends (a client that never sends a `\n`) must not let the
        /// buffer grow without limit.
        private static let maxLineBytes = 32 * 1024 * 1024

        init(_ connection: NWConnection, onClose: @escaping @MainActor (Connection) -> Void) {
            self.connection = connection
            self.onClose = onClose
        }

        func start() {
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .cancelled, .failed:
                    Task { @MainActor [weak self] in self?.close() }
                default:
                    break
                }
            }
            connection.start(queue: .main)
            receive()
        }

        private func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) {
                [weak self] data, _, isComplete, error in
                // `NWError` stays inside the callback: we only let a string of it cross, which avoids any
                // `Sendable` question about the framework's type.
                let failed = error != nil
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let data, !data.isEmpty { self.ingest(data) }
                    if isComplete || failed { self.close() } else { self.receive() }
                }
            }
        }

        private func ingest(_ data: Data) {
            buffer.append(data)
            guard buffer.count <= Self.maxLineBytes else {
                NSLog("[API] oversized line, connection closed")
                close()
                return
            }
            // Splits on newlines; the remainder (an incomplete line) stays in the buffer.
            while let index = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                let line = buffer[buffer.startIndex..<index]
                buffer = buffer[buffer.index(after: index)...]
                let trimmed = Data(line).trimmingTrailingCarriageReturn()
                if !trimmed.isEmpty { pending.append(trimmed) }
            }
            // `buffer` has become a slice: we compact it again, otherwise the start indices drift
            // and `firstIndex(of:)` would work on storage that is never released.
            buffer = Data(buffer)
            drain()
        }

        private func drain() {
            guard !isDraining, !closed else { return }
            guard !pending.isEmpty else { return }
            isDraining = true
            let line = pending.removeFirst()
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.process(line)
                self.isDraining = false
                self.drain()
            }
        }

        private func process(_ line: Data) async {
            guard !dropped else { return }
            let response: JSONValue
            do {
                let request = try JSONValue.decode(line: line)
                let callerID = self.id
                response = await CommandCallContext.$connectionID.withValue(callerID) {
                    await CommandRegistry.shared.handle(request: request)
                }
            } catch {
                // Unreadable JSON: no `id` to send back, but the response stays structured.
                response = .object(["id": .null, "ok": .bool(false),
                                    "error": CommandError(code: .bad_params,
                                                          message: "invalid JSON: \(error)").jsonObject])
            }
            send(response)
        }

        private func send(_ value: JSONValue) {
            guard !closed else { return }
            guard var data = try? value.encodedLine() else {
                NSLog("[API] response not serialisable, ignored")
                return
            }
            data.append(UInt8(ascii: "\n"))
            connection.send(content: data, completion: .contentProcessed { _ in })
        }

        func drop() {
            dropped = true
            close()
        }

        func close() {
            guard !closed else { return }
            closed = true
            connection.cancel()
            onClose(self)
        }
    }
}

private extension Data {
    /// Tolerates CRLF line endings (a Windows client, or a clumsy `printf`).
    func trimmingTrailingCarriageReturn() -> Data {
        guard last == UInt8(ascii: "\r") else { return self }
        return dropLast()
    }
}
