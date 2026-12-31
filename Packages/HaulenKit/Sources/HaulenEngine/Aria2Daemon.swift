import Darwin
import Foundation
import HaulenCore

/// Starts, watches and stops Haulen's own aria2c.
public actor Aria2Daemon {
    public enum Failure: Error { case didNotStart(String) }

    /// Identifies the process we started. A process ID alone can belong to something else later.
    struct Marker: Codable, Equatable { let pid: Int32; let startedAt: Double; let session: String }

    private let support: SupportFolder
    private var process: RunningProcess?
    /// Runs, but has not answered yet.
    private var starting: RunningProcess?
    private var isCancelled = false
    private var generation = 0
    public private(set) var client: Aria2Client?
    public var isRunning: Bool { process?.isRunning == true }

    public init(support: SupportFolder) { self.support = support }

    /// `onExit` is called when aria2c ends without having been asked to.
    public func start(path: String, settings: Settings, proxy: [String: String], torrentPort: Int, onExit: @escaping @Sendable () -> Void) async throws -> Aria2Client {
        if let client, isRunning { return client }
        isCancelled = false
        try support.create()
        await removeOrphan()
        try scrubSession()

        var lastError = ""
        // Another program can take the port between choosing it and aria2c opening it.
        for _ in 0..<3 where !isCancelled {
            guard let port = LocalPort.free() else { continue }
            let secret = RandomToken.make()
            let options = Aria2Options.global(settings, proxy: proxy)
                .merging(Aria2Options.launch(settings, support: support, port: port, secret: secret, torrentPort: torrentPort, parent: getpid())) { $1 }
            let errors = LineBuffer()
            generation += 1
            let current = generation
            let process = RunningProcess(path: path, arguments: Self.arguments, environment: Subprocess.environment(),
                                         input: try Self.unlinkedFile(Aria2Options.file(options)), onOutput: { errors.append($0) }, onError: { errors.append($0) })
            try process.start()
            starting = process
            defer { starting = nil }
            let client = Aria2Client(port: port, secret: secret)
            for _ in 0..<100 where process.isRunning {
                if (try? await client.call("getSessionInfo", as: [String: String].self)) != nil {
                    self.process = process
                    self.client = client
                    writeMarker(process.processIdentifier)
                    Task { [weak self] in
                        _ = await process.waitUntilExit()
                        if await self?.ended(current) == true { onExit() }
                    }
                    return client
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            process.stop()
            lastError = errors.text
        }
        throw Failure.didNotStart(Redactor()(lastError))
    }

    /// The configuration comes through standard input, so neither the RPC secret nor a proxy
    /// password shows up in the process list or on disk.
    static let arguments = ["--conf-path=/dev/fd/0"]

    /// aria2c insists on a regular file. This one has no name by the time anything is written to it.
    static func unlinkedFile(_ data: Data) throws -> FileHandle {
        var path = Array(FileManager.default.temporaryDirectory.appending(path: "haulen.XXXXXX").path(percentEncoded: false).utf8CString)
        let descriptor = mkstemp(&path)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        unlink(path)
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.seek(toOffset: 0)
        return handle
    }

    private func ended(_ generation: Int) -> Bool {
        guard generation == self.generation, process != nil else { return false }
        process = nil
        client = nil
        try? FileManager.default.removeItem(at: support.marker)
        return true
    }

    /// aria2 writes site passwords into its session. While such a download is loaded nothing is
    /// saved; Haulen's own database brings those back.
    public func saveSession(hasPasswords: Bool) async {
        guard !hasPasswords, let client else { return }
        _ = try? await client.call("saveSession")
    }

    /// Asks aria2c to save and quit, then terminates it if it does not.
    public func stop(forgetting passwordProtected: [String]) async {
        // Haulen can be asked to quit before aria2c has answered for the first time.
        isCancelled = true
        if let starting {
            starting.stop()
            if await !wait(for: starting, seconds: 1) { kill(starting.processIdentifier, SIGKILL) }
        }
        guard let process, let client else { return }
        self.process = nil
        self.client = nil
        for gid in passwordProtected { await client.forget(gid) }
        _ = try? await client.call("shutdown")
        if await !wait(for: process, seconds: 6) {
            _ = try? await client.call("forceShutdown")
            if await !wait(for: process, seconds: 2) { kill(process.processIdentifier, SIGTERM) }
        }
        try? scrubSession()
        try? FileManager.default.removeItem(at: support.marker)
    }

    private func wait(for process: RunningProcess, seconds: Double) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while process.isRunning, Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        return !process.isRunning
    }

    // MARK: Session

    private func scrubSession() throws {
        let path = support.session.path(percentEncoded: false)
        guard let text = try? String(contentsOf: support.session, encoding: .utf8) else {
            FileManager.default.createFile(atPath: path, contents: Data(), attributes: [.posixPermissions: 0o600])
            return
        }
        let clean = Self.withoutPasswords(text)
        if clean != text { try Data(clean.utf8).write(to: support.session, options: .atomic) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }

    /// Drops whole entries that carry a password: without it they could not continue anyway.
    static func withoutPasswords(_ session: String) -> String {
        var entries: [[Substring]] = []
        for line in session.split(separator: "\n") {
            if line.first?.isWhitespace == true, !entries.isEmpty { entries[entries.count - 1].append(line) } else { entries.append([line]) }
        }
        let kept = entries.filter { entry in
            !entry.contains { $0.trimmingCharacters(in: .whitespaces).wholeMatch(of: /(?i)([a-z-]*passwd|header)=.*/) != nil }
        }
        return kept.map { $0.joined(separator: "\n") + "\n" }.joined()
    }

    // MARK: Orphans

    private func writeMarker(_ pid: Int32) {
        guard let started = ProcessTable.startTime(pid) else { return }
        let marker = Marker(pid: pid, startedAt: started, session: support.session.path(percentEncoded: false))
        try? JSONEncoder().encode(marker).write(to: support.marker, options: .atomic)
    }

    /// Ends an aria2c left over from a crash, and only that one: the process ID, the start time and
    /// the program all have to match what was written down.
    private func removeOrphan() async {
        guard let data = try? Data(contentsOf: support.marker), let marker = try? JSONDecoder().decode(Marker.self, from: data) else { return }
        try? FileManager.default.removeItem(at: support.marker)
        guard Self.isOurs(marker) else { return }
        kill(marker.pid, SIGTERM)
        for _ in 0..<60 where Self.isOurs(marker) { try? await Task.sleep(for: .milliseconds(100)) }
        if Self.isOurs(marker) { kill(marker.pid, SIGKILL) }
    }

    static func isOurs(_ marker: Marker) -> Bool {
        guard let started = ProcessTable.startTime(marker.pid), abs(started - marker.startedAt) < 0.001 else { return false }
        return ProcessTable.path(marker.pid)?.hasSuffix("/aria2c") == true
    }
}

enum ProcessTable {
    static func startTime(_ pid: Int32) -> Double? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
    }

    static func path(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
    }
}

public enum LocalPort {
    private static func address(_ port: UInt16, _ host: in_addr_t) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = host.bigEndian
        return address
    }

    private static func withSocket<T>(_ work: (Int32) -> T?) -> T? {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        return work(descriptor)
    }

    private static func bind(_ descriptor: Int32, _ port: UInt16, _ host: in_addr_t) -> Bool {
        var address = address(port, host)
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
    }

    /// A port on 127.0.0.1 that nothing uses.
    public static func free() -> Int? {
        withSocket { descriptor in
            guard bind(descriptor, 0, INADDR_LOOPBACK) else { return nil }
            var address = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let status = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) } }
            return status == 0 ? Int(UInt16(bigEndian: address.sin_port)) : nil
        }
    }

    /// Whether aria2 could listen on the port on every interface.
    public static func isFree(_ port: Int) -> Bool {
        guard let port = UInt16(exactly: port) else { return false }
        return withSocket { descriptor in
            var on: Int32 = 1
            setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
            return bind(descriptor, port, INADDR_ANY) && listen(descriptor, 1) == 0
        } ?? false
    }

    public static func random() -> Int {
        for _ in 0..<50 { let port = Int.random(in: 10000...60000); if isFree(port) { return port } }
        return 14082
    }
}
