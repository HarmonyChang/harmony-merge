import AppKit

private final class AboutFlippedContainerView: NSView {
    override var isFlipped: Bool { true }
}

private final class AboutWindow: NSWindow {
    var onEscapeRequested: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onEscapeRequested?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscapeRequested?()
            return
        }
        super.keyDown(with: event)
    }
}

/// Modern tech-styled About & Version Updates window (`关于 HarmonyMerge` / `检查更新…`).
/// Tab 0: App Introduction, capabilities grid, environment chips & diagnostics copy.
/// Tab 1: Live GitHub Releases updater (`HarmonyChang/harmony-merge`) + merged version changelog.
@MainActor
final class AboutAndUpdateWindowController: NSWindowController {
    enum Section: Int {
        case about = 0
        case updates = 1
    }

    var hasUnsavedChangesProvider: (() -> Bool)?

    private let sectionSegment = TechSegmentedControl(
        segments: [
            .init(title: "应用介绍", symbol: "info.circle", tooltip: "了解 HarmonyMerge 核心能力与技术架构"),
            .init(title: "版本更新", symbol: "arrow.triangle.2.circlepath", tooltip: "检查 GitHub Releases 更新并浏览历史版本记录")
        ],
        height: 28,
        cornerRadius: 8
    )
    private let tabView = NSTabView()
    private let copyDiagBtn = TechButton(title: "复制环境信息", symbol: "doc.on.doc", symbolSize: 11, variant: .surface, height: 28)

    // Updates tab dynamic views
    private let statusIconBox = ThemedBoxView(color: ThemeTokens.surfaceSunken, cornerRadius: 9, borderColor: ThemeTokens.controlBorder, borderWidth: 1)
    private let statusIconView = NSImageView()
    private let statusSpinner = NSProgressIndicator()
    private let statusTitleLabel = NSTextField(labelWithString: "")
    private let statusSubtitleLabel = NSTextField(wrappingLabelWithString: "")
    private let actionButtonsStack = NSStackView()
    private let progressContainer = NSStackView()
    private let progressBar = NSProgressIndicator()
    private let progressMetaLabel = NSTextField(labelWithString: "")
    private let autoCheckBox = NSButton(checkboxWithTitle: "启动时自动检查 GitHub 更新", target: nil, action: nil)
    private let lastCheckedLabel = NSTextField(labelWithString: "")
    private let changelogStack = NSStackView()

    private static let dateTimeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return df
    }()

    init(initialSection: Section = .about) {
        let win = AboutWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 572),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "关于 HarmonyMerge"
        win.center()
        super.init(window: win)
        win.onEscapeRequested = { [weak self] in
            self?.window?.close()
        }
        buildUI()
        selectSection(initialSection)
        refreshUpdateUI()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleUpdateStateChanged),
            name: .harmonyUpdateStateChanged,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSettingsChanged),
            name: .harmonySettingsChanged,
            object: nil
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func selectSection(_ section: Section) {
        sectionSegment.selectedSegment = section.rawValue
        tabView.selectTabViewItem(at: section.rawValue)
        window?.title = (section == .about) ? "关于 HarmonyMerge" : "版本更新与日志 — HarmonyMerge"
    }

    func triggerUpdateCheck() {
        selectSection(.updates)
        Task { @MainActor in
            await AppUpdateService.shared.checkForUpdates(userInitiated: true)
        }
    }

    @objc private func handleUpdateStateChanged() {
        refreshUpdateUI()
    }

    @objc private func handleSettingsChanged() {
        if let content = window?.contentView {
            refreshSubtree(content)
        }
        refreshUpdateUI()
    }

    private func refreshSubtree(_ view: NSView) {
        view.needsDisplay = true
        if let tech = view as? TechStyledView {
            tech.refreshThemeAppearance()
        } else if let box = view as? ThemedBoxView {
            box.updateLayer()
        }
        for sub in view.subviews {
            refreshSubtree(sub)
        }
    }

    // MARK: - Build Layout

    private func buildUI() {
        guard let content = window?.contentView else { return }
        content.wantsLayer = true

        let bgCanvas = ThemedBoxView(color: ThemeTokens.windowBackground)
        bgCanvas.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(bgCanvas)
        NSLayoutConstraint.activate([
            bgCanvas.topAnchor.constraint(equalTo: content.topAnchor),
            bgCanvas.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            bgCanvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bgCanvas.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        ])

        // Top unified header bar
        let header = ThemedBoxView(color: ThemeTokens.barBackground)
        header.translatesAutoresizingMaskIntoConstraints = false
        header.heightAnchor.constraint(equalToConstant: 64).isActive = true

        let appIconView = NSImageView(image: loadAppIcon())
        appIconView.imageScaling = .scaleProportionallyUpOrDown
        appIconView.wantsLayer = true
        appIconView.layer?.cornerRadius = 9
        appIconView.layer?.masksToBounds = true
        appIconView.translatesAutoresizingMaskIntoConstraints = false
        appIconView.widthAnchor.constraint(equalToConstant: 40).isActive = true
        appIconView.heightAnchor.constraint(equalToConstant: 40).isActive = true

        let brandLabel = NSTextField(labelWithString: "HarmonyMerge")
        brandLabel.font = NSFont.systemFont(ofSize: 16, weight: .bold)
        brandLabel.textColor = ThemeTokens.textPrimary

        let versionPill = TechBadgePill(
            text: AppUpdateService.shared.displayVersion,
            tintColor: ThemeTokens.accentFocus,
            showDot: false,
            height: 20
        )

        let titleRow = NSStackView(views: [brandLabel, versionPill])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 8

        let subLabel = NSTextField(labelWithString: "原生 macOS 文本、目录与三路比对合并工具")
        subLabel.font = NSFont.systemFont(ofSize: 11.5)
        subLabel.textColor = ThemeTokens.textSecondary

        let titleCol = NSStackView(views: [titleRow, subLabel])
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 3

        sectionSegment.onSelectionChanged = { [weak self] idx in
            guard let self, let sec = Section(rawValue: idx) else { return }
            self.selectSection(sec)
        }

        let headerSep = ThemedBoxView(color: ThemeTokens.separator)
        headerSep.translatesAutoresizingMaskIntoConstraints = false

        header.addSubview(appIconView)
        header.addSubview(titleCol)
        header.addSubview(sectionSegment)
        header.addSubview(headerSep)
        titleCol.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            appIconView.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 18),
            appIconView.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            titleCol.leadingAnchor.constraint(equalTo: appIconView.trailingAnchor, constant: 12),
            titleCol.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            sectionSegment.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -18),
            sectionSegment.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            headerSep.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            headerSep.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            headerSep.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            headerSep.heightAnchor.constraint(equalToConstant: 1)
        ])

        tabView.tabViewType = .noTabsNoBorder
        tabView.translatesAutoresizingMaskIntoConstraints = false

        let aboutItem = NSTabViewItem(identifier: "about")
        aboutItem.view = buildAboutTab()
        tabView.addTabViewItem(aboutItem)

        let updatesItem = NSTabViewItem(identifier: "updates")
        updatesItem.view = buildUpdatesTab()
        tabView.addTabViewItem(updatesItem)

        content.addSubview(header)
        content.addSubview(tabView)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor),

            tabView.topAnchor.constraint(equalTo: header.bottomAnchor),
            tabView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            tabView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            tabView.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        ])
    }

    // MARK: - Tab 0: App Introduction

    private func buildAboutTab() -> NSView {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 14
        root.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)

        // Hero overview card
        let introCard = ThemedBoxView(
            color: ThemeTokens.surfaceElevated,
            cornerRadius: 11,
            borderColor: ThemeTokens.controlBorder,
            borderWidth: 1
        )
        introCard.translatesAutoresizingMaskIntoConstraints = false

        let introTitle = NSTextField(labelWithString: "产品简介")
        introTitle.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        introTitle.textColor = ThemeTokens.textPrimary

        let introBody = NSTextField(wrappingLabelWithString: "HarmonyMerge 是 Harmony 产品矩阵下的专业级 macOS 原生比对与合并工具，对标 Windows 平台 Araxis Merge。底层由 Rust 引擎（ropey、imara-diff、similar、Tree-sitter、blake3）驱动，前端采用纯 AppKit + Core Text 逐行虚拟化渲染，面向十万行大文件与日常 Git 冲突解决打造极速、清晰且安全防误覆盖的比对体验。")
        introBody.font = NSFont.systemFont(ofSize: 12)
        introBody.textColor = ThemeTokens.textSecondary

        let svc = AppUpdateService.shared
        let envRow = NSStackView(views: [
            makeEnvChip(symbol: "cpu", text: svc.architectureLabel),
            makeEnvChip(symbol: "desktopcomputer", text: svc.systemVersionLabel),
            makeEnvChip(symbol: "bolt.fill", text: "Rust Core + Core Text"),
            makeEnvChip(symbol: "chevron.left.forwardslash.chevron.right", text: AppUpdateService.githubRepositoryDisplay)
        ])
        envRow.orientation = .horizontal
        envRow.alignment = .centerY
        envRow.spacing = 6

        let introCol = NSStackView(views: [introTitle, introBody, envRow])
        introCol.orientation = .vertical
        introCol.alignment = .leading
        introCol.spacing = 8
        introCol.translatesAutoresizingMaskIntoConstraints = false
        introCard.addSubview(introCol)
        NSLayoutConstraint.activate([
            introCol.topAnchor.constraint(equalTo: introCard.topAnchor, constant: 13),
            introCol.bottomAnchor.constraint(equalTo: introCard.bottomAnchor, constant: -13),
            introCol.leadingAnchor.constraint(equalTo: introCard.leadingAnchor, constant: 14),
            introCol.trailingAnchor.constraint(equalTo: introCard.trailingAnchor, constant: -14),
            introBody.widthAnchor.constraint(equalTo: introCol.widthAnchor)
        ])

        // Core features 2x3 grid
        let capHeader = NSTextField(labelWithString: "核心特性")
        capHeader.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        capHeader.textColor = ThemeTokens.textPrimary

        let features: [(String, String, String, NSColor)] = [
            ("arrow.triangle.merge", "二路 / 三路合并", "Histogram 与 Myers 高速比对、冲突紫定位、块/行级合并与 Level-3 风险拦截", ThemeTokens.accentFocus),
            ("folder.badge.gearshape", "目录比对与安全同步", "BLAKE3 哈希、NFC 归一化、Dry Run 预览清单与废纸篓原子替换", ThemeTokens.addedBar),
            ("arrow.triangle.branch", "对齐锚点与 Git 集成", "任意行对齐锚点、Commit 互比、冲突直达三路合并与 difftool / mergetool", ThemeTokens.conflictBar),
            ("photo.on.rectangle.angled", "多模态扩展与报告", "16 字节十六进制、图片卷帘与像素差值高亮、HTML / MD / Patch 导出", ThemeTokens.modifiedBar),
            ("paintpalette", "4 套主题与无障碍", "极光冰蓝 / 经典柔和 / 星云紫韵 / 暖阳森木，浅深色与色觉无障碍全适配", ThemeTokens.accentFocus),
            ("terminal", "命令行与系统集成", "内置 mrg --wait --merge、⌘K 命令面板、Finder 右键服务与 Dock 拖放", ThemeTokens.addedBar)
        ]

        let grid = NSStackView()
        grid.orientation = .vertical
        grid.spacing = 8
        grid.translatesAutoresizingMaskIntoConstraints = false

        for rowIdx in 0..<3 {
            let row = NSStackView()
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.spacing = 10
            row.translatesAutoresizingMaskIntoConstraints = false
            for colIdx in 0..<2 {
                let item = features[rowIdx * 2 + colIdx]
                row.addArrangedSubview(makeFeatureCard(symbol: item.0, title: item.1, desc: item.2, accent: item.3))
            }
            grid.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true
        }

        let flex = NSView()
        flex.setContentHuggingPriority(.defaultLow, for: .vertical)

        // Footer actions
        let copyRight = NSTextField(labelWithString: "© 2026 HarmonyChang · Harmony 产品矩阵")
        copyRight.font = NSFont.systemFont(ofSize: 11.5)
        copyRight.textColor = ThemeTokens.textSecondary

        let fSpacer = NSView()
        fSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        copyDiagBtn.horizontalPadding = 10
        copyDiagBtn.target = self
        copyDiagBtn.action = #selector(copyDiagnostics)

        let githubBtn = TechButton(
            title: "GitHub 主页",
            symbol: "safari",
            symbolSize: 11,
            variant: .surface,
            height: 28,
            target: self,
            action: #selector(openGitHubHome)
        )
        githubBtn.horizontalPadding = 10

        let checkBtn = TechButton(
            title: "检查更新",
            symbol: "arrow.triangle.2.circlepath",
            symbolSize: 11,
            variant: .primaryGlow,
            height: 28,
            target: self,
            action: #selector(jumpToCheckUpdates)
        )
        checkBtn.horizontalPadding = 12

        let footerRow = NSStackView(views: [copyRight, fSpacer, copyDiagBtn, githubBtn, checkBtn])
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.spacing = 8

        for v in [introCard, capHeader, grid, flex, footerRow] {
            root.addArrangedSubview(v)
        }
        introCard.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -40).isActive = true
        grid.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -40).isActive = true
        footerRow.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -40).isActive = true
        return root
    }

    private func makeEnvChip(symbol: String, text: String) -> NSView {
        let chip = ThemedBoxView(
            color: ThemeTokens.surfaceSunken,
            cornerRadius: 6,
            borderColor: ThemeTokens.controlBorder,
            borderWidth: 1
        )
        chip.translatesAutoresizingMaskIntoConstraints = false

        let cfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        let iv = NSImageView(image: img ?? NSImage())
        iv.contentTintColor = ThemeTokens.accentFocus
        iv.translatesAutoresizingMaskIntoConstraints = false

        let lbl = NSTextField(labelWithString: text)
        lbl.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
        lbl.textColor = ThemeTokens.textSecondary
        lbl.translatesAutoresizingMaskIntoConstraints = false

        chip.addSubview(iv)
        chip.addSubview(lbl)
        NSLayoutConstraint.activate([
            chip.heightAnchor.constraint(equalToConstant: 22),
            iv.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 7),
            iv.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            lbl.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 4),
            lbl.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -7),
            lbl.centerYAnchor.constraint(equalTo: chip.centerYAnchor)
        ])
        return chip
    }

    private func makeFeatureCard(symbol: String, title: String, desc: String, accent: NSColor) -> NSView {
        let card = ThemedBoxView(
            color: ThemeTokens.surfaceElevated,
            cornerRadius: 10,
            borderColor: ThemeTokens.controlBorder,
            borderWidth: 1
        )
        card.translatesAutoresizingMaskIntoConstraints = false
        card.heightAnchor.constraint(equalToConstant: 74).isActive = true

        let iconBox = ThemedBoxView(
            color: accent.withAlphaComponent(0.13),
            cornerRadius: 8,
            borderColor: accent.withAlphaComponent(0.26),
            borderWidth: 1
        )
        iconBox.translatesAutoresizingMaskIntoConstraints = false
        iconBox.widthAnchor.constraint(equalToConstant: 30).isActive = true
        iconBox.heightAnchor.constraint(equalToConstant: 30).isActive = true

        let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        let iv = NSImageView(image: img ?? NSImage())
        iv.contentTintColor = accent
        iv.translatesAutoresizingMaskIntoConstraints = false
        iconBox.addSubview(iv)
        NSLayoutConstraint.activate([
            iv.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
            iv.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor)
        ])

        let tLbl = NSTextField(labelWithString: title)
        tLbl.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        tLbl.textColor = ThemeTokens.textPrimary

        let dLbl = NSTextField(wrappingLabelWithString: desc)
        dLbl.font = NSFont.systemFont(ofSize: 11)
        dLbl.textColor = ThemeTokens.textSecondary

        let textCol = NSStackView(views: [tLbl, dLbl])
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = 3
        textCol.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(iconBox)
        card.addSubview(textCol)
        NSLayoutConstraint.activate([
            iconBox.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 11),
            iconBox.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            textCol.leadingAnchor.constraint(equalTo: iconBox.trailingAnchor, constant: 10),
            textCol.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -11),
            textCol.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            dLbl.widthAnchor.constraint(equalTo: textCol.widthAnchor)
        ])
        return card
    }

    // MARK: - Tab 1: Version Updates & Changelog

    private func buildUpdatesTab() -> NSView {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 12
        root.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)

        // Update status card
        let card = ThemedBoxView(
            color: ThemeTokens.surfaceElevated,
            cornerRadius: 11,
            borderColor: ThemeTokens.controlBorder,
            borderWidth: 1
        )
        card.translatesAutoresizingMaskIntoConstraints = false

        statusIconBox.translatesAutoresizingMaskIntoConstraints = false
        statusIconBox.widthAnchor.constraint(equalToConstant: 38).isActive = true
        statusIconBox.heightAnchor.constraint(equalToConstant: 38).isActive = true

        statusIconView.translatesAutoresizingMaskIntoConstraints = false
        statusSpinner.style = .spinning
        statusSpinner.controlSize = .small
        statusSpinner.isDisplayedWhenStopped = false
        statusSpinner.translatesAutoresizingMaskIntoConstraints = false
        statusIconBox.addSubview(statusIconView)
        statusIconBox.addSubview(statusSpinner)
        NSLayoutConstraint.activate([
            statusIconView.centerXAnchor.constraint(equalTo: statusIconBox.centerXAnchor),
            statusIconView.centerYAnchor.constraint(equalTo: statusIconBox.centerYAnchor),
            statusSpinner.centerXAnchor.constraint(equalTo: statusIconBox.centerXAnchor),
            statusSpinner.centerYAnchor.constraint(equalTo: statusIconBox.centerYAnchor)
        ])

        statusTitleLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        statusTitleLabel.textColor = ThemeTokens.textPrimary
        statusSubtitleLabel.font = NSFont.systemFont(ofSize: 11.5)
        statusSubtitleLabel.textColor = ThemeTokens.textSecondary

        let textCol = NSStackView(views: [statusTitleLabel, statusSubtitleLabel])
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = 3
        textCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        actionButtonsStack.orientation = .horizontal
        actionButtonsStack.alignment = .centerY
        actionButtonsStack.spacing = 6

        let topRowSpacer = NSView()
        topRowSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let topRow = NSStackView(views: [statusIconBox, textCol, topRowSpacer, actionButtonsStack])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 12

        // Download / verification progress row
        progressBar.style = .bar
        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 1
        progressBar.translatesAutoresizingMaskIntoConstraints = false

        progressMetaLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        progressMetaLabel.textColor = ThemeTokens.textSecondary

        progressContainer.orientation = .vertical
        progressContainer.alignment = .leading
        progressContainer.spacing = 4
        progressContainer.addArrangedSubview(progressBar)
        progressContainer.addArrangedSubview(progressMetaLabel)
        progressContainer.isHidden = true

        let cardSep = ThemedBoxView(color: ThemeTokens.separator)
        cardSep.translatesAutoresizingMaskIntoConstraints = false
        cardSep.heightAnchor.constraint(equalToConstant: 1).isActive = true

        autoCheckBox.font = NSFont.systemFont(ofSize: 11.5)
        autoCheckBox.target = self
        autoCheckBox.action = #selector(toggleAutoCheck(_:))

        lastCheckedLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        lastCheckedLabel.textColor = ThemeTokens.textSecondary

        let metaSpacer = NSView()
        metaSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let metaRow = NSStackView(views: [autoCheckBox, metaSpacer, lastCheckedLabel])
        metaRow.orientation = .horizontal
        metaRow.alignment = .centerY
        metaRow.spacing = 8

        let cardCol = NSStackView(views: [topRow, progressContainer, cardSep, metaRow])
        cardCol.orientation = .vertical
        cardCol.alignment = .leading
        cardCol.spacing = 10
        cardCol.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(cardCol)
        NSLayoutConstraint.activate([
            cardCol.topAnchor.constraint(equalTo: card.topAnchor, constant: 13),
            cardCol.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -11),
            cardCol.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            cardCol.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            topRow.widthAnchor.constraint(equalTo: cardCol.widthAnchor),
            progressContainer.widthAnchor.constraint(equalTo: cardCol.widthAnchor),
            progressBar.widthAnchor.constraint(equalTo: progressContainer.widthAnchor),
            cardSep.widthAnchor.constraint(equalTo: cardCol.widthAnchor),
            metaRow.widthAnchor.constraint(equalTo: cardCol.widthAnchor)
        ])

        // Changelog header row
        let logHeaderTitle = NSTextField(labelWithString: "版本更新记录")
        logHeaderTitle.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        logHeaderTitle.textColor = ThemeTokens.textPrimary

        let releasesLinkBtn = TechButton(
            title: "GitHub Releases ↗",
            symbol: "arrow.up.right.square",
            symbolSize: 11,
            variant: .ghost,
            height: 22,
            target: self,
            action: #selector(openReleasesPage)
        )
        releasesLinkBtn.horizontalPadding = 7

        let logSpacer = NSView()
        logSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let logHeaderRow = NSStackView(views: [logHeaderTitle, logSpacer, releasesLinkBtn])
        logHeaderRow.orientation = .horizontal
        logHeaderRow.alignment = .centerY

        // Scrollable changelog list
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let docView = AboutFlippedContainerView()
        docView.translatesAutoresizingMaskIntoConstraints = false

        changelogStack.orientation = .vertical
        changelogStack.alignment = .leading
        changelogStack.spacing = 10
        changelogStack.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(changelogStack)

        scroll.documentView = docView
        NSLayoutConstraint.activate([
            docView.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            docView.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            docView.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            changelogStack.topAnchor.constraint(equalTo: docView.topAnchor, constant: 2),
            changelogStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -6),
            changelogStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
            changelogStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor)
        ])

        for v in [card, logHeaderRow, scroll] {
            root.addArrangedSubview(v)
        }
        card.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -40).isActive = true
        logHeaderRow.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -40).isActive = true
        scroll.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -40).isActive = true
        return root
    }

    // MARK: - Sync Update State & Changelog

    func refreshUpdateUI() {
        let svc = AppUpdateService.shared
        autoCheckBox.state = svc.autoCheckEnabled ? .on : .off
        if let last = svc.lastCheckedAt {
            lastCheckedLabel.stringValue = "上次检查：\(Self.dateTimeFormatter.string(from: last))"
        } else {
            lastCheckedLabel.stringValue = "更新源：\(AppUpdateService.githubRepositoryDisplay)"
        }

        for v in actionButtonsStack.arrangedSubviews {
            actionButtonsStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        switch svc.state {
        case .idle:
            setStatusIcon(symbol: "sparkles", tint: ThemeTokens.accentFocus, spinning: false)
            statusTitleLabel.stringValue = "当前运行 HarmonyMerge v\(svc.currentVersionString)"
            statusSubtitleLabel.stringValue = svc.statusNote ?? "点击右侧按钮检查 GitHub Releases 最新版本。"
            progressContainer.isHidden = true
            addActionButton(title: "立即检查更新", symbol: "arrow.triangle.2.circlepath", variant: .primaryGlow, action: #selector(handleCheckNow))

        case .checking:
            setStatusIcon(symbol: nil, tint: ThemeTokens.accentFocus, spinning: true)
            statusTitleLabel.stringValue = "正在检查 GitHub Releases 更新…"
            statusSubtitleLabel.stringValue = "正在连接 \(AppUpdateService.githubRepositoryDisplay)"
            progressContainer.isHidden = true

        case .upToDate:
            setStatusIcon(symbol: "checkmark.circle.fill", tint: ThemeTokens.addedBar, spinning: false)
            statusTitleLabel.stringValue = "当前已是最新版本（v\(svc.currentVersionString)）"
            statusSubtitleLabel.stringValue = svc.statusNote ?? "未发现更高版本的正式发布包。"
            progressContainer.isHidden = true
            addActionButton(title: "重新检查", symbol: "arrow.triangle.2.circlepath", variant: .surface, action: #selector(handleCheckNow))

        case .available(let release):
            setStatusIcon(symbol: "arrow.down.circle.fill", tint: ThemeTokens.accentFocus, spinning: false)
            statusTitleLabel.stringValue = "发现新版本 v\(release.versionString)"
            let sizePart = release.expectedSizeBytes > 0
                ? " · \(ByteCountFormatter.string(fromByteCount: release.expectedSizeBytes, countStyle: .file))"
                : ""
            statusSubtitleLabel.stringValue = svc.statusNote ?? "\(release.title)\(sizePart)"
            progressContainer.isHidden = true
            addActionButton(title: "跳过此版本", symbol: nil, variant: .surface, action: #selector(handleSkipVersion))
            let ctaTitle = (release.downloadURL != nil) ? "立即升级并重启" : "前往下载"
            addActionButton(title: ctaTitle, symbol: "arrow.down.circle", variant: .primaryGlow, action: #selector(handleInstallUpdate))

        case .downloading(let release, let progress, let received, let total):
            setStatusIcon(symbol: "arrow.down.circle.fill", tint: ThemeTokens.accentFocus, spinning: false)
            statusTitleLabel.stringValue = "正在下载 v\(release.versionString)…"
            statusSubtitleLabel.stringValue = release.downloadFilename ?? "更新安装包"
            progressContainer.isHidden = false
            progressBar.isIndeterminate = (total <= 0)
            if total > 0 {
                progressBar.doubleValue = progress
                let rStr = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
                let tStr = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                progressMetaLabel.stringValue = "\(rStr) / \(tStr)  (\(Int((progress * 100).rounded()))%)"
            } else {
                progressBar.startAnimation(nil)
                progressMetaLabel.stringValue = "已下载 \(ByteCountFormatter.string(fromByteCount: received, countStyle: .file))"
            }
            addActionButton(title: "取消下载", symbol: "xmark", variant: .surface, action: #selector(handleCancelDownload))

        case .verifying(let release):
            setStatusIcon(symbol: nil, tint: ThemeTokens.accentFocus, spinning: true)
            statusTitleLabel.stringValue = "正在校验 v\(release.versionString) 安装包…"
            statusSubtitleLabel.stringValue = "正在执行 SHA-256 完整性校验、Bundle ID 与签名检查…"
            progressContainer.isHidden = false
            progressBar.isIndeterminate = true
            progressBar.startAnimation(nil)
            progressMetaLabel.stringValue = "安全校验中，请稍候…"

        case .installing(let release):
            setStatusIcon(symbol: nil, tint: ThemeTokens.addedBar, spinning: true)
            statusTitleLabel.stringValue = "正在替换为 v\(release.versionString) 并重启…"
            statusSubtitleLabel.stringValue = "校验通过，即将原子替换应用并自动重新启动。"
            progressContainer.isHidden = false
            progressBar.isIndeterminate = true
            progressBar.startAnimation(nil)
            progressMetaLabel.stringValue = "准备重启 HarmonyMerge…"

        case .error(let msg):
            setStatusIcon(symbol: "exclamationmark.triangle.fill", tint: ThemeTokens.warningAmber, spinning: false)
            statusTitleLabel.stringValue = "检查或升级未完成"
            statusSubtitleLabel.stringValue = msg
            progressContainer.isHidden = true
            addActionButton(title: "重试检查", symbol: "arrow.triangle.2.circlepath", variant: .surface, action: #selector(handleCheckNow))
            addActionButton(title: "前往 Releases", symbol: "arrow.up.right.square", variant: .accentSubtle, action: #selector(openReleasesPage))
        }

        rebuildChangelogCards()
    }

    private func setStatusIcon(symbol: String?, tint: NSColor, spinning: Bool) {
        statusIconBox.bgColor = tint.withAlphaComponent(0.13)
        statusIconBox.layer?.borderColor = tint.withAlphaComponent(0.32).cgColor
        if spinning {
            statusIconView.isHidden = true
            statusSpinner.isHidden = false
            statusSpinner.startAnimation(nil)
        } else {
            statusSpinner.stopAnimation(nil)
            statusSpinner.isHidden = true
            statusIconView.isHidden = false
            if let sym = symbol {
                let cfg = NSImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
                let img = NSImage(systemSymbolName: sym, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
                img?.isTemplate = true
                statusIconView.image = img
                statusIconView.contentTintColor = tint
            }
        }
    }

    private func addActionButton(title: String, symbol: String?, variant: TechButton.Variant, action: Selector) {
        let btn = TechButton(
            title: title,
            symbol: symbol,
            symbolSize: 11,
            variant: variant,
            height: 26,
            target: self,
            action: action
        )
        btn.horizontalPadding = 10
        actionButtonsStack.addArrangedSubview(btn)
    }

    private func rebuildChangelogCards() {
        for v in changelogStack.arrangedSubviews {
            changelogStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        let currentVer = AppUpdateService.shared.currentVersionString
        for entry in AppUpdateService.shared.mergedChangelog {
            let card = makeChangelogCard(entry, isCurrent: entry.version == currentVer)
            changelogStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: changelogStack.widthAnchor).isActive = true
        }
    }

    private func makeChangelogCard(_ entry: HarmonyChangelogEntry, isCurrent: Bool) -> NSView {
        let card = ThemedBoxView(
            color: ThemeTokens.surfaceElevated,
            cornerRadius: 10,
            borderColor: isCurrent ? ThemeTokens.accentGlowBorder : ThemeTokens.controlBorder,
            borderWidth: 1
        )
        card.translatesAutoresizingMaskIntoConstraints = false

        let verPill = TechBadgePill(
            text: "v\(entry.version)",
            tintColor: isCurrent ? ThemeTokens.accentFocus : ThemeTokens.textSecondary,
            showDot: isCurrent,
            height: 20
        )

        let topRow = NSStackView(views: [verPill])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 7

        if isCurrent {
            let curTag = TechBadgePill(text: "当前版本", tintColor: ThemeTokens.addedBar, showDot: false, height: 20)
            topRow.addArrangedSubview(curTag)
        }

        let titleLbl = NSTextField(labelWithString: entry.title)
        titleLbl.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        titleLbl.textColor = ThemeTokens.textPrimary
        titleLbl.lineBreakMode = .byTruncatingTail
        titleLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        topRow.addArrangedSubview(titleLbl)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        topRow.addArrangedSubview(spacer)

        let dateLbl = NSTextField(labelWithString: entry.releaseDate)
        dateLbl.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        dateLbl.textColor = ThemeTokens.textSecondary
        topRow.addArrangedSubview(dateLbl)

        let col = NSStackView(views: [topRow])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 6
        col.translatesAutoresizingMaskIntoConstraints = false

        for note in entry.notes {
            let bullet = NSTextField(wrappingLabelWithString: "•  \(note)")
            bullet.font = NSFont.systemFont(ofSize: 11.5)
            bullet.textColor = ThemeTokens.textSecondary
            col.addArrangedSubview(bullet)
            bullet.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
        }

        card.addSubview(col)
        NSLayoutConstraint.activate([
            col.topAnchor.constraint(equalTo: card.topAnchor, constant: 11),
            col.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -11),
            col.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 13),
            col.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -13),
            topRow.widthAnchor.constraint(equalTo: col.widthAnchor)
        ])
        return card
    }

    private func loadAppIcon() -> NSImage {
        if let appImg = NSApp.applicationIconImage {
            return appImg
        }
        return NSImage(systemSymbolName: "arrow.triangle.merge", accessibilityDescription: "HarmonyMerge") ?? NSImage()
    }

    // MARK: - Actions

    @objc private func copyDiagnostics() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(AppUpdateService.shared.diagnosticsSummary(), forType: .string)
        copyDiagBtn.updateLabel("已复制环境信息", symbol: "checkmark", symbolSize: 11)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.copyDiagBtn.updateLabel("复制环境信息", symbol: "doc.on.doc", symbolSize: 11)
        }
    }

    @objc private func openGitHubHome() {
        AppUpdateService.shared.openGitHubHome()
    }

    @objc private func openReleasesPage() {
        AppUpdateService.shared.openReleasesPage()
    }

    @objc private func jumpToCheckUpdates() {
        triggerUpdateCheck()
    }

    @objc private func handleCheckNow() {
        Task { @MainActor in
            await AppUpdateService.shared.checkForUpdates(userInitiated: true)
        }
    }

    @objc private func handleSkipVersion() {
        AppUpdateService.shared.skipAvailableVersion()
    }

    @objc private func handleCancelDownload() {
        AppUpdateService.shared.cancelDownload()
    }

    @objc private func handleInstallUpdate() {
        let unsaved = hasUnsavedChangesProvider?() ?? false
        AppUpdateService.shared.downloadAndInstallUpdate(hasUnsavedChanges: unsaved)
    }

    @objc private func toggleAutoCheck(_ sender: NSButton) {
        AppUpdateService.shared.autoCheckEnabled = (sender.state == .on)
    }
}
