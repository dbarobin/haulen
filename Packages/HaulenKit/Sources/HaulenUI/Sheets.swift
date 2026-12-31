import HaulenCore
import HaulenEngine
import SwiftUI

struct SheetFrame<Content: View, Buttons: View>: View {
    let title: String
    let symbol: String
    var width: CGFloat = 560
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label { Text(title).font(.system(size: 16, weight: .semibold)) } icon: { Image(systemName: symbol).foregroundStyle(Theme.brand) }
            content
            HStack(spacing: 8) { Spacer(); buttons }
        }
        .padding(20).frame(width: width)
    }
}

/// A label on the left and a control on the right.
struct FormRow<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).font(.system(size: 13)).foregroundStyle(Theme.secondary).frame(width: 96, alignment: .trailing)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The tags a download gets: by the rules until the user picks some.
struct TagChooser: View {
    let tags: [DownloadTag]
    let automatic: [UUID]
    @Binding var chosen: [UUID]?

    var body: some View {
        let current = chosen ?? automatic
        HStack(spacing: 6) {
            ForEach(tags) { tag in
                let isOn = current.contains(tag.id)
                Button { chosen = isOn ? current.filter { $0 != tag.id } : current + [tag.id] } label: {
                    HStack(spacing: 5) { TagDot(color: tag.color.color, size: 7); Text(title(of: tag)).font(.system(size: 12)).lineLimit(1) }
                        .foregroundStyle(isOn ? Theme.ink : Theme.secondary)
                        .padding(.horizontal, 9).frame(height: 24)
                        .background(isOn ? tag.color.color.opacity(0.16) : Theme.raised, in: Capsule())
                        .overlay { if isOn { Capsule().inset(by: 0.5).stroke(tag.color.color.opacity(0.6), lineWidth: 1) } }
                }
                .buttonStyle(.plain).fixedSize().accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }
}

struct NewTaskSheet: View {
    let model: AppModel
    @State var text: String
    @State private var name = ""
    @State private var folder: String?
    @State private var tags: [UUID]?
    @State private var options = TransferOptions()
    @State private var connections = 0
    @State private var password = ""
    @State private var showsAdvanced = false
    @State private var torrents: [String: (data: Data, info: TorrentInfo)] = [:]
    @State private var files: [TorrentFile] = []

    private var links: [RecognizedLink] { if case .links(let links) = InputRecognizer.recognize(text) { links } else { [] } }
    private var single: RecognizedLink? { links.count == 1 ? links.first : nil }
    private var info: TorrentInfo? { single.flatMap { torrents[$0.address]?.info } }

    private var automaticTags: [UUID] {
        guard let link = single else { return [] }
        let title = name.isEmpty ? (info?.name ?? link.suggestedName) : name
        var task = DownloadTask(kind: link.kind == .file || link.kind == .page ? .file : .torrent, source: link.address, name: title, folder: "")
        task.files = files
        return model.tags.matching(task.subject)
    }

    private var checksumIsWrong: Bool { options.checksum.map { !$0.isEmpty && Aria2Options.checksum($0) == nil } ?? false }

    var body: some View {
        SheetFrame(title: tr("new.title"), symbol: "arrow.down.circle") {
            VStack(alignment: .leading, spacing: 12) {
                editor
                if let single {
                    if let info, info.files.count > 1 { torrentFiles(info) }
                    else if single.kind == .file || single.kind == .page { FormRow(title: tr("new.name")) { TextInput(title: tr("new.name"), text: $name, prompt: single.suggestedName) } }
                }
                FormRow(title: tr("new.tags")) { TagChooser(tags: model.tags, automatic: automaticTags, chosen: $tags) }
                FormRow(title: tr("new.folder")) { FolderField(path: folder ?? model.settings.value.folder(for: tags ?? automaticTags)) { folder = $0 } }
                if single?.kind == .file || single?.kind == .page || links.count > 1 { advanced }
            }
        } buttons: {
            if let single, single.kind == .page || single.kind == .file, single.address.hasPrefix("http") {
                Button(tr("new.asMedia")) { model.dismissSheet(); model.present(.media(single.address)) }.buttonStyle(QuietButtonStyle())
            }
            Button(tr("common.cancel")) { model.dismissSheet() }.buttonStyle(QuietButtonStyle()).keyboardShortcut(.cancelAction)
            Button(tr("new.later")) { add(startsNow: false) }.buttonStyle(QuietButtonStyle()).disabled(links.isEmpty || checksumIsWrong)
            Button(tr("new.start")) { add(startsNow: true) }.buttonStyle(BrandButtonStyle()).keyboardShortcut(.defaultAction).disabled(links.isEmpty || checksumIsWrong)
        }
        .onAppear(perform: readTorrents)
        .onChange(of: text) { readTorrents() }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextEditor(text: $text).font(.system(size: 12, design: .monospaced)).scrollContentBackground(.hidden)
                .frame(height: links.count > 1 ? 110 : 54).padding(6)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).strokeBorder(Theme.border, lineWidth: 0.5))
                .overlay(alignment: .topLeading) { if text.isEmpty { Text(tr("new.placeholder")).font(.system(size: 12)).foregroundStyle(Theme.secondary).padding(.horizontal, 12).padding(.vertical, 7).allowsHitTesting(false) } }
                .accessibilityLabel(tr("new.placeholder"))
            HStack {
                Text(links.isEmpty ? (text.isEmpty ? tr("new.hint") : tr("new.nothing")) : tr("new.count", links.count)).foregroundStyle(links.isEmpty && !text.isEmpty ? Theme.amber : Theme.secondary)
                Spacer()
                Button(tr("new.openTorrent")) { if let url = Panels.file(extensions: ["torrent"], in: torrentFolder) { text = (text.isEmpty ? "" : text + "\n") + url.path(percentEncoded: false) } }
                    .buttonStyle(.plain).foregroundStyle(Theme.brand)
            }
            .font(.system(size: 11)).monospacedDigit()
        }
    }

    private var torrentFolder: URL? { model.settings.value.torrents.torrentFolder.map { URL(filePath: $0.expandedPath) } }

    private func torrentFiles(_ info: TorrentInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(info.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer()
                Text(tr("new.selected", files.filter(\.selected).count, files.count, Format.bytes(files.filter(\.selected).reduce(0) { $0 + $1.length }))).font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.secondary)
            }
            FileTree(files: files) { files = $0 }.frame(height: 150).padding(.top, 6).card()
        }
    }

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(Theme.spring) { showsAdvanced.toggle() } } label: {
                HStack(spacing: 5) { Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).rotationEffect(.degrees(showsAdvanced ? 90 : 0)); Text(tr("new.advanced")).font(.system(size: 12, weight: .medium)) }.foregroundStyle(Theme.secondary).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showsAdvanced {
                FormRow(title: tr("new.connections")) { StepperField(title: tr("new.connections"), value: $connections, range: 1...16) }
                FormRow(title: tr("proxy.user")) { HStack { TextInput(title: tr("proxy.user"), text: text(\.user)); TextInput(title: tr("proxy.password"), text: $password, isSecure: true, prompt: tr("proxy.password")) } }
                FormRow(title: "Referer") { TextInput(title: "Referer", text: text(\.referer), prompt: "https://") }
                FormRow(title: "User-Agent") { TextInput(title: "User-Agent", text: text(\.userAgent), prompt: tr("new.default")) }
                if single != nil {
                    FormRow(title: tr("new.checksum")) {
                        VStack(alignment: .leading, spacing: 3) {
                            TextInput(title: tr("new.checksum"), text: text(\.checksum), prompt: "SHA-256 / SHA-1 / MD5")
                            if checksumIsWrong { Text(tr("new.checksumWrong")).font(.system(size: 11)).foregroundStyle(Theme.amber) }
                        }
                    }
                }
            }
        }
        .onAppear { if connections == 0 { connections = model.settings.value.engines.connections } }
    }

    private func text(_ path: WritableKeyPath<TransferOptions, String?>) -> Binding<String> {
        Binding(get: { options[keyPath: path] ?? "" }, set: { options[keyPath: path] = $0.isEmpty ? nil : $0 })
    }

    private func readTorrents() {
        for link in links where link.kind == .torrentFile && torrents[link.address] == nil {
            if let data = try? Data(contentsOf: URL(filePath: link.address)), let info = TorrentInfo(data: data) { torrents[link.address] = (data, info) }
        }
        if let info, files.map(\.path) != info.files.map(\.path) { files = info.files }
    }

    private func add(startsNow: Bool) {
        var added = 0
        for link in links {
            var new = NewTransfer(link: link)
            if link.kind == .torrentFile {
                guard let torrent = torrents[link.address] else { model.show(tr("issue.badTorrent"), symbol: "exclamationmark.triangle", isWarning: true); continue }
                new.torrent = torrent.data
                if single != nil { new.files = files }
            }
            if single != nil, !name.isEmpty { new.name = name }
            new.folder = folder
            new.tags = tags
            new.options = options
            if connections == model.settings.value.engines.connections || connections == 0 { new.options.connections = nil } else { new.options.connections = connections }
            if single == nil { new.options.checksum = nil }
            new.password = password
            new.startsNow = startsNow
            model.center.add(new)
            if link.kind == .torrentFile { model.disposeOfTorrentFile(link.address) }
            added += 1
        }
        model.didAdd(added)
        model.dismissSheet()
    }
}

/// Which files of a magnet link to download, once its contents are known.
struct FilesSheet: View {
    let model: AppModel
    let id: UUID
    @State private var files: [TorrentFile] = []

    var body: some View {
        SheetFrame(title: tr("files.title"), symbol: "checklist") {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.center[id]?.name ?? "").font(.system(size: 13, weight: .medium)).lineLimit(1)
                FileTree(files: files) { files = $0 }.frame(height: 260).padding(.top, 8).card()
                Text(tr("new.selected", files.filter(\.selected).count, files.count, Format.bytes(files.filter(\.selected).reduce(0) { $0 + $1.length }))).font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.secondary)
            }
        } buttons: {
            Button(tr("files.later")) { model.dismissSheet() }.buttonStyle(QuietButtonStyle()).keyboardShortcut(.cancelAction)
            Button(tr("files.start")) { model.center.choose(files: files, for: id); model.dismissSheet() }.buttonStyle(BrandButtonStyle()).keyboardShortcut(.defaultAction)
        }
        .onAppear { files = model.center[id]?.files ?? [] }
    }
}

struct PasswordSheet: View {
    let model: AppModel
    let id: UUID
    @State private var user = ""
    @State private var password = ""

    var body: some View {
        SheetFrame(title: tr("password.title", URL(string: model.center[id]?.source ?? "")?.host() ?? ""), symbol: "key", width: 420) {
            VStack(alignment: .leading, spacing: 10) {
                TextInput(title: tr("proxy.user"), text: $user, prompt: tr("proxy.user"))
                TextInput(title: tr("proxy.password"), text: $password, isSecure: true, prompt: tr("proxy.password"))
                Text(tr("password.hint")).font(.system(size: 11)).foregroundStyle(Theme.secondary)
            }
        } buttons: {
            Button(tr("common.cancel")) { model.dismissSheet() }.buttonStyle(QuietButtonStyle()).keyboardShortcut(.cancelAction)
            Button(tr("password.continue")) { model.center.setPassword(user: user, password: password, for: id); model.dismissSheet() }.buttonStyle(BrandButtonStyle()).keyboardShortcut(.defaultAction).disabled(user.isEmpty)
        }
        .onAppear { user = model.center[id]?.options.user ?? "" }
    }
}

struct CookiePicker: View {
    @Binding var browser: CookieBrowser
    var body: some View {
        Picker(tr("media.cookies"), selection: $browser) {
            Text(tr("media.noCookies")).tag(CookieBrowser.none)
            ForEach(CookieBrowser.allCases.filter { $0 != .none }, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
        }
        .labelsHidden().fixedSize()
    }
}

struct CookiesSheet: View {
    let model: AppModel
    let id: UUID
    @State private var browser = CookieBrowser.safari
    var body: some View {
        SheetFrame(title: tr("cookies.title"), symbol: "person.crop.circle.badge.questionmark", width: 440) {
            VStack(alignment: .leading, spacing: 10) {
                CookiePicker(browser: $browser)
                Text(tr("cookies.hint")).font(.system(size: 12)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } buttons: {
            Button(tr("common.cancel")) { model.dismissSheet() }.buttonStyle(QuietButtonStyle()).keyboardShortcut(.cancelAction)
            Button(tr("password.continue")) { model.center.setCookies(browser, for: id); model.dismissSheet() }.buttonStyle(BrandButtonStyle()).keyboardShortcut(.defaultAction).disabled(browser == .none)
        }
    }
}

// MARK: Media

struct MediaSheet: View {
    enum Load { case loading, ready(MediaInfo), failed(TransferIssue) }
    let model: AppModel
    let address: String
    /// Set for screenshots only.
    var sample: MediaInfo?
    @State private var load = Load.loading
    @State private var request = MediaRequest()
    @State private var isAudio = false
    @State private var audio = AudioFormat.m4a
    @State private var chosen: Set<Int> = []
    @State private var folder: String?
    @State private var tags: [UUID]?
    @State private var attempt = 0

    private var hasFFmpeg: Bool { model.center.hasFFmpeg }

    var body: some View {
        SheetFrame(title: tr("media.title"), symbol: "play.rectangle", width: 600) {
            switch load {
            case .loading:
                VStack(spacing: 12) { ProgressView(); Text(tr("media.loading")).font(.system(size: 13)).foregroundStyle(Theme.secondary) }.frame(maxWidth: .infinity, minHeight: 200)
            case .failed(let issue): failure(issue)
            case .ready(let info): ready(info)
            }
        } buttons: {
            if case .failed = load { Button(tr("media.asFile")) { model.dismissSheet(); model.present(.newTask(Draft(text: address))) }.buttonStyle(QuietButtonStyle()) }
            Button(tr("common.cancel")) { model.dismissSheet() }.buttonStyle(QuietButtonStyle()).keyboardShortcut(.cancelAction)
            if case .ready(let info) = load {
                Button(info.isPlaylist ? tr("media.addMany", chosen.count) : tr("media.download")) { add(info) }.buttonStyle(BrandButtonStyle()).keyboardShortcut(.defaultAction)
                    .disabled((info.isPlaylist && chosen.isEmpty) || info.isLive)
            }
        }
        .task(id: attempt) { await probe() }
    }

    private func probe() async {
        let engines = model.settings.value.engines
        if attempt == 0 {
            request.container = engines.container
            request.height = engines.height > 0 ? engines.height : nil
            request.embedsThumbnail = engines.embedsThumbnail && hasFFmpeg
            request.cookies = engines.cookies
        }
        if let sample { return present(sample) }
        load = .loading
        while model.center.isCheckingEngines { try? await Task.sleep(for: .milliseconds(100)) }
        guard let ytDlp = model.center.ytDlp else { load = .failed(TransferIssue(.ytDlpMissing)); return }
        do { present(try await ytDlp.probe(address, cookies: request.cookies)) }
        catch let issue as TransferIssue { load = .failed(issue) }
        catch {}
    }

    private func present(_ info: MediaInfo) {
        chosen = Set(info.entries.map(\.index))
        if !info.isPlaylist {
            let offered = hasFFmpeg ? info.qualities : info.singleFileQualities
            // The best that does not exceed the preferred quality.
            request.height = offered.first { quality in request.height.map { quality.height <= $0 } ?? true }?.height ?? offered.last?.height
            if info.qualities.isEmpty, info.hasAudioOnly, !info.hasSingleFile { isAudio = true }
            if model.settings.value.engines.embedsSubtitles, hasFFmpeg { request.subtitles = info.subtitles }
        }
        load = .ready(info)
    }

    private func failure(_ issue: TransferIssue) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "questionmark.video").font(.system(size: 30, weight: .light)).foregroundStyle(Theme.bronze)
            Text(tr("issue.\(issue.code.rawValue)")).font(.system(size: 14, weight: .medium))
            Text(tr("issue.\(issue.code.rawValue).hint")).font(.system(size: 12)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            switch issue.fix {
            case .openCookies: HStack { CookiePicker(browser: $request.cookies); Button(tr("fix.retry")) { attempt += 1 }.buttonStyle(QuietButtonStyle()).disabled(request.cookies == .none) }
            case .installEngine, .updateYtDlp, .openEngines: Button(tr("fix.\(issue.fix.rawValue)")) { model.dismissSheet(); model.openSettings(.engines) }.buttonStyle(QuietButtonStyle())
            case .openDiskAccess, .openProxy: Button(tr("fix.\(issue.fix.rawValue)")) { model.fix(issue, for: UUID()) }.buttonStyle(QuietButtonStyle())
            default: Button(tr("fix.retry")) { attempt += 1 }.buttonStyle(QuietButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, minHeight: 200)
    }

    @ViewBuilder private func ready(_ info: MediaInfo) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    Theme.raised
                    if let thumbnail = info.thumbnail { AsyncImage(url: thumbnail) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { Image(systemName: "photo").foregroundStyle(Theme.secondary) } }
                    else { Image(systemName: info.isPlaylist ? "list.and.film" : "film").font(.system(size: 26, weight: .light)).foregroundStyle(Theme.seeding) }
                }
                .frame(width: 144, height: 81).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 5) {
                    Text(info.title).font(.system(size: 14, weight: .medium)).lineLimit(2)
                    HStack(spacing: 6) {
                        if let author = info.author { Text(author).lineLimit(1) }
                        if let duration = info.duration { Text(Format.duration(Int(duration))).monospacedDigit() }
                    }
                    .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    if info.isLive { Pill(text: tr("media.live"), symbol: "dot.radiowaves.left.and.right", color: Theme.amber) }
                }
                Spacer(minLength: 0)
            }
            Segments(values: [false, true], selection: $isAudio) { tr($0 ? "media.audio" : "media.video") }
            if isAudio { audioChoices(info) } else { videoChoices(info) }
            if !hasFFmpeg { ffmpegHint }
            if info.isPlaylist { playlist(info) }
            FormRow(title: tr("media.cookies")) { HStack { CookiePicker(browser: $request.cookies); if request.cookies != .none, sample == nil { Text(tr("media.cookiesHint")).font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(2) } } }
            FormRow(title: tr("new.tags")) { TagChooser(tags: model.tags, automatic: automaticTags(info), chosen: $tags) }
            FormRow(title: tr("new.folder")) { FolderField(path: folder ?? model.settings.value.folder(for: tags ?? automaticTags(info))) { folder = $0 } }
        }
    }

    private func automaticTags(_ info: MediaInfo) -> [UUID] { model.tags.matching(TagSubject(name: info.title, address: info.address, kind: isAudio ? .music : .movie)) }

    @ViewBuilder private func videoChoices(_ info: MediaInfo) -> some View {
        let offered = info.isPlaylist ? [2160, 1440, 1080, 720, 480].map { MediaInfo.Quality(height: $0, bytes: nil, isSingleFile: false) } : (hasFFmpeg ? info.qualities : info.singleFileQualities)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
            if offered.isEmpty || info.isPlaylist { choice(tr("media.best"), info.isPlaylist ? tr("media.upTo") : tr("media.original"), request.height == nil) { request.height = nil } }
            ForEach(offered.prefix(info.isPlaylist ? 4 : 10)) { quality in choice(quality.label, quality.bytes.map { "≈ " + Format.bytes($0) } ?? tr(info.isPlaylist ? "media.upTo" : "media.sizeUnknown"), request.height == quality.height) { request.height = quality.height } }
        }
        if hasFFmpeg {
            FormRow(title: tr("media.container")) { Segments(values: MediaContainer.allCases, selection: $request.container) { $0.rawValue.uppercased() } }
            if !info.subtitles.isEmpty {
                FormRow(title: tr("media.subtitles")) {
                    Menu(request.subtitles.isEmpty ? tr("media.noSubtitles") : request.subtitles.prefix(4).joined(separator: ", ") + (request.subtitles.count > 4 ? "…" : "")) {
                        Button(tr("media.noSubtitles")) { request.subtitles = [] }
                        Button(tr("media.allSubtitles")) { request.subtitles = info.subtitles }
                        Divider()
                        ForEach(info.subtitles.prefix(60), id: \.self) { code in
                            Button { if let index = request.subtitles.firstIndex(of: code) { request.subtitles.remove(at: index) } else { request.subtitles.append(code) } } label: { if request.subtitles.contains(code) { Label(language(code), systemImage: "checkmark") } else { Text(language(code)) } }
                        }
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                }
            }
            if request.container != .webm { FormRow(title: "") { Toggle(tr("media.embedThumbnail"), isOn: $request.embedsThumbnail).toggleStyle(HarborCheckStyle()).font(.system(size: 13)) } }
        }
    }

    private func language(_ code: String) -> String { L10n.shared.locale.localizedString(forIdentifier: code).map { "\($0) (\(code))" } ?? code }

    private func audioChoices(_ info: MediaInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ForEach(AudioFormat.allCases, id: \.self) { format in
                    choice(format.rawValue.uppercased(), format == .m4a ? (info.audioBytes.map { "≈ " + Format.bytes($0) } ?? tr("media.original")) : tr("media.converted"), audio == format) { audio = format }.disabled(format != .m4a && !hasFFmpeg)
                }
            }
            if audio == .flac { Text(tr("media.flacHint")).font(.system(size: 11)).foregroundStyle(Theme.secondary) }
        }
    }

    private func choice(_ title: String, _ detail: String, _ isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(isOn ? Theme.brand : Theme.ink)
                Text(detail).font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity).frame(height: 50)
            .background(isOn ? Theme.brand.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)).card(selected: isOn).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var ffmpegHint: some View {
        HStack(spacing: 10) {
            Image(systemName: "film.stack").foregroundStyle(Theme.amber)
            Text(tr("media.ffmpegHint")).font(.system(size: 12)).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(tr("fix.installEngine")) { model.dismissSheet(); model.openSettings(.engines) }.buttonStyle(QuietButtonStyle())
        }
        .padding(10).background(Theme.amberWash, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    private func playlist(_ info: MediaInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(tr("media.selected", chosen.count, info.entries.count)).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.secondary)
                Spacer()
                Button(tr(chosen.count == info.entries.count ? "media.selectNone" : "media.selectAll")) { chosen = chosen.count == info.entries.count ? [] : Set(info.entries.map(\.index)) }.buttonStyle(.plain).foregroundStyle(Theme.brand).font(.system(size: 12))
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(info.entries) { entry in
                        Toggle(isOn: Binding(get: { chosen.contains(entry.index) }, set: { if $0 { chosen.insert(entry.index) } else { chosen.remove(entry.index) } })) {
                            HStack { Text(verbatim: "\(entry.index)").foregroundStyle(Theme.secondary).frame(width: 28, alignment: .trailing); Text(entry.title).lineLimit(1); Spacer(); if let duration = entry.duration { Text(Format.duration(Int(duration))).foregroundStyle(Theme.secondary) } }.font(.system(size: 12)).monospacedDigit()
                        }
                        .toggleStyle(HarborCheckStyle()).frame(height: 26)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
            }
            .frame(height: 150).card()
        }
    }

    private func add(_ info: MediaInfo) {
        var request = request
        request.audio = isAudio ? audio : nil
        request.singleFile = !hasFFmpeg
        request.thumbnail = info.thumbnail
        request.duration = info.duration
        request.author = info.author
        if isAudio { request.subtitles = [] }
        func make(_ title: String, _ address: String, _ bytes: Int64) -> NewTransfer {
            var new = NewTransfer(link: RecognizedLink(kind: .media, address: address))
            new.name = title
            new.media = request
            new.tags = tags
            new.folder = folder
            new.estimatedBytes = bytes
            return new
        }
        if info.isPlaylist {
            request.thumbnail = nil
            request.duration = nil
            for entry in info.entries where chosen.contains(entry.index) { model.center.add(make(entry.title, entry.address, 0)) }
        } else {
            model.center.add(make(info.title, info.address, (isAudio ? info.audioBytes : info.qualities.first { $0.height == request.height }?.bytes) ?? 0))
        }
        model.didAdd(info.isPlaylist ? chosen.count : 1)
        model.dismissSheet()
    }
}

// MARK: Search results

struct SearchResultsView: View {
    @Bindable var model: AppModel

    var body: some View {
        if let search = model.search {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    IconButton(title: tr("search.back"), symbol: "chevron.left") { model.closeSearch() }
                    Text(verbatim: "“\(search.query)”").font(.system(size: 14, weight: .medium)).lineLimit(1)
                    if search.pending > 0 { ProgressView().controlSize(.small) } else { Text(tr("search.count", search.results.count)).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.secondary) }
                    Spacer()
                    Segments(values: AppModel.SearchScope.allCases, selection: Binding(get: { search.scope }, set: { model.startSearch(search.query, scope: $0) })) { tr("search.\($0.rawValue)") }
                }
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 8)
                ForEach(search.failures, id: \.0) { name, issue in
                    Label(tr("search.failed", name, tr("issue.\(issue.code.rawValue)")), systemImage: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(Theme.amber).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.bottom, 6)
                }
                if search.results.isEmpty, search.pending == 0 { empty } else {
                    ScrollView { LazyVStack(spacing: 8) { ForEach(search.results) { row($0) } }.padding(.horizontal, 16).padding(.vertical, 6) }
                }
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 30, weight: .light)).foregroundStyle(Theme.brand)
            Text(tr("search.empty")).font(.system(size: 15, weight: .medium))
            Button(tr("search.manage")) { model.openSettings(.search) }.buttonStyle(QuietButtonStyle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ result: SearchResult) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Theme.raised
                if let thumbnail = result.thumbnail { AsyncImage(url: thumbnail) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { Color.clear } }
                else { Image(systemName: result.isMedia ? "play.rectangle" : FileKind.torrent.symbol).foregroundStyle(Theme.brand) }
            }
            .frame(width: result.isMedia ? 80 : 42, height: result.isMedia ? 45 : 42).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(result.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                HStack(spacing: 8) {
                    Pill(text: result.sourceName, color: Theme.seeding)
                    if let author = result.author { Text(author).lineLimit(1) }
                    if let duration = result.duration { Text(Format.duration(Int(duration))) }
                    if let size = result.size { Text(Format.bytes(size)) }
                    if let seeders = result.seeders { Label("\(seeders)", systemImage: "leaf").foregroundStyle(seeders > 0 ? Theme.download : Theme.secondary) }
                }
                .font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 0)
            Button(tr("search.add")) {
                if result.isMedia { model.present(.media(result.address)) } else if model.settings.value.general.showsNewTask { model.present(.newTask(Draft(text: result.address))) }
                else if let link = InputRecognizer.link(result.address) { var new = NewTransfer(link: link); new.name = result.title; model.center.add(new); model.show(tr("toast.added", 1)) }
            }
            .buttonStyle(QuietButtonStyle())
        }
        .padding(.horizontal, 12).padding(.vertical, 9).card()
    }
}
