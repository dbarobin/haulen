import Foundation
import HaulenCore

/// Every aria2 option that Haulen uses, built in one place so that a test can check each against
/// `aria2c --help=#all`. aria2 has no µTP, NAT-PMP or UPnP; `PortMapper` does the port mapping.
public enum Aria2Options {
    /// Limits are in bytes per second, zero meaning none.
    public static func global(_ settings: Settings, proxy: [String: String]) -> [String: String] {
        let s = settings.normalized, engines = s.engines, torrents = s.torrents
        var o: [String: String] = [
            "max-concurrent-downloads": "\(s.general.maxDownloads)",
            "max-connection-per-server": "\(engines.connections)",
            "split": "\(engines.connections)",
            "min-split-size": "\(engines.minSplitSize)M",
            "max-tries": "\(engines.maxTries)",
            "retry-wait": "\(engines.retryWait)",
            "user-agent": s.general.userAgentValue,
            "continue": "true",
            "bt-enable-lpd": "\(torrents.usesLPD)",
            "enable-peer-exchange": "\(torrents.usesPEX)",
            "bt-max-peers": "\(torrents.maxPeers)",
            "bt-request-peer-speed-limit": "50K",
            "max-upload-limit": "\(torrents.uploadLimitPerTask * 1000)",
            // Zero means that the ratio does not stop seeding.
            "seed-ratio": torrents.stopsAtRatio ? String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), torrents.ratio) : "0.0",
            "bt-tracker": trackers(torrents.trackers).joined(separator: ","),
        ]
        o.merge(proxy) { $1 }
        return o.mapValues(singleLine)
    }

    /// `seed-time` cannot be cleared once it is set, so it is only sent when it applies.
    public static func seedTime(_ settings: Settings) -> [String: String] {
        settings.torrents.limitsSeedTime ? ["seed-time": "\(settings.normalized.torrents.seedMinutes)"] : [:]
    }

    /// The options that aria2 only reads when it starts.
    public static func launch(_ settings: Settings, support: SupportFolder, port: Int, secret: String, torrentPort: Int, parent: Int32) -> [String: String] {
        let usesDHT = settings.torrents.usesDHT
        return [
            "enable-rpc": "true",
            "rpc-listen-port": "\(port)",
            "rpc-listen-all": "false",
            "rpc-allow-origin-all": "false",
            "rpc-secret": secret,
            // Keeps copies of .torrent files out of the download folder; Haulen has its own.
            "rpc-save-upload-metadata": "false",
            "rpc-max-request-size": "64M",
            "input-file": support.session.path(percentEncoded: false),
            "save-session": support.session.path(percentEncoded: false),
            // Haulen asks for a save itself, see `Aria2Daemon.saveSession`.
            "save-session-interval": "0",
            "auto-save-interval": "30",
            "stop-with-process": "\(parent)",
            // The user's own logins are none of its business, and macOS holds aria2c back until they allow reading that file.
            "no-netrc": "true",
            // Haulen decides what runs, so nothing starts on its own.
            "pause": "true",
            "listen-port": "\(torrentPort)",
            "dht-listen-port": "\(torrentPort)",
            "enable-dht": "\(usesDHT)",
            "enable-dht6": "\(usesDHT)",
            "dht-file-path": support.dht.path(percentEncoded: false),
            "dht-file-path6": support.dht6.path(percentEncoded: false),
            "bt-detach-seed-only": "true",
            "bt-save-metadata": "true",
            "follow-torrent": "mem",
            "file-allocation": "none",
            "auto-file-renaming": "true",
            "allow-overwrite": "false",
            "check-certificate": "true",
            "max-download-result": "1000",
            "disk-cache": "32M",
            "quiet": "true",
            "enable-color": "false",
        ]
    }

    /// The options of one download. The password is only here on its way to aria2.
    public static func task(_ task: DownloadTask, settings: Settings, password: String?) -> [String: String] {
        var o: [String: String] = ["dir": task.folder.expandedPath, "pause": "false"]
        if let gid = task.gid { o["gid"] = gid }
        if task.kind == .torrent {
            o["pause-metadata"] = "\(settings.torrents.afterAdding == .chooseFiles && task.files.isEmpty)"
            if let selection = selection(task.files) { o["select-file"] = selection }
            // The files are there already, and aria2 refuses to touch them without a check.
            if task.completedBytes > 0 { o["check-integrity"] = "true" }
            return o.merging(seedTime(settings)) { $1 }.mapValues(singleLine)
        }
        if let output = task.outputPath { o["out"] = (output as NSString).lastPathComponent.safeFileName }
        if let connections = task.options.connections {
            let value = min(max(connections, 1), 16)
            o["split"] = "\(value)"
            o["max-connection-per-server"] = "\(value)"
        }
        if let agent = task.options.userAgent, !agent.isEmpty { o["user-agent"] = agent }
        if let referer = task.options.referer, !referer.isEmpty { o["referer"] = referer }
        if let checksum = task.options.checksum, let value = self.checksum(checksum) { o["checksum"] = value }
        if let user = task.options.user, !user.isEmpty {
            let isFTP = task.source.lowercased().hasPrefix("ftp") || task.source.lowercased().hasPrefix("sftp")
            o[isFTP ? "ftp-user" : "http-user"] = user
            o[isFTP ? "ftp-passwd" : "http-passwd"] = password ?? ""
        }
        return o.mapValues(singleLine)
    }

    /// Nil when every file is wanted, which is aria2's default.
    public static func selection(_ files: [TorrentFile]) -> String? {
        let chosen = files.filter(\.selected).map(\.index)
        return chosen.isEmpty || chosen.count == files.count ? nil : chosen.map(String.init).joined(separator: ",")
    }

    /// Accepts `sha-256=…` or a bare digest, whose length tells the algorithm.
    public static func checksum(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespaces).lowercased()
        let parts = text.split(separator: "=", maxSplits: 1).map(String.init)
        guard let digest = parts.last, !digest.isEmpty, digest.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return nil }
        let algorithms = [32: "md5", 40: "sha-1", 56: "sha-224", 64: "sha-256", 96: "sha-384", 128: "sha-512"]
        guard let algorithm = algorithms[digest.count] else { return nil }
        if parts.count == 2, parts[0].replacingOccurrences(of: "-", with: "") != algorithm.replacingOccurrences(of: "-", with: "") { return nil }
        return "\(algorithm)=\(digest)"
    }

    public static func trackers(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split { $0.isNewline || $0 == "," || $0 == " " }.map(String.init)
            .filter { address in ["udp://", "http://", "https://"].contains { address.lowercased().hasPrefix($0) } && seen.insert(address).inserted }
    }

    /// A line break would start another option in the configuration.
    static func singleLine(_ text: String) -> String { text.components(separatedBy: .newlines).joined(separator: " ").replacingOccurrences(of: "\0", with: "") }

    static func file(_ options: [String: String]) -> Data {
        Data(options.sorted { $0.key < $1.key }.filter { !$0.value.isEmpty }.map { "\($0.key)=\(singleLine($0.value))\n" }.joined().utf8)
    }
}
