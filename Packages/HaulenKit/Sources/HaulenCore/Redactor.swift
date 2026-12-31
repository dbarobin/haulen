import Foundation

/// Removes credentials and the user's name from text before it is shown or logged.
public struct Redactor: Sendable {
    private var secrets: [String]
    private let home: String
    public static let mark = "•••"

    public init(secrets: [String] = [], home: String = NSHomeDirectory()) {
        self.secrets = secrets.filter { $0.count >= 4 }.sorted { $0.count > $1.count }
        self.home = home
    }

    private static let rules: [(NSRegularExpression, String)] = [
        // user:password@ in an address
        (#"(?i)([a-z][a-z0-9+.-]*://)[^\s/@?#]+@"#, "$1\(mark)@"),
        // Query parameters and options that carry credentials
        (#"(?i)([?&;\s"'](?:api[_-]?key|access[_-]?token|auth[_-]?token|token|key|passkey|pass|passwd|password|secret|sig|signature|auth|authkey|session|x-amz-[a-z-]+|x-goog-[a-z-]+)=)[^&\s"']+"#, "$1\(mark)"),
        (#"(?i)((?:rpc-secret|http-passwd|ftp-passwd|(?:all|http|https|ftp)-proxy-passwd)[= ])\S+"#, "$1\(mark)"),
        (#"(?i)\b((?:authorization|proxy-authorization|cookie|set-cookie|x-api-key)["']?\s*[:=]\s*)[^\r\n]+"#, "$1\(mark)"),
        (#"(?i)\b(bearer|basic)\s+[a-z0-9+/=._~-]{8,}"#, "$1 \(mark)"),
        (#"\btoken:[^\s"',\]]+"#, "token:\(mark)"),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    public func callAsFunction(_ text: String) -> String {
        var result = text
        for secret in secrets { result = result.replacingOccurrences(of: secret, with: Self.mark) }
        for (regex, template) in Self.rules {
            result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: template)
        }
        return home.count > 1 ? result.replacingOccurrences(of: home, with: "~") : result
    }
}
