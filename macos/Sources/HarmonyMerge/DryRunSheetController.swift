import AppKit

/// Mandatory Dry Run Preview & Risk Confirmation Sheet for directory batch synchronization (SPEC 2.3 & 2.2).
/// Enforces Level-3 amber risk lock (default focus = Cancel, NO Return-to-delete, cannot disable) whenever deletions exist.
final class DryRunSheetController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let plan: DryRunPlanInfo
    private let onComplete: (_ confirmed: Bool, _ backupOverwrites: Bool) -> Void
    private let backupCheckbox = NSButton(checkboxWithTitle: "覆盖目标文件前将旧文件备份到系统废纸篓", target: nil, action: nil)
    private let tableView = NSTableView()

    private var hasDeletions: Bool { plan.deleteCount > 0 }

    init(plan: DryRunPlanInfo, onComplete: @escaping (_ confirmed: Bool, _ backupOverwrites: Bool) -> Void) {
        self.plan = plan
        self.onComplete = onComplete

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 440),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.title = plan.deleteCount > 0 ? "同步预览与删除风险确认（Dry Run）" : "同步预览清单（Dry Run）"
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
        root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)

        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20)
        ])

        // Header
        let badgeAccent = hasDeletions ? ThemeTokens.warningAmber : ThemeTokens.accentFocus
        let iconBox = ThemedBoxView(
            color: badgeAccent.withAlphaComponent(0.13),
            cornerRadius: 10,
            borderColor: badgeAccent.withAlphaComponent(0.38),
            borderWidth: 1
        )
        iconBox.translatesAutoresizingMaskIntoConstraints = false
        iconBox.widthAnchor.constraint(equalToConstant: 40).isActive = true
        iconBox.heightAnchor.constraint(equalToConstant: 40).isActive = true

        let iconSymbol = hasDeletions ? "exclamationmark.triangle.fill" : "arrow.left.arrow.right"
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

        let titleLbl = NSTextField(labelWithString: "同步预览清单（\(plan.mode.title)）")
        titleLbl.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        titleLbl.textColor = ThemeTokens.textPrimary
        let badges = NSStackView(views: [
            TechBadgePill(text: "创建 \(plan.createCount)", tintColor: ThemeTokens.addedBar, showDot: false, height: 22),
            TechBadgePill(text: "覆盖 \(plan.overwriteCount)", tintColor: ThemeTokens.modifiedBar, showDot: false, height: 22),
            TechBadgePill(text: "删除 \(plan.deleteCount)（入废纸篓）", tintColor: ThemeTokens.deletedBar, showDot: false, height: 22)
        ])
        badges.orientation = .horizontal
        badges.spacing = 6

        let titleCol = NSStackView(views: [titleLbl, badges])
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 4

        let header = NSStackView(views: [iconBox, titleCol])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 12
        root.addArrangedSubview(header)

        // Scrollable detail list table
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let opCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("op"))
        opCol.title = "操作"
        opCol.width = 88
        opCol.resizingMask = .userResizingMask
        let pathCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("path"))
        pathCol.title = "相对路径"
        pathCol.width = 436
        pathCol.resizingMask = [.autoresizingMask, .userResizingMask]
        let sizeCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("size"))
        sizeCol.title = "大小"
        sizeCol.width = 92
        sizeCol.headerCell.alignment = .right
        sizeCol.resizingMask = .userResizingMask

        tableView.addTableColumn(opCol)
        tableView.addTableColumn(pathCol)
        tableView.addTableColumn(sizeCol)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.rowHeight = 26
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.dataSource = self
        tableView.delegate = self

        scroll.documentView = tableView
        root.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true

        backupCheckbox.state = .on
        root.addArrangedSubview(backupCheckbox)

        let safetyNote = NSTextField(wrappingLabelWithString: hasDeletions
            ? "本次镜像同步包含 \(plan.deleteCount) 项删除操作（移至系统废纸篓）。此风险级确认不可关闭；执行采用单文件原子替换，遇错会生成结果报告。"
            : "执行采用单文件原子替换（临时文件加 rename），遇错将暂停或记录并输出完整执行报告。")
        safetyNote.font = NSFont.systemFont(ofSize: 12, weight: hasDeletions ? .medium : .regular)
        safetyNote.textColor = hasDeletions ? ThemeTokens.warningAmber : ThemeTokens.textSecondary
        root.addArrangedSubview(safetyNote)
        safetyNote.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        // Buttons (REDLINE: deletions => Cancel default, confirm button non-default red without Return!)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let cancelBtn = TechButton(
            title: "取消 ⎋",
            variant: hasDeletions ? .accentSubtle : .surface,
            height: 28,
            target: self,
            action: #selector(handleCancel)
        )
        cancelBtn.horizontalPadding = 12
        cancelBtn.keyEquivalent = "\u{1b}"

        let execTitle = hasDeletions ? "执行同步（含 \(plan.deleteCount) 项删除）" : "执行同步（共 \(plan.actions.count) 项）"
        let execBtn = TechButton(
            title: execTitle,
            symbol: hasDeletions ? "exclamationmark.triangle" : "play.fill",
            symbolSize: 11,
            variant: .primaryGlow,
            height: 28,
            target: self,
            action: #selector(handleExecute)
        )
        execBtn.horizontalPadding = 12
        execBtn.isEnabled = !plan.actions.isEmpty

        if hasDeletions {
            cancelBtn.keyEquivalent = "\r"
            execBtn.keyEquivalent = ""
            execBtn.customAccentColor = ThemeTokens.deletedBar
            window?.initialFirstResponder = cancelBtn
        } else {
            execBtn.keyEquivalent = "\r"
            window?.initialFirstResponder = execBtn
        }

        let footer = NSStackView(views: [spacer, cancelBtn, execBtn])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8
        root.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        plan.actions.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let action = plan.actions[row]
        let id = tableColumn?.identifier.rawValue ?? ""
        let textField = NSTextField(labelWithString: "")
        textField.font = (id == "path") ? ThemeTokens.lineNumberFont : NSFont.systemFont(ofSize: 12)
        textField.lineBreakMode = .byTruncatingMiddle

        switch id {
        case "op":
            switch action.kind {
            case .create:
                textField.stringValue = "+ 创建"
                textField.textColor = ThemeTokens.addedBar
            case .overwrite:
                textField.stringValue = "~ 覆盖"
                textField.textColor = ThemeTokens.modifiedBar
            case .delete:
                textField.stringValue = "− 删除"
                textField.textColor = ThemeTokens.deletedBar
            }
            textField.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        case "path":
            textField.stringValue = action.isSymlink ? "\(action.relPath) ↗" : action.relPath
            textField.textColor = ThemeTokens.textPrimary
        case "size":
            textField.stringValue = action.isSymlink ? "符号链接" : ByteCountFormatter.string(fromByteCount: Int64(action.sizeBytes), countStyle: .file)
            textField.textColor = ThemeTokens.textSecondary
            textField.alignment = .right
        default:
            break
        }
        let container = NSView()
        textField.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(textField)
        NSLayoutConstraint.activate([
            textField.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 4),
            textField.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -4),
            textField.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        return container
    }

    @objc private func handleCancel() {
        dismiss(confirmed: false)
    }

    @objc private func handleExecute() {
        dismiss(confirmed: true)
    }

    private func dismiss(confirmed: Bool) {
        if let win = window, let parent = win.sheetParent {
            parent.endSheet(win)
        } else {
            window?.close()
        }
        onComplete(confirmed, backupCheckbox.state == .on)
    }
}
