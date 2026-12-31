import Foundation

public struct RecognizedLink: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        /// A file that aria2 can fetch.
        case file
        /// A page on a known media site, or a stream.
        case media
        /// A web address that could be either; the server has to be asked.
        case page
        case magnet
        /// A .torrent file on this Mac. `address` is its path.
        case torrentFile
    }

    public let kind: Kind
    public let address: String
    public var id: String { address }

    public init(kind: Kind, address: String) {
        self.kind = kind
        self.address = address
    }

    public var suggestedName: String {
        switch kind {
        case .magnet: return Magnet(address)?.name ?? address
        case .torrentFile: return (address as NSString).lastPathComponent
        case .file, .media, .page:
            guard let url = URL(string: address) else { return address }
            let last = url.lastPathComponent.safeFileName
            return url.lastPathComponent == "/" || last.isEmpty ? (url.host() ?? address) : last
        }
    }
}

public enum RecognizedInput: Equatable, Sendable {
    case empty
    case links([RecognizedLink])
    case search(String)
}

public struct Magnet: Sendable, Equatable {
    public let infoHash: String
    public let name: String?
    public let trackers: [String]

    /// Nil unless there is a BitTorrent v1 hash, the only kind aria2 supports.
    public init?(_ text: String) {
        guard text.lowercased().hasPrefix("magnet:?"), let items = URLComponents(string: text)?.queryItems else { return nil }
        let hash = items.lazy.filter { $0.name == "xt" || $0.name.hasPrefix("xt.") }
            .compactMap { item -> String? in
                guard let value = item.value, value.lowercased().hasPrefix("urn:btih:") else { return nil }
                return Self.normalizedHash(String(value.dropFirst(9)))
            }.first
        guard let hash else { return nil }
        infoHash = hash
        name = items.first { $0.name == "dn" }?.value.map { $0.replacingOccurrences(of: "+", with: " ") }.flatMap { $0.isEmpty ? nil : $0 }
        trackers = items.filter { $0.name == "tr" }.compactMap(\.value)
    }

    /// 40 hexadecimal digits, or 32 of base 32, as lowercase hexadecimal.
    public static func normalizedHash(_ text: String) -> String? {
        if text.count == 40, text.allSatisfy(\.isHexDigit), text.allSatisfy(\.isASCII) { return text.lowercased() }
        guard text.count == 32 else { return nil }
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var bytes: [UInt8] = [], buffer: UInt32 = 0, bits = 0
        for character in text.uppercased() {
            guard let value = alphabet.firstIndex(of: character) else { return nil }
            buffer = (buffer << 5 | UInt32(value)) & 0xFFFFF
            bits += 5
            if bits >= 8 { bits -= 8; bytes.append(UInt8(buffer >> UInt32(bits) & 0xFF)) }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// Decides what the text in the omnibox is.
public enum InputRecognizer {
    private static let transferSchemes: Set<String> = ["http", "https", "ftp", "sftp"]
    private static let mediaHosts: Set<String> = [
        "youtube.com", "youtu.be", "vimeo.com", "bilibili.com", "b23.tv", "tiktok.com", "douyin.com", "dailymotion.com", "twitch.tv",
        "soundcloud.com", "bandcamp.com", "mixcloud.com", "ted.com", "acfun.cn", "ixigua.com", "nicovideo.jp", "rumble.com", "odysee.com",
        "music.youtube.com", "facebook.com", "instagram.com", "twitter.com", "x.com", "reddit.com", "v.qq.com", "youku.com", "iqiyi.com",
        "weibo.com", "xiaohongshu.com", "streamable.com", "loom.com",
    ]
    private static let streamExtensions: Set<String> = ["m3u8", "mpd"]
    private static let pageExtensions: Set<String> = ["", "html", "htm", "php", "asp", "aspx", "jsp", "do", "shtml"]

    public static func recognize(_ text: String) -> RecognizedInput {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        // A path can contain spaces, so it is tried before splitting.
        let lines = trimmed.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var found: [RecognizedLink] = [], seen = Set<String>()
        for line in lines {
            let links = link(line).map { [$0] } ?? embedded(in: line)
            for link in links where seen.insert(link.address).inserted { found.append(link) }
        }
        if !found.isEmpty { return .links(found) }
        return .search(lines.joined(separator: " "))
    }

    /// The links inside running text, such as a selection dragged from a web page.
    private static func embedded(in line: String) -> [RecognizedLink] {
        let pattern = #"(?i)\b(?:(?:https?|s?ftp)://|magnet:\?)[^\s<>"'“”‘’「」（），。、]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(line.startIndex..., in: line)
        return regex.matches(in: line, range: range).compactMap { match in
            guard let range = Range(match.range, in: line) else { return nil }
            var address = String(line[range])
            while let last = address.last, ".,;:!?".contains(last) || (last == ")" && !address.contains("(")) || last == "]" { address.removeLast() }
            return link(address)
        }
    }

    /// The link that the whole text is, if it is one.
    public static func link(_ text: String) -> RecognizedLink? {
        if text.lowercased().hasPrefix("magnet:") { return Magnet(text) == nil ? nil : RecognizedLink(kind: .magnet, address: text) }
        if text.count == 40, let hash = Magnet.normalizedHash(text) { return RecognizedLink(kind: .magnet, address: "magnet:?xt=urn:btih:\(hash)") }
        if text.lowercased().hasSuffix(".torrent") {
            if text.hasPrefix("file://"), let url = URL(string: text) { return RecognizedLink(kind: .torrentFile, address: url.path(percentEncoded: false)) }
            if text.hasPrefix("/") || text.hasPrefix("~/") { return RecognizedLink(kind: .torrentFile, address: text.expandedPath) }
        }
        guard !text.contains(where: \.isWhitespace) else { return nil }
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(), text.contains("://") {
            guard transferSchemes.contains(scheme), let host = url.host(), !host.isEmpty else { return nil }
            return classify(url, address: text)
        }
        // example.com/file.zip, or www.example.com. A bare "node.js" stays a search.
        guard text.wholeMatch(of: /(?i)(www\.[a-z0-9-]+(\.[a-z0-9-]+)+|[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,})(:\d+)?(\/\S*)?/) != nil,
              text.contains("/") || text.lowercased().hasPrefix("www."), let url = URL(string: "https://" + text) else { return nil }
        return classify(url, address: "https://" + text)
    }

    private static func classify(_ url: URL, address: String) -> RecognizedLink {
        guard url.scheme?.lowercased().hasPrefix("http") == true else { return RecognizedLink(kind: .file, address: address) }
        let ext = url.pathExtension.lowercased()
        if streamExtensions.contains(ext) { return RecognizedLink(kind: .media, address: address) }
        if !pageExtensions.contains(ext), FileKind(fileExtension: ext) != .other { return RecognizedLink(kind: .file, address: address) }
        if isMediaHost(url.host() ?? ""), url.path().count > 1 { return RecognizedLink(kind: .media, address: address) }
        return RecognizedLink(kind: .page, address: address)
    }

    public static func isMediaHost(_ host: String) -> Bool {
        let host = host.lowercased()
        return mediaHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

/// `haulen://add?url=…&url=…`, sent by the browser extensions. Any web page can open such an
/// address, so it can only name remote links, and the app shows them before downloading.
public enum HaulenURL {
    public static let maximumLinks = 500

    public static func links(in url: URL) -> [RecognizedLink] {
        guard url.scheme?.lowercased() == "haulen", (url.host() ?? "").lowercased() == "add",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return [] }
        var seen = Set<String>()
        return items.filter { $0.name == "url" }.compactMap(\.value).prefix(maximumLinks)
            .compactMap { InputRecognizer.link($0) }
            .filter { $0.kind != .torrentFile && seen.insert($0.address).inserted }
    }
}
