import AppKit

/// Interactive key-recording keycap button used by Settings to capture custom shortcut chords.
private final class ShortcutCaptureButton: NSButton {
    var isRecording = false {
        didSet {
            if isRecording {
                title = "请按下新快捷键… (⎋ 取消)"
            }
            refreshKeycapStyle()
        }
    }
    var onCaptured: ((ShortcutBinding) -> Void)?
    var onCancel: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: max(84, ceil(base.width) + 18), height: 22)
    }

    func refreshKeycapStyle() {
        wantsLayer = true
        isBordered = false
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.cornerRadius = 6
            self.layer?.borderWidth = 1
            if self.isRecording {
                self.layer?.backgroundColor = ThemeTokens.accentFocus.withAlphaComponent(0.15).cgColor
                self.layer?.borderColor = ThemeTokens.accentFocus.withAlphaComponent(0.55).cgColor
                self.contentTintColor = ThemeTokens.accentFocus
            } else {
                self.layer?.backgroundColor = ThemeTokens.surfaceSunken.cgColor
                self.layer?.borderColor = ThemeTokens.controlBorder.cgColor
                self.contentTintColor = ThemeTokens.textPrimary
            }
        }
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 53 { // Escape
            isRecording = false
            onCancel?()
            return
        }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard !mods.isEmpty, let chars = event.charactersIgnoringModifiers, !chars.isEmpty else {
            NSSound.beep()
            return
        }
        isRecording = false
        onCaptured?(ShortcutBinding(key: chars.lowercased(), modifiersRaw: mods.rawValue))
    }
}

/// Native macOS Preferences / Settings window (`⌘,`):
/// - General & Appearance (Colorblind mode, code font size, tab width, default backup & EOL policy)
/// - Keyboard Shortcuts customization with live recorder & reset
/// - CLI (`mrg --wait`) & Git / Finder integration guide
final class SettingsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    var onOpenAboutAndUpdate: ((AboutAndUpdateWindowController.Section, Bool) -> Void)?

    private let sectionSegment = TechSegmentedControl(
        segments: [
            .init(title: "外观与常规", symbol: "paintpalette", tooltip: "主题、字体与默认行为"),
            .init(title: "快捷键", symbol: "command", tooltip: "自定义全局快捷键"),
            .init(title: "CLI 与系统集成", symbol: "terminal", tooltip: "mrg 命令行、Git 与 Finder 集成"),
            .init(title: "关于与更新", symbol: "info.circle", tooltip: "应用介绍、版本号与 GitHub Releases 检查更新")
        ],
        height: 28,
        cornerRadius: 8
    )
    private let tabView = NSTabView()
    private var themeCardButtons: [(ColorThemePreset, NSView, NSButton)] = []
    private let colorblindCheck = NSButton(checkboxWithTitle: "开启色觉障碍无障碍模式（蓝 / 橙配色 + 块首 +/−/~ 形态标记）", target: nil, action: nil)
    private let ignoreEolCheck = NSButton(checkboxWithTitle: "默认忽略 CRLF / LF 换行符差异", target: nil, action: nil)
    private let fontSizeSlider = NSSlider(value: 12.5, minValue: 10.5, maxValue: 18.0, target: nil, action: nil)
    private let fontSizeLabel = NSTextField(labelWithString: "12.5 pt")
    private let tabWidthPopup = TechDropdownChip(items: ["2 空格", "4 空格", "8 空格"], selectedIndex: 1, variant: .surface, height: 26)
    private let backupPopup = TechDropdownChip(items: ["系统废纸篓（推荐）", "同目录 .bak 备份", "关闭备份"], selectedIndex: 0, variant: .surface, height: 26)

    private let shortcutTable = NSTableView()
    private let actions = ShortcutActionID.allCases
    private var recordingAction: ShortcutActionID?
    private let cliStatusLabel = NSTextField(labelWithString: "")
    private let gitToolStatusLabel = NSTextField(labelWithString: "")
    private let autoUpdateCheck = NSButton(checkboxWithTitle: "启动时自动检查 GitHub Releases 更新（每 6 小时）", target: nil, action: nil)
    private let updateSummaryLabel = NSTextField(wrappingLabelWithString: "")

    init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 520),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "偏好设置 — HarmonyMerge"
        win.center()
        super.init(window: win)
        buildUI()
        syncFromStore()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }

        let bgCanvas = ThemedBoxView(color: ThemeTokens.windowBackground)
        bgCanvas.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(bgCanvas)
        NSLayoutConstraint.activate([
            bgCanvas.topAnchor.constraint(equalTo: content.topAnchor),
            bgCanvas.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            bgCanvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bgCanvas.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        ])

        sectionSegment.selectedSegment = 0
        sectionSegment.onSelectionChanged = { [weak self] idx in
            self?.selectSection(idx)
        }
        sectionSegment.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(sectionSegment)

        let sep = ThemedBoxView(color: ThemeTokens.separator)
        sep.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(sep)

        tabView.tabViewType = .noTabsNoBorder
        tabView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(tabView)

        NSLayoutConstraint.activate([
            sectionSegment.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            sectionSegment.centerXAnchor.constraint(equalTo: content.centerXAnchor),

            sep.topAnchor.constraint(equalTo: sectionSegment.bottomAnchor, constant: 12),
            sep.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            sep.heightAnchor.constraint(equalToConstant: 1),

            tabView.topAnchor.constraint(equalTo: sep.bottomAnchor, constant: 4),
            tabView.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            tabView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            tabView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10)
        ])

        let generalItem = NSTabViewItem(identifier: "general")
        generalItem.label = "外观与常规"
        generalItem.view = buildGeneralTab()
        tabView.addTabViewItem(generalItem)

        let shortcutItem = NSTabViewItem(identifier: "shortcuts")
        shortcutItem.label = "快捷键"
        shortcutItem.view = buildShortcutsTab()
        tabView.addTabViewItem(shortcutItem)

        let cliItem = NSTabViewItem(identifier: "cli")
        cliItem.label = "CLI 与系统集成"
        cliItem.view = buildCLITab()
        tabView.addTabViewItem(cliItem)

        let aboutItem = NSTabViewItem(identifier: "about")
        aboutItem.label = "关于与更新"
        aboutItem.view = buildAboutUpdateTab()
        tabView.addTabViewItem(aboutItem)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(refreshAboutUpdateSummary),
            name: .harmonyUpdateStateChanged,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func selectSection(_ idx: Int) {
        if idx >= 0 && idx < tabView.numberOfTabViewItems {
            sectionSegment.selectedSegment = idx
            tabView.selectTabViewItem(at: idx)
        }
    }

    private func buildGeneralTab() -> NSView {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 13
        root.edgeInsets = NSEdgeInsets(top: 14, left: 18, bottom: 14, right: 18)

        let themeHeader = sectionTitle("主题色系（2 种常用 + 2 种个性色系，均适配浅 / 深色）")

        let rowTop = NSStackView()
        rowTop.orientation = .horizontal
        rowTop.distribution = .fillEqually
        rowTop.spacing = 10
        let rowBot = NSStackView()
        rowBot.orientation = .horizontal
        rowBot.distribution = .fillEqually
        rowBot.spacing = 10

        themeCardButtons.removeAll()
        for (idx, preset) in ColorThemePreset.allCases.enumerated() {
            let (card, btn) = makeThemePresetCard(preset, tag: idx)
            themeCardButtons.append((preset, card, btn))
            if idx < 2 { rowTop.addArrangedSubview(card) } else { rowBot.addArrangedSubview(card) }
        }

        let themeGrid = NSStackView(views: [rowTop, rowBot])
        themeGrid.orientation = .vertical
        themeGrid.spacing = 8
        themeGrid.translatesAutoresizingMaskIntoConstraints = false

        colorblindCheck.target = self
        colorblindCheck.action = #selector(toggleColorblind(_:))

        let editorHeader = sectionTitle("编辑器与比对默认值")
        fontSizeSlider.numberOfTickMarks = 16
        fontSizeSlider.allowsTickMarkValuesOnly = true
        fontSizeSlider.target = self
        fontSizeSlider.action = #selector(changeFontSize(_:))
        fontSizeSlider.translatesAutoresizingMaskIntoConstraints = false
        fontSizeSlider.widthAnchor.constraint(equalToConstant: 200).isActive = true
        fontSizeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)

        let fontRow = NSStackView(views: [makeFieldLabel("代码字号"), fontSizeSlider, fontSizeLabel])
        fontRow.orientation = .horizontal
        fontRow.spacing = 10

        tabWidthPopup.onSelectIndex = { idx in
            let widths = [2, 4, 8]
            let clamped = max(0, min(widths.count - 1, idx))
            AppSettingsStore.shared.update { $0.defaultTabWidth = widths[clamped] }
        }
        let tabRow = NSStackView(views: [makeFieldLabel("默认 Tab 宽度"), tabWidthPopup])
        tabRow.orientation = .horizontal
        tabRow.alignment = .centerY
        tabRow.spacing = 10

        backupPopup.onSelectIndex = { idx in
            let policy: BackupPolicy = (idx == 1) ? .bakFile : (idx == 2 ? .none : .trash)
            AppSettingsStore.shared.update { $0.defaultBackupPolicyRaw = policy.rawValue }
        }
        let backupRow = NSStackView(views: [makeFieldLabel("保存前默认备份"), backupPopup])
        backupRow.orientation = .horizontal
        backupRow.alignment = .centerY
        backupRow.spacing = 10

        ignoreEolCheck.target = self
        ignoreEolCheck.action = #selector(toggleDefaultIgnoreEol(_:))

        let bottomSpacer = NSView()
        bottomSpacer.setContentHuggingPriority(.defaultLow, for: .vertical)

        for v in [themeHeader, themeGrid, colorblindCheck, editorHeader, fontRow, tabRow, backupRow, ignoreEolCheck, bottomSpacer] {
            root.addArrangedSubview(v)
        }
        root.setCustomSpacing(16, after: colorblindCheck)
        themeGrid.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -36).isActive = true
        rowTop.widthAnchor.constraint(equalTo: themeGrid.widthAnchor).isActive = true
        rowBot.widthAnchor.constraint(equalTo: themeGrid.widthAnchor).isActive = true
        return root
    }

    private func makeThemePresetCard(_ preset: ColorThemePreset, tag: Int) -> (NSView, NSButton) {
        let card = ThemedBoxView(color: ThemeTokens.surfaceElevated, cornerRadius: 10)
        card.layer?.borderWidth = 1.0
        card.layer?.borderColor = ThemeTokens.controlBorder.cgColor
        card.translatesAutoresizingMaskIntoConstraints = false
        card.heightAnchor.constraint(equalToConstant: 70).isActive = true

        let titleLbl = NSTextField(labelWithString: preset.displayName)
        titleLbl.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let tagLbl = NSTextField(labelWithString: preset.shortTag)
        tagLbl.font = NSFont.systemFont(ofSize: 10.5)
        tagLbl.textColor = ThemeTokens.textSecondary

        let dots = NSStackView()
        dots.orientation = .horizontal
        dots.spacing = 4
        for h in preset.swatchHexes {
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 5
            dot.layer?.backgroundColor = ThemeTokens.hex(h).cgColor
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.widthAnchor.constraint(equalToConstant: 10).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 10).isActive = true
            dots.addArrangedSubview(dot)
        }

        let descLbl = NSTextField(labelWithString: preset.descriptionText)
        descLbl.font = NSFont.systemFont(ofSize: 11)
        descLbl.textColor = ThemeTokens.textSecondary
        descLbl.lineBreakMode = .byTruncatingTail

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let topRow = NSStackView(views: [titleLbl, tagLbl, spacer, dots])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 6

        let col = NSStackView(views: [topRow, descLbl])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 5
        col.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(col)

        let clickBtn = NSButton(title: "", target: self, action: #selector(selectThemePreset(_:)))
        clickBtn.tag = tag
        clickBtn.isBordered = false
        clickBtn.isTransparent = true
        clickBtn.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(clickBtn)

        NSLayoutConstraint.activate([
            col.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            col.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            col.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            topRow.widthAnchor.constraint(equalTo: col.widthAnchor),
            descLbl.widthAnchor.constraint(equalTo: col.widthAnchor),
            clickBtn.topAnchor.constraint(equalTo: card.topAnchor),
            clickBtn.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            clickBtn.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            clickBtn.trailingAnchor.constraint(equalTo: card.trailingAnchor)
        ])
        return (card, clickBtn)
    }

    @objc private func selectThemePreset(_ sender: NSButton) {
        let presets = ColorThemePreset.allCases
        guard sender.tag >= 0 && sender.tag < presets.count else { return }
        AppSettingsStore.shared.update { $0.colorTheme = presets[sender.tag] }
        syncFromStore()
    }

    private func buildShortcutsTab() -> NSView {
        let container = NSView()
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            root.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
            root.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            root.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14)
        ])

        let tip = NSTextField(labelWithString: "点击任意快捷键按钮即可录制新组合键（需包含 ⌘ / ⌥ / ⌃），修改即时生效并同步到系统菜单栏。")
        tip.font = NSFont.systemFont(ofSize: 12)
        tip.textColor = ThemeTokens.textSecondary
        root.addArrangedSubview(tip)

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let nameCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("action"))
        nameCol.title = "操作"
        nameCol.width = 340
        nameCol.resizingMask = [.autoresizingMask, .userResizingMask]
        let keyCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("shortcut"))
        keyCol.title = "快捷键（点击修改）"
        keyCol.width = 210
        keyCol.resizingMask = .userResizingMask

        shortcutTable.addTableColumn(nameCol)
        shortcutTable.addTableColumn(keyCol)
        shortcutTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        shortcutTable.rowHeight = 28
        shortcutTable.usesAlternatingRowBackgroundColors = true
        shortcutTable.dataSource = self
        shortcutTable.delegate = self

        scroll.documentView = shortcutTable
        root.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        let resetBtn = TechButton(
            title: "恢复全部默认快捷键",
            symbol: "arrow.counterclockwise",
            symbolSize: 11,
            variant: .surface,
            height: 26,
            target: self,
            action: #selector(resetShortcuts)
        )
        root.addArrangedSubview(resetBtn)
        return container
    }

    private func buildCLITab() -> NSView {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.edgeInsets = NSEdgeInsets(top: 14, left: 18, bottom: 14, right: 18)

        let title = sectionTitle("mrg 命令行工具（支持 --wait 与 --merge 三路合并）")
        cliStatusLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        cliStatusLabel.lineBreakMode = .byTruncatingMiddle

        let installSnippet = Self.recommendedInstallCommand()
        let cmdBox = makeCodeSnippetBox(installSnippet)
        let copyInstallBtn = TechButton(
            title: "复制安装命令",
            symbol: "doc.on.doc",
            symbolSize: 11,
            variant: .surface,
            height: 26,
            target: self,
            action: #selector(copyInstallCommand)
        )

        let gitHeader = sectionTitle("Git difftool / mergetool 集成（支持 trustExitCode）")
        gitToolStatusLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        gitToolStatusLabel.lineBreakMode = .byTruncatingTail
        refreshCLIStatus()

        let gitBox = makeCodeSnippetBox(Self.recommendedGitConfigSnippet())

        let registerGitBtn = TechButton(
            title: "一键写入全局 Git 配置",
            symbol: "checkmark.seal",
            symbolSize: 11,
            variant: .primaryGlow,
            height: 26,
            target: self,
            action: #selector(registerGlobalGitTools)
        )

        let unregisterGitBtn = TechButton(
            title: "取消注册",
            symbol: "xmark.circle",
            symbolSize: 11,
            variant: .surface,
            height: 26,
            target: self,
            action: #selector(unregisterGlobalGitTools)
        )

        let copyGitBtn = TechButton(
            title: "复制 Git 配置命令",
            symbol: "doc.on.doc",
            symbolSize: 11,
            variant: .surface,
            height: 26,
            target: self,
            action: #selector(copyGitConfig)
        )

        let gitBtnRow = NSStackView(views: [registerGitBtn, unregisterGitBtn, copyGitBtn])
        gitBtnRow.orientation = .horizontal
        gitBtnRow.spacing = 8

        let finderNote = NSTextField(wrappingLabelWithString: "Finder 集成：将 HarmonyMerge.app 拖入 /Applications 后，右键选中文件或目录可通过「服务 → 使用 HarmonyMerge 比对」直接打开，或直接拖放到 Dock 图标。")
        finderNote.font = NSFont.systemFont(ofSize: 11)
        finderNote.textColor = ThemeTokens.textSecondary

        let bottomSpacer = NSView()
        bottomSpacer.setContentHuggingPriority(.defaultLow, for: .vertical)

        for v in [title, cliStatusLabel, cmdBox, copyInstallBtn, gitHeader, gitToolStatusLabel, gitBox, gitBtnRow, finderNote, bottomSpacer] {
            root.addArrangedSubview(v)
        }
        cmdBox.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -36).isActive = true
        gitBox.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -36).isActive = true
        finderNote.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -36).isActive = true
        return root
    }

    private func buildAboutUpdateTab() -> NSView {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 14
        root.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)

        let svc = AppUpdateService.shared

        // Brand card
        let brandCard = ThemedBoxView(
            color: ThemeTokens.surfaceElevated,
            cornerRadius: 11,
            borderColor: ThemeTokens.controlBorder,
            borderWidth: 1
        )
        brandCard.translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.wantsLayer = true
        iconView.layer?.cornerRadius = 11
        iconView.layer?.masksToBounds = true
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.widthAnchor.constraint(equalToConstant: 48).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 48).isActive = true

        let appTitle = NSTextField(labelWithString: "HarmonyMerge")
        appTitle.font = NSFont.systemFont(ofSize: 16, weight: .bold)
        appTitle.textColor = ThemeTokens.textPrimary

        let verPill = TechBadgePill(text: svc.displayVersion, tintColor: ThemeTokens.accentFocus, showDot: false, height: 20)
        let titleSpacer = NSView()
        titleSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let titleLine = NSStackView(views: [appTitle, verPill, titleSpacer])
        titleLine.orientation = .horizontal
        titleLine.alignment = .centerY
        titleLine.spacing = 8

        let metaLbl = NSTextField(labelWithString: "\(svc.architectureLabel) · \(svc.systemVersionLabel) · Rust Core + AppKit Core Text")
        metaLbl.font = NSFont.systemFont(ofSize: 11.5)
        metaLbl.textColor = ThemeTokens.textSecondary

        let descLbl = NSTextField(wrappingLabelWithString: "原生 macOS 文本、目录与三路比对合并工具，支持手动对齐锚点、Dry Run 安全批量同步、十六进制与图片比对、4 套内置主题及 Git 深度集成。")
        descLbl.font = NSFont.systemFont(ofSize: 12)
        descLbl.textColor = ThemeTokens.textPrimary

        let infoCol = NSStackView(views: [titleLine, metaLbl, descLbl])
        infoCol.orientation = .vertical
        infoCol.alignment = .leading
        infoCol.spacing = 5
        infoCol.translatesAutoresizingMaskIntoConstraints = false

        brandCard.addSubview(iconView)
        brandCard.addSubview(infoCol)
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: brandCard.leadingAnchor, constant: 14),
            iconView.topAnchor.constraint(equalTo: brandCard.topAnchor, constant: 14),
            infoCol.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 14),
            infoCol.trailingAnchor.constraint(equalTo: brandCard.trailingAnchor, constant: -14),
            infoCol.topAnchor.constraint(equalTo: brandCard.topAnchor, constant: 13),
            infoCol.bottomAnchor.constraint(equalTo: brandCard.bottomAnchor, constant: -13),
            descLbl.widthAnchor.constraint(equalTo: infoCol.widthAnchor)
        ])

        // Update card
        let updateCard = ThemedBoxView(
            color: ThemeTokens.surfaceElevated,
            cornerRadius: 11,
            borderColor: ThemeTokens.controlBorder,
            borderWidth: 1
        )
        updateCard.translatesAutoresizingMaskIntoConstraints = false

        let updHeader = sectionTitle("在线更新与版本记录")
        let repoRowLbl = NSTextField(labelWithString: "发布仓库：\(AppUpdateService.githubRepositoryDisplay)")
        repoRowLbl.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
        repoRowLbl.textColor = ThemeTokens.textSecondary

        updateSummaryLabel.font = NSFont.systemFont(ofSize: 12)
        updateSummaryLabel.textColor = ThemeTokens.textPrimary

        autoUpdateCheck.font = NSFont.systemFont(ofSize: 12)
        autoUpdateCheck.target = self
        autoUpdateCheck.action = #selector(toggleAutoUpdateCheck(_:))

        let checkNowBtn = TechButton(
            title: "立即检查更新",
            symbol: "arrow.triangle.2.circlepath",
            symbolSize: 11,
            variant: .primaryGlow,
            height: 28,
            target: self,
            action: #selector(handleSettingsCheckUpdates)
        )
        checkNowBtn.horizontalPadding = 12

        let openChangelogBtn = TechButton(
            title: "查看应用介绍与更新日志",
            symbol: "doc.plaintext",
            symbolSize: 11,
            variant: .surface,
            height: 28,
            target: self,
            action: #selector(handleOpenFullAboutWindow)
        )
        openChangelogBtn.horizontalPadding = 10

        let openRepoBtn = TechButton(
            title: "GitHub 仓库",
            symbol: "safari",
            symbolSize: 11,
            variant: .surface,
            height: 28,
            target: self,
            action: #selector(handleOpenGitHubRepo)
        )
        openRepoBtn.horizontalPadding = 10

        let btnRow = NSStackView(views: [checkNowBtn, openChangelogBtn, openRepoBtn])
        btnRow.orientation = .horizontal
        btnRow.alignment = .centerY
        btnRow.spacing = 8

        let updCol = NSStackView(views: [updHeader, repoRowLbl, updateSummaryLabel, autoUpdateCheck, btnRow])
        updCol.orientation = .vertical
        updCol.alignment = .leading
        updCol.spacing = 9
        updCol.translatesAutoresizingMaskIntoConstraints = false
        updateCard.addSubview(updCol)
        NSLayoutConstraint.activate([
            updCol.topAnchor.constraint(equalTo: updateCard.topAnchor, constant: 13),
            updCol.bottomAnchor.constraint(equalTo: updateCard.bottomAnchor, constant: -13),
            updCol.leadingAnchor.constraint(equalTo: updateCard.leadingAnchor, constant: 14),
            updCol.trailingAnchor.constraint(equalTo: updateCard.trailingAnchor, constant: -14),
            updateSummaryLabel.widthAnchor.constraint(equalTo: updCol.widthAnchor)
        ])

        let copyFooter = NSTextField(labelWithString: "© 2026 HarmonyChang · Harmony 产品矩阵（HarmonyMerge / HarmonyTerm / HarmonyDroid / HarmonyParity）")
        copyFooter.font = NSFont.systemFont(ofSize: 11)
        copyFooter.textColor = ThemeTokens.textSecondary

        let bottomSpacer = NSView()
        bottomSpacer.setContentHuggingPriority(.defaultLow, for: .vertical)

        for v in [brandCard, updateCard, copyFooter, bottomSpacer] {
            root.addArrangedSubview(v)
        }
        brandCard.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -36).isActive = true
        updateCard.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -36).isActive = true
        refreshAboutUpdateSummary()
        return root
    }

    private func sectionTitle(_ text: String) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        return lbl
    }

    private func makeFieldLabel(_ text: String) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = NSFont.systemFont(ofSize: 12.5)
        lbl.alignment = .right
        lbl.translatesAutoresizingMaskIntoConstraints = false
        lbl.widthAnchor.constraint(equalToConstant: 118).isActive = true
        return lbl
    }

    private func makeCodeSnippetBox(_ code: String) -> NSView {
        let box = ThemedBoxView(color: ThemeTokens.barBackground, cornerRadius: 8)
        box.layer?.borderWidth = 1
        box.layer?.borderColor = ThemeTokens.separator.cgColor
        box.translatesAutoresizingMaskIntoConstraints = false

        let lbl = NSTextField(wrappingLabelWithString: code)
        lbl.font = ThemeTokens.lineNumberFont
        lbl.isSelectable = true
        lbl.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(lbl)
        NSLayoutConstraint.activate([
            lbl.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
            lbl.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
            lbl.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
            lbl.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10)
        ])
        return box
    }

    static func locateMrgBinary() -> String {
        let execURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let sibling = execURL.deletingLastPathComponent().appendingPathComponent("mrg").path
        if FileManager.default.isExecutableFile(atPath: sibling) {
            return sibling
        }
        return "/Applications/HarmonyMerge.app/Contents/MacOS/mrg"
    }

    static func recommendedInstallCommand() -> String {
        let src = locateMrgBinary()
        return "sudo ln -sf \"\(src)\" /usr/local/bin/mrg"
    }

    static func recommendedGitConfigSnippet() -> String {
        let mrg = locateMrgBinary()
        return """
        git config --global diff.tool harmony
        git config --global difftool.harmony.cmd '"\(mrg)" --wait "$LOCAL" "$REMOTE"'
        git config --global merge.tool harmony
        git config --global mergetool.harmony.cmd '"\(mrg)" --wait --merge "$BASE" "$LOCAL" "$REMOTE" "$MERGED"'
        git config --global mergetool.harmony.trustExitCode true
        """
    }

    private func refreshCLIStatus() {
        let mrgPath = Self.locateMrgBinary()
        let linked = FileManager.default.isExecutableFile(atPath: "/usr/local/bin/mrg")
            || FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/mrg")
        if linked {
            cliStatusLabel.stringValue = "CLI 状态：全局 mrg 可用（支持 --wait 与 --merge）"
            cliStatusLabel.textColor = ThemeTokens.addedBar
        } else {
            cliStatusLabel.stringValue = "CLI 状态：内置 mrg 就绪（\(mrgPath)）"
            cliStatusLabel.textColor = ThemeTokens.textSecondary
        }

        let gs = GitService.readGitToolStatus()
        if gs.isDiffRegistered && gs.isMergeRegistered {
            gitToolStatusLabel.stringValue = "Git 状态：✓ 已注册为全局 difftool 与 mergetool（harmony）"
            gitToolStatusLabel.textColor = ThemeTokens.addedBar
        } else if gs.isDiffRegistered || gs.isMergeRegistered {
            gitToolStatusLabel.stringValue = "Git 状态：部分注册（diff=\(gs.diffTool.isEmpty ? "未设" : gs.diffTool)，merge=\(gs.mergeTool.isEmpty ? "未设" : gs.mergeTool)）"
            gitToolStatusLabel.textColor = ThemeTokens.modifiedBar
        } else {
            gitToolStatusLabel.stringValue = "Git 状态：尚未注册为全局 diff.tool / merge.tool"
            gitToolStatusLabel.textColor = ThemeTokens.textSecondary
        }
    }

    func syncFromStore() {
        let s = AppSettingsStore.shared.settings
        for (preset, card, _) in themeCardButtons {
            let selected = (preset == s.colorTheme)
            card.layer?.borderWidth = selected ? 2.0 : 1.0
            card.layer?.borderColor = selected ? ThemeTokens.hex(preset.swatchHexes[0]).cgColor : ThemeTokens.controlBorder.cgColor
            if let box = card as? ThemedBoxView {
                box.updateLayer()
            }
        }
        sectionSegment.refreshThemeAppearance()
        colorblindCheck.state = s.colorblindMode ? .on : .off
        ignoreEolCheck.state = s.defaultIgnoreLineEndings ? .on : .off
        fontSizeSlider.doubleValue = s.codeFontSize
        fontSizeLabel.stringValue = String(format: "%.1f pt", s.codeFontSize)
        tabWidthPopup.selectItem(at: s.defaultTabWidth == 2 ? 0 : (s.defaultTabWidth == 8 ? 2 : 1))
        tabWidthPopup.refreshThemeAppearance()
        let bp = AppSettingsStore.shared.defaultBackupPolicy
        backupPopup.selectItem(at: bp == .trash ? 0 : (bp == .bakFile ? 1 : 2))
        backupPopup.refreshThemeAppearance()
        shortcutTable.reloadData()
        refreshCLIStatus()
        refreshAboutUpdateSummary()
    }

    @objc private func refreshAboutUpdateSummary() {
        let svc = AppUpdateService.shared
        autoUpdateCheck.state = svc.autoCheckEnabled ? .on : .off
        switch svc.state {
        case .idle:
            updateSummaryLabel.stringValue = svc.statusNote ?? "当前版本 v\(svc.currentVersionString)，支持在线校验 SHA-256 与一键原子替换升级。"
            updateSummaryLabel.textColor = ThemeTokens.textSecondary
        case .checking:
            updateSummaryLabel.stringValue = "正在连接 GitHub Releases 检查更新…"
            updateSummaryLabel.textColor = ThemeTokens.accentFocus
        case .upToDate:
            updateSummaryLabel.stringValue = svc.statusNote ?? "当前已是最新版本（v\(svc.currentVersionString)）。"
            updateSummaryLabel.textColor = ThemeTokens.addedBar
        case .available(let rel):
            updateSummaryLabel.stringValue = "发现新版本 v\(rel.versionString)：\(rel.title)"
            updateSummaryLabel.textColor = ThemeTokens.accentFocus
        case .downloading(let rel, let progress, _, _):
            updateSummaryLabel.stringValue = "正在下载 v\(rel.versionString)（\(Int((progress * 100).rounded()))%）…"
            updateSummaryLabel.textColor = ThemeTokens.accentFocus
        case .verifying(let rel):
            updateSummaryLabel.stringValue = "正在校验 v\(rel.versionString) 安装包完整性与签名…"
            updateSummaryLabel.textColor = ThemeTokens.accentFocus
        case .installing(let rel):
            updateSummaryLabel.stringValue = "正在安装 v\(rel.versionString) 并准备重启…"
            updateSummaryLabel.textColor = ThemeTokens.addedBar
        case .error(let msg):
            updateSummaryLabel.stringValue = msg
            updateSummaryLabel.textColor = ThemeTokens.warningAmber
        }
    }

    @objc private func toggleAutoUpdateCheck(_ sender: NSButton) {
        AppUpdateService.shared.autoCheckEnabled = (sender.state == .on)
    }

    @objc private func handleSettingsCheckUpdates() {
        if let cb = onOpenAboutAndUpdate {
            cb(.updates, true)
        } else {
            Task { @MainActor in
                await AppUpdateService.shared.checkForUpdates(userInitiated: true)
            }
        }
    }

    @objc private func handleOpenFullAboutWindow() {
        onOpenAboutAndUpdate?(.about, false)
    }

    @objc private func handleOpenGitHubRepo() {
        AppUpdateService.shared.openGitHubHome()
    }

    // MARK: - Actions

    @objc private func toggleColorblind(_ sender: NSButton) {
        AppSettingsStore.shared.update { $0.colorblindMode = (sender.state == .on) }
    }

    @objc private func toggleDefaultIgnoreEol(_ sender: NSButton) {
        AppSettingsStore.shared.update { $0.defaultIgnoreLineEndings = (sender.state == .on) }
    }

    @objc private func changeFontSize(_ sender: NSSlider) {
        let rounded = (sender.doubleValue * 2.0).rounded() / 2.0
        fontSizeLabel.stringValue = String(format: "%.1f pt", rounded)
        AppSettingsStore.shared.update { $0.codeFontSize = rounded }
    }

    @objc private func resetShortcuts() {
        recordingAction = nil
        AppSettingsStore.shared.resetShortcutsToDefault()
        shortcutTable.reloadData()
    }

    @objc private func copyInstallCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.recommendedInstallCommand(), forType: .string)
    }

    @objc private func copyGitConfig() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.recommendedGitConfigSnippet(), forType: .string)
    }

    @objc private func registerGlobalGitTools() {
        let mrg = Self.locateMrgBinary()
        let alert = NSAlert()
        alert.messageText = "将 HarmonyMerge 注册为全局 Git difftool / mergetool？"
        alert.informativeText = "将写入 ~/.gitconfig 的 diff.tool、difftool.harmony.cmd、merge.tool、mergetool.harmony.cmd 与 trustExitCode（指向 \(mrg)），随时可点击「取消注册」移除。"
        alert.addButton(withTitle: "写入全局配置")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        switch GitService.registerHarmonyTools(mrgPath: mrg) {
        case .success:
            refreshCLIStatus()
        case .failure(let err):
            let errAlert = NSAlert()
            errAlert.alertStyle = .warning
            errAlert.messageText = "注册 Git 工具失败"
            errAlert.informativeText = err.localizedDescription
            errAlert.runModal()
        }
    }

    @objc private func unregisterGlobalGitTools() {
        GitService.unregisterHarmonyTools()
        refreshCLIStatus()
    }

    // MARK: - NSTableViewDataSource & Delegate (Shortcuts)

    func numberOfRows(in tableView: NSTableView) -> Int {
        actions.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let action = actions[row]
        let id = tableColumn?.identifier.rawValue ?? ""
        let container = NSView()

        if id == "action" {
            let lbl = NSTextField(labelWithString: action.displayName)
            lbl.font = NSFont.systemFont(ofSize: 12.5)
            lbl.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(lbl)
            NSLayoutConstraint.activate([
                lbl.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
                lbl.centerYAnchor.constraint(equalTo: container.centerYAnchor)
            ])
            return container
        }

        let binding = AppSettingsStore.shared.binding(for: action)
        let btn = ShortcutCaptureButton(title: binding.displayString, target: self, action: #selector(beginRecordShortcut(_:)))
        btn.tag = row
        btn.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.isRecording = (recordingAction == action)
        btn.refreshKeycapStyle()
        btn.onCaptured = { [weak self] newBinding in
            self?.recordingAction = nil
            AppSettingsStore.shared.setBinding(newBinding, for: action)
            self?.shortcutTable.reloadData()
        }
        btn.onCancel = { [weak self] in
            self?.recordingAction = nil
            self?.shortcutTable.reloadData()
        }

        container.addSubview(btn)
        NSLayoutConstraint.activate([
            btn.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 4),
            btn.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -6),
            btn.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        return container
    }

    @objc private func beginRecordShortcut(_ sender: NSButton) {
        guard let recBtn = sender as? ShortcutCaptureButton else { return }
        let idx = recBtn.tag
        guard idx >= 0 && idx < actions.count else { return }
        recordingAction = actions[idx]
        recBtn.isRecording = true
        window?.makeFirstResponder(recBtn)
    }
}
