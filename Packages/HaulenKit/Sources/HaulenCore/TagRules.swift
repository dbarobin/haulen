import Foundation

/// What the rules can ask about a download.
public struct TagSubject: Sendable, Equatable {
    public var name: String
    public var address: String
    public var kind: FileKind
    public var fileExtension: String { (name as NSString).pathExtension.lowercased() }
    public var domain: String { URL(string: address)?.host()?.lowercased() ?? "" }

    public init(name: String, address: String, kind: FileKind) {
        self.name = name
        self.address = address
        self.kind = kind
    }
}

public struct TagCondition: Codable, Hashable, Sendable, Identifiable {
    public enum Field: String, Codable, CaseIterable, Sendable { case kind, fileExtension, name, domain, address }
    public enum Operation: String, Codable, CaseIterable, Sendable {
        case equals, notEquals, contains, notContains, beginsWith, endsWith, matches

        /// A kind is chosen from a list, so only equality makes sense for it.
        public static func available(for field: Field) -> [Operation] { field == .kind ? [.equals, .notEquals] : allCases }
    }

    public var id = UUID()
    public var field: Field
    public var operation: Operation
    public var value: String

    public init(_ field: Field, _ operation: Operation, _ value: String) {
        self.field = field
        self.operation = operation
        self.value = value
    }

    public func evaluate(_ subject: TagSubject) -> Bool {
        let actual: String = switch field {
        case .kind: subject.kind.rawValue
        case .fileExtension: subject.fileExtension
        case .name: subject.name
        case .domain: subject.domain
        case .address: subject.address
        }
        var expected = value.trimmingCharacters(in: .whitespaces)
        // An unfinished condition must not tag everything.
        guard !expected.isEmpty else { return false }
        if operation == .matches {
            guard let regex = try? NSRegularExpression(pattern: expected, options: .caseInsensitive) else { return false }
            return regex.firstMatch(in: actual, range: NSRange(actual.startIndex..., in: actual)) != nil
        }
        if field == .fileExtension, expected.hasPrefix(".") { expected.removeFirst() }
        let left = actual.lowercased(), right = expected.lowercased()
        return switch operation {
        case .equals: left == right
        case .notEquals: left != right
        case .contains: left.contains(right)
        case .notContains: !left.contains(right)
        case .beginsWith: left.hasPrefix(right)
        case .endsWith: left.hasSuffix(right)
        case .matches: false
        }
    }
}

public struct TagRulePredicate: Codable, Hashable, Sendable, Identifiable {
    public enum Match: String, Codable, CaseIterable, Sendable { case all, any, none }

    public enum Node: Codable, Hashable, Sendable, Identifiable {
        case condition(TagCondition)
        case group(TagRulePredicate)
        public var id: UUID {
            switch self {
            case .condition(let condition): condition.id
            case .group(let group): group.id
            }
        }
    }

    public var id = UUID()
    public var match: Match
    public var nodes: [Node]

    public init(_ match: Match = .all, _ nodes: [Node] = []) {
        self.match = match
        self.nodes = nodes
    }

    /// A group without conditions matches nothing, whatever its mode.
    public func evaluate(_ subject: TagSubject) -> Bool {
        guard !nodes.isEmpty else { return false }
        func holds(_ node: Node) -> Bool {
            switch node {
            case .condition(let condition): condition.evaluate(subject)
            case .group(let group): group.evaluate(subject)
            }
        }
        return switch match {
        case .all: nodes.allSatisfy(holds)
        case .any: nodes.contains(where: holds)
        case .none: !nodes.contains(where: holds)
        }
    }
}

public enum TagColor: String, Codable, CaseIterable, Sendable { case harbor, sea, pine, ocean, lilac, amber, bronze, slate }

public struct DownloadTag: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    /// The built-in tags are stored in English and shown translated until they are renamed.
    public var name: String
    public var color: TagColor
    /// Nil follows the default download folder.
    public var folder: String?
    public var addsToMusic = false
    public var autoApplies = true
    public var rule: TagRulePredicate

    public init(id: UUID = UUID(), name: String, color: TagColor, folder: String? = nil, addsToMusic: Bool = false,
                autoApplies: Bool = true, rule: TagRulePredicate) {
        self.id = id
        self.name = name
        self.color = color
        self.folder = folder
        self.addsToMusic = addsToMusic
        self.autoApplies = autoApplies
        self.rule = rule
    }

    public static let builtInNames = ["application", "movie", "music", "other", "picture"]

    /// Fixed identifiers, so that a reset keeps the tags of existing downloads.
    public static let defaults: [DownloadTag] = {
        func kind(_ kind: FileKind) -> TagRulePredicate.Node { .condition(TagCondition(.kind, .equals, kind.rawValue)) }
        func id(_ n: Int) -> UUID { UUID(uuidString: "4A554C45-0000-4000-8000-00000000000\(n)")! }
        return [
            DownloadTag(id: id(1), name: "application", color: .harbor, rule: .init(.any, [kind(.application)])),
            DownloadTag(id: id(2), name: "movie", color: .ocean, rule: .init(.any, [kind(.movie)])),
            DownloadTag(id: id(3), name: "music", color: .lilac, rule: .init(.any, [kind(.music)])),
            DownloadTag(id: id(4), name: "other", color: .slate, rule: .init(.none, [kind(.application), kind(.movie), kind(.music), kind(.picture)])),
            DownloadTag(id: id(5), name: "picture", color: .pine, rule: .init(.any, [kind(.picture)])),
        ]
    }()
}

extension [DownloadTag] {
    public func matching(_ subject: TagSubject) -> [UUID] { filter { $0.autoApplies && $0.rule.evaluate(subject) }.map(\.id) }
}
