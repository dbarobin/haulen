import Foundation
import HaulenCore
import Testing
@testable import HaulenEngine

private let hash = "dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c"

private func everyOption() -> [String: String] {
    var settings = Settings()
    settings.torrents.limitsSeedTime = true
    settings.torrents.trackers = "udp://a.example:80"
    let socks = ResolvedProxy(http: ProxyEndpoint(host: "p", port: 1, user: "u", password: "x"), socks: ProxyEndpoint(host: "s", port: 2), bypass: ProxyBypass("a.com"))
    var file = DownloadTask(kind: .file, source: "https://a.com/1", name: "1", folder: "/tmp")
    file.gid = "0000000000000001"
    file.outputPath = "1"
    file.options.user = "u"
    file.options.referer = "r"
    file.options.userAgent = "a"
    file.options.connections = 40
    file.options.checksum = String(repeating: "a", count: 64)
    var torrent = DownloadTask(kind: .torrent, source: "magnet:", name: "1", folder: "/tmp")
    torrent.completedBytes = 1
    torrent.files = [TorrentFile(index: 1, path: "a", length: 1), TorrentFile(index: 2, path: "b", length: 1, selected: false)]
    return Aria2Options.global(settings, proxy: socks.aria2Options(bridge: ProxyEndpoint(host: "127.0.0.1", port: 3)))
        .merging(Aria2Options.launch(settings, support: SupportFolder(url: URL(filePath: "/tmp/x")), port: 1, secret: "s", torrentPort: 2, parent: 3)) { $1 }
        .merging(Aria2Options.task(file, settings: settings, password: "p")) { $1 }
        .merging(Aria2Options.task(torrent, settings: settings, password: nil)) { $1 }
        .merging(["max-overall-download-limit": "0", "max-overall-upload-limit": "0", "conf-path": ""]) { $1 }
}

struct Aria2OptionTests {
    /// Asks the real program, so an invented flag cannot get past this.
    @Test(.enabled(if: Tools.aria2 != nil)) func everyOptionExists() async throws {
        let help = try await Subprocess.run(Tools.aria2!, ["--help=#all"]).output
        let known = Set(help.matches(of: /--([a-z0-9-]+)/).map { String($0.1) })
        for name in everyOption().keys { #expect(known.contains(name), "aria2c has no --\(name)") }
    }

    @Test func nothingIsInvented() {
        for name in everyOption().keys { for word in ["utp", "upnp", "nat-pmp", "natpmp", "socks"] { #expect(!name.contains(word)) } }
    }

    @Test func connectionsStayWithinOneAndSixteen() {
        var settings = Settings()
        for (value, expected) in [(0, "1"), (8, "8"), (64, "16")] {
            settings.engines.connections = value
            #expect(Aria2Options.global(settings, proxy: [:])["max-connection-per-server"] == expected)
        }
        #expect(everyOption()["max-connection-per-server"] == "16")
    }

    @Test func onlyThisMacCanReachTheRPC() {
        let options = everyOption()
        #expect(options["rpc-listen-all"] == "false" && options["rpc-allow-origin-all"] == "false" && options["rpc-secret"]?.isEmpty == false)
        #expect(RandomToken.make().count == 64 && RandomToken.make() != RandomToken.make())
        #expect(Aria2Daemon.arguments.allSatisfy { !$0.contains("secret") })
    }

    @Test func lineBreaksCannotAddOptions() {
        var settings = Settings()
        settings.general.userAgent = .custom
        settings.general.customUserAgent = "a\non-download-complete=/bin/evil"
        let file = String(decoding: Aria2Options.file(Aria2Options.global(settings, proxy: [:])), as: UTF8.self)
        #expect(!file.split(separator: "\n").contains { $0.hasPrefix("on-download-complete") })
    }

    @Test func seedingLimits() {
        var settings = Settings()
        #expect(Aria2Options.global(settings, proxy: [:])["seed-ratio"] == "2.00")
        settings.torrents.stopsAtRatio = false
        #expect(Aria2Options.global(settings, proxy: [:])["seed-ratio"] == "0.0")
        #expect(Aria2Options.seedTime(settings).isEmpty)
    }

    @Test func checksums() {
        let md5 = String(repeating: "a", count: 32)
        #expect(Aria2Options.checksum(md5.uppercased()) == "md5=\(md5)")
        #expect(Aria2Options.checksum("SHA1=" + String(repeating: "b", count: 40)) == "sha-1=" + String(repeating: "b", count: 40))
        #expect(Aria2Options.checksum("md5=" + String(repeating: "b", count: 40)) == nil)
        #expect(Aria2Options.checksum("hello") == nil)
    }

    @Test func trackersAndSelection() {
        #expect(Aria2Options.trackers("udp://a:1\n\nudp://a:1, https://b/announce\nfile:///etc") == ["udp://a:1", "https://b/announce"])
        let files = [1, 2, 3].map { TorrentFile(index: $0, path: "", length: 1, selected: $0 != 2) }
        #expect(Aria2Options.selection(files) == "1,3")
        #expect(Aria2Options.selection([files[0]]) == nil)
    }

    @Test func passwordsLeaveTheSession() {
        let session = "https://a.com/1\t\n gid=01\n http-user=u\n http-passwd=SECRET\nhttps://b.com/2\t\n gid=02\n dir=/tmp\n"
        #expect(Aria2Daemon.withoutPasswords(session) == "https://b.com/2\t\n gid=02\n dir=/tmp\n")
        #expect(Aria2Daemon.withoutPasswords("") == "")
    }

    @Test func aMarkerMustMatchExactly() throws {
        let started = try #require(ProcessTable.startTime(getpid()))
        // The process is alive and started then, but it is not aria2c.
        #expect(!Aria2Daemon.isOurs(.init(pid: getpid(), startedAt: started, session: "")))
        #expect(!Aria2Daemon.isOurs(.init(pid: 1, startedAt: 0, session: "")))
    }

    @Test func pieces() throws {
        let pieces = try #require(Aria2Pieces(bitfield: "f0", pieces: 8, count: 4))
        #expect(pieces.parts == [1, 1, 0, 0])
        #expect(Aria2Pieces(bitfield: "80", pieces: 1)?.parts == [1])
        #expect(Aria2Pieces(bitfield: "f", pieces: 8) == nil)
    }
}

struct YtDlpTests {
    private let context = YtDlpContext(path: "/x/yt-dlp", ffmpeg: "/x/ffmpeg")

    private func task(_ source: String, name: String = "Name", _ edit: (inout MediaRequest) -> Void = { _ in }) -> DownloadTask {
        var task = DownloadTask(kind: .media, source: source, name: name, folder: "/tmp")
        var request = MediaRequest()
        edit(&request)
        task.media = request
        return task
    }

    @Test(arguments: ["--exec=touch /tmp/x", "https://a.com/$(touch x)", "; rm -rf ~", "`id`"])
    func addressesAreOnlyEverArguments(source: String) throws {
        for arguments in [YtDlpArguments.probe(source, context: context, cookies: .none),
                          YtDlpArguments.download(task(source), context: context, connections: 8, retries: 5, limit: 0)] {
            #expect(arguments.last == source)
            #expect(arguments[arguments.count - 2] == "--")
        }
        #expect(YtDlpArguments.search(source, prefix: "ytsearch", count: 5, context: context).last == "ytsearch5:" + source)
    }

    @Test(.enabled(if: Tools.ytDlp != nil)) func everyOptionExists() async throws {
        let help = try await Subprocess.run(Tools.ytDlp!, ["--help"]).output
        let known = Set(help.matches(of: /--[a-z0-9-]+/).map { String($0.0) })
        var full = context
        full.jsRuntime = "deno:/x"
        let requests = [task("a") { $0.subtitles = ["en"]; $0.embedsThumbnail = true; $0.cookies = .safari }, task("a") { $0.audio = .mp3 }]
        for request in requests {
            for argument in YtDlpArguments.download(request, context: full, connections: 8, retries: 5, limit: 5) where argument.hasPrefix("--") && argument != "--" {
                #expect(known.contains(argument), "yt-dlp has no \(argument)")
            }
        }
    }

    @Test func namesCannotBecomeTemplates() throws {
        let arguments = YtDlpArguments.download(task("a", name: "../100% %(id)s"), context: context, connections: 8, retries: 5, limit: 0)
        let output = arguments[try #require(arguments.firstIndex(of: "--output")) + 1]
        #expect(output == "_100%% %%(id)s [%(id)s].%(ext)s")
    }

    @Test func cookiesAreOptIn() {
        #expect(!YtDlpArguments.download(task("a"), context: context, connections: 8, retries: 5, limit: 0).contains("--cookies-from-browser"))
        #expect(YtDlpArguments.probe("a", context: context, cookies: .safari).contains("--cookies-from-browser"))
    }

    @Test func formats() {
        var request = MediaRequest()
        request.height = 1080
        #expect(YtDlpArguments.format(request).hasPrefix("bv*[height<=?1080][ext=mp4]+ba[ext=m4a]/"))
        request.singleFile = true
        #expect(!YtDlpArguments.format(request).contains("+"))
        request.audio = .flac
        #expect(YtDlpArguments.format(request) == "ba/b")
    }

    @Test func readsTheProbe() throws {
        let json = """
        {"title":"T","uploader":"U","duration":63.5,"webpage_url":"https://a.com/v","subtitles":{"en":[],"live_chat":[]},"formats":[
        {"ext":"mhtml","height":90,"vcodec":"none","acodec":"none"},
        {"ext":"m4a","vcodec":"none","acodec":"mp4a","filesize":100},{"ext":"webm","vcodec":"none","acodec":"opus","filesize":300},
        {"ext":"mp4","height":2160,"vcodec":"av01","acodec":"none","filesize_approx":5000},{"ext":"webm","height":2160,"vcodec":"vp9","acodec":"none","filesize":9000},
        {"ext":"mp4","height":360,"vcodec":"avc1","acodec":"mp4a","filesize":700}]}
        """
        let info = try #require(MediaInfo(json: Data(json.utf8)))
        #expect(info.qualities.map(\.label) == ["4K", "360p"])
        #expect(info.qualities[0].bytes == 5100 && !info.qualities[0].isSingleFile)
        #expect(info.singleFileQualities.map(\.height) == [360])
        #expect(info.subtitles == ["en"] && info.hasAudioOnly && !info.isPlaylist)
        let list = try #require(MediaInfo(json: Data(#"{"title":"L","entries":[{"title":"a","url":"https://a.com/1","duration":5},{"title":"b"}]}"#.utf8)))
        #expect(list.entries.map(\.title) == ["a"])
        #expect(MediaInfo(json: Data("no".utf8)) == nil)
    }

    @Test func progressAddsUpPictureAndSound() {
        var progress = MediaProgress(estimate: 100)
        progress.apply(MediaEvent.parse(#"[haulen]{"status": "downloading", "downloaded_bytes": 40, "total_bytes": 80, "speed": 10.5, "filename": "v"}"#))
        #expect(progress.done == 40 && progress.total == 100)
        progress.apply(MediaEvent.parse(#"[haulen]{"status": "finished", "downloaded_bytes": 80, "total_bytes": 80, "filename": "v"}"#))
        progress.apply(MediaEvent.parse(#"[haulen]{"status": "downloading", "downloaded_bytes": 10, "total_bytes_estimate": 40.7, "speed": null, "filename": "a"}"#))
        #expect(progress.done == 90 && progress.total == 120)
        #expect(MediaEvent.parse("[haulen-file]/tmp/a b.mp4") == .output("/tmp/a b.mp4"))
        #expect(MediaEvent.parse(#"[haulen-step]{"status": "started", "postprocessor": "Merger"}"#) == .processing("Merger"))
        #expect(MediaEvent.parse("[haulen]{broken") == .log("[haulen]{broken"))
    }
}

struct NetworkingTests {
    @Test func proxyForEachEngine() {
        let login = ProxyEndpoint(host: "proxy.lan", port: 3128, user: "me@home", password: "p:w/d")
        var proxy = ResolvedProxy(http: login, bypass: ProxyBypass("example.com"))
        #expect(proxy.environment["http_proxy"] == "http://me%40home:p%3Aw%2Fd@proxy.lan:3128")
        #expect(proxy.environment["https_proxy"] == nil && proxy.environment["no_proxy"] == "example.com")
        let aria2 = proxy.aria2Options(bridge: nil)
        #expect(aria2["http-proxy"] == "http://proxy.lan:3128" && aria2["http-proxy-passwd"] == "p:w/d" && aria2["https-proxy"] == "")
        proxy = ResolvedProxy(socks: ProxyEndpoint(host: "s", port: 1080))
        #expect(proxy.environment["https_proxy"] == "socks5h://s:1080")
        let bridged = proxy.aria2Options(bridge: ProxyEndpoint(host: "127.0.0.1", port: 5, user: "haulen", password: "t"))
        #expect(bridged["all-proxy"] == "http://127.0.0.1:5" && bridged["proxy-method"] == "tunnel")
        #expect(ResolvedProxy(http: login, bypass: ProxyBypass("*")).isDirect)
    }

    @Test func systemProxy() {
        let values: [String: Any] = ["HTTPSEnable": 1, "HTTPSProxy": "h", "HTTPSPort": 8, "SOCKSEnable": 0, "SOCKSProxy": "s", "SOCKSPort": 9, "ExceptionsList": ["*.local", "169.254/16"]]
        let proxy = ResolvedProxy.system(values, extra: "a.com")
        #expect(proxy.https == ProxyEndpoint(host: "h", port: 8) && proxy.socks == nil && proxy.bypass.contains("x.local") && proxy.bypass.contains("a.com"))
    }

    @Test func childrenDoNotInheritProxies() {
        setenv("all_proxy", "socks5://127.0.0.1:1", 1)
        defer { unsetenv("all_proxy") }
        #expect(!Subprocess.environment().keys.contains { $0.lowercased().hasSuffix("_proxy") })
    }

    @Test func connectRequests() {
        func parse(_ text: String) -> ConnectRequest? { ConnectRequest(Data(text.utf8)) }
        #expect(parse("CONNECT a.com:443 HTTP/1.1\r\nProxy-Authorization: Basic x")?.host == "a.com")
        #expect(parse("CONNECT [::1]:80 HTTP/1.1")?.host == "::1")
        #expect(parse("GET http://a.com/ HTTP/1.1") == nil && parse("CONNECT a.com:0 HTTP/1.1") == nil && parse("") == nil)
    }

    @Test func portMappingMessages() {
        #expect([UInt8](NATPMP.request(port: 14082, isTCP: true, lifetime: 3600)) == [0, 2, 0, 0, 0x37, 0x02, 0x37, 0x02, 0, 0, 0x0E, 0x10])
        #expect([UInt8](NATPMP.request(port: 14082, isTCP: false, lifetime: 0)).suffix(6) == [0, 0, 0, 0, 0, 0])
        #expect(NATPMP.resultCode(Data([0, 130, 0, 2, 0, 0, 0, 0]), operation: 2) == 2)
        #expect(NATPMP.resultCode(Data([0, 129, 0, 0]), operation: 2) == nil)
        #expect(UPnP.location("HTTP/1.1 200 OK\r\nLocation: http://192.168.1.1:5000/root.xml\r\n")?.port == 5000)
        #expect(UPnP.location("HTTP/1.1 200 OK\r\nLocation: file:///etc/passwd\r\n") == nil)
        let description = "<service><serviceType>urn:x:Layer3:1</serviceType></service><service><serviceType>urn:schemas-upnp-org:service:WANIPConnection:1</serviceType><controlURL>/ctl</controlURL></service>"
        #expect(UPnP.service(in: description)?.1 == "/ctl")
        #expect(Network.isPrivate("192.168.1.1") && !Network.isPrivate("8.8.8.8"))
    }

    @Test func torznab() throws {
        let source = SearchSource(name: "J", kind: .torznab, address: "http://127.0.0.1:9117/api/v2.0/indexers/all/results/torznab/api?cat=2000")
        let url = try #require(WebSearch.address(for: "a+b & c", source: source, apiKey: "k"))
        #expect(url.query(percentEncoded: true) == "cat=2000&t=search&q=a%2Bb%20%26%20c&apikey=k")
        let xml = """
        <rss><channel><item><title>One &amp; Two</title><link>https://a.com/1.torrent</link><size>42</size><torznab:attr name="seeders" value="7"/><torznab:attr name="magneturl" value="magnet:?xt=urn:btih:\(hash)"/></item>
        <item><title>No link</title></item></channel></rss>
        """
        let results = try TorznabParser.parse(Data(xml.utf8), source: "J")
        #expect(results.count == 1 && results[0].title == "One & Two" && results[0].seeders == 7 && results[0].size == 42 && results[0].address.hasPrefix("magnet:"))
        #expect(throws: TransferIssue.self) { try TorznabParser.parse(Data(#"<error code="100" description="Invalid API Key"/>"#.utf8), source: "J") }
    }

    @Test func jsonTemplates() {
        let data = Data(#"{"response":{"docs":[{"identifier":"a b","title":["First"],"item_size":12},{"title":"no id"}]}}"#.utf8)
        let results = WebSearch.results(data, source: SearchSource.defaults[2])
        #expect(results.map(\.title) == ["First"] && results.first?.size == 12)
        #expect(results.first?.address == "https://archive.org/download/a%20b/a%20b_archive.torrent")
    }

    @Test func versionsAndChecksums() {
        #expect(EngineLocator.parseVersion(.aria2, "aria2 version 1.37.0\nCopyright") == "1.37.0")
        #expect(EngineLocator.parseVersion(.ytDlp, "2026.12.12") == "2026.12.12")
        #expect(EngineLocator.parseVersion(.ffmpeg, "ffmpeg version 9.1 Copyright (c)") == "9.1")
        #expect(EngineLocator.parseVersion(.ffmpeg, "command not found") == nil)
        #expect(EngineInstaller.checksum(of: "yt-dlp_macos", in: "aa  yt-dlp\nbb  yt-dlp_macos\ncc  yt-dlp_macos.zip") == "bb")
    }

    @Test @MainActor func loginsLeaveTheAddress() {
        var address = "https://me:secret@example.com/file.zip?x=1"
        let login = TransferCenter.extractLogin(&address)
        #expect(address == "https://example.com/file.zip?x=1" && login?.user == "me" && login?.password == "secret")
        var magnet = "magnet:?xt=urn:btih:\(hash)"
        #expect(TransferCenter.extractLogin(&magnet) == nil)
    }

    @Test @MainActor func clipboardIgnoresOrdinaryPages() {
        #expect(ClipboardMonitor.downloadable("https://example.com/article").isEmpty)
        #expect(ClipboardMonitor.downloadable("https://example.com/a.zip").count == 1)
        #expect(ClipboardMonitor.downloadable("my password").isEmpty)
    }
}

/// Opened from Finder, aria2c would hang on ~/.netrc until the user lets it read that file.
@Test func aria2LeavesTheUsersLoginsAlone() {
    let options = Aria2Options.launch(Settings(), support: SupportFolder(url: URL(filePath: "/tmp/x")), port: 1, secret: "s", torrentPort: 2, parent: 3)
    #expect(options["no-netrc"] == "true")
}
