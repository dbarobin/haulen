import HaulenCore
import HaulenEngine
import SwiftUI
import UniformTypeIdentifiers

struct MainView: View {
    @Bindable var model: AppModel
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if model.search != nil { SearchResultsView(model: model) } else {
                        FilterBar(model: model)
                        EngineBanner(model: model)
                        TaskListView(model: model)
                        if model.showsInspector, let task = model.selectedTask {
                            Inspector(model: model, task: task).transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if model.showsTags { TagsPanel(model: model).transition(.move(edge: .trailing).combined(with: .opacity)) }
            }
            StatusBar(model: model)
        }
        .background(Theme.background)
        .overlay { if isTargeted { DropHint() } }
        .overlay(alignment: .bottom) { VStack(spacing: 8) { PendingActionBar(center: model.center); ToastView(toast: model.toast) }.padding(.bottom, 48) }
        .onDrop(of: [.fileURL, .url, .plainText], isTargeted: $isTargeted) { model.accept($0) }
        .sheet(item: Binding(get: { model.sheet }, set: { if $0 == nil { model.dismissSheet() } })) { sheet in
            Group {
                switch sheet {
                case .newTask(let draft): NewTaskSheet(model: model, text: draft.text)
                case .media(let address): MediaSheet(model: model, address: address)
                case .files(let id): FilesSheet(model: model, id: id)
                case .password(let id): PasswordSheet(model: model, id: id)
                case .cookies(let id): CookiesSheet(model: model, id: id)
                case .onboarding: OnboardingView(model: model)
                }
            }
            .harbor().background(Theme.background)
        }
        .confirmationDialog(removalTitle, isPresented: Binding(get: { model.removing != nil }, set: { if !$0 { model.removing = nil } })) {
            // No destructive role: macOS would draw it in red.
            Button(tr("remove.keep")) { model.confirmRemoval(trashingFiles: false) }
            Button(tr("remove.trash")) { model.confirmRemoval(trashingFiles: true) }
            Button(tr("common.cancel"), role: .cancel) { model.removing = nil }
        } message: { Text(tr("remove.message")) }
        .harbor()
        .ignoresSafeArea()
        .frame(minWidth: 760, minHeight: 480)
    }

    private var removalTitle: String {
        if let ids = model.removing, ids.count == 1, let task = model.center[ids[0]] { return tr("remove.title", task.name) }
        return tr("remove.titleMany", model.removing?.count ?? 0)
    }
}

private struct DropHint: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(Theme.brand, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
            .background(Theme.brand.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { Label(tr("main.drop"), systemImage: "arrow.down.doc").font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.brand).padding(18).background(.ultraThinMaterial, in: Capsule()) }
            .padding(12).allowsHitTesting(false)
    }
}

struct ToastView: View {
    let toast: Toast?
    var body: some View {
        if let toast {
            Label(toast.text, systemImage: toast.symbol).font(.system(size: 13, weight: .medium))
                .foregroundStyle(toast.isWarning ? Theme.amber : Theme.ink)
                .lineLimit(2)
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(.ultraThinMaterial, in: Capsule()).overlay(Capsule().strokeBorder(Theme.border, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                .transition(.move(edge: .bottom).combined(with: .opacity)).id(toast.id)
        }
    }
}

private struct PendingActionBar: View {
    let center: TransferCenter
    var body: some View {
        if let pending = center.pendingAction {
            HStack(spacing: 12) {
                Image(systemName: pending.action == .sleep ? "moon" : "power").foregroundStyle(Theme.amber)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(tr(pending.action == .sleep ? "pending.sleep" : "pending.quit", max(0, Int(pending.date.timeIntervalSince(context.date).rounded())))).monospacedDigit()
                }
                Button(tr("common.cancel")) { center.cancelPendingAction() }.buttonStyle(QuietButtonStyle())
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule()).overlay(Capsule().strokeBorder(Theme.border, lineWidth: 0.5))
        }
    }
}

// MARK: Top bar

private struct TopBar: View {
    @Bindable var model: AppModel
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 0) {
                Button { model.submitOmnibox() } label: {
                    Image(systemName: "plus").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.onBrand)
                        .frame(width: 36, height: 34).background(Theme.brand).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(tr("main.new")).accessibilityLabel(tr("main.new"))
                TextField("", text: $model.omnibox, prompt: Text(tr("main.omnibox")).foregroundStyle(Theme.secondary))
                    .textFieldStyle(.plain).font(.system(size: 14)).focused($isFocused).padding(.horizontal, 12)
                    .onSubmit { model.submitOmnibox() }
                    .accessibilityLabel(tr("main.omnibox"))
                hint.padding(.trailing, 10)
            }
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(isFocused ? Theme.brand : Theme.border, lineWidth: isFocused ? 1.5 : 0.5))
            HStack(spacing: 4) {
                IconButton(title: tr("main.tags"), symbol: "tag", isOn: model.showsTags) { withAnimation(Theme.spring) { model.showsTags.toggle() } }
                IconButton(title: tr("main.basket"), symbol: "tray.and.arrow.down", isOn: model.settings.value.general.showsBasket) { model.settings.value.general.showsBasket.toggle() }
                IconButton(title: tr("main.settings"), symbol: "gearshape") { model.openSettings(model.settingsPage) }
            }
        }
        // Room for the window's own buttons.
        .padding(.leading, 96).padding(.trailing, 14).frame(height: 54)
        .background(.ultraThinMaterial, ignoresSafeAreaEdges: [])
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 0.5) }
        .onChange(of: model.focusOmnibox) { isFocused = true }
    }

    @ViewBuilder private var hint: some View {
        if model.isAskingServer { ProgressView().controlSize(.small) } else {
            switch InputRecognizer.recognize(model.omnibox) {
            case .empty: EmptyView()
            case .search: Pill(text: tr("input.search"), symbol: "magnifyingglass", color: Theme.brand)
            case .links(let links):
                if links.count > 1 { Pill(text: tr("input.links", links.count), symbol: "link", color: Theme.download) } else if let link = links.first {
                    switch link.kind {
                    case .file: Pill(text: tr("input.file"), symbol: "arrow.down.circle", color: Theme.download)
                    case .media: Pill(text: tr("input.media"), symbol: "play.rectangle", color: Theme.seeding)
                    case .page: Pill(text: tr("input.page"), symbol: "globe", color: Theme.active)
                    case .magnet, .torrentFile: Pill(text: tr("input.torrent"), symbol: FileKind.torrent.symbol, color: Theme.brand)
                    }
                }
            }
        }
    }
}

// MARK: Filters

private struct FilterBar: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 2) { ForEach(TaskFilter.allCases, id: \.self) { chip($0) } }
                HStack(spacing: 2) {
                    ForEach([TaskFilter.all, .downloading, .completed], id: \.self) { chip($0) }
                    Menu {
                        ForEach(TaskFilter.allCases, id: \.self) { filter in Button { model.filter = filter } label: { Text(verbatim: "\(tr("filter.\(filter.rawValue)")) (\(model.count(filter)))") } }
                    } label: { Text([.all, .downloading, .completed].contains(model.filter) ? tr("filter.more") : tr("filter.\(model.filter.rawValue)")) }
                    .menuStyle(.borderlessButton).fixedSize()
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 5) {
                Image(systemName: "line.3.horizontal.decrease").font(.system(size: 11)).foregroundStyle(Theme.secondary)
                TextField("", text: $model.query, prompt: Text(tr("filter.placeholder")).foregroundStyle(Theme.secondary)).textFieldStyle(.plain).font(.system(size: 12)).accessibilityLabel(tr("filter.placeholder"))
                if !model.query.isEmpty { IconButton(title: tr("common.clear"), symbol: "xmark.circle.fill", size: 18) { model.query = "" } }
            }
            .padding(.horizontal, 8).frame(width: 130, height: 26)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
            Menu {
                Picker(tr("sort.title"), selection: $model.sort) { ForEach(TaskSort.allCases, id: \.self) { Text(tr("sort.\($0.rawValue)")).tag($0) } }.pickerStyle(.inline)
            } label: { Image(systemName: "arrow.up.arrow.down").font(.system(size: 11, weight: .medium)) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(tr("sort.title")).accessibilityLabel(tr("sort.title"))
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 8)
    }

    private func chip(_ filter: TaskFilter) -> some View {
        let isOn = model.filter == filter, count = model.count(filter)
        return Button { withAnimation(Theme.spring) { model.filter = filter } } label: {
            HStack(spacing: 5) {
                Text(tr("filter.\(filter.rawValue)")).font(.system(size: 12, weight: isOn ? .semibold : .regular))
                if count > 0 { Text(verbatim: "\(count)").font(.system(size: 11)).monospacedDigit().opacity(0.75) }
            }
            .lineLimit(1).fixedSize()
            .foregroundStyle(isOn ? Theme.brand : Theme.secondary)
            .padding(.horizontal, 10).frame(height: 26)
            .background(isOn ? Theme.brand.opacity(0.13) : .clear, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Says when aria2c is missing or broken, with the way out next to it.
private struct EngineBanner: View {
    let model: AppModel
    var body: some View {
        switch model.center.engineState {
        case .running, .starting: EmptyView()
        case .missing: banner(tr("banner.missing")) { Button(tr("banner.install")) { model.openSettings(.engines) }.buttonStyle(QuietButtonStyle()) }
        case .failed: banner(tr("banner.failed")) { Button(tr("banner.restart")) { Task { await model.center.restartEngine() } }.buttonStyle(QuietButtonStyle()) }
        }
    }

    private func banner(_ text: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "engine.combustion").foregroundStyle(Theme.amber)
            Text(text).foregroundStyle(Theme.amber)
            Spacer()
            action()
        }
        .font(.system(size: 13)).padding(.horizontal, 14).padding(.vertical, 8)
        .background(Theme.amberWash, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .padding(.horizontal, 16).padding(.bottom, 8)
    }
}
