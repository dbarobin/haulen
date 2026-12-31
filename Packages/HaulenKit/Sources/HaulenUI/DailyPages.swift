import AppKit
import HaulenCore
import HaulenEngine
import ServiceManagement
import SwiftUI

struct GeneralPage: View {
    @Bindable var model: AppModel
    @State private var login = SMAppService.mainApp.status

    var body: some View {
        @Bindable var store = model.settings
        VStack(spacing: 0) {
            SettingsGroup(title: tr("general.transfers")) {
                SettingsRow(title: tr("general.maxDownloads")) { StepperField(title: tr("general.maxDownloads"), value: $store.value.general.maxDownloads, range: 1...50) }
                SettingsRow(title: tr("general.maxUploads"), caption: tr("general.maxUploads.hint")) { StepperField(title: tr("general.maxUploads"), value: $store.value.general.maxUploads, range: 1...50) }
                SettingsRow(title: tr("general.folder")) { FolderField(path: store.value.downloadFolder) { store.value.general.folder = $0 }.frame(width: 300) }
                SettingsRow(title: "User Agent") { MenuPicker(title: "User Agent", values: UserAgent.allCases, selection: $store.value.general.userAgent) { tr("agent.\($0.rawValue)") } }
                if store.value.general.userAgent == .custom { TextInput(title: "User Agent", text: $store.value.general.customUserAgent, prompt: UserAgent.safari.value) }
                SettingsRow(title: tr("general.whenFinished")) { MenuPicker(title: tr("general.whenFinished"), values: CompletionAction.allCases, selection: $store.value.general.whenFinished) { tr("finished.\($0.rawValue)") } }
            }
            SettingsGroup(title: tr("general.adding")) {
                SwitchRow(tr("general.showsNewTask"), isOn: $store.value.general.showsNewTask)
                SwitchRow(tr("general.showsAllTasks"), isOn: $store.value.general.showsAllTasks)
            }
            SettingsGroup(title: tr("general.capture")) {
                SwitchRow(tr("general.menuBar"), caption: tr("general.menuBar.hint"), isOn: $store.value.general.showsMenuBar)
                SwitchRow(tr("general.browserLinks"), caption: tr("general.browserLinks.hint"), isOn: $store.value.general.acceptsBrowserLinks)
                SwitchRow(tr("general.clipboard"), caption: tr("general.clipboard.hint"), isOn: $store.value.general.watchesClipboard)
                SwitchRow(tr("general.basket"), caption: tr("general.basket.hint"), isOn: $store.value.general.showsBasket)
            }
            SettingsGroup(title: tr("general.system")) {
                SettingsRow(title: tr("general.language")) {
                    MenuPicker(title: tr("general.language"), values: AppLanguage.allCases, selection: $store.value.general.language) { $0 == .system ? tr("general.followSystem") : $0 == .en ? "English" : "简体中文" }
                }
                SettingsRow(title: tr("general.appearance")) { Segments(values: AppAppearance.allCases, selection: $store.value.general.appearance) { $0 == .system ? tr("general.followSystem") : tr("appearance.\($0.rawValue)") } }
                SwitchRow(tr("general.login"), caption: loginCaption, isOn: Binding(get: { login == .enabled || login == .requiresApproval }, set: { setLogin($0) }))
                if login == .requiresApproval { SettingsRow(title: tr("login.approve")) { Button(tr("login.open")) { SMAppService.openSystemSettingsLoginItems() }.buttonStyle(QuietButtonStyle()) } }
            }
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "hand.raised").font(.system(size: 18)).foregroundStyle(Theme.download)
                VStack(alignment: .leading, spacing: 3) {
                    Text(tr("privacy.title")).font(.system(size: 13, weight: .medium))
                    Text(tr("privacy.text")).font(.system(size: 12)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(14).background(Theme.download.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        }
        // The user can change this in System Settings while the page is open.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in login = SMAppService.mainApp.status }
    }

    private var loginCaption: String? {
        switch login {
        case .enabled: tr("login.on")
        case .requiresApproval: tr("login.waiting")
        case .notFound: tr("login.notFound")
        default: nil
        }
    }

    private func setLogin(_ isOn: Bool) {
        do { if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { if SMAppService.mainApp.status != .requiresApproval { model.show(tr("login.failed"), symbol: "exclamationmark.triangle", isWarning: true) } }
        login = SMAppService.mainApp.status
    }
}

// MARK: Scheduler

struct SchedulerPage: View {
    @Bindable var model: AppModel
    @State private var brush = ScheduleState.active

    var body: some View {
        @Bindable var store = model.settings
        let isOn = store.value.scheduler.isEnabled
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup {
                SwitchRow(tr("scheduler.enable"), caption: status, isOn: $store.value.scheduler.isEnabled)
                SettingsRow(title: tr("scheduler.whenStopped"), caption: tr("scheduler.whenStopped.hint")) { MenuPicker(title: tr("scheduler.whenStopped"), values: StopAction.allCases, selection: $store.value.scheduler.whenStopped) { tr("stop.\($0.rawValue)") } }
                    .disabled(!isOn).opacity(isOn ? 1 : 0.45)
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    ForEach(ScheduleState.allCases, id: \.self) { state in
                        Button { brush = state } label: {
                            HStack(spacing: 7) {
                                RoundedRectangle(cornerRadius: 4, style: .continuous).fill(state.color).frame(width: 18, height: 18)
                                    .overlay { Image(systemName: state.symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(state == .off ? Theme.secondary : Theme.onBrand) }
                                Text(state.title).font(.system(size: 12, weight: brush == state ? .semibold : .regular)).lineLimit(1)
                            }
                            .padding(.horizontal, 9).frame(maxWidth: .infinity).frame(height: 32)
                            .background(brush == state ? state.color.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).strokeBorder(brush == state ? (state == .off ? Theme.secondary : state.color) : Theme.border, lineWidth: brush == state ? 1.5 : 0.5)).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(brush == state ? .isSelected : [])
                    }
                }
                WeekGridView(grid: $store.value.scheduler.grid, brush: brush)
                HStack(spacing: 8) {
                    Text(tr("scheduler.fill")).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    Button(tr("scheduler.allActive")) { store.value.scheduler.grid = WeekGrid(.active) }
                    Button(tr("scheduler.nights")) { store.value.scheduler.grid = .nights }
                    Button(tr("scheduler.allOff")) { store.value.scheduler.grid = WeekGrid(.off) }
                }
                .buttonStyle(QuietButtonStyle())
            }
            .padding(14).card().disabled(!isOn).opacity(isOn ? 1 : 0.5)
        }
    }

    private var status: String {
        guard let state = model.center.scheduleState else { return tr("scheduler.hint") }
        guard let next = model.settings.value.scheduler.grid.nextChange(after: Date()) else { return tr("scheduler.now", state.title) }
        return tr("scheduler.next", state.title, next.date.formatted(.dateTime.weekday().hour().minute().locale(L10n.shared.locale)), next.state.title)
    }
}

/// Seven days across, 24 hours down. A click paints one cell, dragging paints a rectangle.
struct WeekGridView: View {
    @Binding var grid: WeekGrid
    let brush: ScheduleState
    @State private var start: (day: Int, hour: Int)?
    @State private var current: (day: Int, hour: Int)?
    @State private var hover: (day: Int, hour: Int)?
    private static let row: CGFloat = 13, gap: CGFloat = 2, label: CGFloat = 44, header: CGFloat = 20

    private var selection: (days: ClosedRange<Int>, hours: ClosedRange<Int>)? {
        guard let start, let current else { return nil }
        return (min(start.day, current.day)...max(start.day, current.day), min(start.hour, current.hour)...max(start.hour, current.hour))
    }

    private var shown: WeekGrid {
        var grid = grid
        if let selection { grid.fill(days: selection.days, hours: selection.hours, with: brush) }
        return grid
    }

    var body: some View {
        let days = DateFormatter.weekdays
        GeometryReader { proxy in
            let width = (proxy.size.width - Self.label) / 7
            Canvas { context, _ in
                let now = Calendar.current.dateComponents([.weekday, .hour], from: Date()), grid = shown
                for day in 0..<7 {
                    let isToday = day == (now.weekday ?? 1) - 1
                    context.draw(Text(days[day]).font(.system(size: 11, weight: isToday ? .bold : .medium)).foregroundStyle(isToday ? Theme.brand : Theme.secondary), at: CGPoint(x: Self.label + (Double(day) + 0.5) * width, y: Self.header / 2 - 2))
                }
                for hour in 0..<24 {
                    let y = Self.header + Double(hour) * (Self.row + Self.gap)
                    if hour % 2 == 0 { context.draw(Text(verbatim: Format.clock(hour * 60)).font(.system(size: 10)).monospacedDigit().foregroundStyle(Theme.secondary), at: CGPoint(x: Self.label - 8, y: y + Self.row / 2), anchor: .trailing) }
                    for day in 0..<7 {
                        let state = grid[day, hour], box = CGRect(x: Self.label + Double(day) * width, y: y, width: width - Self.gap, height: Self.row)
                        let path = Path(roundedRect: box, cornerRadius: 3)
                        context.fill(path, with: .color(state.color))
                        pattern(state, box, context)
                        if let hover, hover == (day, hour) { context.stroke(path, with: .color(Theme.ink.opacity(0.6)), lineWidth: 1) }
                        if isNow(now, day, hour) { context.stroke(path, with: .color(Theme.ink), lineWidth: 1.5) }
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                start = start ?? cell(value.startLocation, width)
                current = cell(value.location, width)
            }.onEnded { _ in
                if let selection { grid.fill(days: selection.days, hours: selection.hours, with: brush) }
                start = nil; current = nil
            })
            .onContinuousHover { phase in if case .active(let point) = phase, point.x >= Self.label, point.y >= Self.header { hover = cell(point, width) } else { hover = nil } }
        }
        .frame(height: Self.header + 24 * (Self.row + Self.gap))
        .overlay(alignment: .topLeading) { if let selection { readout(selection, days) } }
        .accessibilityElement(children: .contain).accessibilityLabel(tr("scheduler.grid"))
        .accessibilityChildren { ForEach(0..<7, id: \.self) { day in ForEach(0..<24, id: \.self) { hour in Button { grid[day, hour] = brush } label: { Text(verbatim: "\(days[day]) \(Format.clock(hour * 60)), \(grid[day, hour].title)") } } } }
    }

    private func isNow(_ now: DateComponents, _ day: Int, _ hour: Int) -> Bool { day == (now.weekday ?? 1) - 1 && hour == now.hour }

    /// Marks that tell the states apart without color.
    private func pattern(_ state: ScheduleState, _ box: CGRect, _ context: GraphicsContext) {
        let ink = GraphicsContext.Shading.color(Theme.onBrand.opacity(0.75)), x = box.midX, y = box.midY
        var path = Path()
        switch state {
        case .off: return
        case .active: path.addEllipse(in: CGRect(x: x - 2, y: y - 2, width: 4, height: 4))
        case .seeding: path.move(to: CGPoint(x: x - 3.5, y: y + 2)); path.addLine(to: CGPoint(x: x, y: y - 2.5)); path.addLine(to: CGPoint(x: x + 3.5, y: y + 2))
        case .downloading: path.move(to: CGPoint(x: x - 3.5, y: y - 2)); path.addLine(to: CGPoint(x: x, y: y + 2.5)); path.addLine(to: CGPoint(x: x + 3.5, y: y - 2))
        }
        if state == .active { context.fill(path, with: ink) } else { context.stroke(path, with: ink, lineWidth: 1.4) }
    }

    private func readout(_ selection: (days: ClosedRange<Int>, hours: ClosedRange<Int>), _ days: [String]) -> some View {
        Pill(text: "\(days[selection.days.lowerBound])–\(days[selection.days.upperBound])  \(Format.clock(selection.hours.lowerBound * 60))–\(selection.hours.upperBound == 23 ? "24:00" : Format.clock((selection.hours.upperBound + 1) * 60))", color: Theme.ink, wash: Theme.surface).shadow(radius: 2).offset(x: Self.label, y: -2).allowsHitTesting(false)
    }

    private func cell(_ point: CGPoint, _ width: Double) -> (day: Int, hour: Int) {
        (min(6, max(0, Int((point.x - Self.label) / width))), min(23, max(0, Int((point.y - Self.header) / (Self.row + Self.gap)))))
    }
}

extension DateFormatter {
    /// Short names from Sunday to Saturday, in the app's language.
    @MainActor static var weekdays: [String] {
        let formatter = DateFormatter()
        formatter.locale = L10n.shared.locale
        return formatter.shortStandaloneWeekdaySymbols
    }
}

// MARK: Smart Speed

struct SmartSpeedPage: View {
    @Bindable var model: AppModel
    @State private var chosen: String?

    var body: some View {
        @Bindable var store = model.settings
        let speed = store.value.smartSpeed
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 18) {
                SpeedGauge(speed: model.center.downloadSpeed, limit: model.center.speed.limits.download).frame(width: 76, height: 76)
                VStack(alignment: .leading, spacing: 8) {
                    Text(SpeedText.title(model.center.speed)).font(.system(size: 15, weight: .semibold))
                    Segments(values: SpeedMode.allCases, selection: $store.value.smartSpeed.mode) { tr("mode.\($0.rawValue)") }
                    Text(tr("mode.\(speed.mode.rawValue).hint")).font(.system(size: 11)).foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(16).card().padding(.bottom, 18)
            SettingsGroup(title: tr("speed.limits")) {
                SpeedSlider(title: tr("speed.download"), value: $store.value.smartSpeed.limits.download)
                SpeedSlider(title: tr("speed.upload"), value: $store.value.smartSpeed.limits.upload)
            }
            SettingsGroup(title: tr("speed.byApp")) {
                SwitchRow(tr("speed.followsApps"), isOn: automatic($store.value.smartSpeed.followsApps))
                SettingsRow(title: tr("speed.match")) { Segments(values: SmartSpeedSettings.AppMatch.allCases, selection: $store.value.smartSpeed.appMatch) { tr("match.\($0.rawValue)") } }
                appList
            }
            SettingsGroup(title: tr("speed.byTime"), footer: tr("speed.byTime.hint")) {
                SwitchRow(tr("speed.window"), isOn: automatic($store.value.smartSpeed.window.isEnabled))
                VStack(alignment: .leading, spacing: 8) {
                    HStack { Text(tr("speed.weekdays")).font(.system(size: 13)); Spacer(); Text(speed.window.weekdays.isEmpty ? tr("speed.noDays") : tr("speed.days", speed.window.weekdays.count)).font(.system(size: 12)).monospacedDigit().foregroundStyle(speed.window.weekdays.isEmpty ? Theme.amber : Theme.secondary) }
                    HStack(spacing: 6) {
                        ForEach(0..<7, id: \.self) { day in
                            let isOn = speed.window.weekdays.contains(day)
                            Button { if isOn { store.value.smartSpeed.window.weekdays.remove(day) } else { store.value.smartSpeed.window.weekdays.insert(day) } } label: {
                                Text(DateFormatter.weekdays[day]).font(.system(size: 12, weight: isOn ? .semibold : .regular)).foregroundStyle(isOn ? Theme.onBrand : Theme.secondary)
                                    .frame(maxWidth: .infinity).frame(height: 26).background(isOn ? Theme.brand : Theme.raised, in: Capsule()).contentShape(Capsule())
                            }
                            .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
                        }
                    }
                }
                SettingsRow(title: tr("speed.start")) { TimePicker(title: tr("speed.start"), minutes: $store.value.smartSpeed.window.start) }
                SettingsRow(title: tr("speed.end"), caption: speed.window.end <= speed.window.start ? tr("speed.nextDay") : nil) { TimePicker(title: tr("speed.end"), minutes: $store.value.smartSpeed.window.end) }
            }
        }
    }

    /// A trigger does nothing outside the automatic mode, so turning one on also chooses that.
    private func automatic(_ binding: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { binding.wrappedValue }, set: { binding.wrappedValue = $0; if $0 { model.settings.value.smartSpeed.mode = .automatic } })
    }

    private var appList: some View {
        VStack(spacing: 0) {
            ForEach(model.settings.value.smartSpeed.apps) { app in
                Button { chosen = chosen == app.id ? nil : app.id } label: {
                    HStack(spacing: 9) {
                        AppIcon(bundleID: app.bundleID).frame(width: 20, height: 20)
                        Text(app.name).font(.system(size: 13))
                        Spacer()
                        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) == nil { Text(tr("speed.notInstalled")).font(.system(size: 11)).foregroundStyle(Theme.secondary) }
                    }
                    .padding(.horizontal, 8).frame(height: 30)
                    .background(chosen == app.id ? Theme.brand.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous)).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 4) {
                IconButton(title: tr("speed.addApp"), symbol: "plus", size: 24, action: add)
                IconButton(title: tr("speed.removeApp"), symbol: "minus", size: 24) { model.settings.value.smartSpeed.apps.removeAll { $0.id == chosen }; chosen = nil }.disabled(chosen == nil).opacity(chosen == nil ? 0.4 : 1)
                Spacer()
            }
            .padding(.top, 4)
        }
    }

    private func add() {
        guard let url = Panels.file(extensions: ["app"], in: URL(filePath: "/Applications")), let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { return }
        guard !model.settings.value.smartSpeed.apps.contains(where: { $0.bundleID == id }) else { return }
        model.settings.value.smartSpeed.apps.append(TriggerApp(bundleID: id, name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")))
    }
}

struct TimePicker: View {
    let title: String
    @Binding var minutes: Int
    var body: some View {
        DatePicker(title, selection: Binding(get: { Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double(minutes) * 60) }, set: {
            let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
            minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        }), displayedComponents: .hourAndMinute)
        .labelsHidden().datePickerStyle(.stepperField).environment(\.locale, Locale(identifier: "en_GB")).fixedSize()
    }
}

/// An app's own icon without its colors, some of which would be red, or a plain symbol when it is not installed.
struct AppIcon: View {
    let bundleID: String

    private static func gray(_ icon: NSImage) -> NSImage {
        let size = NSSize(width: 40, height: 40)
        return NSImage(size: size, flipped: false) { box in
            icon.draw(in: box)
            guard let context = NSGraphicsContext.current, let mask = icon.cgImage(forProposedRect: nil, context: context, hints: nil) else { return true }
            // This keeps the brightness and takes the color, which gray does not have.
            context.cgContext.clip(to: box, mask: mask)
            NSColor.gray.setFill()
            box.fill(using: .color)
            return true
        }
    }

    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) { Image(nsImage: Self.gray(NSWorkspace.shared.icon(forFile: url.path))).resizable() }
        else { Image(systemName: "app.dashed").resizable().aspectRatio(contentMode: .fit).foregroundStyle(Theme.secondary) }
    }
}

// MARK: Tags

struct TagsPage: View {
    @Bindable var model: AppModel
    @State private var chosen: UUID?

    var body: some View {
        @Bindable var store = model.settings
        VStack(spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(store.value.tags) { tag in
                                let isOn = tag.id == selected
                                Button { chosen = tag.id } label: {
                                    HStack(spacing: 8) { TagDot(color: tag.color.color, size: 10); Text(title(of: tag)).font(.system(size: 13)).lineLimit(1); Spacer(minLength: 0) }
                                        .padding(.horizontal, 9).frame(height: 30).background(isOn ? Theme.brand.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous)).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
                            }
                        }
                        .padding(6)
                    }
                    Rectangle().fill(Theme.border).frame(height: 0.5)
                    HStack(spacing: 2) {
                        IconButton(title: tr("tags.add"), symbol: "plus", size: 26) {
                            let tag = DownloadTag(name: tr("tags.new"), color: TagColor.allCases[store.value.tags.count % TagColor.allCases.count], autoApplies: false, rule: .init(.all))
                            store.value.tags.append(tag)
                            chosen = tag.id
                        }
                        IconButton(title: tr("tags.remove"), symbol: "minus", size: 26) {
                            guard let id = selected else { return }
                            chosen = nil
                            if model.tagFilter == id { model.tagFilter = nil }
                            model.center.tagRemoved(id)
                            store.value.tags.removeAll { $0.id == id }
                        }
                        .disabled(selected == nil)
                        Spacer()
                    }
                    .padding(5)
                }
                .frame(width: 168).card()
                ScrollView {
                    if let index = store.value.tags.firstIndex(where: { $0.id == selected }) { TagEditor(tag: $store.value.tags[index], fallback: store.value.downloadFolder).id(store.value.tags[index].id) }
                    else { Text(tr("tags.none")).foregroundStyle(Theme.secondary).padding(40) }
                }
            }
            SwitchRow(tr("tags.finder"), caption: tr("tags.finder.hint"), isOn: $store.value.syncsFinderTags).padding(.horizontal, 14).padding(.vertical, 9).card()
        }
    }

    private var selected: UUID? { model.tags.contains { $0.id == chosen } ? chosen : model.tags.first?.id }
}

private struct TagEditor: View {
    @Binding var tag: DownloadTag
    let fallback: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup {
                SettingsRow(title: tr("tags.name")) {
                    // A built-in tag shows its translated name; it becomes the user's own once edited.
                    TextInput(title: tr("tags.name"), text: Binding(get: { title(of: tag) }, set: { if $0 != title(of: tag) { tag.name = $0 } })).frame(width: 220)
                }
                SettingsRow(title: tr("tags.color")) {
                    HStack(spacing: 7) {
                        ForEach(TagColor.allCases, id: \.self) { color in
                            Button { tag.color = color } label: { TagDot(color: color.color, size: 17).padding(3).overlay(Circle().strokeBorder(tag.color == color ? Theme.ink : .clear, lineWidth: 1.5)) }
                                .buttonStyle(.plain).accessibilityLabel(tr("color.\(color.rawValue)")).accessibilityAddTraits(tag.color == color ? .isSelected : [])
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(tr("tags.folder")).font(.system(size: 13))
                        Spacer()
                        if tag.folder != nil { Button(tr("tags.defaultFolder")) { tag.folder = nil }.buttonStyle(.plain).foregroundStyle(Theme.brand).font(.system(size: 12)) }
                    }
                    FolderField(path: tag.folder ?? fallback) { tag.folder = $0 }
                }
                SwitchRow(tr("tags.music"), caption: tr("tags.music.hint"), isOn: $tag.addsToMusic)
            }
            SettingsGroup {
                SwitchRow(tr("tags.auto"), isOn: $tag.autoApplies)
                RuleGroupEditor(group: $tag.rule, depth: 0).disabled(!tag.autoApplies).opacity(tag.autoApplies ? 1 : 0.45)
            }
        }
    }
}

/// Finder-like conditions, with groups inside groups.
private struct RuleGroupEditor: View {
    @Binding var group: TagRulePredicate
    let depth: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                MenuPicker(title: tr("rule.match"), values: TagRulePredicate.Match.allCases, selection: $group.match) { tr("rule.\($0.rawValue)") }
                Text(tr("rule.follows")).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                Spacer(minLength: 0)
                addButtons
            }
            if group.nodes.isEmpty { Text(tr("rule.empty")).font(.system(size: 12)).foregroundStyle(Theme.amber) }
            ForEach(group.nodes) { node in
                HStack(alignment: .top, spacing: 6) {
                    switch node {
                    case .condition(let condition): ConditionEditor(condition: Binding(get: { condition }, set: { replace(node.id, .condition($0)) }))
                    case .group(let inner):
                        // Type-erased, since this view contains itself.
                        AnyView(RuleGroupEditor(group: Binding(get: { inner }, set: { replace(node.id, .group($0)) }), depth: depth + 1))
                            .padding(9).background(Theme.ink.opacity(0.035), in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                    }
                    IconButton(title: tr("rule.remove"), symbol: "minus.circle", size: 26) { group.nodes.removeAll { $0.id == node.id } }
                }
            }
        }
    }

    private var addButtons: some View {
        HStack(spacing: 2) {
            IconButton(title: tr("rule.add"), symbol: "plus.circle", size: 26) { group.nodes.append(.condition(TagCondition(.fileExtension, .equals, ""))) }
            if depth < 3 { IconButton(title: tr("rule.addGroup"), symbol: "ellipsis.circle", size: 26) { group.nodes.append(.group(TagRulePredicate(.any, [.condition(TagCondition(.name, .contains, ""))]))) } }
        }
    }

    private func replace(_ id: UUID, _ node: TagRulePredicate.Node) { if let index = group.nodes.firstIndex(where: { $0.id == id }) { group.nodes[index] = node } }
}

private struct ConditionEditor: View {
    @Binding var condition: TagCondition
    private static let kinds: [FileKind] = [.application, .movie, .music, .picture, .archive, .document, .torrent]

    var body: some View {
        HStack(spacing: 5) {
            MenuPicker(title: tr("rule.field"), values: TagCondition.Field.allCases, selection: Binding(get: { condition.field }, set: { field in
                guard field != condition.field else { return }
                if (field == .kind) != (condition.field == .kind) { condition.value = field == .kind ? FileKind.movie.rawValue : "" }
                condition.field = field
                if !TagCondition.Operation.available(for: field).contains(condition.operation) { condition.operation = .equals }
            })) { tr("field.\($0.rawValue)") }
            MenuPicker(title: tr("rule.operation"), values: TagCondition.Operation.available(for: condition.field), selection: $condition.operation) { tr("operation.\($0.rawValue)") }
            if condition.field == .kind { MenuPicker(title: tr("rule.value"), values: Self.kinds.map(\.rawValue), selection: $condition.value) { tr("kind.\($0)") }; Spacer(minLength: 0) }
            else { TextInput(title: tr("rule.value"), text: $condition.value, prompt: tr("prompt.\(condition.field.rawValue)")) }
        }
    }
}
