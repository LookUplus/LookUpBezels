import AppKit
import ServiceManagement
import SwiftUI

struct ProductCatalogView: View {
    let monitor: MonitorRuntime
    @Bindable var selection: DashboardSelection

    private var families: [ProductFamily] {
        ProductFamily.allCases.filter { category in monitor.state.products.contains { $0.family == category } }
    }

    private var visibleProducts: [BezelProduct] {
        let query = selection.search.trimmingCharacters(in: .whitespacesAndNewlines)
        return monitor.state.products.filter { product in
            (selection.family == nil || product.family == selection.family) && (query.isEmpty || product.name.localizedStandardContains(query))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(BezelTheme.muted).accessibilityHidden(true)
                TextField("搜索产品名称", text: $selection.search).textFieldStyle(.plain)
                if !selection.search.isEmpty {
                    Button { selection.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(BezelTheme.muted).accessibilityLabel("清除搜索")
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 13).padding(.vertical, 10)
            .bezelPanel(radius: 11)

            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    FilterChoice(label: "全部", selected: selection.family == nil) { selection.family = nil }
                    ForEach(families) { category in
                        FilterChoice(label: category.rawValue, selected: selection.family == category) { selection.family = category }
                    }
                }
            }
            .scrollIndicators(.hidden)

            if visibleProducts.isEmpty {
                EmptyPanel(symbol: "square.stack", title: monitor.state.products.isEmpty ? "等待 Apple 目录同步" : "没有匹配的产品",
                           detail: monitor.state.products.isEmpty ? "你可以用「立即检查」获取官方目录。" : "试试其他关键词或产品分类。")
                    .frame(minHeight: 170)
                    .bezelPanel()
            } else {
                let products = visibleProducts
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(families) { category in
                        let group = products.filter { $0.family == category }
                        if !group.isEmpty { productGroup(group, name: category.rawValue) }
                    }
                }
            }
        }
    }

    private func productGroup(_ products: [BezelProduct], name: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(BezelTheme.muted)
                .padding(.top, 14).padding(.bottom, 5).padding(.horizontal, 15)
            ForEach(products) { product in
                if product.id != products.first?.id { Divider().padding(.horizontal, 15) }
                productRow(product)
            }
        }
        .padding(.bottom, 3)
        .bezelPanel()
    }

    private func productRow(_ product: BezelProduct) -> some View {
        let missing = monitor.state.suspectedRemovals.contains(product.id)
        let queued = monitor.state.jobs.contains { $0.product.id == product.id }
        return HStack(spacing: 11) {
            BezelGlyph(symbol: product.family.icon, tint: BezelTheme.lavender, fill: BezelTheme.neutralWash)
            Text(product.name).font(.system(size: 13, weight: .semibold)).lineLimit(2)
            Spacer(minLength: 6)
            if missing || queued {
                Text(missing ? "待确认下架" : "已排队").font(.system(size: 11.5)).foregroundStyle(BezelTheme.warning)
            } else {
                Button { monitor.download(product) } label: { Label("获取 PSD", systemImage: "arrow.down") }
                    .buttonStyle(BezelButton(small: true)).disabled(monitor.isWorking)
                    .accessibilityHint("下载 \(product.name) 的官方 Photoshop 文件")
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
                    .buttonStyle(BezelButton(small: true)).disabled(monitor.isWorking)
            }
            ForEach(monitor.state.jobs) { job in
                HStack(alignment: .top, spacing: 9) {
                    BezelGlyph(symbol: job.kind.icon, size: 30)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(job.product.name).font(.system(size: 13, weight: .semibold))
                        if monitor.state.suspectedRemovals.contains(job.product.id) {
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
                    if let license = job.license, monitor.needsReview(job) {
                        Button("查看条款") { selection.license = license }.buttonStyle(BezelButton(small: true))
                    } else if let date = job.retryAt, monitor.automatic {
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
                .buttonStyle(BezelButton(prominent: true)).disabled(monitor.isWorking)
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
            if let problem = monitor.actionProblem {
                statusMessage(problem, symbol: "exclamationmark.circle", tint: BezelTheme.warning)
            }

            VStack(alignment: .leading, spacing: 0) {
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
