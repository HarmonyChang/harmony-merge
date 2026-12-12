import AppKit

struct PaletteCommand {
    let id: String
    let title: String
    let category: String
    let keywords: String
    let shortcutHint: String
    let action: () -> Void
}

private final class CommandPalettePanel: NSPanel {
    var onCancelRequested: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancelRequested?()
    }
}

/// Spotlight-style Command Palette (`⌘K`, SPEC 2.4 & 3.1/3.3) carrying all HarmonyMerge actions
/// with instant Chinese + English fuzzy search, full keyboard (`↑/↓/↩/⎋`) navigation,
/// immediate `ESC` dismissal regardless of focus, and auto-dismiss on clicking outside.
final class CommandPaletteController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let allCommands: [PaletteCommand]
    private var filteredCommands: [PaletteCommand] = []
    private let searchField = NSTextField()
    private let tableView = NSTableView()
    private let emptyLabel = NSTextField(labelWithString: "未找到匹配的命令")
    private let onDismiss: () -> Void
    private var eventMonitor: Any?
    private var isDismissed = false

    init(commands: [PaletteCommand], onDismiss: @escaping () -> Void) {
        self.allCommands = commands
        self.filteredCommands = commands
        self.onDismiss = onDismiss

        let panel = CommandPalettePanel(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 396),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.hasShadow = true
        super.init(window: panel)
        panel.delegate = self
        panel.onCancelRequested = { [weak self] in
            self?.dismissPalette()
        }
        buildUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    deinit {
        removeEventMonitor()
    }

    func presentCentered(over parent: NSWindow?) {
        guard let win = window else { return }
        isDismissed = false
        if let p = parent {
            let pf = p.frame
            let x = pf.midX - win.frame.width * 0.5
            let y = pf.maxY - win.frame.height - 84
            win.setFrameOrigin(NSPoint(x: x, y: max(pf.minY + 40, y)))
            win.appearance = p.appearance
        } else {
            win.center()
        }
        installEventMonitor()
        win.makeKeyAndOrderFront(nil)
        win.makeFirstResponder(searchField)
        if !filteredCommands.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
    }

    private func installEventMonitor() {
        removeEventMonitor()
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, let win = self.window, win.isVisible else { return event }
            if event.type == .keyDown && event.keyCode == 53 { // ESC always closes immediately
                self.dismissPalette()
                return nil
            }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                if event.window !== win {
                    self.dismissPalette()
                }
            }
            return event
        }
    }

    private func removeEventMonitor() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        dismissPalette()
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }

        let effect = ThemedBoxView(
            color: ThemeTokens.surfaceElevated,
            cornerRadius: 12,
            borderColor: ThemeTokens.controlBorder,
            borderWidth: 1
        )
        effect.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(effect)
        NSLayoutConstraint.activate([
            effect.topAnchor.constraint(equalTo: content.topAnchor),
            effect.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            effect.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            effect.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        ])

        let iconCfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        let iconImg = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?.withSymbolConfiguration(iconCfg)
        iconImg?.isTemplate = true
        let searchIcon = NSImageView(image: iconImg ?? NSImage())
        searchIcon.contentTintColor = ThemeTokens.accentFocus
        searchIcon.translatesAutoresizingMaskIntoConstraints = false
        searchIcon.widthAnchor.constraint(equalToConstant: 18).isActive = true
        searchIcon.heightAnchor.constraint(equalToConstant: 18).isActive = true

        searchField.placeholderAttributedString = NSAttributedString(
            string: "输入命令、快捷键或关键词（如：导出、十六进制、图片、色觉、目录…）",
            attributes: [
                .font: NSFont.systemFont(ofSize: 14),
                .foregroundColor: ThemeTokens.textSecondary
            ]
        )
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = NSFont.systemFont(ofSize: 14, weight: .regular)
        searchField.textColor = ThemeTokens.textPrimary
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        let escBtn = TechButton(
            title: "⎋ 关闭",
            variant: .surface,
            height: 22,
            target: self,
            action: #selector(handleEscButton)
        )
        escBtn.labelFont = NSFont.systemFont(ofSize: 11, weight: .medium)
        escBtn.horizontalPadding = 8
        escBtn.cornerRadiusValue = 6

        let topRow = NSStackView(views: [searchIcon, searchField, escBtn])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 10
        topRow.translatesAutoresizingMaskIntoConstraints = false

        let sep = ThemedBoxView(color: ThemeTokens.separator)
        sep.translatesAutoresizingMaskIntoConstraints = false
        sep.heightAnchor.constraint(equalToConstant: 1).isActive = true

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("cmd"))
        col.width = 588
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.rowHeight = 36
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(executeSelectedCommand)
        scroll.documentView = tableView

        emptyLabel.font = NSFont.systemFont(ofSize: 13)
        emptyLabel.textColor = ThemeTokens.textSecondary
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        let footerSep = ThemedBoxView(color: ThemeTokens.separator)
        footerSep.translatesAutoresizingMaskIntoConstraints = false
        footerSep.heightAnchor.constraint(equalToConstant: 1).isActive = true

        let footer = NSTextField(labelWithString: "↑↓ 选择命令   ↩ 执行   ⎋ 或点击空白处关闭")
        footer.font = NSFont.systemFont(ofSize: 11)
        footer.textColor = ThemeTokens.textSecondary
        footer.translatesAutoresizingMaskIntoConstraints = false

        effect.addSubview(topRow)
        effect.addSubview(sep)
        effect.addSubview(scroll)
        effect.addSubview(emptyLabel)
        effect.addSubview(footerSep)
        effect.addSubview(footer)

        NSLayoutConstraint.activate([
            topRow.topAnchor.constraint(equalTo: effect.topAnchor, constant: 13),
            topRow.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 16),
            topRow.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -14),

            sep.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 11),
            sep.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: effect.trailingAnchor),

            scroll.topAnchor.constraint(equalTo: sep.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: footerSep.topAnchor, constant: -6),

            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),

            footerSep.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            footerSep.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            footerSep.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -7),

            footer.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 16),
            footer.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -8)
        ])
    }

    private func filterCommands(query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            filteredCommands = allCommands
        } else {
            let tokens = q.split(separator: " ").map(String.init)
            filteredCommands = allCommands.filter { cmd in
                let haystack = "\(cmd.title) \(cmd.category) \(cmd.keywords) \(cmd.shortcutHint)".lowercased()
                return tokens.allSatisfy { tok in
                    haystack.contains(tok) || fuzzyMatch(needle: tok, haystack: haystack)
                }
            }
        }
        emptyLabel.isHidden = !filteredCommands.isEmpty
        tableView.reloadData()
        if !filteredCommands.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        }
    }

    private func fuzzyMatch(needle: String, haystack: String) -> Bool {
        var idx = haystack.startIndex
        for ch in needle {
            guard let found = haystack[idx...].firstIndex(of: ch) else { return false }
            idx = haystack.index(after: found)
        }
        return true
    }

    // MARK: - NSTextFieldDelegate (Keyboard navigation while typing)

    func controlTextDidChange(_ obj: Notification) {
        filterCommands(query: searchField.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)):
            dismissPalette()
            return true
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(delta: 1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(delta: -1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            executeSelectedCommand()
            return true
        default:
            return false
        }
    }

    private func moveSelection(delta: Int) {
        guard !filteredCommands.isEmpty else { return }
        let cur = tableView.selectedRow
        let next = (cur < 0) ? 0 : (cur + delta + filteredCommands.count) % filteredCommands.count
        tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        tableView.scrollRowToVisible(next)
    }

    @objc private func handleEscButton() {
        dismissPalette()
    }

    @objc private func executeSelectedCommand() {
        let row = tableView.selectedRow
        guard row >= 0 && row < filteredCommands.count else { return }
        let cmd = filteredCommands[row]
        dismissPalette()
        cmd.action()
    }

    func dismissPalette() {
        guard !isDismissed else { return }
        isDismissed = true
        removeEventMonitor()
        window?.orderOut(nil)
        onDismiss()
    }

    // MARK: - NSTableViewDataSource & Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        filteredCommands.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cmd = filteredCommands[row]
        let cell = NSView()

        let catBadge = NSTextField(labelWithString: " \(cmd.category) ")
        catBadge.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        catBadge.textColor = ThemeTokens.accentFocus
        catBadge.wantsLayer = true
        catBadge.layer?.cornerRadius = 5
        catBadge.layer?.backgroundColor = ThemeTokens.accentFocus.withAlphaComponent(0.13).cgColor
        catBadge.translatesAutoresizingMaskIntoConstraints = false

        let titleLbl = NSTextField(labelWithString: cmd.title)
        titleLbl.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLbl.textColor = ThemeTokens.textPrimary
        titleLbl.lineBreakMode = .byTruncatingTail
        titleLbl.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLbl.translatesAutoresizingMaskIntoConstraints = false

        let keyLbl = NSTextField(labelWithString: cmd.shortcutHint.isEmpty ? "" : " \(cmd.shortcutHint) ")
        keyLbl.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        keyLbl.textColor = ThemeTokens.textSecondary
        keyLbl.alignment = .center
        keyLbl.setContentHuggingPriority(.required, for: .horizontal)
        keyLbl.setContentCompressionResistancePriority(.required, for: .horizontal)
        if !cmd.shortcutHint.isEmpty {
            keyLbl.wantsLayer = true
            keyLbl.layer?.cornerRadius = 4
            keyLbl.layer?.backgroundColor = ThemeTokens.surfaceSunken.cgColor
            keyLbl.layer?.borderColor = ThemeTokens.controlBorder.cgColor
            keyLbl.layer?.borderWidth = 1
        }
        keyLbl.translatesAutoresizingMaskIntoConstraints = false

        cell.addSubview(catBadge)
        cell.addSubview(titleLbl)
        cell.addSubview(keyLbl)

        NSLayoutConstraint.activate([
            catBadge.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            catBadge.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            titleLbl.leadingAnchor.constraint(equalTo: catBadge.trailingAnchor, constant: 10),
            titleLbl.trailingAnchor.constraint(lessThanOrEqualTo: keyLbl.leadingAnchor, constant: -10),
            titleLbl.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            keyLbl.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -10),
            keyLbl.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
}
