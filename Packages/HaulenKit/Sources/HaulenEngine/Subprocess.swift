import Foundation
import HaulenCore

public struct ProcessResult: Sendable {
    public let status: Int32
    public let output: String
    public let error: String
}

/// Runs programs with an argument array. Nothing in Haulen goes through a shell.
public enum Subprocess {
    /// What child processes see. Proxy variables of the launching shell are left out, because
    /// aria2 and yt-dlp would obey them, and an app gets no Homebrew in its PATH.
    public static func environment(adding extra: [String: String] = [:]) -> [String: String] {
        var result = ProcessInfo.processInfo.environment.filter { key, _ in
            let name = key.lowercased()
            return !name.hasSuffix("_proxy") && !name.hasPrefix("dyld_") && !name.hasPrefix("python")
        }
        let path = (result["PATH"] ?? "").split(separator: ":").map(String.init)
        result["PATH"] = (path + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"])
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ":")
        result["PYTHONIOENCODING"] = "utf-8"
        return result.merging(extra) { $1 }
    }

    public static func run(_ path: String, _ arguments: [String], environment: [String: String]? = nil, timeout: TimeInterval = 60) async throws -> ProcessResult {
        let output = LineBuffer(), error = LineBuffer()
        let process = RunningProcess(path: path, arguments: arguments, environment: environment ?? Self.environment(),
                                     onOutput: { output.append($0) }, onError: { error.append($0) })
        return try await withTaskCancellationHandler {
            try process.start()
            let watchdog = Task { try await Task.sleep(for: .seconds(timeout)); process.stop() }
            let status = await process.waitUntilExit()
            watchdog.cancel()
            try Task.checkCancellation()
            return ProcessResult(status: status, output: output.text, error: error.text)
        } onCancel: { process.stop() }
    }
}

final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.withLock { lines.append(line) } }
    var text: String { lock.withLock { lines.joined(separator: "\n") } }
}

/// A child process that reports its output line by line.
public final class RunningProcess: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Int32, Never>] = []
    private var status: Int32?
    private let done = DispatchGroup()
    private let onOutput: @Sendable (String) -> Void
    private let onError: @Sendable (String) -> Void
    private let output = Pipe(), error = Pipe()

    public var processIdentifier: Int32 { process.processIdentifier }
    public var isRunning: Bool { process.isRunning }

    public init(path: String, arguments: [String], environment: [String: String], input: FileHandle = .nullDevice,
                onOutput: @escaping @Sendable (String) -> Void, onError: @escaping @Sendable (String) -> Void) {
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = error
        self.onOutput = onOutput
        self.onError = onError
    }

    public func start() throws {
        done.enter()
        process.terminationHandler = { [done] _ in done.leave() }
        do { try process.run() } catch { process.terminationHandler = nil; done.leave(); throw error }
        read(output, onOutput)
        read(error, onError)
        // Reports the exit only after all output has been read.
        done.notify(queue: .global()) { [self] in
            let (code, waiting) = lock.withLock { () -> (Int32, [CheckedContinuation<Int32, Never>]) in
                self.status = process.terminationStatus
                defer { waiters = [] }
                return (process.terminationStatus, waiters)
            }
            for waiter in waiting { waiter.resume(returning: code) }
        }
    }

    private func read(_ pipe: Pipe, _ deliver: @escaping @Sendable (String) -> Void) {
        DispatchQueue.global(qos: .utility).async(group: done) {
            var rest = Data()
            while case let chunk = pipe.fileHandleForReading.availableData, !chunk.isEmpty {
                rest.append(chunk)
                while let end = rest.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                    let line = String(decoding: rest[rest.startIndex..<end], as: UTF8.self)
                    rest = Data(rest[rest.index(after: end)...])
                    if !line.isEmpty { deliver(line) }
                }
            }
            if !rest.isEmpty { deliver(String(decoding: rest, as: UTF8.self)) }
        }
    }

    public func waitUntilExit() async -> Int32 {
        await withCheckedContinuation { continuation in
            let status = lock.withLock { () -> Int32? in
                if self.status == nil { waiters.append(continuation) }
                return self.status
            }
            if let status { continuation.resume(returning: status) }
        }
    }

    /// Interrupts, as ⌃C does, and terminates if that is ignored.
    public func stop() {
        guard process.isRunning else { return }
        process.interrupt()
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) { [process] in if process.isRunning { process.terminate() } }
    }
}

/// Runs blocking work on a dispatch queue, away from both the main thread and Swift's own pool.
func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
    }
}
