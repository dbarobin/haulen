import Foundation
import HaulenCore
import Network

/// The addresses in a tracker's answer.
struct PeerList: Equatable, Sendable {
    var v4: Set<Data> = []
    var v6: Set<Data> = []
    var count: Int { v4.count + v6.count }

    mutating func add(_ other: PeerList) { v4.formUnion(other.v4); v6.formUnion(other.v6) }

    init() {}

    /// 6 bytes for each IPv4 peer or 18 for each IPv6 one. A UDP tracker does not say which, and
    /// means the protocol it was reached over. A VPN can change that on the way: the packet leaves
    /// this Mac over IPv4 and arrives over IPv6. aria2 then reads nonsense, which is why this exists.
    /// - Parameter isCertain: the address was a real IPv4 one, so a single odd entry is a coincidence.
    init(compact data: Data, isCertain: Bool = false) {
        let bytes = [UInt8](data)
        func pieces(_ size: Int) -> [ArraySlice<UInt8>] { stride(from: 0, to: bytes.count - size + 1, by: size).map { bytes[$0..<($0 + size)] } }
        let long = bytes.count % 18 == 0 ? pieces(18) : []
        // Every public IPv6 address is in 2000::/3.
        if !long.isEmpty, long.allSatisfy({ $0.first! & 0xE0 == 0x20 }), !isCertain || long.count > 2 { v6 = Set(long.filter(Self.hasPort).map { Data($0) }) }
        else { v4 = Set(pieces(6).filter { Self.hasPort($0) && Self.isUsable(Array($0)) }.map { Data($0) }) }
    }

    init(compact6 data: Data) {
        let bytes = [UInt8](data)
        v6 = Set(stride(from: 0, to: bytes.count - 17, by: 18).map { bytes[$0..<($0 + 18)] }.filter(Self.hasPort).map { Data($0) })
    }

    private static func hasPort(_ entry: ArraySlice<UInt8>) -> Bool { entry.suffix(2).contains { $0 != 0 } }
    static func isUsable(_ a: [UInt8]) -> Bool { a[0] != 0 && a[0] != 127 && a[0] < 224 && !FakeAddress.contains(a) }
}

/// VPNs that work by name answer DNS with made-up addresses from 198.18.0.0/15.
enum FakeAddress {
    static func contains(_ a: [UInt8]) -> Bool { a.count >= 4 && a[0] == 198 && a[1] & 0xFE == 18 }
    static func contains(_ text: String) -> Bool { contains(text.split(separator: ".").compactMap { UInt8($0) }) }
}

/// Finds IPv4 addresses. Behind a VPN with made-up addresses it asks a public DNS server for the real ones,
/// so that a UDP request keeps to IPv4 all the way.
actor AddressBook {
    private var known: [String: (addresses: [String], until: Date)] = [:]
    private var pending: [String: Task<[String], Never>] = [:]
    /// A VPN answers connections itself, see `PeerWire`.
    private(set) var isBehindVPN = false

    func addresses(of host: String, session: URLSession) async -> [String] {
        if let entry = known[host], entry.until > Date() { return entry.addresses }
        if let task = pending[host] { return await task.value }
        let task = Task {
            let local = await offMain { Self.system(host) }
            guard local.contains(where: FakeAddress.contains) else { return local }
            isBehindVPN = true
            let real = await Self.overHTTPS(host, session)
            return real.isEmpty ? local : real
        }
        pending[host] = task
        let result = await task.value
        pending[host] = nil
        known[host] = (result, Date().addingTimeInterval(result.isEmpty ? 60 : 1800))
        return result
    }

    private static func system(_ host: String) -> [String] {
        var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        guard getaddrinfo(host, nil, &hints, &list) == 0 else { return [] }
        defer { freeaddrinfo(list) }
        return sequence(first: list, next: { $0?.pointee.ai_next }).compactMap { item in
            guard let address = item?.pointee.ai_addr else { return nil }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
            return String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }

    private static func overHTTPS(_ host: String, _ session: URLSession) async -> [String] {
        struct Answer: Decodable { struct Record: Decodable { let type: Int; let data: String }; let Answer: [Record]? }
        var parts = URLComponents(string: "https://1.1.1.1/dns-query")!
        parts.queryItems = [URLQueryItem(name: "name", value: host), URLQueryItem(name: "type", value: "A")]
        var request = URLRequest(url: parts.url!, timeoutInterval: 4)
        request.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        guard let (data, _) = try? await session.data(for: request), let answer = try? JSONDecoder().decode(Answer.self, from: data) else { return [] }
        return (answer.Answer ?? []).filter { $0.type == 1 }.map(\.data)
    }
}

/// What aria2 tells a tracker.
struct Announce: Sendable {
    /// Exactly as aria2 wrote it, since the hash and the identifier are bytes rather than text.
    let query: String
    let infoHash: Data
    let peerID: Data
    let port: UInt16
    let uploaded, downloaded, left: UInt64
    let key: UInt32
    let event: String

    /// Haulen's own question, before aria2 has asked anything.
    init(infoHash: Data, peerID: Data, port: UInt16) {
        func escaped(_ data: Data) -> String { data.map { String(format: "%%%02X", $0) }.joined() }
        self.infoHash = infoHash
        self.peerID = peerID
        self.port = port
        uploaded = 0
        downloaded = 0
        left = 1
        key = .random(in: 0...UInt32.max)
        event = ""
        query = "info_hash=\(escaped(infoHash))&peer_id=\(escaped(peerID))&uploaded=0&downloaded=0&left=1&compact=1&numwant=100&port=\(port)"
    }

    var hash: String { infoHash.map { String(format: "%02x", $0) }.joined() }

    init?(query: String) {
        var fields: [String: Data] = [:]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 { fields[String(parts[0])] = Self.bytes(parts[1]) }
        }
        func text(_ name: String) -> String { String(decoding: fields[name] ?? Data(), as: UTF8.self) }
        guard let hash = fields["info_hash"], hash.count == 20, let peer = fields["peer_id"], peer.count == 20, let port = UInt16(text("port")) else { return nil }
        self.query = query
        infoHash = hash
        peerID = peer
        self.port = port
        uploaded = UInt64(text("uploaded")) ?? 0
        downloaded = UInt64(text("downloaded")) ?? 0
        left = UInt64(text("left")) ?? 0
        key = UInt32(text("key"), radix: 16) ?? UInt32(truncatingIfNeeded: peer.hashValue)
        event = text("event")
    }

    private static func bytes(_ text: Substring) -> Data {
        var result = Data(), rest = Substring(text).utf8[...]
        while let byte = rest.popFirst() {
            if byte == UInt8(ascii: "%"), rest.count >= 2, let value = UInt8(String(decoding: rest.prefix(2), as: UTF8.self), radix: 16) { result.append(value); rest = rest.dropFirst(2) } else { result.append(byte) }
        }
        return result
    }
}

struct TrackerAnswer: Equatable, Sendable {
    var peers = PeerList()
    var interval = 1800
    var seeders = 0
    var leechers = 0
}

/// A tracker on this Mac that asks all the real ones for aria2.
///
/// aria2 asks one tracker at a time and stays with the first that answers, even when it answered
/// with nothing useful. It also mistakes IPv6 peers for IPv4 ones, see `PeerList`. This asks every
/// tracker at once and hands over the peers in a form that aria2 reads correctly.
public actor TrackerRelay {
    private struct Upstream { var answer: TrackerAnswer?; var next = Date.distantPast; var isBusy = false }

    private var listener: NWListener?
    private var address: String?
    private let token = RandomToken.make()
    private let queue = DispatchQueue(label: "haulen.trackers")
    private let book: AddressBook
    private var trackers: [String: [String]] = [:]
    private var upstream: [String: [String: Upstream]] = [:]
    /// When a peer was last asked, and whether it answered.
    private var tested: [String: [Data: (answered: Bool, at: Date)]] = [:]
    private var testing: Set<String> = []
    static let testsAtOnce = 150
    private var session = URLSession(configuration: .ephemeral)
    private var onReport: @Sendable (String, String) -> Void = { _, _ in }

    init(book: AddressBook) { self.book = book }

    /// Returns the address for aria2. `onReport` gets an info hash and a line for the log.
    func start(session: URLSession, onReport: @escaping @Sendable (String, String) -> Void) async throws -> String {
        self.session = session
        self.onReport = onReport
        if let address { return address }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self, queue, token] client in
            client.start(queue: queue)
            Self.readHead(client, Data()) { [weak self] head in
                // GET /<token>/announce?…
                let target = String(decoding: head, as: UTF8.self).split(separator: " ").dropFirst().first ?? ""
                let parts = target.split(separator: "?", maxSplits: 1)
                guard parts.count == 2, parts[0] == "/\(token)/announce", let announce = Announce(query: String(parts[1])) else { return Self.reply(client, "404 Not Found", Data()) }
                Task { [weak self] in Self.reply(client, "200 OK", await self?.answer(announce) ?? Data()) }
            }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready: once.run { continuation.resume(returning: listener?.port?.rawValue ?? 0) }
                case .failed(let error): once.run { continuation.resume(throwing: error) }
                case .cancelled: once.run { continuation.resume(throwing: CancellationError()) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
        self.listener = listener
        address = "http://127.0.0.1:\(port)/\(token)/announce"
        return address!
    }

    func stop() {
        listener?.cancel()
        listener = nil
        address = nil
    }

    func set(_ list: [String], for hash: String) { trackers[hash] = list }

    // MARK: Asking

    private func answer(_ announce: Announce) async -> Data {
        let hash = announce.hash, start = Date()
        // A .torrent address is only understood once aria2 has read the file.
        let isBehindVPN = await book.isBehindVPN
        while trackers[hash] == nil, -start.timeIntervalSinceNow < 5 { try? await Task.sleep(for: .milliseconds(100)) }
        let list = trackers[hash] ?? []
        let isGoodbye = announce.event == "stopped"
        if isGoodbye { tested[hash] = nil }
        ask(announce, list)
        // Enough to start with is better than waiting for the slowest.
        while true {
            let states = upstream[hash]?.values.map { $0 } ?? [], waited = -start.timeIntervalSinceNow
            if !states.contains(where: \.isBusy) || waited > (isGoodbye ? 1.5 : 8) { break }
            if waited > 2, peers(hash).count >= 30 { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if isGoodbye { upstream[hash] = nil; return Self.encode(PeerList(), interval: 1800, seeders: 0, leechers: 0) }

        let states = upstream[hash]?.values.map { $0 } ?? [], found = peers(hash)
        onReport(hash, "trackers: \(states.count { $0.answer != nil }) of \(list.count) answered, \(found.v4.count) IPv4 and \(found.v6.count) IPv6 peers")
        var good = found
        if isBehindVPN {
            _ = await test(announce, wantsMetadata: false)
            let answered = Set((tested[hash] ?? [:]).filter(\.value.answered).keys)
            onReport(hash, "peers: \(answered.count) of \(tested[hash]?.count ?? 0) answered")
            // Silent ones would take up the places of those that are there. A few stay in, as some only talk encrypted.
            good.v4 = found.v4.intersection(answered).union(found.v4.subtracting(answered).prefix(answered.count < 5 ? 20 : 5))
            good.v6 = found.v6.intersection(answered)
        }
        let isIncomplete = states.contains(where: \.isBusy)
        return Self.encode(good, interval: isIncomplete ? 15 : good.count < 30 ? 60 : 300,
                           seeders: states.compactMap(\.answer?.seeders).max() ?? 0, leechers: states.compactMap(\.answer?.leechers).max() ?? 0)
    }

    /// Finds out what a magnet link contains, from any peer that knows. Returns nil if none does right now.
    func metadata(for infoHash: Data, trackers list: [String], port: UInt16, session: URLSession) async -> Data? {
        self.session = session
        let peerID = Data("-HL0100-".utf8) + Data((0..<12).map { _ in UInt8.random(in: 0...255) })
        let announce = Announce(infoHash: infoHash, peerID: peerID, port: port), start = Date()
        trackers[announce.hash] = list
        ask(announce, list)
        // The first tracker to answer is often enough, so peers are asked as they come in.
        repeat {
            if let found = await test(announce, wantsMetadata: true) { return found }
            guard !Task.isCancelled else { return nil }
            try? await Task.sleep(for: .milliseconds(200))
        } while upstream[announce.hash]?.values.contains(where: \.isBusy) == true && -start.timeIntervalSinceNow < 15
        return await test(announce, wantsMetadata: true)
    }

    func tally(_ hash: String) -> (answered: Int, asked: Int) { let all = tested[hash]?.values.map(\.answered) ?? []; return (all.count { $0 }, all.count) }

    /// Asks the peers that have not been asked lately, all at the same time.
    private func test(_ announce: Announce, wantsMetadata: Bool) async -> Data? {
        let hash = announce.hash, now = Date()
        if !wantsMetadata {
            // aria2 and the search for metadata can want this at once.
            var waited = 0
            while testing.contains(hash), waited < 60 { try? await Task.sleep(for: .milliseconds(100)); waited += 1 }
        }
        let all = peers(hash), known = tested[hash] ?? [:]
        let new = all.v4.union(all.v6).filter { peer in known[peer].map { now.timeIntervalSince($0.at) > ($0.answered ? 600 : wantsMetadata ? 45 : 180) } ?? true }.shuffled().prefix(Self.testsAtOnce)
        // Those that answered but could not help may do better the next time.
        let again = wantsMetadata ? known.filter { $0.value.answered && now.timeIntervalSince($0.value.at) > 10 }.map(\.key) : []
        let chosen = Set(new).union(again)
        guard !chosen.isEmpty else { return nil }
        testing.insert(hash)
        defer { testing.remove(hash) }
        return await withTaskGroup(of: (Data, PeerWire.Reply).self) { group in
            for peer in chosen { group.addTask { (peer, await PeerWire.ask(peer, infoHash: announce.infoHash, peerID: announce.peerID, wantsMetadata: wantsMetadata, timeout: wantsMetadata ? 8 : 4)) } }
            for await (peer, reply) in group {
                switch reply {
                case .silent: tested[hash, default: [:]][peer] = (false, Date())
                case .alive: tested[hash, default: [:]][peer] = (true, Date())
                case .metadata(let data):
                    tested[hash, default: [:]][peer] = (true, Date())
                    group.cancelAll()
                    return data
                }
            }
            return nil
        }
    }

    private func ask(_ announce: Announce, _ list: [String]) {
        let hash = announce.hash, isGoodbye = announce.event == "stopped"
        for tracker in list {
            let state = upstream[hash]?[tracker] ?? Upstream()
            // Trackers say how often they want to be asked. Only news is told right away.
            guard !state.isBusy, isGoodbye ? state.answer != nil : (!announce.event.isEmpty || state.next < Date()) else { continue }
            upstream[hash, default: [:]][tracker, default: Upstream()].isBusy = true
            let session = session, book = book
            Task {
                let answer = await Self.ask(tracker, announce, session, book)
                finished(hash, tracker, answer)
            }
        }
    }

    private func peers(_ hash: String) -> PeerList {
        (upstream[hash]?.values.compactMap(\.answer?.peers) ?? []).reduce(into: PeerList()) { $0.add($1) }
    }

    private func finished(_ hash: String, _ tracker: String, _ answer: TrackerAnswer?) {
        guard upstream[hash]?[tracker] != nil else { return }
        upstream[hash]?[tracker]?.isBusy = false
        if let answer { upstream[hash]?[tracker]?.answer = answer }
        upstream[hash]?[tracker]?.next = Date().addingTimeInterval(answer.map { Double(min(max($0.interval, 60), 3600)) } ?? 120)
    }

    static func ask(_ tracker: String, _ announce: Announce, _ session: URLSession, _ book: AddressBook) async -> TrackerAnswer? {
        guard let parts = URLComponents(string: tracker), let host = parts.host, !host.isEmpty else { return nil }
        if parts.scheme?.lowercased() == "udp" {
            guard let port = UInt16(exactly: parts.port ?? 80), let address = await book.addresses(of: host, session: session).first else { return nil }
            return await offMain { overUDP(address, port, announce) }
        }
        var url = parts
        url.percentEncodedQuery = [parts.percentEncodedQuery, announce.query].compactMap { $0 }.joined(separator: "&")
        guard let url = url.url, let (data, _) = try? await session.data(for: URLRequest(url: url, timeoutInterval: 10)) else { return nil }
        return parse(data)
    }

    /// The answer of an HTTP tracker, which names the kinds of peers apart.
    static func parse(_ data: Data) -> TrackerAnswer? {
        var parser = Bencode(data)
        guard case .dictionary(let root)? = parser.value(), root["failure reason"] == nil else { return nil }
        var answer = TrackerAnswer()
        func number(_ name: String) -> Int? { if case .integer(let value)? = root[name] { Int(value) } else { nil } }
        answer.interval = number("interval") ?? 1800
        answer.seeders = number("complete") ?? 0
        answer.leechers = number("incomplete") ?? 0
        if case .bytes(let data)? = root["peers"] { answer.peers.add(PeerList(compact: data, isCertain: true)) }
        if case .bytes(let data)? = root["peers6"] { answer.peers.add(PeerList(compact6: data)) }
        if case .list(let list)? = root["peers"] {
            for case .dictionary(let peer) in list {
                guard let ip = peer["ip"]?.text, case .integer(let port)? = peer["port"], let port = UInt16(exactly: port), port > 0 else { continue }
                let end = Data([UInt8(port >> 8), UInt8(port & 0xFF)])
                if let v4 = IPv4Address(ip) { answer.peers.v4.insert(v4.rawValue + end) } else if let v6 = IPv6Address(ip) { answer.peers.v6.insert(v6.rawValue + end) }
            }
        }
        return answer
    }

    /// BEP 15.
    static func overUDP(_ address: String, _ port: UInt16, _ announce: Announce) -> TrackerAnswer? {
        let descriptor = socket(AF_INET, SOCK_DGRAM, 0)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = port.bigEndian
        guard inet_pton(AF_INET, address, &target.sin_addr) == 1,
              withUnsafePointer(to: &target, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }) == 0 else { return nil }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        func exchange(_ request: Data, action: UInt32, transaction: UInt32) -> Data? {
            // Packets get lost, so each is sent twice at most.
            for _ in 0..<2 {
                guard request.withUnsafeBytes({ send(descriptor, $0.baseAddress, $0.count, 0) }) == request.count else { return nil }
                var buffer = [UInt8](repeating: 0, count: 8192)
                let length = recv(descriptor, &buffer, buffer.count, 0)
                guard length >= 8 else { continue }
                let reply = Data(buffer[0..<length])
                if reply.number(0) == action, reply.number(4) == transaction { return reply }
                if reply.number(0) == 3 { return nil }
            }
            return nil
        }
        let first = UInt32.random(in: 0...UInt32.max), second = UInt32.random(in: 0...UInt32.max)
        var hello = Data()
        hello.append(big: UInt64(0x417_2710_1980)); hello.append(big: UInt32(0)); hello.append(big: first)
        guard let greeting = exchange(hello, action: 0, transaction: first), greeting.count >= 16 else { return nil }
        var request = Data(greeting[8..<16])
        request.append(big: UInt32(1)); request.append(big: second)
        request.append(announce.infoHash); request.append(announce.peerID)
        for value in [announce.downloaded, announce.left, announce.uploaded] { request.append(big: value) }
        request.append(big: UInt32(["completed": 1, "started": 2, "stopped": 3][announce.event] ?? 0))
        request.append(big: UInt32(0)); request.append(big: announce.key); request.append(big: UInt32(100)); request.append(big: announce.port)
        guard let reply = exchange(request, action: 1, transaction: second), reply.count >= 20 else { return nil }
        return TrackerAnswer(peers: PeerList(compact: Data(reply[20...]), isCertain: !FakeAddress.contains(address)),
                             interval: Int(reply.number(8)), seeders: Int(reply.number(16)), leechers: Int(reply.number(12)))
    }

    // MARK: Talking to aria2

    static func encode(_ peers: PeerList, interval: Int, seeders: Int, leechers: Int) -> Data {
        // Bencode wants its keys in order.
        var data = Data("d8:completei\(seeders)e10:incompletei\(leechers)e8:intervali\(interval)e12:min intervali\(min(interval, 60))e5:peers\(peers.v4.count * 6):".utf8)
        peers.v4.forEach { data.append($0) }
        data.append(Data("6:peers6\(peers.v6.count * 18):".utf8))
        peers.v6.forEach { data.append($0) }
        data.append(UInt8(ascii: "e"))
        return data
    }

    private static func readHead(_ connection: NWConnection, _ data: Data, _ done: @escaping @Sendable (Data) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { chunk, _, finished, error in
            let data = data + (chunk ?? Data())
            if data.range(of: Data("\r\n\r\n".utf8)) != nil { return done(data) }
            guard !finished, error == nil, data.count < 16384 else { return connection.cancel() }
            readHead(connection, data, done)
        }
    }

    private static func reply(_ client: NWConnection, _ status: String, _ body: Data) {
        client.send(content: Data("HTTP/1.1 \(status)\r\nContent-Type: text/plain\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body, completion: .contentProcessed { _ in client.cancel() })
    }
}

private extension Data {
    mutating func append<T: FixedWidthInteger>(big value: T) { Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) } }
    /// Four bytes at an offset, big end first.
    func number(_ offset: Int) -> UInt32 { self[(startIndex + offset)..<(startIndex + offset + 4)].reduce(0) { $0 << 8 | UInt32($1) } }
}
