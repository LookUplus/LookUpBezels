import AppKit
import SwiftUI

enum DashboardPage: String, CaseIterable, Identifiable {
    case overview, catalog, activity, settings

    var id: Self { self }

    var label: String {
        switch self {
        case .overview: "监控概览"
        case .catalog: "在线目录"
        case .activity: "活动记录"
        case .settings: "设置"
        }
    }

    var title: String { self == .overview ? "产品边框监控" : label }

    var caption: String {
        switch self {
        case .overview: "Apple Developer · Product Bezels"
        case .catalog: "Apple 官方在架的 Photoshop 边框资源"
        case .activity: "查看边框变化和已保存的 PSD 文件"
        case .settings: "管理后台运行、登录启动与系统提醒"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "rectangle.grid.2x2"
        case .catalog: "square.stack"
        case .activity: "clock.arrow.circlepath"
        case .settings: "gearshape"
        }
    }
}

enum CatalogFilter: Equatable {
    case all, family(ProductFamily), suspectedRemovals
}

@MainActor @Observable
final class DashboardSelection {
    var page = DashboardPage.overview
    var search = ""
    var catalogFilter = CatalogFilter.all
    var requestsSearchFocus = false
    var activityFilter: ChangeKind?
    var license: AppleLicense?

    func openCatalog(_ filter: CatalogFilter) {
        search = ""
        catalogFilter = filter
        page = .catalog
    }

    func findInCatalog() {
        if page != .catalog { openCatalog(.all) }
        requestsSearchFocus = true
    }

    func filteredProducts(in state: WatchState) -> [BezelProduct] {
        let words = search.split(whereSeparator: \.isWhitespace).map(String.init)
        return state.products.filter { product in
            switch catalogFilter {
            case .family(let family) where family != product.family: return false
            case .suspectedRemovals where !state.suspectedRemovals.contains(product.id): return false
            default: return words.allSatisfy { product.name.localizedStandardContains($0) }
            }
        }
    }
}

struct BezelDashboard: View {
    let monitor: MonitorRuntime
    @Bindable var selection: DashboardSelection

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            BezelTheme.border.frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                header
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let problem = monitor.problem {
                            statusMessage(problem, symbol: "exclamationmark.circle", tint: BezelTheme.warning)
                        }
                        if let problem = monitor.actionProblem, problem != monitor.problem {
                            HStack {
                                statusMessage(problem, symbol: "exclamationmark.circle", tint: BezelTheme.warning)
                                Button(action: monitor.dismissActionProblem) { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain).accessibilityLabel("关闭提示")
                            }
                        }
                        if let notice = monitor.revisionNotice, selection.page == .catalog || selection.page == .overview {
                            statusMessage(notice, symbol: "exclamationmark.triangle", tint: BezelTheme.warning)
                        }
                        switch selection.page {
                        case .overview: overview
                        case .catalog: ProductCatalogView(monitor: monitor, selection: selection)
                        case .activity: ActivityList(monitor: monitor, selection: selection)
                        case .settings: MonitorSettingsView(monitor: monitor)
                        }
                    }
                    .frame(maxWidth: 1_080)
                    .padding(.horizontal, 28)
                    .padding(.bottom, 28)
                    .frame(maxWidth: .infinity)
                }
                .id(selection.page)
            }
            .tint(BezelTheme.coral)
            .background(BezelTheme.canvas)
        }
        .foregroundStyle(BezelTheme.ink)
        .tint(BezelTheme.coralInk)
        .ignoresSafeArea(.container, edges: .top)
        .sheet(item: $selection.license) { license in
            AppleLicenseReview(license: license, monitor: monitor)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                BezelGlyph(symbol: "rectangle.on.rectangle", size: 35)
                VStack(alignment: .leading, spacing: 3) {
                    Text("LookUp Bezels").font(.system(size: 15, weight: .bold))
                    Text("Apple 产品边框").font(.system(size: 11)).foregroundStyle(BezelTheme.muted)
                }
            }
            .padding(.leading, 3)
            .padding(.bottom, 28)

            ForEach(DashboardPage.allCases) { page in
                let selected = selection.page == page
                Button {
                    selection.page = page
                } label: {
                    Label(page.label, systemImage: page.symbol)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? BezelTheme.coralInk : BezelTheme.ink)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                        .background(selected ? BezelTheme.coralWash : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .padding(.bottom, 4)
            }

            Spacer()

            Link(destination: AppleBezels.section) {
                HStack(spacing: 8) {
                    Image(systemName: "globe").accessibilityHidden(true)
                    Text("Apple 官方目录")
                    Spacer(minLength: 4)
                    Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold)).accessibilityHidden(true)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(BezelTheme.muted)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 52)
        .padding(.bottom, 17)
        .frame(width: 194)
        .background(BezelTheme.sidebar)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(selection.page.title).font(.system(size: 28, weight: .bold, design: .default))
                Text(selection.page.caption).font(.system(size: 12.5)).foregroundStyle(BezelTheme.muted)
            }
            Spacer(minLength: 6)
            Button { monitor.openDownloads() } label: { Label("下载目录", systemImage: "folder") }
                .buttonStyle(BezelButton())
            Button { monitor.checkNow() } label: {
                if monitor.isWorking {
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.mini).frame(width: 13, height: 13)
                        Text("处理中")
                    }
                } else {
                    Label("立即检查", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(BezelButton(prominent: true))
            .accessibilityLabel(monitor.operation ?? "立即检查")
            .help(monitor.operation ?? "检查 Apple 官方目录是否有变动")
            .disabled(monitor.isWorking)
        }
        .frame(maxWidth: 1_080)
        .padding(.horizontal, 28)
        .padding(.top, 43)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity)
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 15) {
            hero
            HStack(spacing: 14) {
                metric("目录产品", count: monitor.state.lastCatalogCheck == nil ? "—" : String(monitor.state.products.count),
                       symbol: "square.stack") { selection.openCatalog(.all) }
                metric("待下载", count: String(monitor.state.jobs.count), symbol: "arrow.down.to.line") {
                    selection.page = .activity
                }
                metric("下架待确认", count: String(monitor.state.suspectedRemovals.count), symbol: "minus.circle") {
                    selection.openCatalog(.suspectedRemovals)
                }
            }

            HStack(alignment: .top, spacing: 14) {
                recentActivity.frame(maxWidth: .infinity, alignment: .topLeading)
                backgroundCard.frame(width: 246, alignment: .topLeading)
            }
        }
    }

    private var hero: some View {
        let shape = RoundedRectangle(cornerRadius: 18)
        return ZStack(alignment: .trailing) {
            shape.fill(LinearGradient(colors: [Color(red: 0.20, green: 0.22, blue: 0.31),
                                               Color(red: 0.14, green: 0.15, blue: 0.22)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
            WindowIllustration().frame(width: 276, height: 166).padding(.trailing, 15)
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 6) {
                    Circle().fill(monitor.automatic ? Color(red: 0.55, green: 0.86, blue: 0.76) : .white.opacity(0.45))
                        .frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(monitor.automatic ? "自动检查 · \(monitor.interval.label)" : "自动检查已暂停")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(0.83))

                Text(heroTitle).font(.system(size: 23, weight: .bold)).foregroundStyle(.white).lineLimit(2)

                HStack(alignment: .top, spacing: 24) {
                    heroDate("上次目录检查", date: monitor.state.lastCatalogCheck, placeholder: "等待首次检查")
                    heroDate("下次检查", date: monitor.scheduledCheck, placeholder: "已暂停")
                }
            }
            .padding(.leading, 24)
            .padding(.trailing, 250)
            .padding(.vertical, 23)
            .frame(maxWidth: .infinity, minHeight: 170, alignment: .leading)
        }
        .clipShape(shape)
    }

    private var heroTitle: String {
        if let operation = monitor.operation { return operation }
        if monitor.problem != nil { return "等待重新检查" }
        if monitor.state.lastCatalogCheck == nil { return "准备建立目录基线" }
        guard monitor.automatic else { return "监控已暂停" }
        if let gaps = monitor.state.revisionGaps {
            return gaps.failedURLs.isEmpty ? "部分资源缺少版本信息" : "资源版本待复查"
        }
        return "后台监控中"
    }

    private func heroDate(_ label: String, date: Date?, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 11)).foregroundStyle(.white.opacity(0.58))
            Text(date.map(monitorDate) ?? placeholder).font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.9)).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private func metric(_ label: String, count: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                BezelGlyph(symbol: symbol, tint: BezelTheme.lavender, fill: BezelTheme.neutralWash, size: 35)
                VStack(alignment: .leading, spacing: 3) {
                    Text(label).font(.system(size: 11.5, weight: .medium)).foregroundStyle(BezelTheme.muted)
                    Text(count).font(.system(size: 21, weight: .semibold, design: .rounded).monospacedDigit())
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(BezelTheme.muted)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 12)
            .bezelPanel(radius: 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private var recentActivity: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("最近活动").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button("查看记录") {
                    selection.activityFilter = nil
                    selection.page = .activity
                }
                    .buttonStyle(.plain).foregroundStyle(BezelTheme.coralInk).font(.system(size: 12, weight: .semibold))
            }
            if monitor.state.events.isEmpty {
                EmptyPanel(symbol: "clock.arrow.circlepath", title: "暂无边框变更",
                           detail: "新增、更新和下架记录会显示在这里。")
                    .frame(minHeight: 113)
            } else {
                ForEach(monitor.state.events.prefix(3)) { event in
                    EventRow(event: event, compact: true, onReveal: monitor.reveal)
                }
            }
        }
        .padding(16)
        .bezelPanel()
    }

    private var backgroundCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("后台配置").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button("管理") { selection.page = .settings }
                    .buttonStyle(.plain).foregroundStyle(BezelTheme.coralInk).font(.system(size: 12, weight: .semibold))
            }
            configurationRow("登录时启动", value: monitor.loginLabel, symbol: "power", ready: monitor.loginStatus == .enabled)
            configurationRow("系统通知", value: monitor.notificationPermission.label, symbol: "bell", ready: monitor.notificationPermission == .allowed)
            if monitor.needsLicenseReview {
                Button("查看待确认许可") { selection.page = .activity }
                    .buttonStyle(.plain).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(BezelTheme.coralInk)
                    .padding(.top, 3)
            } else {
                Text(monitor.automatic ? "关闭窗口后继续在后台检查。" : "自动检查已暂停，可手动检查。")
                    .font(.system(size: 11.5)).foregroundStyle(BezelTheme.muted)
                    .padding(.top, 3)
            }
        }
        .padding(16)
        .bezelPanel()
    }

    private func configurationRow(_ label: String, value: String, symbol: String, ready: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).frame(width: 14).foregroundStyle(BezelTheme.muted).accessibilityHidden(true)
            Text(label).font(.system(size: 12, weight: .medium))
            Spacer(minLength: 4)
            Text(value).font(.system(size: 11.5, weight: .medium)).foregroundStyle(ready ? BezelTheme.jade : BezelTheme.muted)
        }
        .accessibilityElement(children: .combine)
    }
}

func monitorDate(_ date: Date) -> String {
    date.formatted(.dateTime.month(.defaultDigits).day().hour(.twoDigits(amPM: .omitted)).minute().locale(Locale(identifier: "zh_CN")))
}

@MainActor
func statusMessage(_ message: String, symbol: String, tint: Color = BezelTheme.muted) -> some View {
    Label(message, systemImage: symbol)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(tint)
        .lineLimit(3)
        .help(message)
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .bezelPanel(radius: 11)
}

struct EmptyPanel: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 7) {
            BezelGlyph(symbol: symbol, tint: BezelTheme.lavender, fill: BezelTheme.neutralWash, size: 33)
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(detail).font(.system(size: 11.5)).foregroundStyle(BezelTheme.muted).multilineTextAlignment(.center)
        }
        .padding(12)
        .frame(maxWidth: .infinity)
    }
}
