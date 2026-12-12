import AppKit
import Observation
import ServiceManagement
@preconcurrency import UserNotifications

enum CheckInterval: Int, CaseIterable, Identifiable {
    case oneHour = 1, threeHours = 3, sixHours = 6, oneDay = 24

    var id: Int { rawValue }
    var seconds: TimeInterval { 3_600 * Double(rawValue) }
    var label: String { self == .oneDay ? "每天" : "每 \(rawValue) 小时" }
}

enum NotificationPermission {
    case notAsked, allowed, disabled

    var label: String {
        switch self {
        case .notAsked: "等待授权"
        case .allowed: "已开启"
        case .disabled: "系统已关闭"
        }
    }
}

@MainActor @Observable
final class MonitorRuntime {
    private(set) var state = WatchState()
    private(set) var automatic: Bool
    private(set) var interval: CheckInterval
    private(set) var operation: String?
    private(set) var catalogProblem: String?
    private(set) var storageProblem: String?
    private(set) var actionProblem: String?
    private(set) var approvedLicenses: Set<String>
    private(set) var nextCatalogCheck = Date.now
    private(set) var loginStatus: SMAppService.Status = .notRegistered
    private(set) var notificationPermission: NotificationPermission = .notAsked

    let location: DownloadLocation
    @ObservationIgnored private let store: StateStore
    @ObservationIgnored private let apple: AppleClient
    @ObservationIgnored private let pendingImages: PendingImageCache
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var requestedProducts: Set<String> = []
    @ObservationIgnored private let login = SMAppService.loginItem(identifier: "com.lookuplus.bezels.login")
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var loadedState = false
    @ObservationIgnored private var sendingNotifications = false
    @ObservationIgnored private var notifiedLicenses: Set<String>

    init(store: StateStore = .standard, location: DownloadLocation = .standard,
         apple: AppleClient = AppleClient(), defaults: UserDefaults = .standard,
         pendingImages: PendingImageCache = .standard) {
        self.store = store
        self.location = location
        self.apple = apple
        self.defaults = defaults
        self.pendingImages = pendingImages
        automatic = defaults.object(forKey: "automaticChecks") as? Bool ?? true
        interval = CheckInterval(rawValue: defaults.integer(forKey: "intervalHours")) ?? .sixHours
        approvedLicenses = Set(defaults.stringArray(forKey: "approvedAppleLicenses") ?? [])
        notifiedLicenses = Set(defaults.stringArray(forKey: "notifiedAppleLicenses") ?? [])
    }

    var isWorking: Bool { operation != nil }
    var problem: String? { storageProblem ?? catalogProblem }
    private var nextCheck: Date {
        guard problem == nil, let retry = state.revisionGaps?.retryAt else { return nextCatalogCheck }
        return min(nextCatalogCheck, retry)
    }

    var scheduledCheck: Date? { automatic ? nextCheck : nil }
    var revisionNotice: String? {
        guard let gaps = state.revisionGaps else { return nil }
        var messages: [String] = []
        if !gaps.failedURLs.isEmpty {
            let retry = automatic ? "将在下次检查时重试。" : "可点「立即检查」重试。"
            messages.append("\(gaps.failedURLs.count) 个资源的版本查询失败，\(retry)")
        }
        if !gaps.unversionedURLs.isEmpty {
            messages.append("Apple 未提供 \(gaps.unversionedURLs.count) 个资源的版本信息，只能跟踪它们的链接变动。")
        }
        return messages.joined(separator: " ")
    }

    var canRetryDownloads: Bool { !isWorking && !runnableJobs.isEmpty }
    var needsLicenseReview: Bool { state.jobs.contains { needsReview($0) } }

    var loginLabel: String {
        switch loginStatus {
        case .enabled: "已开启"
        case .requiresApproval: "等待系统批准"
        default: "已关闭"
        }
    }

    func start() {
        guard wakeObserver == nil else { return }
        Task.detached(priority: .background) { [pendingImages] in pendingImages.prune() }
        loadIfNeeded()
        nextCatalogCheck = nextDateFromCatalog()
        refreshSystemStatus()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        armTimer()
    }

    func setAutomatic(_ enabled: Bool) {
        automatic = enabled
        defaults.set(enabled, forKey: "automaticChecks")
        armTimer()
    }

    func setInterval(_ value: CheckInterval) {
        interval = value
        defaults.set(value.rawValue, forKey: "intervalHours")
        nextCatalogCheck = nextDateFromCatalog()
        armTimer()
    }

    func checkNow() { begin(checkCatalog: true, downloads: .due) }

    func retryDownloads() { begin(checkCatalog: false, downloads: .all) }

    func needsReview(_ job: DownloadJob) -> Bool {
        job.license.map { !approvedLicenses.contains($0.id) } ?? false
    }

    func approveLicense(_ license: AppleLicense) {
        guard state.jobs.contains(where: { $0.license?.id == license.id }) else { return }
        approvedLicenses.insert(license.id)
        defaults.set(approvedLicenses.sorted(), forKey: "approvedAppleLicenses")
        requestDownloads(for: state.jobs.filter { $0.license?.id == license.id }.map { $0.product.id })
    }

    func download(_ product: BezelProduct) {
        guard loadIfNeeded(), !state.suspectedRemovals.contains(product.id) else { return }
        var next = state
        next.enqueue(product, kind: .manual, at: .now)
        do {
            try commit(next)
            requestDownloads(for: [product.id])
        } catch { storageProblem = error.localizedDescription }
    }

    private func requestDownloads(for products: [String]) {
        requestedProducts.formUnion(products)
        if !isWorking { begin(checkCatalog: false, downloads: .requested) }
    }

    func setLogin(_ enabled: Bool) {
        actionProblem = nil
        do {
            if enabled { try login.register() }
            else { try login.unregister() }
        } catch {
            actionProblem = "登录启动设置暂时无法更新。\(error.localizedDescription)"
        }
        loginStatus = login.status
    }

    func refreshSystemStatus() {
        loginStatus = login.status
        Task {
            await readNotificationPermission()
            await sendChangeNotifications()
        }
    }

    func configureNotifications() {
        switch notificationPermission {
        case .allowed, .disabled:
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
        case .notAsked:
            Task {
                actionProblem = nil
                do { _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
                catch { actionProblem = error.localizedDescription }
                await readNotificationPermission()
                await sendChangeNotifications()
            }
        }
    }

    func testNotification() {
        Task {
            await readNotificationPermission()
            guard notificationPermission == .allowed else { return }
            let content = UNMutableNotificationContent()
            content.title = "LookUp Bezels"
            content.body = "通知已就绪。Apple 产品边框发生变化时，会在这里提醒你。"
            content.sound = .default
            do {
                try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString,
                                                                                       content: content, trigger: nil))
                actionProblem = nil
            } catch { actionProblem = error.localizedDescription }
        }
    }

    func dismissActionProblem() {
        actionProblem = nil
    }

    func openDownloads() {
        do {
            try FileManager.default.createDirectory(at: location.root, withIntermediateDirectories: true)
            NSWorkspace.shared.open(location.root)
            actionProblem = nil
        } catch {
            actionProblem = "无法打开下载目录。\(error.localizedDescription)"
        }
    }

    func reveal(_ receipt: DownloadReceipt) {
        let folder = location.root.appendingPathComponent(receipt.directoryName, isDirectory: true)
        if FileManager.default.fileExists(atPath: folder.path) {
            actionProblem = nil
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        } else {
            actionProblem = "在下载目录中找不到「\(receipt.directoryName)」。可从在线目录重新获取 PSD。"
        }
    }

    private func tick() {
        guard automatic, !isWorking else { return }
        let now = Date.now
        let shouldReadCatalog = now >= nextCatalogCheck
        if now >= nextCheck || runnableJobs.contains(where: { ($0.retryAt ?? .distantPast) <= now }) {
            begin(checkCatalog: shouldReadCatalog, downloads: .automatic)
        } else {
            armTimer()
        }
    }

    private var runnableJobs: [DownloadJob] {
        state.jobs.filter { !state.suspectedRemovals.contains($0.product.id) && !needsReview($0) }
    }

    private func armTimer() {
        timer?.invalidate()
        timer = nil
        guard automatic, !isWorking else { return }
        let retry = runnableJobs.map { $0.retryAt ?? .now }.min() ?? .distantFuture
        let deadline = max(min(nextCheck, retry), Date.now.addingTimeInterval(0.1))
        let next = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        next.tolerance = min(60, max(0, deadline.timeIntervalSinceNow * 0.08))
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    private func nextDateFromCatalog() -> Date {
        guard let last = state.lastCatalogCheck else { return .now }
        return last.addingTimeInterval(state.suspectedRemovals.isEmpty ? interval.seconds : 600)
    }

    @discardableResult
    private func loadIfNeeded() -> Bool {
        guard !loadedState else { return true }
        do {
            state = try store.load()
            loadedState = true
            storageProblem = nil
        } catch { storageProblem = error.localizedDescription }
        return loadedState
    }

    private func commit(_ next: WatchState) throws {
        try store.save(next)
        state = next
        storageProblem = nil
    }

    private enum Downloads { case automatic, due, all, requested }

    private func begin(checkCatalog: Bool, downloads: Downloads) {
        guard !isWorking else { return }
        guard loadIfNeeded() else {
            nextCatalogCheck = Date.now.addingTimeInterval(600)
            armTimer()
            return
        }
        timer?.invalidate()
        operation = checkCatalog ? "正在检查 Apple 目录" : "正在准备下载"
        Task {
            defer {
                operation = nil
                armTimer()
            }
            if checkCatalog {
                await updateCatalog()
            } else if downloads == .automatic, let gaps = state.revisionGaps,
                      let retry = gaps.retryAt, retry <= .now, problem == nil {
                await retryRevisions(gaps.failedURLs)
            }
            await sendChangeNotifications()

            let installer = PSDInstaller(apple: apple, location: location, pendingImages: pendingImages)
            if downloads != .requested {
                let jobs = runnableJobs.filter { downloads == .all || ($0.retryAt ?? .distantPast) <= .now }
                for job in jobs {
                    // Let an overdue scan run between background downloads.
                    if downloads == .automatic && nextCheck <= .now { break }
                    let requested = requestedProducts.remove(job.product.id) != nil
                    guard requested || downloads != .automatic || automatic else { continue }
                    await install(job, using: installer)
                }
            }
            // A click during a catalog request or another download joins the same serial worker.
            while !requestedProducts.isEmpty {
                let requested = requestedProducts
                requestedProducts.removeAll()
                for job in runnableJobs where requested.contains(job.product.id) {
                    await install(job, using: installer)
                }
            }
        }
    }

    private func install(_ job: DownloadJob, using installer: PSDInstaller) async {
        operation = "正在下载 \(job.product.name)"
        do {
            let receipt = try await installer.install(job, approvedLicenses: approvedLicenses)
            var next = state
            next.finish(job, receipt: receipt, at: .now)
            try commit(next)
            await sendChangeNotifications()
        } catch BezelError.licenseRequired(let license) {
            var next = state
            guard let index = next.jobs.firstIndex(where: { $0.id == job.id }) else { return }
            next.jobs[index].license = license
            next.jobs[index].problem = nil
            next.jobs[index].retryAt = nil
            do {
                try commit(next)
                await sendChangeNotifications()
            } catch {
                storageProblem = error.localizedDescription
                state.jobs[index] = next.jobs[index]
            }
        } catch {
            var next = state
            guard let index = next.jobs.firstIndex(where: { $0.id == job.id }) else { return }
            next.jobs[index].retry(after: error, at: .now)
            do { try commit(next) }
            catch {
                storageProblem = error.localizedDescription
                // Back off even while the state file cannot be saved. The disk queue remains recoverable.
                state.jobs[index] = next.jobs[index]
            }
        }
    }

    private func updateCatalog() async {
        do {
            let catalog = try await apple.catalog()
            var next = state
            next.recordCatalog(catalog, at: .now)
            try commit(next)
            catalogProblem = nil
            nextCatalogCheck = nextDateFromCatalog()
        } catch {
            catalogProblem = error.localizedDescription
            nextCatalogCheck = Date.now.addingTimeInterval(600)
        }
    }

    private func retryRevisions(_ urls: Set<URL>) async {
        operation = "正在重试资源版本查询"
        let scan = await apple.probeRevisions(for: urls)
        var next = state
        next.recordRevisions(scan, at: .now)
        do {
            try commit(next)
        } catch {
            storageProblem = error.localizedDescription
            nextCatalogCheck = .now.addingTimeInterval(600)
        }
    }

    private func readNotificationPermission() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        switch status {
        case .notDetermined: notificationPermission = .notAsked
        case .authorized, .provisional, .ephemeral: notificationPermission = .allowed
        default: notificationPermission = .disabled
        }
    }

    private func sendChangeNotifications() async {
        guard !sendingNotifications, !state.unsentNotifications.isEmpty || needsLicenseReview else { return }
        sendingNotifications = true
        defer { sendingNotifications = false }
        await readNotificationPermission()
        guard notificationPermission == .allowed else { return }

        let events = state.events.reversed().filter { state.unsentNotifications.contains($0.id) }
        for event in events {
            let content = UNMutableNotificationContent()
            content.title = "产品边框\(event.kind.label)"
            if let download = event.download {
                content.body = "\(event.productName) · 已将 \(download.fileCount) 个 PSD 存入「下载」。"
            } else {
                content.body = "\(event.productName) 已从 Apple Developer Product Bezels 下架。"
            }
            content.sound = .default
            let request = UNNotificationRequest(identifier: event.id.uuidString, content: content, trigger: nil)
            do {
                try await UNUserNotificationCenter.current().add(request)
                var next = state
                next.unsentNotifications.remove(event.id)
                try commit(next)
            } catch {
                actionProblem = "提醒暂时无法发送。\(error.localizedDescription)"
                break
            }
        }

        for job in state.jobs where needsReview(job) {
            guard let license = job.license, !notifiedLicenses.contains(license.id) else { continue }
            let content = UNMutableNotificationContent()
            content.title = "Apple 素材许可待确认"
            content.body = "\(job.product.name) 的 PSD 正在等待。打开 LookUp Bezels 查看 Apple 条款。"
            content.sound = .default
            do {
                try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "terms-\(license.id)",
                                                                                       content: content, trigger: nil))
                notifiedLicenses.insert(license.id)
                defaults.set(notifiedLicenses.sorted(), forKey: "notifiedAppleLicenses")
            } catch {
                actionProblem = "提醒暂时无法发送。\(error.localizedDescription)"
                break
            }
        }
    }
}
