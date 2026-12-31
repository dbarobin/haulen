import HaulenCore
import HaulenEngine
import SwiftUI

/// The tags on the right, with the number of downloads each has.
struct TagsPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "tag.fill").font(.system(size: 11)).foregroundStyle(Theme.brand)
                Text(tr("main.tags")).font(.system(size: 12, weight: .semibold))
                Spacer()
                IconButton(title: tr("tags.manage"), symbol: "slider.horizontal.3", size: 24) { model.openSettings(.tags) }
                IconButton(title: tr("tags.hide"), symbol: "sidebar.trailing", size: 24) { withAnimation(Theme.spring) { model.showsTags = false } }
            }
            .padding(.leading, 14).padding(.trailing, 8).padding(.top, 13).padding(.bottom, 8)
            ScrollView {
                VStack(spacing: 2) {
                    row(nil, tr("filter.all"), Theme.brand, model.center.tasks.count)
                    ForEach(model.tags) { tag in
                        row(tag.id, title(of: tag), tag.color.color, model.count(tag: tag.id))
                            .dropDestination(for: String.self) { items, _ in
                                let ids = items.compactMap(UUID.init(uuidString:)).filter { model.center[$0] != nil }
                                for id in ids { if let task = model.center[id], !task.tags.contains(tag.id) { model.center.setTags([tag.id] + task.tags, for: id) } }
                                if !ids.isEmpty { model.show(tr("toast.tagged", title(of: tag)), symbol: "tag") }
                                return !ids.isEmpty
                            }
                    }
                }
                .padding(.horizontal, 8)
            }
            Text(tr("tags.dragHint")).font(.system(size: 11)).foregroundStyle(Theme.secondary).padding(14).fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 196)
        // By default it would reach up into the title bar, over the search field.
        .background(.ultraThinMaterial, ignoresSafeAreaEdges: [])
        .overlay(alignment: .leading) { Rectangle().fill(Theme.border).frame(width: 0.5) }
    }

    private func row(_ id: UUID?, _ name: String, _ color: Color, _ count: Int) -> some View {
        let isOn = model.tagFilter == id
        return Button { withAnimation(Theme.spring) { model.tagFilter = isOn ? nil : id; model.search = nil } } label: {
            HStack(spacing: 9) {
                TagDot(color: color, size: 9)
                Text(name).font(.system(size: 13, weight: isOn ? .medium : .regular)).lineLimit(1)
                Spacer(minLength: 4)
                Text(verbatim: "\(count)").font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(count > 0 ? Theme.ink : Theme.secondary.opacity(0.7)).contentTransition(.numericText())
            }
            .padding(.horizontal, 9).frame(height: 30)
            .background(isOn ? Theme.brand.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: Status bar

struct StatusBar: View {
    let model: AppModel
    @State private var showsGauge = false

    var body: some View {
        HStack(spacing: 12) {
            Button { showsGauge.toggle() } label: {
                HStack(spacing: 8) {
                    SpeedGauge(speed: model.center.downloadSpeed, limit: model.center.speed.limits.download).frame(width: 26, height: 26)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(SpeedText.title(model.center.speed)).font(.system(size: 12, weight: .medium)).foregroundStyle(model.center.speed.limits.isUnlimited ? Theme.ink : Theme.amber)
                        if let detail = SpeedText.detail(model.center.speed) { Text(detail).font(.system(size: 10)).monospacedDigit().foregroundStyle(Theme.secondary) }
                    }
                    Image(systemName: "chevron.up").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(tr("settings.smartSpeed"))
            .popover(isPresented: $showsGauge, arrowEdge: .top) { SpeedPopover(model: model) { showsGauge = false }.harbor() }
            Spacer()
            if let state = model.center.scheduleState {
                Button { model.openSettings(.scheduler) } label: { Pill(text: state.title, symbol: state.symbol, color: state == .off ? Theme.secondary : state.color) }.buttonStyle(.plain).help(tr("settings.scheduler"))
            }
            SpeedReadout(symbol: "arrow.down", speed: model.center.downloadSpeed, color: Theme.download)
            SpeedReadout(symbol: "arrow.up", speed: model.center.uploadSpeed, color: Theme.seeding)
        }
        .padding(.horizontal, 14).frame(height: 40)
        .background(.ultraThinMaterial, ignoresSafeAreaEdges: [])
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 0.5) }
    }
}

struct SpeedReadout: View {
    let symbol: String
    let speed: Int64
    let color: Color
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(speed > 0 ? color : Theme.secondary.opacity(0.6))
            Text(Format.speed(speed)).font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(speed > 0 ? Theme.ink : Theme.secondary).contentTransition(.numericText())
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tr(symbol == "arrow.down" ? "speed.download" : "speed.upload"))
    }
}

@MainActor
enum SpeedText {
    static func title(_ decision: SpeedDecision) -> String {
        switch decision.reason {
        case .unlimited: tr("speed.unlimited")
        case .preset: tr("speed.limited")
        case .app(let name): tr("speed.limitedBy", name)
        case .time: tr("speed.limitedByTime")
        }
    }
    static func detail(_ decision: SpeedDecision) -> String? { decision.limits.isUnlimited ? nil : limits(decision.limits) }
    static func limits(_ limits: SpeedLimits) -> String {
        "↓ \(limits.download > 0 ? Format.speed(limits.download) : "∞")   ↑ \(limits.upload > 0 ? Format.speed(limits.upload) : "∞")"
    }
}

/// An open ring from indigo over teal to amber. With a limit the needle shows how much of it is used,
/// otherwise the speed on a logarithmic scale up to 100 MB/s.
struct SpeedGauge: View {
    let speed: Int64
    let limit: Int64

    static func position(speed: Int64, limit: Int64) -> Double {
        guard speed > 0 else { return 0 }
        if limit > 0 { return min(1, Double(speed) / Double(limit)) }
        return min(1, max(0, log10(Double(speed) / 1000) / 5))
    }

    var body: some View {
        let position = Self.position(speed: speed, limit: limit)
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height), line = size * 0.13
            ZStack {
                arc(1).stroke(Theme.off, style: StrokeStyle(lineWidth: line, lineCap: .round))
                arc(max(0.02, position)).stroke(AngularGradient(colors: Theme.gauge, center: .center, startAngle: .degrees(0), endAngle: .degrees(270)), style: StrokeStyle(lineWidth: line, lineCap: .round))
                Capsule().fill(Theme.ink).frame(width: size * 0.07, height: size * 0.34).offset(y: -size * 0.13).rotationEffect(.degrees(-135 + 270 * position))
                Circle().fill(Theme.ink).frame(width: size * 0.14)
            }
            .rotationEffect(.degrees(0)).padding(line / 2).animation(.spring(response: 0.6, dampingFraction: 0.8), value: position)
        }
        .aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
    }

    private func arc(_ end: Double) -> some Shape { Circle().trim(from: 0, to: 0.75 * end).rotation(.degrees(135)) }
}

struct SpeedPopover: View {
    @Bindable var model: AppModel
    let close: () -> Void

    var body: some View {
        @Bindable var store = model.settings
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 14) {
                SpeedGauge(speed: model.center.downloadSpeed, limit: model.center.speed.limits.download).frame(width: 58, height: 58)
                VStack(alignment: .leading, spacing: 2) {
                    Text(SpeedText.title(model.center.speed)).font(.system(size: 14, weight: .semibold))
                    Text(verbatim: "↓ \(Format.speed(model.center.downloadSpeed))   ↑ \(Format.speed(model.center.uploadSpeed))").font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.secondary)
                }
            }
            .padding(.bottom, 8)
            option(.unlimited, "infinity", tr("speed.unlimited"), nil)
            option(.preset, "tortoise", tr("speed.preset"), SpeedText.limits(model.settings.value.smartSpeed.limits))
            option(.automatic, "wand.and.stars", tr("speed.automatic"), tr("speed.automaticHint"))
            Divider().padding(.vertical, 6)
            Text(tr("speed.quick")).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.secondary)
            SpeedSlider(title: tr("speed.download"), value: $store.value.smartSpeed.limits.download)
            SpeedSlider(title: tr("speed.upload"), value: $store.value.smartSpeed.limits.upload)
            Button(tr("speed.more")) { close(); model.openSettings(.smartSpeed) }.buttonStyle(.plain).foregroundStyle(Theme.brand).font(.system(size: 12, weight: .medium)).padding(.top, 6)
        }
        .padding(16).frame(width: 340)
    }

    private func option(_ mode: SpeedMode, _ symbol: String, _ title: String, _ detail: String?) -> some View {
        let isOn = model.settings.value.smartSpeed.mode == mode
        return Button { withAnimation(Theme.spring) { model.settings.value.smartSpeed.mode = mode } } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 20).foregroundStyle(isOn ? Theme.brand : Theme.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: isOn ? .medium : .regular))
                    if let detail { Text(detail).font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.secondary) }
                }
                Spacer()
                if isOn { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.brand) }
            }
            .padding(.horizontal, 9).padding(.vertical, 7)
            .background(isOn ? Theme.brand.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A speed on a logarithmic slider, with a number and unit next to it. All the way right is no limit.
struct SpeedSlider: View {
    let title: String
    @Binding var value: Int64
    @State private var usesMegabytes = false

    private static let low = 3.0, high = 8.0
    private var position: Binding<Double> {
        Binding(get: { value <= 0 ? Self.high : min(Self.high, max(Self.low, log10(Double(value)))) }, set: { value = $0 >= Self.high - 0.01 ? 0 : Self.rounded(pow(10, $0)) })
    }

    /// Two significant digits, in steps of a kilobyte.
    static func rounded(_ value: Double) -> Int64 {
        let step = max(1000, pow(10, floor(log10(value)) - 1))
        return Int64((value / step).rounded() * step)
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 13)).frame(width: 62, alignment: .leading)
            Slider(value: position, in: Self.low...Self.high).controlSize(.small).accessibilityLabel(title).accessibilityValue(value > 0 ? Format.speed(value) : tr("speed.unlimited"))
            NumberField(title: title, value: Binding(get: { Int(value / unit) }, set: { value = Int64($0) * unit }), range: 0...1_000_000, width: 58)
            Menu(usesMegabytes ? "MB/s" : "KB/s") { Button("KB/s") { usesMegabytes = false }; Button("MB/s") { usesMegabytes = true; value = value == 0 ? 0 : max(1_000_000, value / 1_000_000 * 1_000_000) } }
                .menuStyle(.borderlessButton).fixedSize().frame(width: 58)
        }
        .onAppear { usesMegabytes = value >= 1_000_000 && value % 1_000_000 == 0 }
    }

    private var unit: Int64 { usesMegabytes ? 1_000_000 : 1000 }
}

// MARK: Inspector

struct Inspector: View {
    enum Tab: String, CaseIterable { case overview, files, peers, log }
    @Bindable var model: AppModel
    let task: DownloadTask
    @State private var tab = Tab.overview
    @State private var pieces: Aria2Pieces?
    @State private var peers: [Aria2Peer] = []

    private var tabs: [Tab] { task.kind == .torrent ? Tab.allCases : [.overview, .log] }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Segments(values: tabs, selection: $tab) { tr("inspector.\($0.rawValue)") }
                Spacer()
                IconButton(title: tr("common.close"), symbol: "xmark", size: 24) { withAnimation(Theme.spring) { model.showsInspector = false } }
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            Group {
                switch tabs.contains(tab) ? tab : .overview {
                case .overview: overview
                case .files: FileTree(files: task.files, isEditable: !task.status.hasFinished) { model.center.choose(files: $0, for: task.id) }
                case .peers: peerList
                case .log: log
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(height: 232).background(Theme.surface)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 0.5) }
        .task(id: task.id) {
            pieces = nil; peers = []
            while !Task.isCancelled {
                if task.kind != .media {
                    pieces = await model.center.pieces(task.id) ?? pieces
                    peers = await model.center.peers(task.id)
                }
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let pieces, !task.status.hasFinished { PieceBar(parts: pieces.parts) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .topLeading)], alignment: .leading, spacing: 10) {
                    fact("inspector.status", task.status.title)
                    fact("inspector.size", task.totalBytes > 0 ? Format.bytes(task.totalBytes) : "–")
                    fact("inspector.done", Format.bytes(task.completedBytes))
                    if task.kind == .torrent {
                        fact("inspector.ratio", String(format: "%.2f", task.ratio))
                        fact("inspector.uploaded", Format.bytes(task.uploadedBytes))
                        fact("inspector.peersSeeds", "\(task.connections) / \(task.seeders)")
                    } else if task.kind == .file { fact("inspector.connections", "\(task.connections)") }
                    if let media = task.media { fact("inspector.quality", media.audio?.rawValue.uppercased() ?? media.height.map { "\($0)p" } ?? tr("media.best")) }
                    fact("inspector.added", task.addedAt.formatted(.dateTime.month().day().hour().minute().locale(L10n.shared.locale)))
                    if let checksum = task.options.checksum { fact("inspector.checksum", tr(task.status.hasFinished ? "inspector.verified" : "inspector.willVerify") + " " + checksum.prefix(18) + "…") }
                }
                wide("inspector.source", Redactor()(task.source))
                wide("inspector.folder", task.folder)
                if let hash = task.infoHash { wide("inspector.hash", hash) }
                if let issue = task.issue {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tr("issue.\(issue.code.rawValue)")).fontWeight(.medium)
                        Text(tr("issue.\(issue.code.rawValue).hint")).foregroundStyle(Theme.secondary)
                    }
                    .font(.system(size: 12)).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.bronzeWash, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 14)
        }
    }

    private func fact(_ key: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(tr(key)).font(.system(size: 11)).foregroundStyle(Theme.secondary)
            Text(value).font(.system(size: 12, weight: .medium)).monospacedDigit().lineLimit(1).textSelection(.enabled)
        }
    }

    private func wide(_ key: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(tr(key)).font(.system(size: 11)).foregroundStyle(Theme.secondary).frame(width: 64, alignment: .leading)
            Text(value).font(.system(size: 12)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
    }

    @ViewBuilder private var peerList: some View {
        if peers.isEmpty { Text(tr("inspector.noPeers")).font(.system(size: 12)).foregroundStyle(Theme.secondary).padding(16) } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(peers) { peer in
                        HStack {
                            Image(systemName: peer.seeder == "true" ? "leaf" : "person").foregroundStyle(peer.seeder == "true" ? Theme.download : Theme.secondary).frame(width: 18)
                            Text(verbatim: peer.ip).frame(maxWidth: .infinity, alignment: .leading)
                            Text(verbatim: "↓ " + Format.speed(Int64(peer.downloadSpeed) ?? 0)).frame(width: 110, alignment: .trailing)
                            Text(verbatim: "↑ " + Format.speed(Int64(peer.uploadSpeed) ?? 0)).frame(width: 110, alignment: .trailing)
                        }
                        .font(.system(size: 12)).monospacedDigit().padding(.horizontal, 16).frame(height: 24)
                    }
                }
            }
        }
    }

    private var log: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(tr("inspector.logHint")).font(.system(size: 11)).foregroundStyle(Theme.secondary)
                Text((model.center.logs[task.id] ?? []).joined(separator: "\n").isEmpty ? tr("inspector.noLog") : (model.center.logs[task.id] ?? []).joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10).background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
            }
            .padding(.horizontal, 16).padding(.bottom, 14)
        }
    }
}

private struct PieceBar: View {
    let parts: [Double]
    var body: some View {
        Canvas { context, size in
            let width = size.width / Double(max(1, parts.count))
            for (index, part) in parts.enumerated() {
                let box = CGRect(x: Double(index) * width, y: 0, width: max(1, width - 1), height: size.height)
                context.fill(Path(roundedRect: box, cornerRadius: 1.5), with: .color(part > 0 ? Theme.download.opacity(0.3 + 0.7 * part) : Theme.raised))
            }
        }
        .frame(height: 14).accessibilityLabel(tr("inspector.pieces")).accessibilityValue(Format.percent(parts.isEmpty ? 0 : parts.reduce(0, +) / Double(parts.count)))
    }
}

/// The files of a torrent. Folders are shown by path, which stays readable for thousands of files.
struct FileTree: View {
    let files: [TorrentFile]
    var isEditable = true
    let change: ([TorrentFile]) -> Void

    private var folders: [(name: String, files: [TorrentFile])] {
        Dictionary(grouping: files) { ($0.path as NSString).deletingLastPathComponent }.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .map { ($0.key, $0.value.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(folders, id: \.name) { folder in
                    if !folder.name.isEmpty {
                        row(isOn: folder.files.allSatisfy(\.selected), symbol: "folder", name: folder.name, size: folder.files.reduce(0) { $0 + $1.length }, done: nil) { set(folder.files, $0) }
                    }
                    ForEach(folder.files) { file in
                        row(isOn: file.selected, symbol: FileKind(fileName: file.path).symbol, name: (file.path as NSString).lastPathComponent, size: file.length, done: file.completed > 0 && file.length > 0 ? Double(file.completed) / Double(file.length) : nil) { set([file], $0) }
                            .padding(.leading, folder.name.isEmpty ? 0 : 20)
                    }
                }
            }
            .padding(.horizontal, 14).padding(.bottom, 10)
        }
    }

    private func set(_ chosen: [TorrentFile], _ isOn: Bool) {
        let ids = Set(chosen.map(\.index))
        let new = files.map { file in var file = file; if ids.contains(file.index) { file.selected = isOn }; return file }
        if new.contains(where: \.selected) { change(new) }
    }

    private func row(isOn: Bool, symbol: String, name: String, size: Int64, done: Double?, set: @escaping @MainActor @Sendable (Bool) -> Void) -> some View {
        // Passing `set` itself crashes the compiler of Xcode 26.
        Toggle(isOn: Binding(get: { isOn }, set: { set($0) })) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(Theme.secondary).frame(width: 16)
                Text(name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                if let done { Text(Format.percent(done)).foregroundStyle(Theme.download) }
                Text(Format.bytes(size)).foregroundStyle(Theme.secondary)
            }
            .font(.system(size: 12)).monospacedDigit()
        }
        .toggleStyle(HarborCheckStyle()).disabled(!isEditable).frame(height: 25)
    }
}
