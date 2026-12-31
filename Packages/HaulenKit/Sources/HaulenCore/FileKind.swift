import Foundation

public enum FileKind: String, Codable, CaseIterable, Sendable {
    case application, movie, music, picture, archive, document, torrent, other

    private static let extensions: [FileKind: Set<String>] = [
        .application: ["dmg", "pkg", "app", "mpkg", "exe", "msi", "deb", "rpm", "apk", "ipa", "appimage", "jar", "xip"],
        .movie: ["mp4", "mkv", "mov", "avi", "webm", "m4v", "wmv", "flv", "ts", "m2ts", "mpg", "mpeg", "3gp", "rmvb", "ogv", "vob"],
        .music: ["mp3", "m4a", "flac", "wav", "aac", "ogg", "opus", "aiff", "aif", "alac", "wma", "ape", "m4b", "mka"],
        .picture: ["jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "tiff", "tif", "bmp", "svg", "raw", "cr2", "nef", "arw", "dng", "psd", "avif", "ico"],
        .archive: ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst", "iso", "lz", "lzma", "cab", "img"],
        .document: ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "rtf", "md", "epub", "mobi", "azw3", "csv", "pages", "numbers", "key", "odt", "json", "xml"],
        .torrent: ["torrent"],
    ]

    public init(fileExtension: String) {
        let ext = fileExtension.lowercased()
        self = Self.extensions.first { $0.value.contains(ext) }?.key ?? .other
    }

    public init(fileName: String) { self.init(fileExtension: (fileName as NSString).pathExtension) }

    /// The formats that Music can import.
    public static func musicAppAccepts(_ fileName: String) -> Bool {
        ["mp3", "m4a", "aac", "aiff", "aif", "wav", "m4b", "alac"].contains((fileName as NSString).pathExtension.lowercased())
    }

    public var symbol: String {
        switch self {
        case .application: "shippingbox"
        case .movie: "film"
        case .music: "music.note"
        case .picture: "photo"
        case .archive: "archivebox"
        case .document: "doc.text"
        case .torrent: "point.3.connected.trianglepath.dotted"
        case .other: "doc"
        }
    }
}
