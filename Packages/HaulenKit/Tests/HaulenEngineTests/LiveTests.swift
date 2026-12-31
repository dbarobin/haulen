import Foundation
import HaulenCore
import Network
import Testing
@testable import HaulenEngine

enum Tools {
    private static func find(_ name: String) -> String? { ["/opt/homebrew/bin/", "/usr/local/bin/"].map { $0 + name }.first(where: FileManager.default.isExecutableFile) }
    static let aria2 = find("aria2c"), ytDlp = find("yt-dlp")
}

/// Serves one file from memory, with ranges, and optionally behind a password.
private final class FileServer: @unchecked Sendable {
    let listener: NWListener
    let data: Data
    let authorization: String?
    var port: Int { Int(listener.port?.rawValue ?? 0) }

    init(_ data: Data, authorization: String? = nil) async throws {
        self.data = data
        self.authorization = authorization
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in $0.start(queue: .global()); self?.serve($0) }
        listener.start(queue: .global())
        while listener.port?.rawValue ?? 0 == 0 { try await Task.sleep(for: .milliseconds(10)) }
    }

    private func serve(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] request, _, _, _ in
            guard let request else { return connection.cancel() }
            let text = String(decoding: request, as: UTF8.self)
            if let authorization, !text.contains("Authorization: \(authorization)") {
                return connection.send(content: Data("HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"x\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
            var range = 0..<data.count, status = "200 OK", extra = ""
            if let match = text.firstMatch(of: /Range: bytes=(\d+)-(\d*)/), let start = Int(match.1) {
                range = start..<(Int(match.2).map { $0 + 1 } ?? data.count)
                status = "206 Partial Content"
                extra = "Content-Range: bytes \(range.lowerBound)-\(range.upperBound - 1)/\(data.count)\r\n"
            }
            let head = "HTTP/1.1 \(status)\r\nContent-Length: \(range.count)\r\nAccept-Ranges: bytes\r\n\(extra)Connection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + (text.hasPrefix("HEAD") ? Data() : data[range]), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

/// `HAULEN_LIVE_TESTS=1` runs these with the real aria2c, in a temporary folder.
/// `scripts/test.sh --live` runs them side by side.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HAULEN_LIVE_TESTS"] != nil && Tools.aria2 != nil), .serialized)
@MainActor struct LiveTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "haulen-live-\(UUID().uuidString)")
    let suite = "haulen.live.\(UUID().uuidString)"
    var support: SupportFolder { SupportFolder(url: folder.appending(path: "support")) }
    var downloads: String { folder.appending(path: "downloads").path(percentEncoded: false) }

    private func center(_ edit: (inout Settings) -> Void = { _ in }, secrets: MemorySecrets = MemorySecrets()) throws -> TransferCenter {
        let store = SettingsStore(defaults: UserDefaults(suiteName: suite)!)
        store.value.general.folder = downloads
        store.value.general.whenFinished = .nothing
        store.value.torrents.usesNATPMP = false
        store.value.torrents.usesUPnP = false
        store.value.torrents.port = LocalPort.random()
        store.value.torrents.usesDHT = false
        edit(&store.value)
        return TransferCenter(settings: store, secrets: secrets, support: support, database: try TaskDatabase(url: support.database))
    }

    private func wait(_ seconds: Double = 20, _ what: String = "", until condition: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !condition(), Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        #expect(condition(), "timed out: \(what)")
    }

    private func clean() {
        try? FileManager.default.removeItem(at: folder)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    private func transfer(_ port: Int, _ name: String) -> NewTransfer { NewTransfer(link: RecognizedLink(kind: .file, address: "http://127.0.0.1:\(port)/\(name)")) }

    @Test func downloadPauseResumeAndRestart() async throws {
        defer { clean() }
        let data = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let server = try await FileServer(data)
        // Slow enough to catch in the middle.
        var center = try center { $0.smartSpeed.mode = .preset; $0.smartSpeed.limits = SpeedLimits(download: 400_000, upload: 0); $0.engines.minSplitSize = 1 }
        await center.start()
        #expect(center.engineState == .running)
        let id = center.add(transfer(server.port, "photo.png"))
        await wait(20, "progress") { (center[id]?.completedBytes ?? 0) > 300_000 }
        #expect(center[id]?.tags == [DownloadTag.defaults[4].id])
        center.pause(id)
        await wait(20, "pause") { center[id]?.status == .paused && center.downloadSpeed == 0 }
        try await Task.sleep(for: .seconds(1.5))
        let stopped = try #require(center[id]?.completedBytes)
        #expect(stopped < 3_000_000)

        // Quit, and start again as the next launch would.
        await center.stop()
        #expect(!FileManager.default.fileExists(atPath: support.marker.path))
        center = try self.center { $0.smartSpeed.mode = .preset; $0.smartSpeed.limits = SpeedLimits(download: 400_000, upload: 0); $0.engines.minSplitSize = 1 }
        await center.start()
        #expect(center[id]?.status == .paused)
        center.resume(id)
        await wait(20, "resume") { center[id]?.status == .downloading && (center[id]?.completedBytes ?? 0) > stopped }
        center.settings.value.smartSpeed.mode = .unlimited
        await wait(20, "completion") { center[id]?.status == .completed }
        let path = try #require(center[id]?.primaryFile)
        #expect(try Data(contentsOf: URL(filePath: path)) == data)
        await center.stop()
    }

    @Test func queueAndSchedule() async throws {
        defer { clean() }
        let server = try await FileServer(Data(count: 4_000_000))
        let center = try center { $0.general.maxDownloads = 2; $0.smartSpeed.mode = .preset; $0.smartSpeed.limits = SpeedLimits(download: 200_000, upload: 0) }
        await center.start()
        let ids = (0..<4).map { center.add(transfer(server.port, "\($0).bin")) }
        await wait(5, "two run") { ids.map { center[$0]?.status } == [.downloading, .downloading, .waiting, .waiting] }
        var off = center.settings.value.scheduler
        off.isEnabled = true
        off.grid = WeekGrid(.off)
        center.settings.value.scheduler = off
        await wait(5, "all wait") { ids.allSatisfy { center[$0]?.status == .waiting } }
        center.resume(ids[3])
        await wait(5, "one by request") { center[ids[3]]?.status == .downloading && center[ids[0]]?.status == .waiting }
        center.settings.value.scheduler.isEnabled = false
        await wait(5, "back to two") { center.tasks.filter { $0.status == .downloading }.count == 2 }
        center.remove(ids, trashingFiles: false)
        #expect(center.tasks.isEmpty)
        await center.stop()
    }

    @Test func passwordsStayOffTheDisk() async throws {
        defer { clean() }
        let server = try await FileServer(Data(count: 2_000_000), authorization: "Basic " + Data("me:hunter22".utf8).base64EncodedString())
        let secrets = MemorySecrets()
        let center = try center({ $0.smartSpeed.mode = .preset; $0.smartSpeed.limits = SpeedLimits(download: 200_000, upload: 0) }, secrets: secrets)
        await center.start()
        let denied = center.add(transfer(server.port, "denied.bin"))
        await wait(20, "401") { center[denied]?.issue?.code == .passwordNeeded }
        var new = transfer(server.port, "x")
        new.link = RecognizedLink(kind: .file, address: "http://me:hunter22@127.0.0.1:\(server.port)/allowed.bin")
        let id = center.add(new)
        await wait(20, "progress with login") { (center[id]?.completedBytes ?? 0) > 0 }
        #expect(center[id]?.source.contains("hunter22") == false)
        await center.stop()
        for file in FileManager.default.enumerator(at: support.url, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [] {
            if let data = try? Data(contentsOf: file) { #expect(data.range(of: Data("hunter22".utf8)) == nil, "\(file.lastPathComponent)") }
        }
    }

    @Test func theSecretIsNotInTheProcessListAndCrashesAreCleanedUp() async throws {
        defer { clean() }
        let daemon = Aria2Daemon(support: support)
        let client = try await daemon.start(path: Tools.aria2!, settings: Settings(), proxy: [:], torrentPort: LocalPort.random()) {}
        #expect(try await client.call("getVersion", as: Version.self).version.isEmpty == false)
        let marker = try JSONDecoder().decode(Aria2Daemon.Marker.self, from: Data(contentsOf: support.marker))
        let list = try await Subprocess.run("/bin/ps", ["-o", "args=", "-p", "\(marker.pid)"]).output
        #expect(list.contains("--conf-path=/dev/fd/0") && !list.contains("secret"))
        await #expect(throws: (any Error).self) { try await Aria2Client(port: 1, secret: "x").call("getVersion") }

        // A second instance finds the first one's marker, as after a crash.
        let next = Aria2Daemon(support: support)
        _ = try await next.start(path: Tools.aria2!, settings: Settings(), proxy: [:], torrentPort: LocalPort.random()) {}
        #expect(ProcessTable.startTime(marker.pid) != marker.startedAt)
        await next.stop(forgetting: [])
        #expect(await !next.isRunning)
    }

    private struct Version: Decodable, Sendable { let version: String }

    /// A tiny SOCKS5 server stands behind the bridge.
    @Test func aria2ReachesASOCKSProxyThroughTheBridge() async throws {
        defer { clean() }
        let data = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0) })
        let server = try await FileServer(data), socks = try await SOCKSServer(target: server.port)
        let center = try center { $0.proxy.socks = ProxyServer(isEnabled: true, host: "127.0.0.1", port: socks.port); $0.proxy.exceptions = "" }
        await center.start()
        // This name only exists behind the proxy.
        let id = center.add(NewTransfer(link: RecognizedLink(kind: .file, address: "http://behind.invalid/file.bin")))
        await wait(20, "through SOCKS") { center[id]?.status == .completed || center[id]?.status == .failed }
        #expect(center[id]?.status == .completed, "\(String(describing: center[id]?.issue))")
        #expect(socks.names == ["behind.invalid"])
        await center.stop()
    }

    /// These two need the internet.
    private nonisolated static let isOnline = ProcessInfo.processInfo.environment["HAULEN_NETWORK_TESTS"] != nil

    @Test(.enabled(if: isOnline && Tools.ytDlp != nil)) func videoWithSeparateSound() async throws {
        defer { clean() }
        let center = try center()
        await center.start()
        let address = "https://www.youtube.com/watch?v=jNQXAC9IVRw"
        let info = try await #require(center.ytDlp).probe(address)
        #expect(info.duration == 19 && !info.qualities.isEmpty)
        var new = NewTransfer(link: RecognizedLink(kind: .media, address: address))
        var request = MediaRequest()
        request.height = 240
        new.media = request
        new.name = "100% zoo"
        let id = center.add(new)
        await wait(50, "video") { [.completed, .failed].contains(center[id]?.status) }
        #expect(center[id]?.status == .completed, "\(center.logs[id]?.filter { !$0.contains("added: magnet") } ?? [])")
        #expect(center[id]?.name == "100% zoo [jNQXAC9IVRw].mp4" && center[id]?.fileKind == .movie)
        #expect(FileManager.default.fileExists(atPath: center[id]?.primaryFile ?? ""))
        await center.stop()
    }

    @Test(.enabled(if: isOnline)) func torrentAddressAsksForFiles() async throws {
        defer { clean() }
        let center = try center()
        await center.start()
        // A public-domain NASA picture.
        let results = try await WebSearch(session: center.webSession()).search("nasa apollo 11 image", source: SearchSource.defaults[2], apiKey: nil)
        #expect(!results.isEmpty)
        let smallest = try #require(results.filter { ($0.size ?? 0) > 1000 }.min { $0.size! < $1.size! })
        let id = center.add(NewTransfer(link: RecognizedLink(kind: .file, address: smallest.address)))
        await wait(30, "metadata") { center[id]?.awaitsFileChoice == true || center[id]?.status == .failed }
        let task = try #require(center[id])
        #expect(task.awaitsFileChoice && task.files.count > 1 && task.torrentCopy != nil, "\(String(describing: task.issue))")
        let first = try #require(task.files.min { $0.length < $1.length })
        center.choose(files: task.files.map { var file = $0; file.selected = $0.index == first.index; return file }, for: id)
        await wait(10, "running") { center[id]?.status.isRunning == true || center[id]?.status.hasFinished == true }
        #expect(center[id]?.files.filter(\.selected).map(\.index) == [first.index])
        await center.stop()
    }

    /// Needs the trackers and peers that answer, neither of which aria2 alone finds behind some VPNs.
    /// Creative Commons films of the Blender Foundation.
    @Test(.enabled(if: isOnline)) func magnetSintel() async throws { try await magnetDownloads("Sintel", "08ada5a7a6183aae1e09d831df6748d566095a10") }
    @Test(.enabled(if: isOnline)) func magnetTears() async throws { try await magnetDownloads("Tears of Steel", "209c8226b299b308beaf2b9cd3fb49212dbd13ec") }
    @Test(.enabled(if: isOnline)) func magnetBunny() async throws { try await magnetDownloads("Big Buck Bunny", "dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c") }

    private func magnetDownloads(_ name: String, _ hash: String) async throws {
        defer { clean() }
        let center = try center { $0.torrents.afterAdding = .start }
        await center.start()
        let trackers = ["udp://tracker.opentrackr.org:1337/announce", "udp://open.stealth.si:80/announce", "udp://open.demonii.com:1337/announce", "udp://tracker.torrent.eu.org:451/announce"]
        let start = Date()
        let id = center.add(NewTransfer(link: RecognizedLink(kind: .magnet, address: "magnet:?xt=urn:btih:\(hash)&dn=\(name.replacingOccurrences(of: " ", with: "+"))" + trackers.map { "&tr=" + $0 }.joined())))
        await wait(30, "metadata") { center[id]?.torrentCopy != nil }
        let listed = -start.timeIntervalSinceNow
        await wait(30, "data") { (center[id]?.completedBytes ?? 0) > 0 }
        let first = -start.timeIntervalSinceNow
        try? await Task.sleep(for: .seconds(10))
        print("LOG \(name): list \(String(format: "%.1f", listed)) s, data \(String(format: "%.1f", first)) s,", center[id].map { "\($0.completedBytes / 1000) KB, \($0.downloadSpeed / 1000) KB/s, \($0.connections) peers" } ?? "", center.logs[id]?.filter { !$0.contains("added: magnet") } ?? [])
        await center.stop()
    }
}

private final class SOCKSServer: @unchecked Sendable {
    let listener: NWListener
    private let target: Int
    private let lock = NSLock()
    private var seen: Set<String> = []
    var names: Set<String> { lock.withLock { seen } }
    var port: Int { Int(listener.port?.rawValue ?? 0) }

    init(target: Int) async throws {
        self.target = target
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in $0.start(queue: .global()); self?.greet($0) }
        listener.start(queue: .global())
        while listener.port?.rawValue ?? 0 == 0 { try await Task.sleep(for: .milliseconds(10)) }
    }

    private func greet(_ client: NWConnection) {
        client.receive(minimumIncompleteLength: 3, maximumLength: 257) { [self] _, _, _, _ in
            client.send(content: Data([5, 0]), completion: .idempotent)
            client.receive(minimumIncompleteLength: 7, maximumLength: 300) { [self] request, _, _, _ in
                guard let request, request.count > 5, request[request.startIndex + 3] == 3 else { return client.cancel() }
                let length = Int(request[request.startIndex + 4])
                lock.withLock { _ = seen.insert(String(decoding: request.dropFirst(5).prefix(length), as: UTF8.self)) }
                let server = NWConnection(host: "127.0.0.1", port: .init(rawValue: UInt16(target))!, using: .tcp)
                server.start(queue: .global())
                client.send(content: Data([5, 0, 0, 1, 0, 0, 0, 0, 0, 0]), completion: .idempotent)
                Self.pump(client, server)
                Self.pump(server, client)
            }
        }
    }

    private static func pump(_ a: NWConnection, _ b: NWConnection) {
        a.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, finished, error in
            if let data { b.send(content: data, completion: .idempotent) }
            if finished || error != nil { b.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent) } else { pump(a, b) }
        }
    }
}
