import CryptoKit
import Foundation

public struct TorrentFile: Codable, Hashable, Sendable, Identifiable {
    /// Counted from 1, as aria2 does.
    public let index: Int
    public let path: String
    public let length: Int64
    public var completed: Int64
    public var selected: Bool
    public var id: Int { index }

    public init(index: Int, path: String, length: Int64, completed: Int64 = 0, selected: Bool = true) {
        self.index = index
        self.path = path
        self.length = length
        self.completed = completed
        self.selected = selected
    }
}

/// What a .torrent file describes, read without adding it.
public struct TorrentInfo: Equatable, Sendable {
    public let name: String
    public let infoHash: String
    public let files: [TorrentFile]
    public let trackers: [String]
    /// Peers come only from its own trackers.
    public let isPrivate: Bool
    public var totalBytes: Int64 { files.reduce(0) { $0 + $1.length } }

    public init?(data: Data) {
        var parser = Bencode(data)
        guard case .dictionary(let root)? = parser.value(), case .dictionary(let info)? = root["info"], let range = parser.infoRange,
              let name = info["name.utf-8"]?.text ?? info["name"]?.text else { return nil }
        self.name = name.safeFileName
        infoHash = Insecure.SHA1.hash(data: data[range]).map { String(format: "%02x", $0) }.joined()
        if case .integer(1)? = info["private"] { isPrivate = true } else { isPrivate = false }
        var trackers = [root["announce"]?.text].compactMap { $0 }
        if case .list(let tiers)? = root["announce-list"] {
            for case .list(let tier) in tiers { for tracker in tier.compactMap(\.text) where !trackers.contains(tracker) { trackers.append(tracker) } }
        }
        self.trackers = trackers
        if case .list(let list)? = info["files"] {
            files = list.enumerated().compactMap { index, entry in
                guard case .dictionary(let file) = entry, case .integer(let length)? = file["length"], length >= 0,
                      case .list(let parts)? = file["path.utf-8"] ?? file["path"] else { return nil }
                return TorrentFile(index: index + 1, path: parts.compactMap { $0.text?.safeFileName }.joined(separator: "/"), length: length)
            }
            guard files.count == list.count else { return nil }
        } else if case .integer(let length)? = info["length"], length >= 0 {
            files = [TorrentFile(index: 1, path: self.name, length: length)]
        } else {
            return nil
        }
    }
}

public struct Bencode {
    public indirect enum Value {
        case integer(Int64), bytes(Data), list([Value]), dictionary([String: Value])
        public var text: String? { if case .bytes(let data) = self { String(decoding: data, as: UTF8.self) } else { nil } }
    }

    private let data: Data
    private var position: Data.Index
    private(set) var infoRange: Range<Data.Index>?

    /// What follows the values read so far.
    public var rest: Data { Data(data[position...]) }

    public init(_ data: Data) {
        self.data = data
        position = data.startIndex
    }

    public mutating func value(depth: Int = 0) -> Value? {
        guard depth < 32, position < data.endIndex else { return nil }
        switch data[position] {
        case UInt8(ascii: "i"):
            position += 1
            return number(until: "e").map(Value.integer)
        case UInt8(ascii: "l"):
            position += 1
            var list: [Value] = []
            while position < data.endIndex, data[position] != UInt8(ascii: "e") {
                guard let item = value(depth: depth + 1) else { return nil }
                list.append(item)
            }
            guard position < data.endIndex else { return nil }
            position += 1
            return .list(list)
        case UInt8(ascii: "d"):
            position += 1
            var dictionary: [String: Value] = [:]
            while position < data.endIndex, data[position] != UInt8(ascii: "e") {
                guard let key = string() else { return nil }
                let start = position
                guard let item = value(depth: depth + 1) else { return nil }
                let name = String(decoding: key, as: UTF8.self)
                if depth == 0, name == "info" { infoRange = start..<position }
                dictionary[name] = item
            }
            guard position < data.endIndex else { return nil }
            position += 1
            return .dictionary(dictionary)
        default:
            return string().map(Value.bytes)
        }
    }

    private mutating func number(until end: Character) -> Int64? {
        guard let stop = data[position...].prefix(24).firstIndex(of: end.asciiValue!) else { return nil }
        defer { position = stop + 1 }
        return Int64(String(decoding: data[position..<stop], as: UTF8.self))
    }

    private mutating func string() -> Data? {
        guard position < data.endIndex, let length = number(until: ":"), length >= 0, length <= Int64(data.endIndex - position) else { return nil }
        defer { position += Int(length) }
        return data[position..<(position + Int(length))]
    }
}
