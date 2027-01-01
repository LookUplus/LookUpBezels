import AppKit
import ServiceManagement
import SwiftUI

struct ProductCatalogView: View {
    let monitor: MonitorRuntime
    @Bindable var selection: DashboardSelection
    @FocusState private var searchFocused: Bool

    var body: some View {
        let products = monitor.state.products
        let availableFamilies = Set(products.map(\.family))
        let suspected = monitor.state.suspectedRemovals
        let queued = Set(monitor.state.jobs.map(\.product.id))
        let matches = selection.filteredProducts(in: monitor.state)
        let groups = Dictionary(grouping: matches, by: \.family)

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(BezelTheme.muted).accessibilityHidden(true)
                TextField("搜索产品名称", text: $selection.search)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .help("搜索产品名称（⌘F）")
                    .onExitCommand {
                        if selection.search.isEmpty { searchFocused = false }
                        else { selection.search = "" }
                    }
                if !selection.search.isEmpty {
                    Button {
                        selection.search = ""
                        searchFocused = true
                    } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(BezelTheme.muted).accessibilityLabel("清除搜索")
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 13).padding(.vertical, 10)
            .bezelPanel(radius: 11)

            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    FilterChoice(label: "全部", selected: selection.catalogFilter == .all) { selection.catalogFilter = .all }
                    if !suspected.isEmpty || selection.catalogFilter == .suspectedRemovals {
                        FilterChoice(label: "待确认下架", selected: selection.catalogFilter == .suspectedRemovals) {
                            selection.catalogFilter = .suspectedRemovals
                        }
                    }
                    ForEach(ProductFamily.allCases) { family in
                        if availableFamilies.contains(family) || selection.catalogFilter == .family(family) {
                            FilterChoice(label: family.rawValue, selected: selection.catalogFilter == .family(family)) {
                                selection.catalogFilter = .family(family)
                            }
                        }
                    }
                }
            }

            if matches.isEmpty {
                VStack(spacing: 0) {
                    if selection.catalogFilter == .suspectedRemovals && suspected.isEmpty {
                        EmptyPanel(symbol: "checkmark.circle", title: "暂无待确认下架的产品",
                                   detail: "产品首次从 Apple 目录消失时会显示在这里。")
                    } else if monitor.state.lastCatalogCheck == nil {
                        EmptyPanel(symbol: "square.stack", title: "等待 Apple 目录同步", detail: "你可以用「立即检查」获取官方目录。")
                    } else {
                        EmptyPanel(symbol: "magnifyingglass", title: "没有匹配的产品", detail: "试试其他关键词或产品分类。")
                    }
                    if !selection.search.isEmpty || selection.catalogFilter != .all {
                        Button("显示全部产品") { selection.openCatalog(.all) }.buttonStyle(BezelButton(small: true))
                    }
                }
                .frame(minHeight: 170)
                .bezelPanel()
            } else {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(ProductFamily.allCases) { family in
                        if let group = groups[family] {
                            productGroup(group, name: family.rawValue, suspected: suspected, queued: queued)
                        }
                    }
                }
            }
        }
        .onChange(of: selection.requestsSearchFocus, initial: true) { _, requested in
            if requested {
                searchFocused = true
                selection.requestsSearchFocus = false
            }
        }
    }

    private func productGroup(_ products: [BezelProduct], name: String, suspected: Set<String>, queued: Set<String>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(BezelTheme.muted)
                .padding(.top, 14).padding(.bottom, 5).padding(.horizontal, 15)
            ForEach(products) { product in
                if product.id != products.first?.id { Divider().padding(.horizontal, 15) }
                productRow(product, missing: suspected.contains(product.id), queued: queued.contains(product.id))
            }
        }
        .padding(.bottom, 3)
        .bezelPanel()
    }

    private func productRow(_ product: BezelProduct, missing: Bool, queued: Bool) -> some View {
        HStack(spacing: 11) {
            BezelGlyph(symbol: product.family.icon, tint: BezelTheme.lavender, fill: BezelTheme.neutralWash)
            VStack(alignment: .leading, spacing: 3) {
                Text(product.name).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                if !missing, let gaps = monitor.state.revisionGaps {
                    if !product.urls.isDisjoint(with: gaps.failedURLs) {
                        Text("版本查询失败").font(.system(size: 11.5)).foregroundStyle(BezelTheme.warning)
                    } else if !product.urls.isDisjoint(with: gaps.unversionedURLs) {
                        Text("缺少版本信息").font(.system(size: 11.5)).foregroundStyle(BezelTheme.muted)
                    }
                }
            }
            Spacer(minLength: 6)
            if missing {
                Text("待确认下架").font(.system(size: 11.5)).foregroundStyle(BezelTheme.warning)
            } else if queued {
                Button("查看队列") { selection.page = .activity }
                    .buttonStyle(BezelButton(small: true))
                    .accessibilityLabel("查看 \(product.name) 的下载队列")
            } else {
                Button { monitor.download(product) } label: { Label("获取 PSD", systemImage: "arrow.down") }
                    .buttonStyle(BezelButton(small: true))
                    .accessibilityLabel("获取 \(product.name) 的 PSD")
            }
        }
        .padding(.horizontal, 15).padding(.vertical, 10)
    }
}

private struct FilterChoice: View {
    let label: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label).font(.system(size: 12, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? BezelTheme.coralInk : BezelTheme.muted)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(selected ? BezelTheme.coralWash : BezelTheme.surface, in: Capsule())
                .overlay { Capsule().strokeBorder(selected ? .clear : BezelTheme.border, lineWidth: 1) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

struct ActivityList: View {
    let monitor: MonitorRuntime
    let selection: DashboardSelection

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !monitor.state.jobs.isEmpty { pending }
            HStack(spacing: 7) {
                FilterChoice(label: "全部", selected: selection.activityFilter == nil) { selection.activityFilter = nil }
                ForEach([ChangeKind.added, .updated, .removed, .manual], id: \.self) { kind in
                    FilterChoice(label: kind.label, selected: selection.activityFilter == kind) { selection.activityFilter = kind }
                }
            }
            let events = monitor.state.events.filter { selection.activityFilter == nil || $0.kind == selection.activityFilter }
            if events.isEmpty {
                EmptyPanel(symbol: "clock.arrow.circlepath", title: "暂无记录", detail: "有边框变更或手动下载时，记录会显示在这里。")
                    .frame(minHeight: 170)
                    .bezelPanel()
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(events) { event in
                        if event.id != events.first?.id { Divider().padding(.horizontal, 16) }
                        EventRow(event: event, onReveal: monitor.reveal).padding(.horizontal, 16).padding(.vertical, 12)
                    }
                }
                .bezelPanel()
            }
        }
    }

    private var pending: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("下载队列").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button("立即重试", action: monitor.retryDownloads)
                    .buttonStyle(BezelButton(small: true)).disabled(!monitor.canRetryDownloads)
            }
            ForEach(monitor.state.jobs) { job in
                let suspected = monitor.state.suspectedRemovals.contains(job.product.id)
                HStack(alignment: .top, spacing: 9) {
                    BezelGlyph(symbol: job.kind.icon, size: 30)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(job.product.name).font(.system(size: 13, weight: .semibold))
                        if suspected {
                            Text("等待确认该产品是否下架").font(.system(size: 11.5)).foregroundStyle(BezelTheme.muted)
                        } else if monitor.needsReview(job) {
                            Text("等待确认 Apple 素材许可").font(.system(size: 11.5)).foregroundStyle(BezelTheme.warning)
                        } else if let problem = job.problem {
                            Text(problem).font(.system(size: 11.5)).foregroundStyle(BezelTheme.warning).lineLimit(2).help(problem)
                        } else {
                            Text("等待下载 PSD").font(.system(size: 11.5)).foregroundStyle(BezelTheme.muted)
                        }
                    }
                    Spacer()
                    if let license = job.license, !suspected, monitor.needsReview(job) {
                        Button("查看条款") { selection.license = license }.buttonStyle(BezelButton(small: true))
                    } else if let date = job.retryAt, monitor.automatic, !suspected {
                        Text("重试 \(monitorDate(date))").font(.system(size: 11)).foregroundStyle(BezelTheme.muted)
                    }
                }
            }
        }
        .padding(16)
        .bezelPanel()
    }
}

struct AppleLicenseReview: View {
    let license: AppleLicense
    let monitor: MonitorRuntime
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                BezelGlyph(symbol: "doc.text", size: 37)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Apple 素材许可").font(.system(size: 18, weight: .bold))
                    Text("以下为 Apple 随官方资源包附带的许可原文。")
                        .font(.system(size: 12)).foregroundStyle(BezelTheme.muted)
                }
            }

            ScrollView {
                Text(license.text).font(.system(size: 12.5)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
            .bezelPanel(radius: 11)

            Text("同意后，App 会为附带相同条款的 Apple 资源包沿用本次确认。条款变动时会再次提示。")
                .font(.system(size: 12)).foregroundStyle(BezelTheme.muted).fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 9) {
                Spacer()
                Button("稍后") { dismiss() }.buttonStyle(BezelButton()).keyboardShortcut(.cancelAction)
                Button("同意并继续") {
                    monitor.approveLicense(license)
                    dismiss()
                }
                .buttonStyle(BezelButton(prominent: true))
            }
        }
        .foregroundStyle(BezelTheme.ink)
        .padding(22)
        .frame(width: 660, height: 530)
        .background(BezelTheme.canvas)
    }
}

struct EventRow: View {
    let event: BezelEvent
    var compact = false
    let onReveal: (DownloadReceipt) -> Void

    var body: some View {
        let removed = event.kind == .removed
        HStack(spacing: 9) {
            BezelGlyph(symbol: event.kind.icon, tint: removed ? BezelTheme.lavender : BezelTheme.jade,
                       fill: removed ? BezelTheme.neutralWash : BezelTheme.jadeWash, size: compact ? 30 : 35)
            VStack(alignment: .leading, spacing: 4) {
                Text(event.productName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(detail).font(.system(size: 11.5)).foregroundStyle(BezelTheme.muted).lineLimit(1)
            }
            Spacer(minLength: 5)
            if let download = event.download {
                Button { onReveal(download) } label: {
                    if compact { Image(systemName: "folder") }
                    else { Label("在 Finder 中显示", systemImage: "folder") }
                }
                .buttonStyle(BezelButton(small: true))
                .help("在 Finder 中显示")
                .accessibilityLabel("在 Finder 中显示 \(event.productName)")
            }
        }
    }

    private var detail: String {
        let summary = event.download.map { "\(event.kind.label) · \($0.fileCount) 个 PSD" } ?? event.kind.label
        return "\(summary) · \(monitorDate(event.date))"
    }
}

struct MonitorSettingsView: View {
    let monitor: MonitorRuntime

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                setting("界面外观", detail: "跟随 macOS 系统，或固定使用浅色 / 深色模式。", symbol: "circle.lefthalf.righthalf.filled") {
                    Picker("界面外观", selection: Binding<String>(
                        get: { UserDefaults.standard.string(forKey: "appearance.v1") ?? "system" },
                        set: { raw in
                            UserDefaults.standard.set(raw, forKey: "appearance.v1")
                            BezelAppearanceMode(rawValue: raw)?.apply()
                        }
                    )) {
                        Text("跟随系统").tag("system")
                        Text("浅色模式").tag("light")
                        Text("深色模式").tag("dark")
                    }
                    .labelsHidden()
                    .frame(width: 116)
                }
                Divider().padding(.horizontal, 16)
                setting("自动检查", detail: "在当前 macOS 登录会话内，关闭窗口后仍会运行。", symbol: "clock.arrow.circlepath") {
                    Toggle("自动检查", isOn: Binding(get: { monitor.automatic }, set: monitor.setAutomatic))
                        .toggleStyle(.switch).labelsHidden()
                }
                Divider().padding(.horizontal, 16)
                setting("检查间隔", detail: "Mac 唤醒后补做已到期的检查。", symbol: "timer") {
                    Picker("检查间隔", selection: Binding(get: { monitor.interval }, set: monitor.setInterval)) {
                        ForEach(CheckInterval.allCases) { interval in Text(interval.label).tag(interval) }
                    }
                    .labelsHidden().fixedSize()
                }
                Divider().padding(.horizontal, 16)
                setting("登录时启动", detail: "\(monitor.loginLabel) · 登录 macOS 后静默启动。", symbol: "power") {
                    if monitor.loginStatus == .requiresApproval {
                        Button("系统设置") { SMAppService.openSystemSettingsLoginItems() }.buttonStyle(BezelButton(small: true))
                    }
                    Toggle("登录时启动", isOn: Binding(get: { monitor.loginStatus == .enabled || monitor.loginStatus == .requiresApproval },
                                                         set: monitor.setLogin))
                        .toggleStyle(.switch).labelsHidden()
                }
            }
            .bezelPanel()

            VStack(alignment: .leading, spacing: 0) {
                setting("macOS 通知", detail: "\(monitor.notificationPermission.label) · 点击提醒可打开活动记录。", symbol: "bell") {
                    if monitor.notificationPermission == .allowed {
                        Button("发送测试通知", action: monitor.testNotification).buttonStyle(BezelButton(small: true))
                    }
                    Button(monitor.notificationPermission == .notAsked ? "允许通知" : "系统设置", action: monitor.configureNotifications)
                        .buttonStyle(BezelButton(small: true))
                }
                Divider().padding(.horizontal, 16)
                setting("PSD 存放位置", detail: "下载 / Apple Product Bezels", symbol: "folder") {
                    Button("打开目录", action: monitor.openDownloads).buttonStyle(BezelButton(small: true))
                }
            }
            .bezelPanel()

            HStack {
                Text("LookUp Bezels \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")")
                    .font(.system(size: 11.5)).foregroundStyle(BezelTheme.muted)
                Spacer()
                Button("退出 App") { NSApplication.shared.terminate(nil) }.buttonStyle(BezelButton(small: true))
            }
        }
    }

    private func setting<Control: View>(_ title: String, detail: String, symbol: String,
                                        @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 10) {
            BezelGlyph(symbol: symbol, tint: BezelTheme.lavender, fill: BezelTheme.neutralWash)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(BezelTheme.muted)
            }
            Spacer(minLength: 6)
            control()
        }
        .padding(15)
    }
}
