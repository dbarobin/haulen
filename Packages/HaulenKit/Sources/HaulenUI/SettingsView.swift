import HaulenCore
import HaulenEngine
import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel
    static let size = CGSize(width: 860, height: 640)

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Group {
                // Pages that fill the window themselves do not scroll as a whole.
                if model.settingsPage == .tags { TagsPage(model: model).padding(.horizontal, 24).padding(.bottom, 20) } else {
                    ScrollView { page.padding(.horizontal, 28).padding(.bottom, 28).frame(maxWidth: .infinity, alignment: .topLeading) }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                Text(model.settingsPage.title).font(.system(size: 18, weight: .semibold)).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 12).background(Theme.background.opacity(0.94))
            }
            .id(model.settingsPage)
        }
        .overlay(alignment: .bottom) { ToastView(toast: model.toast).padding(.bottom, 16) }
        .frame(minWidth: Self.size.width, minHeight: 480)
        .background(Theme.background)
        .harbor()
        .ignoresSafeArea()
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsPage.groups, id: \.0) { title, pages in
                Text(tr(title)).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary).padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 3)
                ForEach(pages) { page in
                    let isOn = page == model.settingsPage
                    Button { model.settingsPage = page } label: {
                        HStack(spacing: 9) {
                            Image(systemName: page.symbol).font(.system(size: 13)).frame(width: 20).foregroundStyle(isOn ? Theme.brand : Theme.secondary)
                            Text(page.title).font(.system(size: 13, weight: isOn ? .medium : .regular))
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8).frame(height: 30)
                        .background(isOn ? Theme.brand.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
            Spacer()
        }
        .padding(.horizontal, 10).padding(.top, 34).frame(width: 196)
        .background(.ultraThinMaterial)
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.border).frame(width: 0.5) }
    }

    @ViewBuilder private var page: some View {
        switch model.settingsPage {
        case .general: GeneralPage(model: model)
        case .scheduler: SchedulerPage(model: model)
        case .smartSpeed: SmartSpeedPage(model: model)
        case .tags: EmptyView()
        case .engines: EnginesPage(model: model)
        case .proxy: ProxyPage(model: model)
        case .torrents: TorrentsPage(model: model)
        case .browsers: BrowsersPage(model: model)
        case .search: SearchPage(model: model)
        case .donation: DonationPage()
        case .about: AboutPage(model: model)
        }
    }
}

/// A titled card of rows with lines between them.
struct SettingsGroup<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title { Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary).padding(.leading, 4) }
            VStack(alignment: .leading, spacing: 0) {
                _VariadicView.Tree(Lines()) { content }
            }
            .frame(maxWidth: .infinity, alignment: .leading).card()
            if let footer { Text(footer).font(.system(size: 11)).foregroundStyle(Theme.secondary).padding(.leading, 4).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.bottom, 18)
    }

    private struct Lines: _VariadicView_MultiViewRoot {
        func body(children: _VariadicView.Children) -> some View {
            ForEach(children) { child in
                child.padding(.horizontal, 14).padding(.vertical, 9)
                if child.id != children.last?.id { Rectangle().fill(Theme.border).frame(height: 0.5).padding(.leading, 14) }
            }
        }
    }
}

struct SettingsRow<Content: View>: View {
    let title: String
    var caption: String?
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 12) {
            RowLabel(title: title, caption: caption)
            Spacer(minLength: 12)
            content
        }
        .frame(minHeight: 28)
    }
}

struct RowLabel: View {
    let title: String
    var caption: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            if let caption { Text(caption).font(.system(size: 11)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

struct SwitchRow: View {
    let title: String
    var caption: String?
    @Binding var isOn: Bool
    init(_ title: String, caption: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.caption = caption
        _isOn = isOn
    }
    var body: some View { Toggle(isOn: $isOn) { RowLabel(title: title, caption: caption) }.toggleStyle(HarborToggleStyle()).frame(minHeight: 28) }
}

struct MenuPicker<Value: Hashable>: View {
    let title: String
    let values: [Value]
    @Binding var selection: Value
    let name: (Value) -> String
    var body: some View {
        Picker(title, selection: $selection) { ForEach(values, id: \.self) { Text(name($0)).tag($0) } }.labelsHidden().pickerStyle(.menu).fixedSize()
    }
}
