import AppKit
import HaulenCore
import HaulenEngine
import SwiftUI
import UniformTypeIdentifiers

struct EngineCard: View {
    let model: AppModel
    let kind: EngineKind
    var allowsCustomPath = true

    var body: some View {
        let info = model.center.engines[kind], progress = model.center.installing[kind]
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: kind == .aria2 ? "bolt.horizontal" : kind == .ytDlp ? "play.rectangle.on.rectangle" : "film.stack").font(.system(size: 17)).foregroundStyle(Theme.brand)
                .frame(width: 38, height: 38).background(Theme.brand.opacity(0.1), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text(verbatim: kind.executable).font(.system(size: 13, weight: .semibold))
                    if let version = info?.version { Text(verbatim: version).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.secondary).lineLimit(1) }
                    state(info)
                }
                Text(tr("engine.\(kind.rawValue).role")).font(.system(size: 12)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                if let info { Text(verbatim: "\(tr("source.\(info.source.rawValue)")) · \(info.path.abbreviatedPath)").font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(1).truncationMode(.middle).help(info.path.abbreviatedPath) }
                if let progress {
                    HStack { ProgressBar(fraction: progress, color: Theme.brand, isIndeterminate: progress == 0); if progress > 0 { Text(Format.percent(progress)).font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.secondary) } }.padding(.top, 3)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                if progress == nil { action(info) }
                if allowsCustomPath {
                    Menu(tr("engine.more")) {
                        Button(tr("engine.choose")) { if let url = Panels.file() { model.settings.value.engines.customPaths[kind.rawValue] = url.path(percentEncoded: false).abbreviatedPath } }
                        if model.settings.value.engines.customPaths[kind.rawValue] != nil { Button(tr("engine.automatic")) { model.settings.value.engines.customPaths[kind.rawValue] = nil } }
                        if kind != .aria2, info?.source != .managed { Button(tr("engine.installOwn")) { model.install(kind) } }
                        Button(tr("engine.copyBrew")) {
                            ClipboardMonitor.ownText = "brew install \(kind.formula)"
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString("brew install \(kind.formula)", forType: .string); model.show(tr("toast.copied"), symbol: "doc.on.doc")
                        }
                    }
                    .menuStyle(.borderlessButton).fixedSize().font(.system(size: 12))
                }
            }
        }
        .padding(14).card()
    }

    @ViewBuilder private func state(_ info: EngineInfo?) -> some View {
        if model.center.isCheckingEngines { ProgressView().controlSize(.mini) }
        else if let version = model.center.engineUpdates[kind] { Pill(text: tr("engine.update", version), symbol: "arrow.up.circle", color: Theme.active) }
        else if info == nil { Pill(text: tr("engine.missing"), symbol: "circle.dashed", color: Theme.amber) }
        else if info?.isHealthy == false { Pill(text: tr("engine.broken"), symbol: "exclamationmark.circle", color: Theme.bronze) }
        else { Pill(text: tr("engine.ready"), symbol: "checkmark", color: Theme.download) }
    }

    @ViewBuilder private func action(_ info: EngineInfo?) -> some View {
        let isManaged = info?.source == .managed, isBrew = EngineInstaller.method(for: kind) == .homebrew
        if info?.isHealthy != true || (isManaged && model.center.engineUpdates[kind] != nil) {
            Button(tr(info?.isHealthy == true ? "engine.updateNow" : isBrew ? "engine.installBrew" : "engine.install")) { model.install(kind) }.buttonStyle(BrandButtonStyle())
        }
    }
}

struct EnginesPage: View {
    @Bindable var model: AppModel

    var body: some View {
        @Bindable var store = model.settings
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 10) { ForEach(EngineKind.allCases, id: \.self) { EngineCard(model: model, kind: $0) } }
            HStack(alignment: .firstTextBaseline) {
                Text(tr("engine.sources")).font(.system(size: 11)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button(tr("engine.recheck")) { Task { await model.center.refreshEngines(); await model.center.checkEngineUpdates(); if model.center.engineState != .running { await model.center.restartEngine() } } }.buttonStyle(QuietButtonStyle()).disabled(model.center.isCheckingEngines)
            }
            .padding(.top, 8).padding(.bottom, 20).padding(.horizontal, 4)
            SettingsGroup(title: "aria2c") {
                SettingsRow(title: tr("engine.connections"), caption: tr("engine.connections.hint")) { StepperField(title: tr("engine.connections"), value: $store.value.engines.connections, range: 1...16) }
                SettingsRow(title: tr("engine.split"), caption: tr("engine.split.hint")) { HStack { NumberField(title: tr("engine.split"), value: $store.value.engines.minSplitSize, range: 1...1024); Text(verbatim: "MB").foregroundStyle(Theme.secondary) } }
                SettingsRow(title: tr("engine.tries")) { StepperField(title: tr("engine.tries"), value: $store.value.engines.maxTries, range: 1...100) }
                SettingsRow(title: tr("engine.wait")) { HStack { NumberField(title: tr("engine.wait"), value: $store.value.engines.retryWait, range: 0...600); Text(tr("unit.seconds")).foregroundStyle(Theme.secondary) } }
                SettingsRow(title: tr("engine.save"), caption: tr("engine.save.hint")) { HStack { NumberField(title: tr("engine.save"), value: $store.value.engines.saveInterval, range: 10...3600); Text(tr("unit.seconds")).foregroundStyle(Theme.secondary) } }
            }
            SettingsGroup(title: "yt-dlp", footer: tr("engine.js.hint")) {
                SettingsRow(title: tr("engine.quality")) { MenuPicker(title: tr("engine.quality"), values: [0, 2160, 1440, 1080, 720, 480], selection: $store.value.engines.height) { $0 == 0 ? tr("media.best") : $0 == 2160 ? "4K" : "\($0)p" } }
                SettingsRow(title: tr("media.container")) { Segments(values: MediaContainer.allCases, selection: $store.value.engines.container) { $0.rawValue.uppercased() } }
                SwitchRow(tr("engine.subtitles"), isOn: $store.value.engines.embedsSubtitles)
                SwitchRow(tr("media.embedThumbnail"), isOn: $store.value.engines.embedsThumbnail)
                SettingsRow(title: tr("media.cookies"), caption: tr("media.cookiesHint")) { CookiePicker(browser: $store.value.engines.cookies) }
                SettingsRow(title: tr("engine.js"), caption: EngineLocator.jsRuntime(custom: store.value.engines.jsRuntime).map { $0.abbreviatedPath } ?? tr("engine.js.none")) { TextInput(title: tr("engine.js"), text: $store.value.engines.jsRuntime, prompt: tr("engine.js.auto")).frame(width: 230) }
            }
        }
        .task { if model.center.engineUpdates.isEmpty, model.center.engines[.ytDlp]?.source == .managed { await model.center.checkEngineUpdates() } }
    }
}

// MARK: Proxy

struct ProxyPage: View {
    @Bindable var model: AppModel
    @State private var kind = ProxyKind.http
    @State private var password = ""

    var body: some View {
        @Bindable var store = model.settings
        let follows = store.value.proxy.followsSystem
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup { SwitchRow(tr("proxy.system"), caption: tr("proxy.system.hint"), isOn: $store.value.proxy.followsSystem) }
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 3) {
                    ForEach(ProxyKind.allCases, id: \.self) { item in
                        HStack(spacing: 8) {
                            Toggle(isOn: $store.value.proxy[item].isEnabled) { EmptyView() }.toggleStyle(HarborCheckStyle()).accessibilityLabel(name(item))
                            Button { kind = item } label: { Text(name(item)).font(.system(size: 13, weight: kind == item ? .medium : .regular)).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10).frame(height: 32).background(kind == item ? Theme.brand.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                }
                .padding(6).frame(width: 160).card()
                SettingsGroup {
                    SettingsRow(title: tr("proxy.server")) { TextInput(title: tr("proxy.server"), text: $store.value.proxy[kind].host, prompt: "127.0.0.1").frame(width: 230) }
                    SettingsRow(title: tr("proxy.port")) { NumberField(title: tr("proxy.port"), value: $store.value.proxy[kind].port, range: 1...65535, width: 80) }
                    SettingsRow(title: tr("proxy.user")) { TextInput(title: tr("proxy.user"), text: $store.value.proxy[kind].user, prompt: tr("proxy.optional")).frame(width: 230) }
                    SettingsRow(title: tr("proxy.password"), caption: tr("proxy.keychain")) { TextInput(title: tr("proxy.password"), text: $password, isSecure: true, prompt: tr("proxy.optional")).frame(width: 230).onSubmit(save) }
                }
                .id(kind)
            }
            .disabled(follows).opacity(follows ? 0.45 : 1)
            if kind == .socks || store.value.proxy.socks.isEnabled { Text(tr("proxy.socks.hint")).font(.system(size: 11)).foregroundStyle(Theme.secondary).padding(.horizontal, 4).padding(.bottom, 18).fixedSize(horizontal: false, vertical: true) }
            SettingsGroup(title: tr("proxy.exceptions"), footer: tr("proxy.exceptions.hint")) { TextInput(title: tr("proxy.exceptions"), text: $store.value.proxy.exceptions, prompt: "example.com, localhost, 127.0.0.1") }
            HStack(alignment: .top, spacing: 8) { Image(systemName: "info.circle"); Text(tr("proxy.torrents")).fixedSize(horizontal: false, vertical: true) }.font(.system(size: 11)).foregroundStyle(Theme.amber)
        }
        .onAppear(perform: load)
        .onChange(of: kind) { old, _ in save(for: old); load() }
        .onDisappear(perform: save)
    }

    private func name(_ kind: ProxyKind) -> String { kind == .socks ? "SOCKS5" : kind.rawValue.uppercased() }
    private func load() { password = model.center.secrets.secret(for: kind.secretAccount) ?? "" }
    private func save() { save(for: kind) }
    private func save(for kind: ProxyKind) {
        guard password != model.center.secrets.secret(for: kind.secretAccount) ?? "" else { return }
        if model.center.secrets.setSecret(password, for: kind.secretAccount) { model.center.proxySecretChanged() } else { model.show(tr("proxy.keychainFailed"), symbol: "key", isWarning: true) }
    }
}

// MARK: Torrents

struct TorrentsPage: View {
    enum Tab: String, CaseIterable { case network, peers, files }
    @Bindable var model: AppModel
    @State var tab = Tab.network
    @State private var isRefreshing = false

    var body: some View {
        VStack(spacing: 18) {
            Segments(values: Tab.allCases, selection: $tab) { $0 == .files ? ".torrent" : tr("torrents.\($0.rawValue)") }
            switch tab {
            case .network: network
            case .peers: peers
            case .files: files
            }
        }
    }

    private var network: some View {
        @Bindable var store = model.settings
        return VStack(alignment: .leading, spacing: 0) {
            SettingsGroup(title: tr("torrents.port")) {
                SettingsRow(title: tr("torrents.incoming")) {
                    HStack(spacing: 8) {
                        NumberField(title: tr("torrents.incoming"), value: $store.value.torrents.port, range: 1024...65535, width: 72)
                        Button(tr("torrents.random")) { model.center.randomizePort() }.buttonStyle(QuietButtonStyle())
                    }
                }
                HStack(spacing: 10) {
                    let light = portLight
                    Circle().fill(light.color).frame(width: 9, height: 9).shadow(color: light.color.opacity(0.5), radius: 3)
                    RowLabel(title: tr("port.\(light.key)"), caption: tr("port.\(light.key).hint"))
                    Spacer()
                    Button(tr("torrents.check")) { Task { await model.center.mapPort() } }.buttonStyle(QuietButtonStyle()).disabled(model.center.portState == .checking || model.center.portMapping == .working)
                }
                .frame(minHeight: 28)
                SwitchRow(tr("torrents.randomize"), isOn: $store.value.torrents.randomizesPort)
            }
            SettingsGroup(title: tr("torrents.mapping"), footer: tr("torrents.utp")) {
                SwitchRow("NAT-PMP", isOn: $store.value.torrents.usesNATPMP)
                SwitchRow("UPnP", isOn: $store.value.torrents.usesUPnP)
                HStack(spacing: 8) { Image(systemName: mapping.symbol).foregroundStyle(mapping.color); Text(mapping.text).font(.system(size: 12)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            SettingsGroup(title: tr("torrents.seeding")) {
                SwitchRow(tr("torrents.stopsAtRatio"), isOn: $store.value.torrents.stopsAtRatio)
                SettingsRow(title: tr("torrents.ratio")) { HStack(spacing: 6) { Text(String(format: "%.2f", store.value.torrents.ratio)).font(.system(size: 13, weight: .medium)).monospacedDigit(); Stepper(tr("torrents.ratio"), value: $store.value.torrents.ratio, in: 0.1...100, step: 0.1).labelsHidden() } }.disabled(!store.value.torrents.stopsAtRatio).opacity(store.value.torrents.stopsAtRatio ? 1 : 0.45)
                SwitchRow(tr("torrents.limitsTime"), isOn: $store.value.torrents.limitsSeedTime)
                SettingsRow(title: tr("torrents.minutes")) { HStack { NumberField(title: tr("torrents.minutes"), value: $store.value.torrents.seedMinutes, range: 1...525_600, width: 80); Text(tr("unit.minutes")).foregroundStyle(Theme.secondary) } }.disabled(!store.value.torrents.limitsSeedTime).opacity(store.value.torrents.limitsSeedTime ? 1 : 0.45)
            }
        }
    }

    private var portLight: (key: String, color: Color) {
        switch model.center.portState {
        case .checking: ("checking", Theme.secondary)
        case .idle: ("idle", Theme.Tokens.slate.color)
        case .usedByOther: ("taken", Theme.amberFill)
        case .local: ("local", Theme.amberFill)
        case .mapped: ("mapped", Theme.download)
        case .open: ("open", Theme.download)
        }
    }

    private var mapping: (symbol: String, color: Color, text: String) {
        switch model.center.portMapping {
        case .off: ("circle.dashed", Theme.secondary, tr("mapping.off"))
        case .working: ("arrow.triangle.2.circlepath", Theme.secondary, tr("mapping.working"))
        case .mapped(let method, _): ("checkmark.circle", Theme.download, tr("mapping.mapped", method.rawValue, String(model.center.torrentPort)))
        case .unsupported: ("wifi.router", Theme.amberFill, tr("mapping.unsupported"))
        case .refused(let method, let code): ("wifi.exclamationmark", Theme.amberFill, tr("mapping.refused", method.rawValue, code))
        }
    }

    private var peers: some View {
        @Bindable var store = model.settings
        return VStack(alignment: .leading, spacing: 0) {
            SettingsGroup(title: tr("torrents.finding")) {
                SwitchRow("DHT", caption: tr("torrents.dht"), isOn: $store.value.torrents.usesDHT)
                SwitchRow("PEX", caption: tr("torrents.pex"), isOn: $store.value.torrents.usesPEX)
                SwitchRow("LPD", caption: tr("torrents.lpd"), isOn: $store.value.torrents.usesLPD)
            }
            SettingsGroup(title: tr("torrents.limits"), footer: tr("torrents.zero")) {
                SettingsRow(title: tr("torrents.maxPeers")) { NumberField(title: tr("torrents.maxPeers"), value: $store.value.torrents.maxPeers, range: 1...1000) }
                SettingsRow(title: tr("torrents.upload")) { HStack { NumberField(title: tr("torrents.upload"), value: $store.value.torrents.uploadLimit, range: 0...10_000_000, width: 80); Text(verbatim: "KB/s").foregroundStyle(Theme.secondary) } }
                SettingsRow(title: tr("torrents.uploadEach")) { HStack { NumberField(title: tr("torrents.uploadEach"), value: $store.value.torrents.uploadLimitPerTask, range: 0...10_000_000, width: 80); Text(verbatim: "KB/s").foregroundStyle(Theme.secondary) } }
            }
            SettingsGroup(title: tr("torrents.trackers"), footer: tr("torrents.trackers.hint")) {
                TextEditor(text: $store.value.torrents.trackers).font(.system(size: 12, design: .monospaced)).scrollContentBackground(.hidden).frame(height: 84).accessibilityLabel(tr("torrents.trackers"))
                HStack {
                    TextInput(title: tr("torrents.trackerList"), text: $store.value.torrents.trackerListURL, prompt: tr("torrents.trackerList"))
                    Button(tr("torrents.refresh")) {
                        isRefreshing = true
                        Task {
                            do { model.show(tr("torrents.refreshed", try await model.center.refreshTrackers())) } catch { model.show(tr("torrents.refreshFailed"), symbol: "exclamationmark.triangle", isWarning: true) }
                            isRefreshing = false
                        }
                    }
                    .buttonStyle(QuietButtonStyle()).disabled(isRefreshing || store.value.torrents.trackerListURL.isEmpty)
                }
            }
        }
    }

    private var files: some View {
        @Bindable var store = model.settings
        return VStack(alignment: .leading, spacing: 0) {
            SettingsGroup {
                SettingsRow(title: tr("torrents.afterAdding")) { MenuPicker(title: tr("torrents.afterAdding"), values: HaulenCore.Settings.Torrents.AfterAdding.allCases, selection: $store.value.torrents.afterAdding) { tr("afterAdding.\($0.rawValue)") } }
                SwitchRow(tr("torrents.trash"), caption: tr("torrents.trash.hint"), isOn: $store.value.torrents.trashesTorrentFile)
                SwitchRow(tr("torrents.keepCopy"), isOn: $store.value.torrents.savesTorrentFiles)
                SettingsRow(title: tr("torrents.folder")) { FolderField(path: store.value.torrents.torrentFolder ?? store.value.downloadFolder) { store.value.torrents.torrentFolder = $0 }.frame(width: 300) }.disabled(!store.value.torrents.savesTorrentFiles).opacity(store.value.torrents.savesTorrentFiles ? 1 : 0.45)
            }
            SettingsGroup(title: tr("handlers.title")) { HandlerRow(target: .torrent); HandlerRow(target: .magnet) }
        }
    }
}

// MARK: Default apps

/// Turns Haulen into the app that opens a kind of link, or hands it back to another one.
struct HandlerRow: View {
    enum Target { case magnet, torrent, haulen }
    let target: Target
    @State private var isOurs = false
    @State private var others: [URL] = []

    var body: some View {
        SwitchRow(tr("handlers.\(target)"), caption: isOurs && others.isEmpty && target != .haulen ? tr("handlers.only") : nil, isOn: Binding(get: { isOurs }, set: { set($0) }))
            .disabled((isOurs && others.isEmpty) || target == .haulen)
            .onAppear(perform: read)
    }

    private static let type = UTType(importedAs: "org.bittorrent.torrent")
    private var sample: URL { URL(string: target == .magnet ? "magnet:?xt=urn:btih:0" : "haulen://add")! }

    private func read() {
        let workspace = NSWorkspace.shared, own = Bundle.main.bundleURL.standardizedFileURL
        let current = target == .torrent ? workspace.urlForApplication(toOpen: Self.type) : workspace.urlForApplication(toOpen: sample)
        let all = target == .torrent ? workspace.urlsForApplications(toOpen: Self.type) : workspace.urlsForApplications(toOpen: sample)
        isOurs = current.flatMap { Bundle(url: $0)?.bundleIdentifier } == Links.bundleID
        others = all.filter { $0.standardizedFileURL != own && Bundle(url: $0)?.bundleIdentifier != Links.bundleID }
    }

    private func set(_ isOn: Bool) {
        guard let app = isOn ? Bundle.main.bundleURL : others.first else { return }
        Task {
            if target == .torrent { try? await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: Self.type) } else { try? await NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: "magnet") }
            read()
        }
    }
}

// MARK: Browsers

struct BrowsersPage: View {
    @Bindable var model: AppModel
    private struct Browser: Identifiable { let name: String, id: String, symbol: String, isChromium: Bool }
    private static let browsers = [
        Browser(name: "Safari", id: "com.apple.Safari", symbol: "safari", isChromium: false),
        Browser(name: "Google Chrome", id: "com.google.Chrome", symbol: "circle.circle", isChromium: true),
        Browser(name: "Firefox", id: "org.mozilla.firefox", symbol: "flame", isChromium: false),
        Browser(name: "Opera", id: "com.operasoftware.Opera", symbol: "circle", isChromium: true),
    ]

    var body: some View {
        @Bindable var store = model.settings
        VStack(alignment: .leading, spacing: 0) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                ForEach(Self.browsers) { browser in
                    let isInstalled = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.id) != nil
                    HStack(spacing: 12) {
                        Image(systemName: browser.symbol).font(.system(size: 20, weight: .light)).symbolRenderingMode(.palette).foregroundStyle(Theme.brand, Theme.active)
                            .frame(width: 42, height: 42).background(Theme.brand.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: browser.name).font(.system(size: 13, weight: .medium))
                            Text(tr(isInstalled ? "browsers.installed" : "browsers.notInstalled")).font(.system(size: 11)).foregroundStyle(Theme.secondary)
                        }
                        Spacer(minLength: 0)
                        Button(tr("browsers.install")) { NSWorkspace.shared.open(Links.extensions) }.buttonStyle(QuietButtonStyle(color: Theme.brand)).disabled(!isInstalled)
                    }
                    .padding(12).card()
                }
            }
            Text(tr("browsers.hint")).font(.system(size: 11)).foregroundStyle(Theme.secondary).padding(.horizontal, 4).padding(.top, 8).padding(.bottom, 20).fixedSize(horizontal: false, vertical: true)
            SettingsGroup(title: tr("browsers.links")) { SwitchRow(tr("general.browserLinks"), caption: tr("general.browserLinks.hint"), isOn: $store.value.general.acceptsBrowserLinks) }
            SettingsGroup(title: tr("handlers.title"), footer: tr("handlers.hint")) { HandlerRow(target: .magnet); HandlerRow(target: .torrent); HandlerRow(target: .haulen) }
        }
    }
}

// MARK: Search sources

struct SearchPage: View {
    @Bindable var model: AppModel
    @State private var editing: SearchSource?

    var body: some View {
        @Bindable var store = model.settings
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup(title: tr("sources.title"), footer: tr("sources.hint")) {
                ForEach($store.value.searchSources) { $source in
                    HStack(spacing: 11) {
                        Text(verbatim: String(source.name.prefix(1)).uppercased()).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(Theme.brand).frame(width: 28, height: 28).background(Theme.brand.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(source.name).font(.system(size: 13))
                            Text(tr("sources.kind.\(source.kind.rawValue)") + (source.kind == .media ? "" : " · " + (URL(string: source.address.replacingOccurrences(of: "{query}", with: "q"))?.host() ?? ""))).font(.system(size: 11)).foregroundStyle(Theme.secondary)
                        }
                        Spacer()
                        IconButton(title: tr("sources.up"), symbol: "chevron.up", size: 24) { move(source.id, -1) }.disabled(store.value.searchSources.first?.id == source.id)
                        IconButton(title: tr("sources.down"), symbol: "chevron.down", size: 24) { move(source.id, 1) }.disabled(store.value.searchSources.last?.id == source.id)
                        IconButton(title: tr("sources.edit"), symbol: "pencil", size: 24) { editing = source }
                        Toggle(isOn: $source.isEnabled) { EmptyView() }.toggleStyle(HarborToggleStyle()).fixedSize().accessibilityLabel(source.name)
                    }
                }
            }
            HStack(spacing: 8) {
                Button(tr("sources.addTorznab")) { editing = SearchSource(name: "", kind: .torznab, address: "") }.buttonStyle(BrandButtonStyle())
                Button(tr("sources.addJSON")) { editing = SearchSource(name: "", kind: .json, address: "", template: .init(items: "", title: "title", link: "link")) }
                Spacer()
                Button(tr("sources.import")) { importSources() }
                Button(tr("sources.export")) { if let data = try? SearchSource.export(store.value.searchSources) { Panels.save(data, name: "haulen-search.json") } }
            }
            .buttonStyle(QuietButtonStyle())
        }
        .sheet(item: $editing) { source in SourceEditor(model: model, source: source) { editing = nil }.harbor().background(Theme.background) }
    }

    private func move(_ id: UUID, _ delta: Int) {
        var sources = model.settings.value.searchSources
        guard let index = sources.firstIndex(where: { $0.id == id }), sources.indices.contains(index + delta) else { return }
        sources.swapAt(index, index + delta)
        withAnimation(Theme.spring) { model.settings.value.searchSources = sources }
    }

    private func importSources() {
        guard let url = Panels.file(extensions: ["json"]), let data = try? Data(contentsOf: url) else { return }
        let new = (try? SearchSource.import(data)) ?? []
        let known = Set(model.settings.value.searchSources.map(\.address))
        let added = new.filter { !known.contains($0.address) }
        model.settings.value.searchSources += added
        if new.isEmpty { model.show(tr("sources.importFailed"), symbol: "exclamationmark.triangle", isWarning: true) } else { model.show(tr("sources.imported", added.count)) }
    }
}

private struct SourceEditor: View {
    let model: AppModel
    @State var source: SearchSource
    let close: () -> Void
    @State private var key = ""

    private var isNew: Bool { !model.settings.value.searchSources.contains { $0.id == source.id } }

    var body: some View {
        SheetFrame(title: tr(isNew ? "sources.new" : "sources.edit"), symbol: "magnifyingglass", width: 540) {
            VStack(alignment: .leading, spacing: 10) {
                FormRow(title: tr("sources.name")) { TextInput(title: tr("sources.name"), text: $source.name) }
                FormRow(title: tr(source.kind == .media ? "sources.prefix" : "sources.address")) { TextInput(title: tr("sources.address"), text: $source.address, prompt: source.kind == .torznab ? "http://127.0.0.1:9117/…/results/torznab/api" : source.kind == .json ? "https://example.com/search?q={query}" : "ytsearch") }
                if source.kind == .torznab { FormRow(title: tr("sources.key")) { VStack(alignment: .leading, spacing: 3) { TextInput(title: tr("sources.key"), text: $key, isSecure: true); Text(tr("proxy.keychain")).font(.system(size: 11)).foregroundStyle(Theme.secondary) } } }
                if source.kind == .json {
                    field("sources.items", \.items, "response.docs")
                    field("sources.titleField", \.title, "title")
                    field("sources.linkField", \.link, "https://…/{id}.torrent")
                    optional("sources.sizeField", \.size)
                    optional("sources.seedersField", \.seeders)
                    Text(tr("sources.template.hint")).font(.system(size: 11)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        } buttons: {
            if !isNew {
                Button(tr("sources.delete")) { model.center.secrets.setSecret(nil, for: source.secretAccount); model.settings.value.searchSources.removeAll { $0.id == source.id }; close() }.buttonStyle(QuietButtonStyle(color: Theme.bronze, fill: Theme.bronzeWash))
                Spacer()
            }
            Button(tr("common.cancel"), action: close).buttonStyle(QuietButtonStyle()).keyboardShortcut(.cancelAction)
            Button(tr("common.save"), action: save).buttonStyle(BrandButtonStyle()).keyboardShortcut(.defaultAction).disabled(!source.isValid)
        }
        .onAppear { if source.kind == .torznab { key = model.center.secrets.secret(for: source.secretAccount) ?? "" } }
    }

    private func field(_ title: String, _ path: WritableKeyPath<SearchSource.Template, String>, _ prompt: String) -> some View {
        FormRow(title: tr(title)) { TextInput(title: tr(title), text: Binding(get: { source.template?[keyPath: path] ?? "" }, set: { source.template?[keyPath: path] = $0 }), prompt: prompt) }
    }

    private func optional(_ title: String, _ path: WritableKeyPath<SearchSource.Template, String?>) -> some View {
        FormRow(title: tr(title)) { TextInput(title: tr(title), text: Binding(get: { source.template?[keyPath: path] ?? "" }, set: { source.template?[keyPath: path] = $0.isEmpty ? nil : $0 }), prompt: tr("proxy.optional")) }
    }

    private func save() {
        if source.kind == .torznab { model.center.secrets.setSecret(key, for: source.secretAccount) }
        if let index = model.settings.value.searchSources.firstIndex(where: { $0.id == source.id }) { model.settings.value.searchSources[index] = source } else { model.settings.value.searchSources.append(source) }
        close()
    }
}

// MARK: Support and about

struct DonationPage: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "cup.and.saucer").font(.system(size: 40, weight: .light)).foregroundStyle(Theme.brand)
                .frame(width: 104, height: 104).background(Theme.brand.opacity(0.09), in: Circle())
            Text(tr("donate.title")).font(.system(size: 18, weight: .semibold))
            Text(tr("donate.hint")).font(.system(size: 13)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
            HStack(spacing: 10) {
                Button { NSWorkspace.shared.open(Links.sponsors) } label: { Label(tr("donate.sponsor"), systemImage: "arrow.up.right") }.buttonStyle(BrandButtonStyle())
                Button { NSWorkspace.shared.open(Links.donation) } label: { Label(tr("donate.action"), systemImage: "arrow.up.right") }.buttonStyle(QuietButtonStyle())
            }
            Text(verbatim: "github.com/sponsors/dbarobin · ko-fi.com/robinwen").font(.system(size: 12)).foregroundStyle(Theme.secondary).textSelection(.enabled)
            SettingsGroup(title: tr("donate.other")) {
                SettingsRow(title: tr("donate.star"), caption: tr("donate.star.hint")) { Button(tr("about.repository")) { NSWorkspace.shared.open(Links.repository) }.buttonStyle(QuietButtonStyle()) }
                SettingsRow(title: tr("donate.report"), caption: tr("donate.report.hint")) { Button(tr("general.feedback")) { NSWorkspace.shared.open(Links.issues) }.buttonStyle(QuietButtonStyle()) }
            }
            .padding(.top, 16)
        }
        .frame(maxWidth: .infinity).padding(.top, 20)
    }
}

struct AboutPage: View {
    let model: AppModel
    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 104, height: 104).accessibilityHidden(true)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: "Haulen").font(.system(size: 26, weight: .semibold))
                Text(tr("about.version", UpdateChecker.version)).font(.system(size: 13)).monospacedDigit().foregroundStyle(Theme.secondary)
            }
            .padding(.top, 6)
            Text(tr("about.meaning")).font(.system(size: 13)).foregroundStyle(Theme.secondary).padding(.top, 4).padding(.bottom, 20)
            SettingsGroup {
                SettingsRow(title: tr("about.updates"), caption: updateText) {
                    if case .available(_, let page) = model.updates.state { Button(tr("about.get")) { NSWorkspace.shared.open(page) }.buttonStyle(BrandButtonStyle()) }
                    Button(tr("about.check")) { Task { await model.updates.check(model.center.webSession()) } }.buttonStyle(QuietButtonStyle()).disabled(model.updates.state == .checking)
                }
                SettingsRow(title: tr("privacy.title"), caption: tr("about.privacy")) { EmptyView() }
                SettingsRow(title: tr("about.license"), caption: tr("about.mit")) { Button(tr("about.licenseButton")) { NSWorkspace.shared.open(Links.license) }.buttonStyle(QuietButtonStyle()) }
                SettingsRow(title: tr("about.source"), caption: "github.com/dbarobin/haulen") {
                    Button(tr("general.feedback")) { NSWorkspace.shared.open(Links.issues) }.buttonStyle(QuietButtonStyle())
                    Button(tr("about.repository")) { NSWorkspace.shared.open(Links.repository) }.buttonStyle(QuietButtonStyle())
                }
            }
            SettingsGroup(title: tr("about.thanks"), footer: tr("about.thanks.hint")) {
                credit("aria2", "GPL-2.0", "https://aria2.github.io")
                credit("yt-dlp", "Unlicense", "https://github.com/yt-dlp/yt-dlp")
                credit("FFmpeg", "LGPL-2.1 / GPL-2.0", "https://ffmpeg.org")
            }
            Text(verbatim: "Copyright © 2026 Robin Wen").font(.system(size: 11)).foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var updateText: String {
        switch model.updates.state {
        case .idle: tr("about.updatesIdle")
        case .checking: tr("about.checking")
        case .upToDate: tr("about.upToDate")
        case .available(let version, _): tr("about.available", version)
        case .failed: tr("about.updateFailed")
        }
    }

    private func credit(_ name: String, _ license: String, _ address: String) -> some View {
        SettingsRow(title: name, caption: license) { IconButton(title: address, symbol: "arrow.up.right") { NSWorkspace.shared.open(URL(string: address)!) } }
    }
}
