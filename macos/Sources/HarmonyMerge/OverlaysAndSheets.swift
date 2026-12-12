import AppKit

// MARK: - Level 1: Sleek Floating Bottom Toast (SPEC 2.2)

final class ToastBannerView: NSView, TechStyledView {
    private let dot = NSView()
    private let messageLabel = NSTextField(labelWithString: "")
    private let undoButton = TechButton(title: "撤销 ⌘Z", variant: .accentSubtle, height: 22)
    private let locateButton = TechButton(title: "定位更改", variant: .ghost, height: 22)
    private var hideWorkItem: DispatchWorkItem?

    var onUndo: (() -> Void)?
    var onLocate: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.28
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: -4)

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        dot.translatesAutoresizingMaskIntoConstraints = false

        messageLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        messageLabel.textColor = NSColor(white: 0.96, alpha: 1.0)

        undoButton.labelFont = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        undoButton.horizontalPadding = 8
        undoButton.target = self
        undoButton.action = #selector(handleUndo)

        locateButton.labelFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        locateButton.customAccentColor = NSColor(white: 0.78, alpha: 1.0)
        locateButton.horizontalPadding = 7
        locateButton.target = self
        locateButton.action = #selector(handleLocate)

        let stack = NSStackView(views: [dot, messageLabel, undoButton, locateButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
        ])
        refreshThemeAppearance()
        isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    func refreshThemeAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = ThemeTokens.hex(0x181C26, alpha: 0.94).cgColor
            self.layer?.borderWidth = 1
            self.layer?.borderColor = ThemeTokens.accentFocus.withAlphaComponent(0.35).cgColor
            self.dot.layer?.backgroundColor = ThemeTokens.accentFocus.cgColor
            self.undoButton.customAccentColor = ThemeTokens.accentFocus
            self.undoButton.refreshThemeAppearance()
            self.locateButton.refreshThemeAppearance()
        }
    }

    func show(message: String, showUndo: Bool = true, showLocate: Bool = true, autoDismissSeconds: Double = 5.0) {
        hideWorkItem?.cancel()
        refreshThemeAppearance()
        messageLabel.stringValue = message
        undoButton.isHidden = !showUndo
        locateButton.isHidden = !showLocate
        isHidden = false
        alphaValue = 1.0

        if autoDismissSeconds > 0 {
            let item = DispatchWorkItem { [weak self] in
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.25
                    self?.animator().alphaValue = 0.0
                }, completionHandler: {
                    self?.isHidden = true
                    self?.alphaValue = 1.0
                })
            }
            hideWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + autoDismissSeconds, execute: item)
        }
    }

    func dismissImmediately() {
        hideWorkItem?.cancel()
        isHidden = true
    }

    @objc private func handleUndo() {
        dismissImmediately()
        onUndo?()
    }

    @objc private func handleLocate() {
        onLocate?()
    }
}

// MARK: - Level 2 & Level 3 Confirmation Sheet (SPEC 2.2)

enum ConfirmSheetAction {
    case cancel
    case confirm(backupPolicy: BackupPolicy)
    case viewDiskChanges
}

struct ConfirmSheetModel {
    let title: String
    let targetPathLabel: String
    let addedLines: Int
    let addedRanges: String
    let modifiedLines: Int
    let modifiedRanges: String
    let deletedLines: Int
    let deletedRanges: String
    let isRiskLevel3: Bool
    let riskSummaryText: String
    let showViewDiskChanges: Bool
    let confirmButtonTitle: String
    let defaultBackupPolicy: BackupPolicy
}

final class MergeConfirmSheetController: NSWindowController {
    private let model: ConfirmSheetModel
    private let onComplete: (ConfirmSheetAction) -> Void
    private let backupCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)

    init(model: ConfirmSheetModel, onComplete: @escaping (ConfirmSheetAction) -> Void) {
        self.model = model
        self.onComplete = onComplete

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 344),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = model.isRiskLevel3 ? "风险确认" : "确认全部应用"
        super.init(window: panel)
        buildUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 14
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)

        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22)
        ])

        // Header row with translucent semantic icon badge
        let badgeAccent = model.isRiskLevel3 ? ThemeTokens.warningAmber : ThemeTokens.accentFocus
        let iconBox = ThemedBoxView(
            color: badgeAccent.withAlphaComponent(0.13),
            cornerRadius: 10,
            borderColor: badgeAccent.withAlphaComponent(0.38),
            borderWidth: 1
        )
        iconBox.translatesAutoresizingMaskIntoConstraints = false
        iconBox.widthAnchor.constraint(equalToConstant: 40).isActive = true
        iconBox.heightAnchor.constraint(equalToConstant: 40).isActive = true

        let iconSymbol = model.isRiskLevel3 ? "exclamationmark.triangle.fill" : "arrow.left.arrow.right"
        let iconCfg = NSImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        let iconImg = NSImage(systemSymbolName: iconSymbol, accessibilityDescription: nil)?.withSymbolConfiguration(iconCfg)
        iconImg?.isTemplate = true
        let iconView = NSImageView(image: iconImg ?? NSImage())
        iconView.contentTintColor = badgeAccent
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBox.addSubview(iconView)
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor)
        ])

        let titleLabel = NSTextField(labelWithString: model.title)
        titleLabel.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = ThemeTokens.textPrimary
        let subLabel = NSTextField(labelWithString: model.targetPathLabel)
        subLabel.font = NSFont.systemFont(ofSize: 12)
        subLabel.textColor = ThemeTokens.textSecondary

        let titleCol = NSStackView(views: [titleLabel, subLabel])
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 2

        let header = NSStackView(views: [iconBox, titleCol])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 12
        root.addArrangedSubview(header)

        // Summary card (Target perspective: Added / Modified / Deleted)
        if model.addedLines > 0 || model.modifiedLines > 0 || model.deletedLines > 0 {
            let card = ThemedBoxView(
                color: ThemeTokens.surfaceElevated,
                cornerRadius: 10,
                borderColor: ThemeTokens.controlBorder,
                borderWidth: 1
            )
            card.translatesAutoresizingMaskIntoConstraints = false

            let rows = NSStackView()
            rows.orientation = .vertical
            rows.spacing = 0
            rows.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(rows)
            NSLayoutConstraint.activate([
                rows.topAnchor.constraint(equalTo: card.topAnchor),
                rows.bottomAnchor.constraint(equalTo: card.bottomAnchor),
                rows.leadingAnchor.constraint(equalTo: card.leadingAnchor),
                rows.trailingAnchor.constraint(equalTo: card.trailingAnchor)
            ])

            rows.addArrangedSubview(makeSummaryRow(badge: "+ 新增", tint: ThemeTokens.addedBar, count: "\(model.addedLines) 行", rangeText: model.addedRanges, addDivider: true))
            rows.addArrangedSubview(makeSummaryRow(badge: "~ 修改", tint: ThemeTokens.modifiedBar, count: "\(model.modifiedLines) 行", rangeText: model.modifiedRanges, addDivider: true))
            rows.addArrangedSubview(makeSummaryRow(badge: "− 删除", tint: ThemeTokens.deletedBar, count: "\(model.deletedLines) 行", rangeText: model.deletedRanges, addDivider: false))

            root.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        }

        // Risk / info description
        let desc = NSTextField(wrappingLabelWithString: model.riskSummaryText)
        desc.font = NSFont.systemFont(ofSize: 12.5)
        desc.textColor = model.isRiskLevel3 ? ThemeTokens.textPrimary : ThemeTokens.textSecondary
        root.addArrangedSubview(desc)
        desc.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        // Backup checkbox (Trash or .bak mutually exclusive; NO "don't ask again"!)
        let backupTitle = (model.defaultBackupPolicy == .bakFile)
            ? "保存时将原文件备份为 .bak（可在状态栏切换为废纸篓）"
            : "保存时将原文件备份到系统废纸篓（可在状态栏切换为 .bak）"
        backupCheckbox.title = backupTitle
        backupCheckbox.state = (model.defaultBackupPolicy == .none) ? .off : .on
        root.addArrangedSubview(backupCheckbox)

        if model.isRiskLevel3 {
            let bottomLineNote = NSTextField(labelWithString: "存在未保存编辑或外部磁盘变更时，此风险级确认不可关闭。")
            bottomLineNote.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            bottomLineNote.textColor = ThemeTokens.warningAmber
            root.addArrangedSubview(bottomLineNote)
        }

        // Action row (REDLINE: Level 3 MUST default to Cancel, NEVER Return-to-overwrite!)
        let actionRow = NSStackView()
        actionRow.orientation = .horizontal
        actionRow.alignment = .centerY
        actionRow.spacing = 8

        if model.showViewDiskChanges {
            let diskBtn = TechButton(
                title: "查看磁盘变更",
                symbol: "doc.text.magnifyingglass",
                symbolSize: 11,
                variant: .surface,
                height: 28,
                target: self,
                action: #selector(handleViewDisk)
            )
            diskBtn.horizontalPadding = 10
            actionRow.addArrangedSubview(diskBtn)
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        actionRow.addArrangedSubview(spacer)

        let cancelBtn = TechButton(
            title: "取消 ⎋",
            variant: model.isRiskLevel3 ? .accentSubtle : .surface,
            height: 28,
            target: self,
            action: #selector(handleCancel)
        )
        cancelBtn.horizontalPadding = 12
        cancelBtn.keyEquivalent = "\u{1b}"

        let confirmBtn = TechButton(
            title: model.confirmButtonTitle,
            symbol: model.isRiskLevel3 ? "exclamationmark.shield" : "checkmark",
            symbolSize: 11,
            variant: .primaryGlow,
            height: 28,
            target: self,
            action: #selector(handleConfirm)
        )
        confirmBtn.horizontalPadding = 12

        if model.isRiskLevel3 {
            // Level 3 safety redline: Cancel gets default focus; confirm has NO Return shortcut
            cancelBtn.keyEquivalent = "\r"
            confirmBtn.keyEquivalent = ""
            confirmBtn.customAccentColor = ThemeTokens.deletedBar
            window?.initialFirstResponder = cancelBtn
        } else {
            confirmBtn.keyEquivalent = "\r"
            window?.initialFirstResponder = confirmBtn
        }

        actionRow.addArrangedSubview(cancelBtn)
        actionRow.addArrangedSubview(confirmBtn)
        root.addArrangedSubview(actionRow)
        actionRow.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
    }

    private func makeSummaryRow(badge: String, tint: NSColor, count: String, rangeText: String, addDivider: Bool) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 32).isActive = true

        let pill = TechBadgePill(text: badge, tintColor: tint, showDot: false, height: 20)

        let countLabel = NSTextField(labelWithString: count)
        countLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        countLabel.textColor = ThemeTokens.textPrimary
        countLabel.translatesAutoresizingMaskIntoConstraints = false

        let rangeLabel = NSTextField(labelWithString: rangeText.isEmpty ? "—" : rangeText)
        rangeLabel.font = NSFont.systemFont(ofSize: 11.5)
        rangeLabel.textColor = ThemeTokens.textSecondary
        rangeLabel.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(pill)
        row.addSubview(countLabel)
        row.addSubview(rangeLabel)

        NSLayoutConstraint.activate([
            pill.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 12),
            pill.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            countLabel.leadingAnchor.constraint(equalTo: pill.trailingAnchor, constant: 12),
            countLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            rangeLabel.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -12),
            rangeLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])

        if addDivider {
            let sep = ThemedBoxView(color: ThemeTokens.separator)
            sep.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(sep)
            NSLayoutConstraint.activate([
                sep.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 12),
                sep.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -12),
                sep.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                sep.heightAnchor.constraint(equalToConstant: 1)
            ])
        }
        return row
    }

    @objc private func handleCancel() {
        closeWith(.cancel)
    }

    @objc private func handleConfirm() {
        let policy: BackupPolicy
        if backupCheckbox.state == .on {
            policy = (model.defaultBackupPolicy == .bakFile) ? .bakFile : .trash
        } else {
            policy = .none
        }
        closeWith(.confirm(backupPolicy: policy))
    }

    @objc private func handleViewDisk() {
        closeWith(.viewDiskChanges)
    }

    private func closeWith(_ action: ConfirmSheetAction) {
        if let win = window, let parent = win.sheetParent {
            parent.endSheet(win)
        } else {
            window?.close()
        }
        onComplete(action)
    }
}

// MARK: - Modern Tech New Comparison Sheet (`⌘N`)

final class DropZoneBox: NSView, TechStyledView {
    private let roleAccent: () -> NSColor
    private let iconBadge = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subLabel = NSTextField(labelWithString: "")
    private let pathPill = ThemedBoxView(
        color: ThemeTokens.surfaceElevated,
        cornerRadius: 6,
        borderColor: ThemeTokens.controlBorder,
        borderWidth: 1
    )
    private let pathLabel = NSTextField(labelWithString: "尚未选择")
    private var isHovering = false
    private var isDraggingOver = false
    private var hoverArea: NSTrackingArea?

    var selectedPath: String? {
        didSet {
            if let p = selectedPath {
                pathLabel.stringValue = (p as NSString).abbreviatingWithTildeInPath
                pathLabel.textColor = roleAccent()
            } else {
                pathLabel.stringValue = "尚未选择"
                pathLabel.textColor = ThemeTokens.textSecondary
            }
            refreshThemeAppearance()
        }
    }

    var onSelectRequested: (() -> Void)?
    var onPathDropped: ((String) -> Void)?

    init(title: String, shortcutHint: String, symbol: String, roleAccent: @escaping () -> NSColor) {
        self.roleAccent = roleAccent
        super.init(frame: .zero)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])

        iconBadge.wantsLayer = true
        iconBadge.layer?.cornerRadius = 18
        iconBadge.translatesAutoresizingMaskIntoConstraints = false
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBadge.addSubview(iconView)
        NSLayoutConstraint.activate([
            iconBadge.widthAnchor.constraint(equalToConstant: 36),
            iconBadge.heightAnchor.constraint(equalToConstant: 36),
            iconView.centerXAnchor.constraint(equalTo: iconBadge.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBadge.centerYAnchor)
        ])

        titleLabel.stringValue = title
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = ThemeTokens.textPrimary

        subLabel.stringValue = "拖放至此或点击选择 · \(shortcutHint)"
        subLabel.font = NSFont.systemFont(ofSize: 11.5)
        subLabel.textColor = ThemeTokens.textSecondary

        pathLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        pathLabel.textColor = ThemeTokens.textSecondary
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.translatesAutoresizingMaskIntoConstraints = false

        pathPill.translatesAutoresizingMaskIntoConstraints = false
        pathPill.addSubview(pathLabel)
        NSLayoutConstraint.activate([
            pathPill.heightAnchor.constraint(equalToConstant: 24),
            pathLabel.leadingAnchor.constraint(equalTo: pathPill.leadingAnchor, constant: 9),
            pathLabel.trailingAnchor.constraint(equalTo: pathPill.trailingAnchor, constant: -9),
            pathLabel.centerYAnchor.constraint(equalTo: pathPill.centerYAnchor)
        ])

        let stack = NSStackView(views: [iconBadge, titleLabel, subLabel, pathPill])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.setCustomSpacing(10, after: subLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
            pathPill.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -28)
        ])

        updateSymbol(symbol)
        refreshThemeAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    func updatePrompt(title: String, symbol: String) {
        titleLabel.stringValue = title
        updateSymbol(symbol)
        refreshThemeAppearance()
    }

    private func updateSymbol(_ symbol: String) {
        let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        iconView.image = img
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        refreshThemeAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        refreshThemeAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshThemeAppearance()
    }

    func refreshThemeAppearance() {
        let accent = roleAccent()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.cornerRadius = 11
            self.layer?.borderWidth = (self.isDraggingOver || self.selectedPath != nil) ? 1.5 : 1.0
            if self.isDraggingOver {
                self.layer?.backgroundColor = accent.withAlphaComponent(0.13).cgColor
                self.layer?.borderColor = accent.withAlphaComponent(0.75).cgColor
            } else if self.isHovering {
                self.layer?.backgroundColor = ThemeTokens.surfaceHover.cgColor
                self.layer?.borderColor = accent.withAlphaComponent(0.55).cgColor
            } else if self.selectedPath != nil {
                self.layer?.backgroundColor = accent.withAlphaComponent(0.06).cgColor
                self.layer?.borderColor = accent.withAlphaComponent(0.45).cgColor
            } else {
                self.layer?.backgroundColor = ThemeTokens.surfaceSunken.cgColor
                self.layer?.borderColor = ThemeTokens.controlBorder.cgColor
            }

            self.iconBadge.layer?.backgroundColor = accent.withAlphaComponent(0.13).cgColor
            self.iconBadge.layer?.borderWidth = 1
            self.iconBadge.layer?.borderColor = accent.withAlphaComponent(0.28).cgColor
            self.iconView.contentTintColor = accent
            self.pathPill.updateLayer()
        }
    }

    override func mouseDown(with event: NSEvent) {
        onSelectRequested?()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isDraggingOver = true
        refreshThemeAppearance()
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDraggingOver = false
        refreshThemeAppearance()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDraggingOver = false
        refreshThemeAppearance()
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              let first = urls.first else { return false }
        selectedPath = first.path
        onPathDropped?(first.path)
        return true
    }
}

enum NewComparisonChoice {
    case cancel
    case openDirectories(left: String, right: String, config: DirCompareConfig)
    case openFiles(left: String, right: String)
    case pasteMode
}

/// Custom panel catching `⌘1~⌘4` and `ESC` strictly while the New Comparison Sheet is active (SPEC 2.4 & 3.3).
private final class NewComparisonPanel: NSPanel {
    var onQuickRecentIndex: ((Int) -> Void)?
    var onCancelRequested: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 {
            onCancelRequested?()
            return true
        }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let chars = event.charactersIgnoringModifiers,
           let num = Int(chars), (1...4).contains(num) {
            onQuickRecentIndex?(num - 1)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onCancelRequested?()
    }
}

final class NewComparisonSheetController: NSWindowController {
    private var isDirectoryMode: Bool = true
    private let modeSegment = TechSegmentedControl(
        segments: [
            .init(title: "目录比对", symbol: "folder", tooltip: "比对两个目录树与文件差异"),
            .init(title: "文件比对", symbol: "doc.text", tooltip: "比对两个文本 / 二进制 / 图片文件")
        ],
        height: 28,
        cornerRadius: 8
    )
    private let pasteModeBtn = TechButton(
        title: "文本粘贴比对 ⌘⇧V",
        symbol: "doc.on.clipboard",
        symbolSize: 11.5,
        variant: .accentSubtle,
        height: 28
    )

    private let leftZone = DropZoneBox(title: "左侧 · 拖入目录", shortcutHint: "⌘O", symbol: "folder.badge.plus", roleAccent: { ThemeTokens.accentFocus })
    private let rightZone = DropZoneBox(title: "右侧 · 拖入目录", shortcutHint: "⌘⇧O", symbol: "folder.badge.plus", roleAccent: { ThemeTokens.addedBar })
    private let optionsCard = ThemedBoxView(
        color: ThemeTokens.surfaceElevated,
        cornerRadius: 10,
        borderColor: ThemeTokens.controlBorder,
        borderWidth: 1
    )
    private let gitignoreCheck = NSButton(checkboxWithTitle: "遵循 .gitignore", target: nil, action: nil)
    private let recursiveCheck = NSButton(checkboxWithTitle: "递归子目录", target: nil, action: nil)
    private let strategySegment = TechSegmentedControl(
        segments: [
            .init(title: "大小 + 修改时间", symbol: "clock", tooltip: "快速元数据比对"),
            .init(title: "内容哈希", symbol: "number", tooltip: "逐字节 BLAKE3 精确哈希比对")
        ],
        height: 26,
        cornerRadius: 7
    )
    private let hintLabel = NSTextField(labelWithString: "拖入时自动识别目录 / 文件；左右类型不一致会提示。")
    private let startButton = TechButton(
        title: "开始比对 ↩",
        symbol: "arrow.right.circle.fill",
        symbolSize: 12,
        variant: .primaryGlow,
        height: 28
    )
    private let recentListStack = NSStackView()

    private let onComplete: (NewComparisonChoice) -> Void

    init(initialDirectoryMode: Bool = true, onComplete: @escaping (NewComparisonChoice) -> Void) {
        self.isDirectoryMode = initialDirectoryMode
        self.onComplete = onComplete
        let panel = NewComparisonPanel(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 428),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "新建比对"
        super.init(window: panel)
        panel.onQuickRecentIndex = { [weak self] idx in
            self?.openRecentItem(at: idx)
        }
        panel.onCancelRequested = { [weak self] in
            self?.cancel()
        }
        buildUI()
        syncModeUI()
        rebuildRecentList()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let outer = NSStackView()
        outer.orientation = .horizontal
        outer.alignment = .top
        outer.spacing = 18
        outer.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(outer)

        NSLayoutConstraint.activate([
            outer.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            outer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            outer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            outer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20)
        ])

        // Left main form column
        let leftCol = NSStackView()
        leftCol.orientation = .vertical
        leftCol.alignment = .leading
        leftCol.spacing = 14
        leftCol.translatesAutoresizingMaskIntoConstraints = false

        modeSegment.selectedSegment = isDirectoryMode ? 0 : 1
        modeSegment.onSelectionChanged = { [weak self] idx in
            guard let self else { return }
            self.isDirectoryMode = (idx == 0)
            self.syncModeUI()
        }

        pasteModeBtn.horizontalPadding = 11
        pasteModeBtn.target = self
        pasteModeBtn.action = #selector(startPasteMode)

        let modeSpacer = NSView()
        modeSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let modeRow = NSStackView(views: [modeSegment, modeSpacer, pasteModeBtn])
        modeRow.orientation = .horizontal
        modeRow.alignment = .centerY
        modeRow.spacing = 8
        leftCol.addArrangedSubview(modeRow)
        modeRow.widthAnchor.constraint(equalTo: leftCol.widthAnchor).isActive = true

        let swapBtn = TechButton(
            symbol: "arrow.left.arrow.right",
            symbolSize: 12.5,
            variant: .surface,
            height: 34,
            target: self,
            action: #selector(swapPaths)
        )
        swapBtn.iconOnlyWidth = 34
        swapBtn.cornerRadiusValue = 17
        swapBtn.toolTip = "交换左右路径"

        leftZone.translatesAutoresizingMaskIntoConstraints = false
        rightZone.translatesAutoresizingMaskIntoConstraints = false
        leftZone.heightAnchor.constraint(equalToConstant: 176).isActive = true
        rightZone.heightAnchor.constraint(equalToConstant: 176).isActive = true

        leftZone.onSelectRequested = { [weak self] in self?.pickPath(isRight: false) }
        rightZone.onSelectRequested = { [weak self] in self?.pickPath(isRight: true) }
        leftZone.onPathDropped = { [weak self] p in self?.handlePathAssigned(p, isRight: false) }
        rightZone.onPathDropped = { [weak self] p in self?.handlePathAssigned(p, isRight: true) }

        let zoneRow = NSStackView(views: [leftZone, swapBtn, rightZone])
        zoneRow.orientation = .horizontal
        zoneRow.alignment = .centerY
        zoneRow.spacing = 10
        leftCol.addArrangedSubview(zoneRow)
        zoneRow.widthAnchor.constraint(equalTo: leftCol.widthAnchor).isActive = true
        leftZone.widthAnchor.constraint(equalTo: rightZone.widthAnchor).isActive = true

        // Directory compare options card
        optionsCard.translatesAutoresizingMaskIntoConstraints = false

        let optStack = NSStackView()
        optStack.orientation = .vertical
        optStack.alignment = .leading
        optStack.spacing = 9
        optStack.translatesAutoresizingMaskIntoConstraints = false
        optionsCard.addSubview(optStack)
        NSLayoutConstraint.activate([
            optStack.topAnchor.constraint(equalTo: optionsCard.topAnchor, constant: 11),
            optStack.bottomAnchor.constraint(equalTo: optionsCard.bottomAnchor, constant: -11),
            optStack.leadingAnchor.constraint(equalTo: optionsCard.leadingAnchor, constant: 14),
            optStack.trailingAnchor.constraint(equalTo: optionsCard.trailingAnchor, constant: -14)
        ])

        gitignoreCheck.state = .on
        recursiveCheck.state = .on
        strategySegment.selectedSegment = 0

        let filterTitle = NSTextField(labelWithString: "过滤规则")
        filterTitle.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        filterTitle.textColor = ThemeTokens.textPrimary
        let presetLabel = NSTextField(labelWithString: "预置排除：node_modules · target · .git · .DS_Store")
        presetLabel.font = NSFont.systemFont(ofSize: 11.5)
        presetLabel.textColor = ThemeTokens.textSecondary

        let row1 = NSStackView(views: [filterTitle, gitignoreCheck, presetLabel])
        row1.orientation = .horizontal
        row1.alignment = .centerY
        row1.spacing = 10

        let modeTitle = NSTextField(labelWithString: "比对方式")
        modeTitle.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        modeTitle.textColor = ThemeTokens.textPrimary
        let row2 = NSStackView(views: [modeTitle, strategySegment, recursiveCheck])
        row2.orientation = .horizontal
        row2.alignment = .centerY
        row2.spacing = 10

        optStack.addArrangedSubview(row1)
        optStack.addArrangedSubview(row2)
        leftCol.addArrangedSubview(optionsCard)
        optionsCard.widthAnchor.constraint(equalTo: leftCol.widthAnchor).isActive = true

        let verticalFlex = NSView()
        verticalFlex.setContentHuggingPriority(.defaultLow, for: .vertical)
        leftCol.addArrangedSubview(verticalFlex)

        // Footer
        hintLabel.font = NSFont.systemFont(ofSize: 11.5)
        hintLabel.textColor = ThemeTokens.textSecondary

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let cancelBtn = TechButton(
            title: "取消",
            variant: .surface,
            height: 28,
            target: self,
            action: #selector(cancel)
        )
        cancelBtn.horizontalPadding = 13
        cancelBtn.keyEquivalent = "\u{1b}"

        startButton.horizontalPadding = 13
        startButton.keyEquivalent = "\r"
        startButton.target = self
        startButton.action = #selector(startComparison)
        startButton.isEnabled = false

        let footer = NSStackView(views: [hintLabel, spacer, cancelBtn, startButton])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8
        leftCol.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: leftCol.widthAnchor).isActive = true

        // Right sidebar: Recent Comparisons & Pinned Favorites (`⌘1~⌘4`)
        let recentCard = ThemedBoxView(
            color: ThemeTokens.surfaceElevated,
            cornerRadius: 11,
            borderColor: ThemeTokens.controlBorder,
            borderWidth: 1
        )
        recentCard.layer?.masksToBounds = true
        recentCard.translatesAutoresizingMaskIntoConstraints = false
        recentCard.widthAnchor.constraint(equalToConstant: 304).isActive = true

        let recentHeader = ThemedBoxView(color: ThemeTokens.surfaceSunken)
        recentHeader.translatesAutoresizingMaskIntoConstraints = false
        recentHeader.heightAnchor.constraint(equalToConstant: 36).isActive = true

        let clockCfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        let clockImg = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)?.withSymbolConfiguration(clockCfg)
        clockImg?.isTemplate = true
        let clockIcon = NSImageView(image: clockImg ?? NSImage())
        clockIcon.contentTintColor = ThemeTokens.accentFocus
        clockIcon.translatesAutoresizingMaskIntoConstraints = false

        let recentTitle = NSTextField(labelWithString: "最近比对与收藏")
        recentTitle.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        recentTitle.textColor = ThemeTokens.textPrimary
        recentTitle.translatesAutoresizingMaskIntoConstraints = false

        let headerSep = ThemedBoxView(color: ThemeTokens.separator)
        headerSep.translatesAutoresizingMaskIntoConstraints = false

        recentHeader.addSubview(clockIcon)
        recentHeader.addSubview(recentTitle)
        recentHeader.addSubview(headerSep)
        NSLayoutConstraint.activate([
            clockIcon.leadingAnchor.constraint(equalTo: recentHeader.leadingAnchor, constant: 12),
            clockIcon.centerYAnchor.constraint(equalTo: recentHeader.centerYAnchor),
            recentTitle.leadingAnchor.constraint(equalTo: clockIcon.trailingAnchor, constant: 7),
            recentTitle.centerYAnchor.constraint(equalTo: recentHeader.centerYAnchor),
            headerSep.leadingAnchor.constraint(equalTo: recentHeader.leadingAnchor),
            headerSep.trailingAnchor.constraint(equalTo: recentHeader.trailingAnchor),
            headerSep.bottomAnchor.constraint(equalTo: recentHeader.bottomAnchor),
            headerSep.heightAnchor.constraint(equalToConstant: 1)
        ])

        recentListStack.orientation = .vertical
        recentListStack.alignment = .leading
        recentListStack.spacing = 0
        recentListStack.translatesAutoresizingMaskIntoConstraints = false

        let recentFooter = NSTextField(wrappingLabelWithString: "点击星标可固定常用目录对；⌘1~⌘4 仅在此页生效。")
        recentFooter.font = NSFont.systemFont(ofSize: 11)
        recentFooter.textColor = ThemeTokens.textSecondary
        recentFooter.translatesAutoresizingMaskIntoConstraints = false

        recentCard.addSubview(recentHeader)
        recentCard.addSubview(recentListStack)
        recentCard.addSubview(recentFooter)

        NSLayoutConstraint.activate([
            recentHeader.topAnchor.constraint(equalTo: recentCard.topAnchor),
            recentHeader.leadingAnchor.constraint(equalTo: recentCard.leadingAnchor),
            recentHeader.trailingAnchor.constraint(equalTo: recentCard.trailingAnchor),
            recentListStack.topAnchor.constraint(equalTo: recentHeader.bottomAnchor),
            recentListStack.leadingAnchor.constraint(equalTo: recentCard.leadingAnchor),
            recentListStack.trailingAnchor.constraint(equalTo: recentCard.trailingAnchor),
            recentFooter.leadingAnchor.constraint(equalTo: recentCard.leadingAnchor, constant: 12),
            recentFooter.trailingAnchor.constraint(equalTo: recentCard.trailingAnchor, constant: -12),
            recentFooter.bottomAnchor.constraint(equalTo: recentCard.bottomAnchor, constant: -12)
        ])

        outer.addArrangedSubview(leftCol)
        outer.addArrangedSubview(recentCard)
        recentCard.heightAnchor.constraint(equalTo: outer.heightAnchor).isActive = true
    }

    private func syncModeUI() {
        modeSegment.selectedSegment = isDirectoryMode ? 0 : 1
        leftZone.updatePrompt(
            title: isDirectoryMode ? "左侧 · 拖入目录" : "左侧 · 拖入文件",
            symbol: isDirectoryMode ? "folder.badge.plus" : "doc.badge.plus"
        )
        rightZone.updatePrompt(
            title: isDirectoryMode ? "右侧 · 拖入目录" : "右侧 · 拖入文件",
            symbol: isDirectoryMode ? "folder.badge.plus" : "doc.badge.plus"
        )
        optionsCard.isHidden = !isDirectoryMode
        validateSelection()
    }

    private func rebuildRecentList() {
        for v in recentListStack.arrangedSubviews {
            recentListStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        let items = Array(RecentComparisonsStore.shared.items.prefix(5))
        if items.isEmpty {
            let empty = NSTextField(wrappingLabelWithString: "暂无历史记录，开始一次比对后自动显示在此处。")
            empty.font = NSFont.systemFont(ofSize: 12)
            empty.textColor = ThemeTokens.textSecondary
            empty.translatesAutoresizingMaskIntoConstraints = false
            let box = NSView()
            box.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(empty)
            NSLayoutConstraint.activate([
                empty.topAnchor.constraint(equalTo: box.topAnchor, constant: 18),
                empty.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -18),
                empty.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
                empty.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -12)
            ])
            recentListStack.addArrangedSubview(box)
            box.widthAnchor.constraint(equalTo: recentListStack.widthAnchor).isActive = true
            return
        }

        for (idx, item) in items.enumerated() {
            let row = NSView()
            row.translatesAutoresizingMaskIntoConstraints = false
            row.heightAnchor.constraint(equalToConstant: 50).isActive = true

            let pinBtn = TechButton(
                symbol: item.isPinned ? "star.fill" : "star",
                symbolSize: 11.5,
                variant: .ghost,
                height: 22,
                target: self,
                action: #selector(toggleRecentPin(_:))
            )
            pinBtn.iconOnlyWidth = 22
            pinBtn.customAccentColor = item.isPinned ? ThemeTokens.modifiedBar : nil
            pinBtn.identifier = NSUserInterfaceItemIdentifier(item.id)

            let openBtn = NSButton(title: item.displayTitle, target: self, action: #selector(handleRecentClick(_:)))
            openBtn.tag = idx
            openBtn.isBordered = false
            openBtn.alignment = .left
            openBtn.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
            openBtn.contentTintColor = ThemeTokens.textPrimary
            openBtn.lineBreakMode = .byTruncatingMiddle
            openBtn.translatesAutoresizingMaskIntoConstraints = false

            let sub = NSTextField(labelWithString: item.subtitle)
            sub.font = NSFont.systemFont(ofSize: 11)
            sub.textColor = ThemeTokens.textSecondary
            sub.translatesAutoresizingMaskIntoConstraints = false

            let shortcut = NSTextField(labelWithString: idx < 4 ? " ⌘\(idx + 1) " : "")
            shortcut.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
            shortcut.textColor = ThemeTokens.textSecondary
            if idx < 4 {
                shortcut.wantsLayer = true
                shortcut.layer?.cornerRadius = 4
                shortcut.layer?.backgroundColor = ThemeTokens.surfaceSunken.cgColor
                shortcut.layer?.borderWidth = 1
                shortcut.layer?.borderColor = ThemeTokens.controlBorder.cgColor
            }
            shortcut.translatesAutoresizingMaskIntoConstraints = false

            let sep = ThemedBoxView(color: ThemeTokens.separator)
            sep.translatesAutoresizingMaskIntoConstraints = false
            sep.heightAnchor.constraint(equalToConstant: 1).isActive = true

            row.addSubview(pinBtn)
            row.addSubview(openBtn)
            row.addSubview(sub)
            row.addSubview(shortcut)
            row.addSubview(sep)

            NSLayoutConstraint.activate([
                pinBtn.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 8),
                pinBtn.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                openBtn.leadingAnchor.constraint(equalTo: pinBtn.trailingAnchor, constant: 5),
                openBtn.trailingAnchor.constraint(lessThanOrEqualTo: shortcut.leadingAnchor, constant: -6),
                openBtn.topAnchor.constraint(equalTo: row.topAnchor, constant: 7),
                sub.leadingAnchor.constraint(equalTo: openBtn.leadingAnchor),
                sub.topAnchor.constraint(equalTo: openBtn.bottomAnchor, constant: 2),
                shortcut.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -10),
                shortcut.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                sep.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                sep.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                sep.bottomAnchor.constraint(equalTo: row.bottomAnchor)
            ])
            recentListStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: recentListStack.widthAnchor).isActive = true
        }
    }

    private func handlePathAssigned(_ path: String, isRight: Bool) {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir) {
            if isDir.boolValue != isDirectoryMode && (isRight ? leftZone.selectedPath == nil : rightZone.selectedPath == nil) {
                isDirectoryMode = isDir.boolValue
                syncModeUI()
            }
        }
        validateSelection()
    }

    private func validateSelection() {
        guard let l = leftZone.selectedPath, let r = rightZone.selectedPath else {
            startButton.isEnabled = false
            hintLabel.stringValue = "拖入时自动识别目录 / 文件；左右类型不一致会提示。"
            hintLabel.textColor = ThemeTokens.textSecondary
            return
        }
        var lDir: ObjCBool = false
        var rDir: ObjCBool = false
        let lExists = FileManager.default.fileExists(atPath: l, isDirectory: &lDir)
        let rExists = FileManager.default.fileExists(atPath: r, isDirectory: &rDir)
        if !lExists || !rExists {
            startButton.isEnabled = false
            hintLabel.stringValue = "所选路径不存在，请重新选择。"
            hintLabel.textColor = ThemeTokens.deletedBar
            return
        }
        if lDir.boolValue != rDir.boolValue {
            startButton.isEnabled = false
            hintLabel.stringValue = "左右类型不一致（一侧为目录、另一侧为文件），请保持两侧同类型。"
            hintLabel.textColor = ThemeTokens.deletedBar
            return
        }
        isDirectoryMode = lDir.boolValue
        startButton.isEnabled = true
        hintLabel.stringValue = isDirectoryMode ? "就绪：目录比对（NFC 归一化 · 不跟随符号链接）" : "就绪：文本文件比对"
        hintLabel.textColor = ThemeTokens.textSecondary
    }

    private func pickPath(isRight: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !isDirectoryMode
        panel.canChooseDirectories = isDirectoryMode
        panel.allowsMultipleSelection = false
        panel.title = isRight ? (isDirectoryMode ? "选择右侧目录" : "选择右侧文件") : (isDirectoryMode ? "选择左侧目录" : "选择左侧文件")
        if panel.runModal() == .OK, let url = panel.url {
            if isRight { rightZone.selectedPath = url.path } else { leftZone.selectedPath = url.path }
            handlePathAssigned(url.path, isRight: isRight)
        }
    }

    private func buildDirConfig() -> DirCompareConfig {
        var cfg = DirCompareConfig()
        cfg.respectGitignore = (gitignoreCheck.state == .on)
        cfg.recursive = (recursiveCheck.state == .on)
        cfg.strategy = (strategySegment.selectedSegment == 1) ? .contentHash : .sizeAndMtime
        return cfg
    }

    private func openRecentItem(at idx: Int) {
        let items = RecentComparisonsStore.shared.items
        guard idx >= 0 && idx < items.count else { return }
        let item = items[idx]
        if item.kind == .directory {
            dismiss(with: .openDirectories(left: item.leftPath, right: item.rightPath, config: buildDirConfig()))
        } else {
            dismiss(with: .openFiles(left: item.leftPath, right: item.rightPath))
        }
    }

    @objc private func handleRecentClick(_ sender: NSButton) { openRecentItem(at: sender.tag) }
    @objc private func toggleRecentPin(_ sender: NSButton) {
        if let id = sender.identifier?.rawValue {
            RecentComparisonsStore.shared.togglePin(id: id)
            rebuildRecentList()
        }
    }

    @objc private func swapPaths() {
        let tmp = leftZone.selectedPath
        leftZone.selectedPath = rightZone.selectedPath
        rightZone.selectedPath = tmp
        validateSelection()
    }

    @objc private func startComparison() {
        guard let l = leftZone.selectedPath, let r = rightZone.selectedPath else { return }
        if isDirectoryMode {
            dismiss(with: .openDirectories(left: l, right: r, config: buildDirConfig()))
        } else {
            dismiss(with: .openFiles(left: l, right: r))
        }
    }

    @objc private func startPasteMode() { dismiss(with: .pasteMode) }
    @objc private func cancel() { dismiss(with: .cancel) }

    private func dismiss(with choice: NewComparisonChoice) {
        if let win = window, let parent = win.sheetParent {
            parent.endSheet(win)
        } else {
            window?.close()
        }
        onComplete(choice)
    }
}
