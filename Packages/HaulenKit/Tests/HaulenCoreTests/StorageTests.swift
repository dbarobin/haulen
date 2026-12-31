import Foundation
import Testing
@testable import HaulenCore

struct ProxyTests {
    @Test func bypass() {
        let bypass = ProxyBypass("example.com, localhost;127.0.0.1 *.internal.net, 10.0.0.0/8, Example.com")
        for host in ["example.com", "a.example.com", "LOCALHOST", "127.0.0.1", "x.internal.net", "10.20.30.40"] { #expect(bypass.contains(host), "\(host)") }
        for host in ["badexample.com", "example.com.evil.org", "internal.net", "11.0.0.1", "128.0.0.1"] { #expect(!bypass.contains(host), "\(host)") }
        #expect(bypass.aria2Value == "example.com,.example.com,localhost,127.0.0.1,.internal.net,10.0.0.0/8")
        #expect(bypass.environmentValue == "example.com,localhost,127.0.0.1,.internal.net,10.0.0.0/8")
        #expect(ProxyBypass("*").contains("anything.org"))
        #expect(!ProxyBypass("").contains("anything.org"))
    }
}

struct RedactorTests {
    @Test(arguments: [
        "https://robin:hunter22@example.com/file", "https://a.com/x?apikey=hunter22&q=1", "--http-passwd=hunter22", "Authorization: Basic hunter22hunter22",
        "Cookie: sid=hunter22; b=2", "\"token:hunter22\"", "https://t.org/announce?passkey=hunter22", "https://s3.com/a?X-Amz-Signature=hunter22&e=1", "all-proxy-passwd hunter22",
    ]) func removesSecrets(text: String) {
        let clean = Redactor(home: "/Users/someone")(text)
        #expect(!clean.contains("hunter22"), "\(clean)")
        #expect(clean.contains(Redactor.mark))
    }

    @Test func keepsTheRest() {
        let clean = Redactor(secrets: ["s3cretvalue"], home: "/Users/someone")("Saved /Users/someone/Downloads/a.zip with s3cretvalue from https://a.com/key/b?page=2")
        #expect(clean == "Saved ~/Downloads/a.zip with ••• from https://a.com/key/b?page=2")
    }
}

struct IssueTests {
    @Test(arguments: [(3, "", TransferIssue.Code.notFound), (8, "", .cannotResume), (9, "", .diskFull), (24, "", .passwordNeeded), (22, "status=403", .forbidden),
                      (22, "status=503", .serverError), (6, "SSL/TLS handshake failure", .certificate), (1, "???", .unknown), (32, "", .checksum)])
    func aria2(code: Int, message: String, expected: TransferIssue.Code) { #expect(TransferIssue.aria2(code: code, message: message).code == expected) }

    @Test(arguments: [
        ("ERROR: [youtube] x: Sign in to confirm you’re not a bot. Use --cookies-from-browser", TransferIssue.Code.cookiesNeeded),
        ("ERROR: You have requested merging of multiple formats but ffmpeg is not installed. Aborting", .ffmpegMissing),
        ("ERROR: Unsupported URL: https://example.com/", .unsupportedPage),
        ("ERROR: [youtube] x: Video unavailable", .unavailable),
        ("ERROR: unable to download video data: HTTP Error 403: Forbidden", .forbidden),
        ("ERROR: The uploader has not made this video available in your country", .geoBlocked),
        ("ERROR: [Errno 1] Operation not permitted: '/x/Cookies.binarycookies'", .cookiesUnreadable),
        ("ERROR: This video is DRM protected", .protected),
    ]) func ytDlp(output: String, expected: TransferIssue.Code) { #expect(TransferIssue.ytDlp("WARNING: a\n" + output).code == expected) }
}

struct SettingsTests {
    @Test func defaults() {
        let settings = Settings()
        #expect(settings.general.maxDownloads == 5 && settings.general.maxUploads == 5)
        #expect(settings.smartSpeed.limits == SpeedLimits(download: 100_000, upload: 5_000))
        #expect(settings.smartSpeed.apps.map(\.name) == ["Safari", "Firefox", "Opera", "Google Chrome"])
        #expect(settings.torrents.ratio == 2 && settings.engines.cookies == .none)
        #expect(settings.downloadFolder == Settings.systemDownloads)
    }

    @Test func newSettingsGetDefaultsAndDamageStaysLocal() {
        let old = Settings(stored: Data(#"{"general":{"maxDownloads":3},"engines":{"connections":99},"future":1}"#.utf8))
        #expect(old.general.maxDownloads == 3 && old.general.maxUploads == 5)
        #expect(old.engines.connections == 16)
        let damaged = Settings(stored: Data(#"{"general":{"maxDownloads":3},"torrents":{"port":"x"}}"#.utf8))
        #expect(damaged.general.maxDownloads == 3 && damaged.torrents.port == 14082)
        #expect(Settings(stored: Data("nonsense".utf8)) == Settings())
    }

    @Test @MainActor func storeRoundTrip() throws {
        let suite = "haulen.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        store.value.engines.height = 0
        store.value.scheduler.grid = .nights
        store.value.tags.removeLast()
        #expect(SettingsStore(defaults: defaults).value == store.value)
    }

    @Test func tagFolders() {
        var settings = Settings()
        settings.tags[1].folder = "/Volumes/Media"
        #expect(settings.folder(for: [settings.tags[0].id, settings.tags[1].id]) == "/Volumes/Media")
        #expect(settings.folder(for: []) == Settings.systemDownloads)
    }

    @Test func searchSourcesLeaveIdentifiersOut() throws {
        let data = try SearchSource.export(SearchSource.defaults)
        let back = try SearchSource.import(data)
        #expect(back.map(\.name) == SearchSource.defaults.map(\.name))
        #expect(!String(decoding: data, as: UTF8.self).contains(SearchSource.defaults[0].id.uuidString))
        #expect(try SearchSource.import(Data(#"{"version":1,"sources":[{"name":"bad","kind":"json","address":"file:///etc/{query}"}]}"#.utf8)).isEmpty)
    }
}

struct DatabaseTests {
    @Test func keepsTasks() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "tasks.sqlite")
        var a = DownloadTask(kind: .file, source: "https://a.com/'; DROP TABLE task;--", name: "引号 ' \"", folder: "~/Downloads")
        a.addedAt = Date(timeIntervalSince1970: 1)
        let b = DownloadTask(kind: .media, source: "https://b.com", name: "b", folder: "/")
        let database = try TaskDatabase(url: url)
        try await database.save([b, a])
        a.status = .completed
        try await database.save([a])
        #expect(try await TaskDatabase(url: url).load() == [a, b])
        try await database.delete([a.id])
        #expect(try await database.load() == [b])
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }
}

struct FormatTests {
    @Test func numbers() {
        #expect(Format.bytes(0) == "0 B" && Format.bytes(999) == "999 B" && Format.bytes(1000) == "1 KB")
        #expect(Format.bytes(1_234_567) == "1.23 MB" && Format.bytes(46_935_223) == "46.9 MB" && Format.bytes(999_999) == "1 MB")
        #expect(Format.duration(65) == "1:05" && Format.duration(3661) == "1:01:01")
        #expect(Format.percent(0.9999) == "99.9%" && Format.percent(1) == "100%")
        #expect(Version("v1.10.0")! > Version("1.9.9")!)
    }

    @Test func filtersAndSorting() {
        var a = DownloadTask(kind: .file, source: "", name: "b", folder: ""), b = DownloadTask(kind: .torrent, source: "", name: "a", folder: "")
        a.totalBytes = 5; a.status = .failed
        b.status = .seeding
        #expect(TaskSort.name.ordered([a, b]).map(\.name) == ["a", "b"])
        #expect(TaskSort.size.ordered([b, a]).map(\.name) == ["b", "a"])
        #expect(TaskFilter.attention.includes(a) && !TaskFilter.attention.includes(b))
        #expect(TaskFilter.completed.includes(b) && TaskFilter.seeding.includes(b) && TaskFilter.torrents.includes(b))
    }
}
