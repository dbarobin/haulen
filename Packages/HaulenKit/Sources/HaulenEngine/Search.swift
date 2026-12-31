import Foundation
import HaulenCore

/// Asks the sources that are not yt-dlp.
public struct WebSearch: Sendable {
    private let session: URLSession
    public init(session: URLSession) { self.session = session }

    public func search(_ query: String, source: SearchSource, apiKey: String?) async throws -> [SearchResult] {
        guard let url = Self.address(for: query, source: source, apiKey: apiKey) else { throw TransferIssue(.unsupportedAddress) }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 25)) }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch { throw TransferIssue(.network, detail: Redactor()(error.localizedDescription)) }
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: break
        case 401, 403: throw TransferIssue(.passwordNeeded)
        case let status: throw TransferIssue(.serverError, detail: "HTTP \(status)")
        }
        switch source.kind {
        case .torznab: return try TorznabParser.parse(data, source: source.name)
        case .json: return Self.results(data, source: source)
        case .media: return []
        }
    }

    static func address(for query: String, source: SearchSource, apiKey: String?) -> URL? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard source.isValid, let escaped = query.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        if source.kind == .json { return URL(string: source.address.replacingOccurrences(of: "{query}", with: escaped)) }
        guard source.kind == .torznab, var parts = URLComponents(string: source.address) else { return nil }
        var items = (parts.queryItems ?? []).filter { !["t", "q", "apikey"].contains($0.name) } + [URLQueryItem(name: "t", value: "search"), URLQueryItem(name: "q", value: query)]
        if let apiKey, !apiKey.isEmpty { items.append(URLQueryItem(name: "apikey", value: apiKey)) }
        parts.queryItems = items
        // URLComponents leaves "+" alone, which servers read as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }

    static func results(_ data: Data, source: SearchSource) -> [SearchResult] {
        guard let template = source.template, var node = try? JSONSerialization.jsonObject(with: data) else { return [] }
        for key in template.items.split(separator: ".") where !template.items.isEmpty { node = (node as? [String: Any])?[String(key)] ?? [] }
        guard let items = node as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            func value(_ field: String, escape: Bool) -> String? {
                guard field.contains("{") else { return scalar(item[field]) }
                var result = field
                for match in field.matches(of: /\{([A-Za-z0-9_]+)\}/) {
                    guard let text = scalar(item[String(match.1)]) else { return nil }
                    result = result.replacingOccurrences(of: String(match.0), with: escape ? text.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "" : text)
                }
                return result
            }
            guard let title = value(template.title, escape: false), let link = value(template.link, escape: true), let recognized = InputRecognizer.link(link), recognized.kind != .torrentFile else { return nil }
            var result = SearchResult(title: title, address: recognized.address, sourceName: source.name)
            result.size = template.size.flatMap { value($0, escape: false) }.flatMap { Int64($0) }
            result.seeders = template.seeders.flatMap { value($0, escape: false) }.flatMap { Int($0) }
            result.isMedia = recognized.kind == .media
            return result
        }
    }

    private static func scalar(_ value: Any?) -> String? {
        switch value {
        case let text as String: text
        case let number as NSNumber: number.stringValue
        case let list as [Any]: scalar(list.first)
        default: nil
        }
    }
}

final class TorznabParser: NSObject, XMLParserDelegate {
    private var results: [SearchResult] = []
    private var fields: [String: String]?
    private var text = ""
    private var failure: TransferIssue?
    private let source: String
    private init(source: String) { self.source = source }

    static func parse(_ data: Data, source: String) throws -> [SearchResult] {
        let delegate = TorznabParser(source: source), parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        let isValid = parser.parse()
        if let failure = delegate.failure { throw failure }
        guard isValid || !delegate.results.isEmpty else { throw TransferIssue(.serverError, detail: "not XML") }
        return delegate.results
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        switch name {
        case "item": fields = [:]
        case "enclosure": fields?["enclosure"] = attributes["url"]; if let length = attributes["length"], fields?["size"] == nil { fields?["size"] = length }
        case "torznab:attr", "newznab:attr": if let key = attributes["name"] { fields?["attr." + key] = attributes["value"] }
        case "error":
            let code = attributes["code"] ?? ""
            failure = TransferIssue(code.hasPrefix("10") ? .passwordNeeded : .serverError, detail: attributes["description"] ?? "")
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, foundCDATA block: Data) { text += String(decoding: block, as: UTF8.self) }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if name != "item" { if fields != nil, !value.isEmpty { fields?[name] = value }; return }
        guard let fields else { return }
        self.fields = nil
        let address = [fields["attr.magneturl"], fields["enclosure"], fields["link"], fields["guid"]].compactMap { $0 }
            .first { $0.hasPrefix("magnet:") || $0.hasPrefix("http") }
        guard let address, let title = fields["title"] else { return }
        var result = SearchResult(title: title, address: address, sourceName: source)
        result.size = (fields["size"] ?? fields["attr.size"]).flatMap { Int64($0) }
        result.seeders = fields["attr.seeders"].flatMap { Int($0) }
        results.append(result)
    }
}

/// Finds out whether an address is a file or a page.
public struct LinkProbe: Sendable {
    public struct Answer: Sendable, Equatable {
        public let isPage: Bool
        public let name: String?
        public let size: Int64?
        public let supportsResume: Bool
    }

    private let session: URLSession
    private let userAgent: String
    public init(session: URLSession, userAgent: String) {
        self.session = session
        self.userAgent = userAgent
    }

    public func ask(_ address: String) async -> Answer? {
        guard let url = URL(string: address), url.scheme?.hasPrefix("http") == true else { return nil }
        if let answer = await ask(url, method: "HEAD") { return answer }
        return await ask(url, method: "GET")
    }

    private func ask(_ url: URL, method: String) async -> Answer? {
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = method
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if method == "GET" { request.setValue("bytes=0-0", forHTTPHeaderField: "Range") }
        // Only the headers are wanted: leaving the stream cancels the rest.
        guard let (stream, response) = try? await session.bytes(for: request), let http = response as? HTTPURLResponse else { return nil }
        stream.task.cancel()
        return (200..<300).contains(http.statusCode) ? Self.read(http) : nil
    }

    static func read(_ response: HTTPURLResponse) -> Answer {
        let type = response.mimeType?.lowercased() ?? "", disposition = response.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        let isPage = ["text/html", "application/xhtml+xml"].contains(type) && !disposition.contains("attachment")
        var size = response.expectedContentLength > 0 ? response.expectedContentLength : nil
        if response.statusCode == 206 { size = response.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap { Int64($0) } }
        let name = response.suggestedFilename?.safeFileName
        return Answer(isPage: isPage, name: isPage || name?.isEmpty != false || name == "Unknown" ? nil : name, size: isPage ? nil : size,
                      supportsResume: response.statusCode == 206 || response.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() == "bytes")
    }
}
