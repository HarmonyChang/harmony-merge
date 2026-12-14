import AppKit
import CryptoKit
import Foundation

/// Semantic version parser & comparator supporting `v0.5.0`, `0.5.0`, `0.6.0-beta.1`.
struct HarmonySemanticVersion: Comparable, Sendable, Equatable, Hashable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int
    let preRelease: String?

    init?(_ rawString: String) {
        var cleaned = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        if let plusIdx = cleaned.firstIndex(of: "+") {
            cleaned = String(cleaned[..<plusIdx])
        }
        guard !cleaned.isEmpty else { return nil }

        let corePart: String
        let prePart: String?
        if let dashIdx = cleaned.firstIndex(of: "-") {
            corePart = String(cleaned[..<dashIdx])
            let suffix = String(cleaned[cleaned.index(after: dashIdx)...])
            prePart = suffix.isEmpty ? nil : suffix
        } else {
            corePart = cleaned
            prePart = nil
        }

        let parts = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var nums: [Int] = []
        for token in parts {
            guard let v = Int(token), v >= 0 else { return nil }
            nums.append(v)
        }
        self.major = nums[0]
        self.minor = nums.count > 1 ? nums[1] : 0
        self.patch = nums.count > 2 ? nums[2] : 0
        self.preRelease = prePart
    }

    var description: String {
        let base = "\(major).\(minor).\(patch)"
        return preRelease.map { "\(base)-\($0)" } ?? base
    }

    static func < (lhs: HarmonySemanticVersion, rhs: HarmonySemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.preRelease, rhs.preRelease) {
        case (nil, nil): return false
        case (.some, nil): return true
        case (nil, .some): return false
        case (.some(let lPre), .some(let rPre)):
            let lParts = lPre.split(separator: ".").map(String.init)
            let rParts = rPre.split(separator: ".").map(String.init)
            for i in 0..<max(lParts.count, rParts.count) {
                if i >= lParts.count { return true }
                if i >= rParts.count { return false }
                let lt = lParts[i], rt = rParts[i]
                if let ln = Int(lt), let rn = Int(rt) {
                    if ln != rn { return ln < rn }
                } else if lt != rt {
                    return lt.localizedStandardCompare(rt) == .orderedAscending
                }
            }
            return false
        }
    }
}

/// Bundled & remote changelog entry displayed in the About / Updates window.
struct HarmonyChangelogEntry: Equatable, Sendable {
    let version: String
    let title: String
    let releaseDate: String
    let notes: [String]
    let releaseURL: URL?

    static let bundledHistory: [HarmonyChangelogEntry] = [
        HarmonyChangelogEntry(
            version: "0.5.1",
            title: "文本比对与三路合并跨屏选区及快捷复制全面升级",
            releaseDate: "2026-12-14",
            notes: [
                "文本比对支持跨屏 Shift+Click 选区、全套键盘 Shift 扩展（方向键 / 按词 / 行首尾 / 翻页 / 文档首尾）与视口自动跟随，只读窗格同步保留低饱和度光标锚点方便确认起点。",
                "新增 60Hz 拖拽边缘平滑自动滚屏、双击选词、三击选整行与行号槽点击 / Shift+Click / 拖拽整行连选，按 ESC 可快速清除选区。",
                "重写多行选区复制引擎：严格按首尾列精确裁切、自动跳过空占位行，采用 4,096 行分块拉取彻底解除 5,000 行复制截断上限；右键菜单保留选区并新增复制选中/当前行/差异块/整侧全文。",
                "左右路径栏新增一键复制整侧全文按钮、状态栏实时显示选中行数与 2 秒轻量复制 Toast；三路合并三栏视图与底部结果编辑区同步升级跨屏选区、边缘滚屏与右键复制。"
            ],
            releaseURL: URL(string: "https://github.com/HarmonyChang/harmony-merge/releases/tag/v0.5.1")
        ),
        HarmonyChangelogEntry(
            version: "0.5.0",
            title: "三路合并、手动对齐锚点、Git 深度集成与现代科技风 UI",
            releaseDate: "2026-12-03",
            notes: [
                "新增完整三路合并工作区（LOCAL / BASE / REMOTE 三栏同步滚动 + 底部 NSTextInputClient 可编辑结果面板），支持冲突紫专用色、单块/批量解决、协同撤销重做与 Level-3 未解冲突保存拦截。",
                "新增手动对齐锚点（Synchronization Links，⌃⌥L 或右键菜单），Rust 核心按锚点分区重算差异并防止交叉，行号区与连接带同步绘制虚线标尺与菱形锚点徽章。",
                "内置 Git 仓库比对面板（⌘⇧G），支持工作区 vs 历史提交、双提交互比与冲突 :1:/:2:/:3: 一键三路合并；偏好设置支持一键注册/取消全局 git difftool 与 mergetool（mrg --wait --merge + trustExitCode）。",
                "换装「极光双流汇合」原生应用图标、新增 4 套浅/深色内置主题色系（极光冰蓝 / 经典柔和 / 星云紫韵 / 暖阳森木），并全量重构现代扁平科技风控件、精准居中交通灯、标题栏双击最大化及应用介绍与 GitHub Releases 自动更新系统。"
            ],
            releaseURL: URL(string: "https://github.com/HarmonyChang/harmony-merge/releases/tag/v0.5.0")
        ),
        HarmonyChangelogEntry(
            version: "0.4.0",
            title: "命令面板、偏好设置、十六进制与图片比对、mrg CLI 打包",
            releaseDate: "2026-12-03",
            notes: [
                "新增 Spotlight 风格命令面板（⌘K）与原生偏好设置窗口（⌘,），支持快捷键实时录制、字号/Tab 宽度/默认备份策略配置及色觉障碍无障碍模式（蓝/橙配色 + 块首 +/−/~ 形态标记）。",
                "新增二进制 16 字节虚拟化十六进制比对视图、图片比对视图（并排 / 卷帘滑块 / 逐像素 RGBA 差值高亮）与 HTML / Markdown / Unified Diff Patch 报告导出。",
                "构建独立 mrg 命令行工具与本地 Unix Domain Socket IPC（支持 --wait 阻塞返回），补齐 Finder 右键服务与 Dock 拖放入口。"
            ],
            releaseURL: URL(string: "https://github.com/HarmonyChang/harmony-merge/releases/tag/v0.4.0")
        ),
        HarmonyChangelogEntry(
            version: "0.3.0",
            title: "目录树比对、Dry Run 安全批量同步与新建比对页",
            releaseDate: "2026-12-03",
            notes: [
                "基于 Rust ignore 并行遍历实现目录比对，默认遵循 .gitignore 与预置排除规则、不跟随符号链接、Unicode NFC 归一化并显式标注 APFS 大小写不一致。",
                "支持大小+时间 / BLAKE3 内容哈希 / 文本忽略规则三层比对策略，提供 4 种同步模式与强制 Dry Run 预览清单（含删除触发 Level-3 风险拦截，删除与覆盖备份均入系统废纸篓）。",
                "新增 ⌘N 新建比对页与最近比对收藏（⌘1~⌘4 快捷直达），支持文本与目录混合多标签页与双击文件钻取。"
            ],
            releaseURL: URL(string: "https://github.com/HarmonyChang/harmony-merge/releases/tag/v0.3.0")
        ),
        HarmonyChangelogEntry(
            version: "0.2.0",
            title: "完整文本双向合并体验、安全保存与双布局",
            releaseDate: "2026-12-03",
            notes: [
                "实现块级 / 行级 / 选中行 / 全文双向合并（严格解耦内存合并与落盘保存）、协同撤销重做、可点击连接带、20px 可拖拽 Minimap 与并排 / 上下堆叠双布局。",
                "支持文件内正则查找替换（⌘F / ⌘⌥F）、空白符显示、忽略规则菜单、单侧只读锁、文本粘贴比对持久化、原子写盘备份与磁盘外部变更实时监听。"
            ],
            releaseURL: URL(string: "https://github.com/HarmonyChang/harmony-merge/releases/tag/v0.2.0")
        ),
        HarmonyChangelogEntry(
            version: "0.1.0",
            title: "Rust 核心引擎与 AppKit Core Text 虚拟化底座",
            releaseDate: "2026-12-03",
            notes: [
                "确立 Rust ropey::Rope 单一内存真源 + imara-diff（Histogram / Myers）+ 视口懒算 similar 行内差异 + 后台增量 Tree-sitter 语法高亮架构。",
                "自研 AppKit + Core Text 逐行虚拟化视图与 NSTextInputClient 中文 IME 编辑支持，通过 10 万--100 万行滚动与 100 MB 大文件 Spike 性能基准验收。"
            ],
            releaseURL: URL(string: "https://github.com/HarmonyChang/harmony-merge/releases/tag/v0.1.0")
        )
    ]
}

/// Remote release metadata decoded from GitHub Releases API.
struct HarmonyUpdateRelease: Sendable, Equatable {
    let tagName: String
    let versionString: String
    let title: String
    let releaseDate: String
    let releaseNotes: String
    let htmlURL: URL
    let downloadURL: URL?
    let downloadFilename: String?
    let expectedSizeBytes: Int64
    let sha256AssetURL: URL?
    let sha256Inline: String?
}

/// Lifecycle state machine for update checking, download, verification & install.
enum HarmonyUpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(latestVersion: String)
    case available(HarmonyUpdateRelease)
    case downloading(release: HarmonyUpdateRelease, progress: Double, receivedBytes: Int64, totalBytes: Int64)
    case verifying(release: HarmonyUpdateRelease)
    case installing(release: HarmonyUpdateRelease)
    case error(String)
}

extension Notification.Name {
    static let harmonyUpdateStateChanged = Notification.Name("com.harmonychang.harmony-merge.updateStateChanged")
}

/// Zero-dependency GitHub Releases update checker, SHA-256 / codesign verifier & atomic self-updater
/// matching the Harmony product matrix (`HarmonyChang/harmony-merge`).
@MainActor
final class AppUpdateService {
    static let shared = AppUpdateService()

    nonisolated static let githubOwner = "HarmonyChang"
    nonisolated static let githubRepo = "harmony-merge"
    nonisolated static let expectedBundleIdentifier = "com.harmonychang.harmony-merge"
    nonisolated static let githubRepositoryDisplay = "\(githubOwner)/\(githubRepo)"
    nonisolated static let githubHomeURL = URL(string: "https://github.com/\(githubOwner)/\(githubRepo)")!
    nonisolated static let releasesPageURL = URL(string: "https://github.com/\(githubOwner)/\(githubRepo)/releases")!
    nonisolated static let releasesAPIURL = URL(string: "https://api.github.com/repos/\(githubOwner)/\(githubRepo)/releases?per_page=20")!

    private static let autoCheckDefaultsKey = "harmonymerge.update.autoCheckEnabled"
    private static let lastCheckDefaultsKey = "harmonymerge.update.lastCheckedAt"
    private static let skippedVersionDefaultsKey = "harmonymerge.update.skippedVersion"
    private static let autoCheckIntervalSeconds: TimeInterval = 6 * 3600

    let currentVersionString: String
    let currentBuildString: String

    private(set) var state: HarmonyUpdateState = .idle {
        didSet { notifyStateChanged() }
    }
    private(set) var remoteReleases: [HarmonyUpdateRelease] = []
    private(set) var lastCheckedAt: Date?
    private(set) var statusNote: String? {
        didSet { notifyStateChanged() }
    }
    private(set) var skippedVersion: String? {
        didSet { notifyStateChanged() }
    }

    var autoCheckEnabled: Bool {
        didSet {
            userDefaults.set(autoCheckEnabled, forKey: Self.autoCheckDefaultsKey)
            notifyStateChanged()
        }
    }

    private let userDefaults: UserDefaults
    private let dataFetcher: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private var downloadTask: Task<Void, Never>?

    init(
        currentVersionString: String? = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
        currentBuildString: String? = Bundle.main.infoDictionary?["CFBundleVersion"] as? String,
        userDefaults: UserDefaults = .standard,
        dataFetcher: (@Sendable (URLRequest) async throws -> (Data, URLResponse))? = nil
    ) {
        self.currentVersionString = (currentVersionString?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? "0.5.1"
        self.currentBuildString = (currentBuildString?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? "501"
        self.userDefaults = userDefaults
        self.dataFetcher = dataFetcher ?? { req in
            try await URLSession.shared.data(for: req)
        }

        if userDefaults.object(forKey: Self.autoCheckDefaultsKey) != nil {
            self.autoCheckEnabled = userDefaults.bool(forKey: Self.autoCheckDefaultsKey)
        } else {
            self.autoCheckEnabled = true
        }
        self.lastCheckedAt = userDefaults.object(forKey: Self.lastCheckDefaultsKey) as? Date
        self.skippedVersion = userDefaults.string(forKey: Self.skippedVersionDefaultsKey)
    }

    var displayVersion: String {
        "v\(currentVersionString) (Build \(currentBuildString))"
    }

    var architectureLabel: String {
        #if arch(arm64)
        return "Apple Silicon (arm64)"
        #else
        return "macOS (x86_64)"
        #endif
    }

    var systemVersionLabel: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
    }

    var shouldHighlightUpdate: Bool {
        guard case .available(let release) = state else { return false }
        return release.versionString != skippedVersion
    }

    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .verifying, .installing:
            return true
        case .idle, .upToDate, .available, .error:
            return false
        }
    }

    var mergedChangelog: [HarmonyChangelogEntry] {
        var map: [String: HarmonyChangelogEntry] = [:]
        for item in HarmonyChangelogEntry.bundledHistory {
            let key = HarmonySemanticVersion(item.version)?.description ?? item.version
            map[key] = item
        }
        for remoteEntry in Self.convertToChangelogEntries(remoteReleases) {
            let key = HarmonySemanticVersion(remoteEntry.version)?.description ?? remoteEntry.version
            if let existing = map[key], remoteEntry.notes.isEmpty {
                map[key] = HarmonyChangelogEntry(
                    version: existing.version,
                    title: remoteEntry.title.isEmpty ? existing.title : remoteEntry.title,
                    releaseDate: remoteEntry.releaseDate.isEmpty ? existing.releaseDate : remoteEntry.releaseDate,
                    notes: existing.notes,
                    releaseURL: remoteEntry.releaseURL ?? existing.releaseURL
                )
            } else {
                map[key] = remoteEntry
            }
        }
        return map.values.sorted { lhs, rhs in
            switch (HarmonySemanticVersion(lhs.version), HarmonySemanticVersion(rhs.version)) {
            case (.some(let lVer), .some(let rVer)):
                return lVer > rVer
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            case (nil, nil):
                return lhs.releaseDate > rhs.releaseDate
            }
        }
    }

    func diagnosticsSummary() -> String {
        """
        HarmonyMerge \(displayVersion)
        Architecture: \(architectureLabel)
        System: \(systemVersionLabel)
        Engine: Rust Core (ropey + imara-diff + similar + tree-sitter + blake3) + AppKit Core Text
        Repository: \(Self.githubHomeURL.absoluteString)
        Bundle ID: \(Self.expectedBundleIdentifier)
        """
    }

    func checkForUpdatesOnLaunchIfNeeded() {
        guard autoCheckEnabled else { return }
        if let lastCheckedAt, Date().timeIntervalSince(lastCheckedAt) < Self.autoCheckIntervalSeconds {
            return
        }
        Task { @MainActor [weak self] in
            await self?.checkForUpdates(userInitiated: false)
        }
    }

    func checkForUpdates(userInitiated: Bool) async {
        guard !isBusy else { return }
        state = .checking
        statusNote = nil

        var request = URLRequest(url: Self.releasesAPIURL)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("HarmonyMerge/\(currentVersionString)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await dataFetcher(request)
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 404 {
                    recordCheckedTimestamp()
                    remoteReleases = []
                    statusNote = "GitHub Releases 暂未发布线上版本，下方已展示本地完整版本记录。"
                    state = .upToDate(latestVersion: currentVersionString)
                    return
                }
                if http.statusCode == 403 {
                    let msg = "GitHub 接口访问受限（HTTP 403），请稍后再试或直接前往 Releases 页面查看。"
                    state = userInitiated ? .error(msg) : .idle
                    return
                }
                guard (200...299).contains(http.statusCode) else {
                    let msg = "检查更新失败（HTTP \(http.statusCode)）"
                    state = userInitiated ? .error(msg) : .idle
                    return
                }
            }

            let parsed = try Self.parseReleasesJSON(data)
            remoteReleases = parsed
            recordCheckedTimestamp()

            if let newer = Self.findNewerRelease(from: parsed, currentVersion: currentVersionString) {
                state = .available(newer)
            } else {
                let latest = parsed.first?.versionString ?? currentVersionString
                if let skipped = skippedVersion,
                   let skippedSemver = HarmonySemanticVersion(skipped),
                   let currentSemver = HarmonySemanticVersion(currentVersionString),
                   currentSemver >= skippedSemver {
                    skippedVersion = nil
                    userDefaults.removeObject(forKey: Self.skippedVersionDefaultsKey)
                }
                statusNote = parsed.isEmpty ? "仓库暂未发布线上 Release，当前 v\(currentVersionString) 为最新构建。" : nil
                state = .upToDate(latestVersion: latest)
            }
        } catch is CancellationError {
            state = .idle
        } catch {
            state = userInitiated ? .error("检查更新失败：\(error.localizedDescription)") : .idle
        }
    }

    func skipAvailableVersion() {
        guard case .available(let release) = state else { return }
        skippedVersion = release.versionString
        userDefaults.set(release.versionString, forKey: Self.skippedVersionDefaultsKey)
        statusNote = "已忽略 v\(release.versionString) 的启动提醒，仍可随时在此页执行升级。"
    }

    func cancelDownload() {
        guard case .downloading(let release, _, _, _) = state else { return }
        downloadTask?.cancel()
        downloadTask = nil
        state = .available(release)
    }

    func openGitHubHome() {
        NSWorkspace.shared.open(Self.githubHomeURL)
    }

    func openReleasesPage() {
        NSWorkspace.shared.open(Self.releasesPageURL)
    }

    func downloadAndInstallUpdate(hasUnsavedChanges: Bool) {
        if hasUnsavedChanges {
            state = .error("当前存在未保存的编辑或合并内容，请先保存后再点击「立即升级并重启」。")
            return
        }
        guard case .available(let release) = state else { return }
        guard release.downloadURL != nil, release.downloadFilename != nil else {
            NSWorkspace.shared.open(release.htmlURL)
            statusNote = "该 Release 未附带 .dmg / .zip 直装包，已在浏览器打开发布页。"
            return
        }

        downloadTask?.cancel()
        downloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performDownloadAndInstall(release: release)
        }
    }

    private func recordCheckedTimestamp() {
        let now = Date()
        lastCheckedAt = now
        userDefaults.set(now, forKey: Self.lastCheckDefaultsKey)
    }

    private func notifyStateChanged() {
        NotificationCenter.default.post(name: .harmonyUpdateStateChanged, object: self)
    }

    private func performDownloadAndInstall(release: HarmonyUpdateRelease) async {
        guard let downloadURL = release.downloadURL, let downloadFilename = release.downloadFilename else { return }
        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("HarmonyMergeUpdate-\(UUID().uuidString)", isDirectory: true)
        var cleanupStagingOnFailure = true
        defer {
            if cleanupStagingOnFailure {
                try? FileManager.default.removeItem(at: stagingRoot)
            }
        }

        do {
            try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
            let packageURL = stagingRoot.appendingPathComponent(downloadFilename)

            state = .downloading(
                release: release,
                progress: 0,
                receivedBytes: 0,
                totalBytes: max(0, release.expectedSizeBytes)
            )

            let computedSHA256 = try await Self.streamDownload(
                from: downloadURL,
                to: packageURL,
                expectedBytes: release.expectedSizeBytes,
                userAgent: "HarmonyMerge/\(currentVersionString)"
            ) { [weak self] received, total in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let ratio = total > 0 ? min(1, max(0, Double(received) / Double(total))) : 0
                    self.state = .downloading(
                        release: release,
                        progress: ratio,
                        receivedBytes: received,
                        totalBytes: total
                    )
                }
            }

            try Task.checkCancellation()
            state = .verifying(release: release)

            if let expectedDigest = try await resolveExpectedSHA256(for: release) {
                guard expectedDigest.caseInsensitiveCompare(computedSHA256) == .orderedSame else {
                    throw UpdateError.checksumMismatch
                }
            }

            let stagedAppURL = stagingRoot.appendingPathComponent("HarmonyMerge.app", isDirectory: true)
            try await extractAndVerifyAppBundle(
                from: packageURL,
                filename: downloadFilename,
                stagingRoot: stagingRoot,
                destinationAppURL: stagedAppURL
            )

            guard let targetAppURL = Self.resolveWritableTargetAppURL(currentBundleURL: Bundle.main.bundleURL) else {
                cleanupStagingOnFailure = false
                NSWorkspace.shared.activateFileViewerSelecting([packageURL])
                state = .error("当前安装位置无直接写入权限，已在 Finder 中定位安装包，请手动拖入「应用程序」。")
                return
            }

            state = .installing(release: release)
            let backupAppURL = stagingRoot.appendingPathComponent("HarmonyMerge-backup.app", isDirectory: true)
            let scriptText = Self.buildInstallScript(
                pid: ProcessInfo.processInfo.processIdentifier,
                stagedAppPath: stagedAppURL.path,
                targetAppPath: targetAppURL.path,
                backupAppPath: backupAppURL.path,
                stagingRootPath: stagingRoot.path
            )
            let scriptURL = stagingRoot.appendingPathComponent("install-update.sh")
            try scriptText.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

            try Self.launchDetachedInstaller(scriptURL: scriptURL)
            cleanupStagingOnFailure = false
            NSApplication.shared.terminate(nil)
        } catch is CancellationError {
            state = .available(release)
        } catch {
            state = .error(error.localizedDescription)
        }
    }

    private func resolveExpectedSHA256(for release: HarmonyUpdateRelease) async throws -> String? {
        if let inline = release.sha256Inline { return inline }
        guard let assetURL = release.sha256AssetURL else { return nil }
        var req = URLRequest(url: assetURL)
        req.timeoutInterval = 15
        req.setValue("HarmonyMerge/\(currentVersionString)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await dataFetcher(req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            return nil
        }
        return Self.parseSHA256Text(String(data: data, encoding: .utf8) ?? "")
    }

    private nonisolated static func streamDownload(
        from url: URL,
        to destinationURL: URL,
        expectedBytes: Int64,
        userAgent: String,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            var req = URLRequest(url: url)
            req.timeoutInterval = 120
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")

            let (bytes, response) = try await URLSession.shared.bytes(for: req)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw UpdateError.downloadFailed("HTTP \(http.statusCode)")
            }

            let totalBytes = max(expectedBytes, response.expectedContentLength)
            FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
            let handle = try FileHandle(forWritingTo: destinationURL)
            defer { try? handle.close() }

            var hasher = SHA256()
            var buffer = Data()
            buffer.reserveCapacity(64 * 1024)
            var received: Int64 = 0
            var lastReport = CFAbsoluteTimeGetCurrent()

            for try await byte in bytes {
                try Task.checkCancellation()
                buffer.append(byte)
                received += 1
                if buffer.count >= 64 * 1024 {
                    hasher.update(data: buffer)
                    try handle.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastReport >= 0.08 {
                        lastReport = now
                        onProgress(received, totalBytes)
                    }
                }
            }
            if !buffer.isEmpty {
                hasher.update(data: buffer)
                try handle.write(contentsOf: buffer)
            }
            try handle.synchronize()
            onProgress(received, max(received, totalBytes))
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }

    private func extractAndVerifyAppBundle(
        from packageURL: URL,
        filename: String,
        stagingRoot: URL,
        destinationAppURL: URL
    ) async throws {
        let lower = filename.lowercased()
        if lower.hasSuffix(".dmg") {
            let mountPoint = try await Self.attachDMG(at: packageURL)
            defer { Self.detachDMG(mountPoint: mountPoint) }
            guard let sourceApp = Self.locateAppBundle(under: URL(fileURLWithPath: mountPoint, isDirectory: true)) else {
                throw UpdateError.invalidPackage("镜像中未找到 HarmonyMerge.app")
            }
            try await Self.runProcess(executablePath: "/usr/bin/ditto", arguments: [sourceApp.path, destinationAppURL.path])
        } else if lower.hasSuffix(".zip") {
            let extractDir = stagingRoot.appendingPathComponent("unzipped", isDirectory: true)
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
            try await Self.runProcess(executablePath: "/usr/bin/ditto", arguments: ["-xk", packageURL.path, extractDir.path])
            guard let sourceApp = Self.locateAppBundle(under: extractDir) else {
                throw UpdateError.invalidPackage("压缩包中未找到 HarmonyMerge.app")
            }
            try await Self.runProcess(executablePath: "/usr/bin/ditto", arguments: [sourceApp.path, destinationAppURL.path])
        } else {
            throw UpdateError.invalidPackage("不支持的安装包格式：\(filename)")
        }

        let bundleID = Bundle(url: destinationAppURL)?.bundleIdentifier
        guard bundleID == Self.expectedBundleIdentifier else {
            throw UpdateError.invalidPackage("新版本应用标识异常（\(bundleID ?? "未知")）")
        }
        try await Self.runProcess(
            executablePath: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", destinationAppURL.path]
        )
    }

    // MARK: - Pure Static Parsers & Install Helpers (Deterministic Self-Testable)

    nonisolated static func parseReleasesJSON(_ data: Data) throws -> [HarmonyUpdateRelease] {
        guard let rawArray = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw UpdateError.malformedResponse
        }
        var results: [HarmonyUpdateRelease] = []
        for item in rawArray {
            if (item["draft"] as? Bool) == true || (item["prerelease"] as? Bool) == true {
                continue
            }
            guard let tagName = item["tag_name"] as? String,
                  let version = HarmonySemanticVersion(tagName),
                  let htmlStr = item["html_url"] as? String,
                  let htmlURL = URL(string: htmlStr) else {
                continue
            }

            let assets = (item["assets"] as? [[String: Any]]) ?? []
            let primaryAsset = selectPreferredAsset(from: assets)
            let downloadURL = (primaryAsset?["browser_download_url"] as? String).flatMap(URL.init(string:))
            let assetName = primaryAsset?["name"] as? String
            let expectedSize = (primaryAsset?["size"] as? NSNumber)?.int64Value ?? 0
            let shaAssetURL = assetName.flatMap { findSHA256AssetURL(for: $0, in: assets) }
            let body = (item["body"] as? String) ?? ""
            let inlineDigest = parseSHA256Text(body)
            let rawName = ((item["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = rawName.isEmpty ? "HarmonyMerge v\(version.description)" : rawName
            let publishedRaw = (item["published_at"] as? String) ?? (item["created_at"] as? String) ?? ""
            let dateStr = publishedRaw.count >= 10 ? String(publishedRaw.prefix(10)) : publishedRaw

            results.append(HarmonyUpdateRelease(
                tagName: tagName,
                versionString: version.description,
                title: title,
                releaseDate: dateStr,
                releaseNotes: body,
                htmlURL: htmlURL,
                downloadURL: downloadURL,
                downloadFilename: assetName,
                expectedSizeBytes: expectedSize,
                sha256AssetURL: shaAssetURL,
                sha256Inline: inlineDigest
            ))
        }

        return results.sorted { lhs, rhs in
            switch (HarmonySemanticVersion(lhs.versionString), HarmonySemanticVersion(rhs.versionString)) {
            case (.some(let lVer), .some(let rVer)):
                return lVer > rVer
            default:
                return lhs.releaseDate > rhs.releaseDate
            }
        }
    }

    nonisolated static func findNewerRelease(from releases: [HarmonyUpdateRelease], currentVersion: String) -> HarmonyUpdateRelease? {
        guard let current = HarmonySemanticVersion(currentVersion) else { return nil }
        return releases.first { release in
            guard let candidate = HarmonySemanticVersion(release.versionString) else { return false }
            return candidate > current
        }
    }

    nonisolated static func parseSHA256Text(_ text: String) -> String? {
        let hexChars = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        for token in text.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)) {
            guard token.count == 64 else { continue }
            if token.unicodeScalars.allSatisfy({ hexChars.contains($0) }) {
                return token.lowercased()
            }
        }
        return nil
    }

    nonisolated static func convertToChangelogEntries(_ releases: [HarmonyUpdateRelease]) -> [HarmonyChangelogEntry] {
        releases.map { release in
            let lines = release.releaseNotes
                .split(whereSeparator: \.isNewline)
                .map { line -> String in
                    var text = String(line).trimmingCharacters(in: .whitespaces)
                    if text.hasPrefix("- ") || text.hasPrefix("* ") {
                        text = String(text.dropFirst(2))
                    } else if text.hasPrefix("### ") {
                        text = String(text.dropFirst(4))
                    } else if text.hasPrefix("## ") {
                        text = String(text.dropFirst(3))
                    }
                    return text.trimmingCharacters(in: .whitespaces)
                }
                .filter { !$0.isEmpty && parseSHA256Text($0) == nil }

            return HarmonyChangelogEntry(
                version: release.versionString,
                title: release.title,
                releaseDate: release.releaseDate,
                notes: lines,
                releaseURL: release.htmlURL
            )
        }
    }

    nonisolated static func resolveWritableTargetAppURL(
        currentBundleURL: URL,
        applicationsURL: URL = URL(fileURLWithPath: "/Applications", isDirectory: true)
    ) -> URL? {
        let path = currentBundleURL.path
        if currentBundleURL.pathExtension == "app",
           !path.hasPrefix("/Volumes/"),
           !path.contains("/DerivedData/") {
            let parentDir = currentBundleURL.deletingLastPathComponent()
            if FileManager.default.isWritableFile(atPath: parentDir.path) {
                return currentBundleURL
            }
        }
        if FileManager.default.isWritableFile(atPath: applicationsURL.path) {
            return applicationsURL.appendingPathComponent("HarmonyMerge.app", isDirectory: true)
        }
        return nil
    }

    nonisolated static func buildInstallScript(
        pid: Int32,
        stagedAppPath: String,
        targetAppPath: String,
        backupAppPath: String,
        stagingRootPath: String
    ) -> String {
        """
        #!/bin/sh
        set -eu
        PID=\(pid)
        STAGED_APP=\(shellQuote(stagedAppPath))
        TARGET_APP=\(shellQuote(targetAppPath))
        BACKUP_APP=\(shellQuote(backupAppPath))
        STAGING_ROOT=\(shellQuote(stagingRootPath))

        WAITED=0
        while kill -0 "$PID" 2>/dev/null && [ "$WAITED" -lt 150 ]; do
          sleep 0.2
          WAITED=$((WAITED + 1))
        done

        if kill -0 "$PID" 2>/dev/null; then
          rm -rf "$STAGING_ROOT"
          exit 1
        fi

        rm -rf "$BACKUP_APP"
        if [ -e "$TARGET_APP" ]; then
          mv "$TARGET_APP" "$BACKUP_APP"
        fi

        if /usr/bin/ditto "$STAGED_APP" "$TARGET_APP"; then
          /usr/bin/xattr -dr com.apple.quarantine "$TARGET_APP" 2>/dev/null || true
          rm -rf "$BACKUP_APP" "$STAGING_ROOT"
          /usr/bin/open "$TARGET_APP"
        else
          rm -rf "$TARGET_APP"
          if [ -e "$BACKUP_APP" ]; then
            mv "$BACKUP_APP" "$TARGET_APP"
          fi
          rm -rf "$STAGING_ROOT"
          exit 1
        fi
        """
    }

    private nonisolated static func selectPreferredAsset(from assets: [[String: Any]]) -> [String: Any]? {
        let valid = assets.filter { item in
            guard let name = (item["name"] as? String)?.lowercased(),
                  let urlStr = item["browser_download_url"] as? String,
                  !urlStr.isEmpty else {
                return false
            }
            return name.hasSuffix(".dmg") || name.hasSuffix(".zip")
        }
        return valid.first {
            let name = (($0["name"] as? String) ?? "").lowercased()
            return name.hasSuffix(".dmg") && name.contains("arm64")
        }
            ?? valid.first { (($0["name"] as? String) ?? "").lowercased().hasSuffix(".dmg") }
            ?? valid.first
    }

    private nonisolated static func findSHA256AssetURL(for assetName: String, in assets: [[String: Any]]) -> URL? {
        let lowerTarget = assetName.lowercased()
        let exact = assets.first {
            let name = (($0["name"] as? String) ?? "").lowercased()
            return name == "\(lowerTarget).sha256" || name == "\(lowerTarget).sha256sum"
        }
        let fallback = assets.first {
            let name = (($0["name"] as? String) ?? "").lowercased()
            return name.hasSuffix(".sha256")
        }
        guard let urlStr = (exact ?? fallback)?["browser_download_url"] as? String else { return nil }
        return URL(string: urlStr)
    }

    private nonisolated static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private nonisolated static func locateAppBundle(under root: URL) -> URL? {
        let direct = root.appendingPathComponent("HarmonyMerge.app", isDirectory: true)
        if FileManager.default.fileExists(atPath: direct.path) { return direct }
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return nil }
        for child in children where child.pathExtension == "app" {
            if Bundle(url: child)?.bundleIdentifier == expectedBundleIdentifier { return child }
        }
        return children.first { $0.pathExtension == "app" }
    }

    private nonisolated static func attachDMG(at dmgURL: URL) async throws -> String {
        let stdoutData = try await runProcessCapturingStdout(
            executablePath: "/usr/bin/hdiutil",
            arguments: ["attach", dmgURL.path, "-nobrowse", "-readonly", "-plist"]
        )
        guard let plist = try PropertyListSerialization.propertyList(from: stdoutData, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let mountPoint = entities.compactMap({ $0["mount-point"] as? String }).first else {
            throw UpdateError.invalidPackage("无法挂载更新镜像")
        }
        return mountPoint
    }

    private nonisolated static func detachDMG(mountPoint: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        proc.arguments = ["detach", mountPoint, "-force"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        proc.waitUntilExit()
    }

    private nonisolated static func launchDetachedInstaller(scriptURL: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [scriptURL.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    private nonisolated static func runProcess(executablePath: String, arguments: [String]) async throws {
        _ = try await runProcessCapturingStdout(executablePath: executablePath, arguments: arguments)
    }

    private nonisolated static func runProcessCapturingStdout(executablePath: String, arguments: [String]) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: executablePath)
            proc.arguments = arguments
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            try proc.run()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else {
                let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                throw UpdateError.verificationFailed(msg.isEmpty ? "退出码 \(proc.terminationStatus)" : msg)
            }
            return outData
        }.value
    }

    /// Deterministic offline self-test used by automated verification.
    nonisolated static func runSelfTest() {
        // 1. Semver ordering (stable vs prerelease & patch/minor/major)
        guard let v050 = HarmonySemanticVersion("v0.5.0"),
              let v060Beta = HarmonySemanticVersion("0.6.0-beta.1"),
              let v060 = HarmonySemanticVersion("v0.6.0"),
              v050 < v060Beta, v060Beta < v060 else {
            fatalError("HarmonySemanticVersion comparison failed")
        }

        // 2. GitHub Releases JSON parsing & preferred arm64 DMG + SHA-256 selection
        let sampleJSON = """
        [
          {
            "tag_name": "v0.6.0",
            "name": "HarmonyMerge v0.6.0 — PDF 导出与性能优化",
            "published_at": "2026-12-10T08:00:00Z",
            "draft": false,
            "prerelease": false,
            "html_url": "https://github.com/HarmonyChang/harmony-merge/releases/tag/v0.6.0",
            "body": "- 新增 PDF 报告导出\\n- 优化超长行渲染\\nSHA-256: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
            "assets": [
              {
                "name": "HarmonyMerge-0.6.0-arm64.dmg",
                "size": 14680064,
                "browser_download_url": "https://github.com/HarmonyChang/harmony-merge/releases/download/v0.6.0/HarmonyMerge-0.6.0-arm64.dmg"
              },
              {
                "name": "HarmonyMerge-0.6.0-arm64.dmg.sha256",
                "size": 96,
                "browser_download_url": "https://github.com/HarmonyChang/harmony-merge/releases/download/v0.6.0/HarmonyMerge-0.6.0-arm64.dmg.sha256"
              }
            ]
          },
          {
            "tag_name": "v0.7.0-alpha.1",
            "name": "Prerelease",
            "published_at": "2026-12-12T08:00:00Z",
            "draft": false,
            "prerelease": true,
            "html_url": "https://github.com/HarmonyChang/harmony-merge/releases/tag/v0.7.0-alpha.1",
            "body": "",
            "assets": []
          }
        ]
        """.data(using: .utf8)!

        guard let parsed = try? parseReleasesJSON(sampleJSON),
              parsed.count == 1,
              let newer = findNewerRelease(from: parsed, currentVersion: "0.5.0"),
              newer.versionString == "0.6.0",
              newer.downloadFilename == "HarmonyMerge-0.6.0-arm64.dmg",
              newer.sha256AssetURL != nil,
              newer.sha256Inline == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
              findNewerRelease(from: parsed, currentVersion: "0.6.0") == nil else {
            fatalError("GitHub Releases JSON parsing or newer-release detection failed")
        }

        // 3. Changelog conversion strips raw SHA-256 lines cleanly
        let entries = convertToChangelogEntries(parsed)
        guard entries.count == 1, entries[0].notes.count == 2 else {
            fatalError("Changelog entry conversion failed")
        }
    }

    private enum UpdateError: LocalizedError {
        case malformedResponse
        case downloadFailed(String)
        case checksumMismatch
        case invalidPackage(String)
        case verificationFailed(String)

        var errorDescription: String? {
            switch self {
            case .malformedResponse:
                return "解析 GitHub 版本发布信息失败。"
            case .downloadFailed(let detail):
                return "下载升级包失败（\(detail)）。"
            case .checksumMismatch:
                return "升级包 SHA-256 校验未通过，已放弃安装。"
            case .invalidPackage(let detail):
                return detail
            case .verificationFailed(let detail):
                return "校验或解压升级包失败：\(detail)"
            }
        }
    }
}
