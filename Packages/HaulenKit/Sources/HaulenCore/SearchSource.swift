import Foundation

public struct SearchResult: Hashable, Sendable, Identifiable {
    public let title: String
    /// A magnet link, a .torrent address or a media page.
    public let address: String
    public let sourceName: String
    public var size: Int64?
    public var seeders: Int?
    public var duration: Double?
    public var author: String?
    public var thumbnail: URL?
    public var isMedia = false
    public var id: String { sourceName + address }

    public init(title: String, address: String, sourceName: String) {
        self.title = title
        self.address = address
        self.sourceName = sourceName
    }
}

/// Where the omnibox looks things up. Users can add, reorder, import and export them.
public struct SearchSource: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// yt-dlp's own search. `address` is its prefix, such as `ytsearch`.
        case media
        /// Jackett, Prowlarr or any other Torznab service. The API key is in the Keychain.
        case torznab
        /// Any JSON API, described by `template`.
        case json
    }

    /// How to read a JSON answer. `items` is a dotted path to the list. The others are a field
    /// name, or a pattern with `{field}` in it.
    public struct Template: Codable, Hashable, Sendable {
        public var items: String
        public var title: String
        public var link: String
        public var size: String?
        public var seeders: String?
        public init(items: String, title: String, link: String, size: String? = nil, seeders: String? = nil) {
            self.items = items
            self.title = title
            self.link = link
            self.size = size
            self.seeders = seeders
        }
    }

    public var id = UUID()
    public var name: String
    public var kind: Kind
    /// For `json`, the address to ask, with `{query}` in it.
    public var address: String
    public var isEnabled = true
    public var template: Template?
    public var secretAccount: String { "search.\(id.uuidString)" }

    public init(id: UUID = UUID(), name: String, kind: Kind, address: String, isEnabled: Bool = true, template: Template? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.address = address
        self.isEnabled = isEnabled
        self.template = template
    }

    public static let defaults = [
        SearchSource(id: UUID(uuidString: "4A554C45-0000-4000-8000-000000000101")!, name: "YouTube", kind: .media, address: "ytsearch"),
        SearchSource(id: UUID(uuidString: "4A554C45-0000-4000-8000-000000000102")!, name: "SoundCloud", kind: .media, address: "scsearch", isEnabled: false),
        // A library of public-domain and freely licensed works that offers its own torrents.
        SearchSource(id: UUID(uuidString: "4A554C45-0000-4000-8000-000000000103")!, name: "Internet Archive", kind: .json,
                     address: "https://archive.org/advancedsearch.php?q={query}+AND+format%3A%22Archive+BitTorrent%22&fl%5B%5D=identifier&fl%5B%5D=title&fl%5B%5D=item_size&rows=40&output=json",
                     template: Template(items: "response.docs", title: "title", link: "https://archive.org/download/{identifier}/{identifier}_archive.torrent", size: "item_size")),
    ]

    public var isValid: Bool {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        switch kind {
        case .media: return address.wholeMatch(of: /[a-z0-9]+/) != nil
        case .torznab: return ["http", "https"].contains(URL(string: address)?.scheme ?? "")
        case .json: return template != nil && address.contains("{query}") && (address.hasPrefix("https://") || address.hasPrefix("http://"))
        }
    }

    // MARK: Sharing

    private struct Exchange: Codable {
        struct Item: Codable { var name: String; var kind: Kind; var address: String; var template: Template? }
        var version = 1
        var sources: [Item]
    }

    /// Without API keys and without identifiers.
    public static func export(_ sources: [SearchSource]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(Exchange(sources: sources.map { .init(name: $0.name, kind: $0.kind, address: $0.address, template: $0.template) }))
    }

    public static func `import`(_ data: Data) throws -> [SearchSource] {
        try JSONDecoder().decode(Exchange.self, from: data).sources
            .map { SearchSource(name: $0.name, kind: $0.kind, address: $0.address, template: $0.template) }.filter(\.isValid)
    }
}
