import AppKit
import HaulenCore
import HaulenEngine
import SwiftUI

struct MenuBarView: View {
    @Bindable var model: AppModel
    let close: () -> Void

    var body: some View {
        let center = model.center, active = center.tasks.filter { $0.status.isRunning }.sorted { $0.addedAt > $1.addedAt }
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                SpeedGauge(speed: center.downloadSpeed, limit: center.speed.limits.download).frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 3) {
                    SpeedReadout(symbol: "arrow.down", speed: center.downloadSpeed, color: Theme.download)
                    SpeedReadout(symbol: "arrow.up", speed: center.uploadSpeed, color: Theme.seeding)
                }
                Spacer()
                Button { withAnimation(Theme.spring) { model.settings.value.smartSpeed.mode = center.speed.limits.isUnlimited ? .preset : .unlimited } } label: {
                    Pill(text: tr(center.speed.limits.isUnlimited ? "speed.unlimited" : "speed.limited"), symbol: center.speed.limits.isUnlimited ? "infinity" : "tortoise", color: center.speed.limits.isUnlimited ? Theme.brand : Theme.amber)
                }
                .buttonStyle(.plain).help(tr("menu.toggleLimit"))
            }
            if active.isEmpty { Text(tr("menu.idle")).font(.system(size: 12)).foregroundStyle(Theme.secondary).frame(maxWidth: .infinity).padding(.vertical, 14) } else {
                VStack(spacing: 10) {
                    ForEach(active.prefix(5)) { task in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack { Image(systemName: task.fileKind.symbol).font(.system(size: 11)).foregroundStyle(task.status.color); Text(task.name).lineLimit(1).truncationMode(.middle); Spacer(); Text(task.status == .seeding ? "↑ " + Format.speed(task.uploadSpeed) : Format.percent(task.fraction)).monospacedDigit().foregroundStyle(Theme.secondary) }.font(.system(size: 12))
                            ProgressBar(fraction: task.fraction, color: task.status.color, isIndeterminate: task.status == .processing, height: 3)
                        }
                    }
                    if active.count > 5 { Text(tr("menu.more", active.count - 5)).font(.system(size: 11)).foregroundStyle(Theme.secondary) }
                }
            }
            Divider()
            HStack(spacing: 6) {
                IconButton(title: tr("main.new"), symbol: "plus", color: Theme.brand) { close(); model.present(.newTask(Draft())) }
                IconButton(title: tr("menu.paste"), symbol: "doc.on.clipboard") { close(); if let text = NSPasteboard.general.string(forType: .string) { model.openMain(); model.accept(text) } }
                IconButton(title: tr("menu.pauseAll"), symbol: "pause.fill") { center.pauseAll() }
                IconButton(title: tr("menu.resumeAll"), symbol: "play.fill") { center.resumeAll() }
                Spacer()
                IconButton(title: tr("main.settings"), symbol: "gearshape") { close(); model.openSettings(model.settingsPage) }
                Button(tr("menu.open")) { close(); model.openMain() }.buttonStyle(QuietButtonStyle())
            }
        }
        .padding(14).frame(width: 320).harbor()
    }
}

struct BasketView: View {
    let model: AppModel
    @State private var isTargeted = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous), speed = model.center.downloadSpeed
        VStack(spacing: 5) {
            Image(systemName: isTargeted ? "tray.and.arrow.down.fill" : "tray.and.arrow.down").font(.system(size: 22, weight: .light)).foregroundStyle(Theme.brand).symbolBounce(isTargeted)
            Text(speed > 0 ? Format.speed(speed) : tr("basket.drop")).font(.system(size: 10, weight: .medium)).monospacedDigit().foregroundStyle(Theme.secondary).lineLimit(1)
        }
        .frame(width: 84, height: 84)
        .background(.ultraThinMaterial, in: shape)
        .overlay(shape.strokeBorder(isTargeted ? Theme.brand : Theme.border, lineWidth: isTargeted ? 2 : 0.5))
        .scaleEffect(isTargeted ? 1.05 : 1).animation(Theme.spring, value: isTargeted)
        .padding(6)
        .onDrop(of: [.fileURL, .url, .plainText], isTargeted: $isTargeted) { model.accept($0) }
        .onTapGesture(count: 2) { model.openMain() }
        .contextMenu { Button(tr("menu.open")) { model.openMain() }; Button(tr("basket.hide")) { model.settings.value.general.showsBasket = false } }
        .harbor().accessibilityLabel(tr("main.basket"))
    }
}

struct OnboardingView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 76, height: 76).accessibilityHidden(true)
            VStack(spacing: 5) {
                Text(tr("welcome.title")).font(.system(size: 20, weight: .semibold))
                Text(tr("welcome.text")).font(.system(size: 13)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 8) { ForEach(EngineKind.allCases, id: \.self) { EngineCard(model: model, kind: $0, allowsCustomPath: false) } }
            HStack(spacing: 6) { Image(systemName: "hand.raised").foregroundStyle(Theme.download); Text(tr("welcome.privacy")).foregroundStyle(Theme.secondary) }.font(.system(size: 12))
            HStack {
                Button(tr("engine.recheck")) { Task { await model.center.refreshEngines(); await model.center.restartEngine() } }.buttonStyle(QuietButtonStyle()).disabled(model.center.isCheckingEngines)
                Spacer()
                Button(tr("welcome.start")) { model.settings.value.general.hasFinishedOnboarding = true; model.dismissSheet() }.buttonStyle(BrandButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 540)
    }
}
