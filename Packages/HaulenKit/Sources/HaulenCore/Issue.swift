import Foundation

public enum EngineKind: String, Codable, CaseIterable, Sendable {
    case aria2, ytDlp, ffmpeg
    public var executable: String { switch self { case .aria2: "aria2c"; case .ytDlp: "yt-dlp"; case .ffmpeg: "ffmpeg" } }
    public var formula: String { switch self { case .aria2: "aria2"; case .ytDlp: "yt-dlp"; case .ffmpeg: "ffmpeg" } }
}

/// Why a transfer failed, in terms a person can act on. The text is `issue.<code>` and
/// `issue.<code>.hint` in the string catalog.
public struct TransferIssue: Codable, Hashable, Sendable, Error {
    public enum Code: String, Codable, CaseIterable, Sendable {
        case aria2Missing, ytDlpMissing, ffmpegMissing, engineStopped
        case cookiesNeeded, cookiesUnreadable, geoBlocked, protected, unavailable, unsupportedPage, outdatedExtractor, noFormat
        case notFound, forbidden, passwordNeeded, serverBusy, serverError, timedOut, network, dns, tooManyRedirects, certificate, proxy
        case cannotResume, checksum, diskFull, cannotWrite, fileExists, duplicate, badTorrent, badMagnet, unsupportedAddress, unknown
    }

    public enum Fix: String, CaseIterable, Sendable { case installEngine, openEngines, openCookies, openDiskAccess, openProxy, startOver, chooseFolder, enterPassword, updateYtDlp, retry }

    public let code: Code
    /// The redacted message of the engine, for the diagnostic log only.
    public let detail: String

    public init(_ code: Code, detail: String = "") {
        self.code = code
        self.detail = detail
    }

    public var fix: Fix {
        switch code {
        case .aria2Missing, .ytDlpMissing, .ffmpegMissing: .installEngine
        case .engineStopped: .openEngines
        case .cookiesNeeded: .openCookies
        case .cookiesUnreadable: .openDiskAccess
        case .outdatedExtractor: .updateYtDlp
        case .passwordNeeded: .enterPassword
        case .proxy: .openProxy
        case .cannotResume, .checksum: .startOver
        case .cannotWrite, .diskFull: .chooseFolder
        default: .retry
        }
    }

    /// Worth trying again without the user doing anything.
    public var isTransient: Bool { [.timedOut, .network, .serverBusy, .serverError, .dns, .engineStopped].contains(code) }

    // MARK: aria2

    /// The exit codes in the aria2 manual, refined by the message where one code covers several causes.
    public static func aria2(code: Int, message: String) -> TransferIssue {
        let text = message.lowercased()
        let mapped: Code = switch code {
        case 2, 5: .timedOut
        case 3, 4: .notFound
        case 6: text.contains("ssl") || text.contains("tls") || text.contains("certificate") ? .certificate : (text.contains("proxy") ? .proxy : .network)
        case 7: .engineStopped
        case 8: .cannotResume
        case 9: .diskFull
        case 11, 12: .duplicate
        case 13: .fileExists
        case 14, 15, 16, 17, 18: .cannotWrite
        case 19: .dns
        case 23: .tooManyRedirects
        case 24: .passwordNeeded
        case 25, 26: .badTorrent
        case 27: .badMagnet
        case 29: .serverBusy
        case 32: .checksum
        default:
            if text.contains("403") { .forbidden }
            else if text.contains("401") { .passwordNeeded }
            else if text.contains("404") { .notFound }
            else if text.contains("proxy") { .proxy }
            else if text.contains("ssl") || text.contains("certificate") { .certificate }
            else if text.contains("no uri available") || text.contains("unsupported") { .unsupportedAddress }
            else if text.contains("infohash") { .duplicate }
            else if code == 22 || text.contains("status=5") { .serverError }
            else { .unknown }
        }
        return TransferIssue(mapped, detail: Redactor()(message))
    }

    // MARK: yt-dlp

    public static func ytDlp(_ output: String) -> TransferIssue {
        let text = output.lowercased()
        func has(_ parts: String...) -> Bool { parts.contains { text.contains($0) } }
        let code: Code =
            if has("ffmpeg is not installed", "ffmpeg not found", "ffprobe and ffmpeg not found", "ffmpeg could not be found") { .ffmpegMissing }
            else if has("operation not permitted: '", "could not find firefox cookies", "could not find chrome cookies", "cookies database", "failed to decrypt", "permission denied: '/users") && has("cookie") { .cookiesUnreadable }
            else if has("drm") { .protected }
            else if has("available in your country", "geo restrict", "geo-restrict", "blocked it in your country") { .geoBlocked }
            else if has("sign in to confirm", "--cookies", "login required", "log in", "members-only", "private video", "age-restricted", "need to be logged") { .cookiesNeeded }
            else if has("video unavailable", "has been removed", "no longer available", "http error 404") { .unavailable }
            else if has("unsupported url", "is not a valid url", "no video could be found", "no media found") { .unsupportedPage }
            else if has("requested format is not available") { .noFormat }
            else if has("no space left") { .diskFull }
            else if has("read-only file system", "permission denied", "unable to open for writing") { .cannotWrite }
            else if has("proxy") { .proxy }
            else if has("http error 403") { .forbidden }
            else if has("http error 429", "too many requests") { .serverBusy }
            else if has("name or service not known", "nodename nor servname", "failed to resolve") { .dns }
            else if has("certificate") { .certificate }
            else if has("timed out") { .timedOut }
            else if has("unable to extract", "please report this issue", "nsig extraction failed", "signature extraction failed") { .outdatedExtractor }
            else if has("http error 5") { .serverError }
            else if has("connection", "network is unreachable", "unable to download webpage") { .network }
            else { .unknown }
        let lines = output.split(whereSeparator: \.isNewline)
        let detail = lines.last { $0.contains("ERROR") } ?? lines.last ?? ""
        return TransferIssue(code, detail: Redactor()(String(detail)))
    }
}
