import HaulenCore
import HaulenEngine
import SwiftUI

struct TaskListView: View {
    @Bindable var model: AppModel
    @FocusState private var isFocused: Bool
    @State private var anchor: UUID?

    var body: some View {
        let tasks = model.visibleTasks
        if tasks.isEmpty { empty } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(tasks) { task in
                            TaskRow(model: model, task: task, isSelected: model.selection.contains(task.id))
                                .onTapGesture(count: 2) { task.status.hasFinished ? model.open(task) : withAnimation(Theme.spring) { model.selection = [task.id]; model.showsInspector = true } }
                                .simultaneousGesture(TapGesture().onEnded { select(task.id, in: tasks) })
                                .contextMenu { TaskMenu(model: model, tasks: model.selection.contains(task.id) ? tasks.filter { model.selection.contains($0.id) } : [task]) }
                                .draggable(task.id.uuidString) { Label(task.name, systemImage: task.fileKind.symbol).padding(8).background(Theme.surface, in: Capsule()) }
                                .id(task.id)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 6)
                }
                .background(Color.clear.contentShape(Rectangle()).onTapGesture { model.selection = [] })
                .focusable().focused($isFocused).focusEffectDisabled()
                .onKeyPress(.downArrow) { step(1, tasks, proxy) }
                .onKeyPress(.upArrow) { step(-1, tasks, proxy) }
                .onKeyPress(.space) { model.preview(); return .handled }
                .onKeyPress(.return) { if let task = model.selectedTask { task.status.hasFinished ? model.open(task) : model.toggle(task) }; return .handled }
                .onKeyPress(.escape) { model.selection = []; return .handled }
                .onDeleteCommand { if !model.selection.isEmpty { model.removing = Array(model.selection) } }
                .onCommand(#selector(NSResponder.selectAll(_:))) { model.selection = Set(tasks.map(\.id)) }
            }
        }
    }

    private func select(_ id: UUID, in tasks: [DownloadTask]) {
        isFocused = true
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) { if model.selection.remove(id) == nil { model.selection.insert(id) } }
        else if flags.contains(.shift), let anchor, let a = tasks.firstIndex(where: { $0.id == anchor }), let b = tasks.firstIndex(where: { $0.id == id }) {
            model.selection = Set(tasks[min(a, b)...max(a, b)].map(\.id))
            return
        } else { model.selection = [id] }
        anchor = id
    }

    private func step(_ delta: Int, _ tasks: [DownloadTask], _ proxy: ScrollViewProxy) -> KeyPress.Result {
        let current = tasks.firstIndex { model.selection.contains($0.id) }
        let next = min(max((current ?? (delta > 0 ? -1 : tasks.count)) + delta, 0), tasks.count - 1)
        model.selection = [tasks[next].id]
        anchor = tasks[next].id
        withAnimation { proxy.scrollTo(tasks[next].id) }
        return .handled
    }

    private var empty: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().fill(Theme.brand.opacity(0.08)).frame(width: 112, height: 112)
                Circle().strokeBorder(Theme.brand.opacity(0.16), lineWidth: 1).frame(width: 84, height: 84)
                Image(systemName: model.center.tasks.isEmpty ? "arrow.down.to.line" : "line.3.horizontal.decrease").font(.system(size: 32, weight: .light)).foregroundStyle(Theme.brand)
            }
            Text(tr(model.center.tasks.isEmpty ? "empty.title" : "empty.filtered")).font(.system(size: 16, weight: .medium))
            Text(tr(model.center.tasks.isEmpty ? "empty.hint" : "empty.filteredHint")).font(.system(size: 12)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 30).accessibilityElement(children: .combine)
    }
}

struct TaskRow: View {
    let model: AppModel
    let task: DownloadTask
    let isSelected: Bool
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            icon
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(task.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    ForEach(task.tags, id: \.self) { id in if let tag = model.tags.first(where: { $0.id == id }) { Pill(text: title(of: tag), color: tag.color.color).fixedSize() } }
                    Spacer(minLength: 0)
                    if !isHovering, task.status.isDownloading, task.totalBytes > 0 { Text(Format.percent(task.fraction)).font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(Theme.secondary) }
                }
                .frame(height: 18)
                if !task.status.hasFinished { ProgressBar(fraction: task.fraction, color: task.status.color, isIndeterminate: task.status == .processing || (task.status == .downloading && task.totalBytes == 0)) }
                info
            }
            if isHovering { buttons.transition(.opacity) }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .card(selected: isSelected)
        .contentShape(RoundedRectangle(cornerRadius: Theme.cardRadius))
        .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: tr(task.status.isRunning ? "action.pause" : "action.resume")) { model.toggle(task) }
    }

    private var icon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(task.status.color.opacity(0.13))
            if let thumbnail = task.media?.thumbnail {
                AsyncImage(url: thumbnail) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { symbol }
            } else { symbol }
        }
        .frame(width: 42, height: 42).clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var symbol: some View { Image(systemName: task.fileKind.symbol).font(.system(size: 18)).foregroundStyle(task.status.color) }

    @ViewBuilder private var info: some View {
        if task.status == .failed, let issue = task.issue {
            HStack(spacing: 8) {
                Label(tr("issue.\(issue.code.rawValue)"), systemImage: "exclamationmark.circle").foregroundStyle(Theme.bronze).lineLimit(1).help(tr("issue.\(issue.code.rawValue).hint"))
                Button(tr("fix.\(issue.fix.rawValue)")) { model.fix(issue, for: task.id) }.buttonStyle(.plain).foregroundStyle(Theme.brand).fontWeight(.medium)
                Spacer(minLength: 0)
            }
            .font(.system(size: 11))
        } else if task.awaitsFileChoice {
            HStack(spacing: 8) {
                Label(tr("task.chooseFiles", task.files.count), systemImage: "checklist").foregroundStyle(Theme.amber)
                Button(tr("task.choose")) { model.present(.files(task.id)) }.buttonStyle(.plain).foregroundStyle(Theme.brand).fontWeight(.medium)
            }
            .font(.system(size: 11))
        } else {
            HStack(spacing: 5) {
                Text(details).monospacedDigit().lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.system(size: 11)).foregroundStyle(Theme.secondary)
        }
    }

    private var details: String {
        var parts: [String] = []
        let size = task.totalBytes > 0 ? Format.bytes(task.totalBytes) : nil
        switch task.status {
        case .downloading where task.kind == .torrent && task.totalBytes == 0: parts = [tr("task.metadata"), model.center.peerAnswers[task.id].map { tr($0.answered == 0 ? "task.nobody" : "task.answered", $0.answered, $0.asked) }].compactMap { $0 }
        case .downloading:
            parts.append(task.totalBytes > 0 ? tr("task.of", Format.bytes(task.completedBytes), Format.bytes(task.totalBytes)) : Format.bytes(task.completedBytes))
            parts.append(Format.speed(task.downloadSpeed))
            if let eta = task.eta { parts.append(tr("task.eta", Format.duration(eta))) }
            if task.kind == .torrent { parts.append(tr("task.peers", task.connections, task.seeders)) } else if task.connections > 1 { parts.append(tr("task.parts", task.connections)) }
        case .processing: parts = [tr(task.media?.audio == nil ? "task.merging" : "task.converting")] + [size].compactMap { $0 }
        case .seeding: parts = [size, "↑ " + Format.speed(task.uploadSpeed), tr("task.ratio", String(format: "%.2f", task.ratio))].compactMap { $0 }
        case .completed: parts = [size, task.completedAt?.formatted(.relative(presentation: .named).locale(L10n.shared.locale)), URL(string: task.source)?.host()].compactMap { $0 }
        case .waiting where model.center.scheduleState?.allowsDownloads == false: parts = [tr("task.held"), size].compactMap { $0 }
        default: parts = [task.status.title, size].compactMap { $0 }; if task.fraction > 0, !task.status.hasFinished { parts.append(Format.percent(task.fraction)) }
        }
        return parts.joined(separator: "  ·  ")
    }

    private var buttons: some View {
        HStack(spacing: 4) {
            if task.status != .completed {
                let runs = task.status.isRunning || task.status == .waiting || task.status == .seedWaiting
                IconButton(title: tr(task.status.hasFinished ? "action.stopSeeding" : runs ? "action.pause" : "action.resume"), symbol: task.status.hasFinished ? "stop.fill" : runs ? "pause.fill" : "play.fill", color: Theme.brand) { model.toggle(task) }
            } else { IconButton(title: tr("action.open"), symbol: "arrow.up.right", color: Theme.brand) { model.open(task) } }
            IconButton(title: tr("action.reveal"), symbol: "folder") { model.reveal(task) }
            IconButton(title: tr("action.remove"), symbol: "trash", color: Theme.bronze) { model.removing = [task.id] }
        }
    }
}

struct TaskMenu: View {
    let model: AppModel
    let tasks: [DownloadTask]

    var body: some View {
        if tasks.contains(where: { $0.status.isRunning || $0.status == .waiting || $0.status == .seedWaiting }) { Button(tr("action.pause")) { tasks.forEach { model.center.pause($0.id) } } }
        if tasks.contains(where: { $0.status == .paused || $0.status == .failed || $0.status == .waiting }) { Button(tr("action.resume")) { tasks.forEach { model.center.resume($0.id) } } }
        if let task = tasks.first, tasks.count == 1 {
            if task.status.hasFinished { Button(tr("action.open")) { model.open(task) } }
            Button(tr("action.reveal")) { model.reveal(task) }
            Button(tr("action.copy")) { model.copyAddress(task) }
            if task.kind == .torrent, !task.files.isEmpty, !task.status.hasFinished { Button(tr("task.choose")) { model.present(.files(task.id)) } }
            if !task.status.hasFinished { Button(tr("fix.startOver")) { model.center.startOver(task.id) } }
            Button(tr("action.details")) { withAnimation(Theme.spring) { model.selection = [task.id]; model.showsInspector = true } }
        }
        Menu(tr("main.tags")) {
            ForEach(model.tags) { tag in
                let has = tasks.allSatisfy { $0.tags.contains(tag.id) }
                Button { for task in tasks { model.center.setTags(has ? task.tags.filter { $0 != tag.id } : task.tags.filter { $0 != tag.id } + [tag.id], for: task.id) } } label: { if has { Label(title(of: tag), systemImage: "checkmark") } else { Text(title(of: tag)) } }
            }
        }
        Divider()
        Button(tr("action.remove")) { model.removing = tasks.map(\.id) }
    }
}
