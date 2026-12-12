import AppKit

/// Full native macOS Directory Comparison View matching docs/design/02-dir-diff-light.html & 06-dir-diff-dark.html.
final class DirDiffView: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate {
    private var dirSession: RustDirDiffSession?
    private var treeRoots: [DirTreeNode] = []
    private var selectedRelPaths: Set<String> = []
    private var statusFilter: DirEntryStatusKind? = nil
    private var searchQuery: String = ""
    private var syncMode: DirSyncModeOption = .leftToRightMirror
    private var currentDryRun: DryRunPlanInfo = DryRunPlanInfo(mode: .leftToRightMirror, createCount: 0, overwriteCount: 0, deleteCount: 0, actions: [])

    var onOpenFileDiff: ((DirFileEntry) -> Void)?
    var onRequestShowDryRun: ((DryRunPlanInfo) -> Void)?
    var onRootsChanged: ((String, String) -> Void)?

    // Toolbar
    private let strategyPopup = TechDropdownChip(items: DirCompareStrategyOption.allCases.map { $0.title }, selectedIndex: 0, prefix: "比对: ", symbol: "cpu", variant: .surface, height: 26)
    private let filterMenuButton = TechButton(title: "过滤：.gitignore + .DS_Store ▾", symbol: "line.3.horizontal.decrease.circle", symbolSize: 11, variant: .surface, height: 26)
    private let syncModePopup = TechDropdownChip(items: DirSyncModeOption.allCases.map { $0.title }, selectedIndex: 1, prefix: "同步: ", symbol: "arrow.triangle.2.circlepath", variant: .surface, height: 26)

    // Pathbar
    private let leftRootButton = NSButton(title: "", target: nil, action: nil)
    private let rightRootButton = NSButton(title: "", target: nil, action: nil)

    // Filter bar
    private let filterAllBtn = TechButton(title: "全部 0", variant: .ghostToggle, height: 24)
    private let filterDiffBtn = TechButton(title: "不同 0", variant: .ghostToggle, height: 24)
    private let filterLeftBtn = TechButton(title: "仅左 0", variant: .ghostToggle, height: 24)
    private let filterRightBtn = TechButton(title: "仅右 0", variant: .ghostToggle, height: 24)
    private let filterEqualBtn = TechButton(title: "相同 0", variant: .ghostToggle, height: 24)
    private let searchField = NSSearchField()
    private let selectedSummaryLabel = NSTextField(labelWithString: "已勾选 0 项")

    // Tree outline view
    private let outlineScroll = NSScrollView()
    private let outlineView = NSOutlineView()

    // Dry Run bottom bar
    private let dryRunTitleLabel = NSTextField(labelWithString: "同步预览（Dry Run）")
    private let createBadge = NSTextField(labelWithString: " 创建 0 ")
    private let overwriteBadge = NSTextField(labelWithString: " 覆盖 0 ")
    private let deleteBadge = NSTextField(labelWithString: " 删除 0（入废纸篓） ")
    private let detailBtn = TechButton(title: "查看明细清单", symbol: "list.bullet.rectangle", symbolSize: 11, variant: .surface, height: 26)
    private let executeBtn = TechButton(title: "确认并执行同步", symbol: "play.fill", symbolSize: 10.5, variant: .primaryGlow, height: 26)

    // Status bar
    private let statusLeftLabel = NSTextField(labelWithString: "已选 0 项   双击打开文本比对")
    private let statusRightLabel = NSTextField(labelWithString: "文件名 NFC 归一化 · 不跟随符号链接")

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        return df
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    var currentPlan: DryRunPlanInfo { currentDryRun }

    func bind(session: RustDirDiffSession, preserveSelection: Bool = false) {
        let isSameSession = (self.dirSession === session)
        self.dirSession = session
        if !preserveSelection || !isSameSession {
            // Default select all non-equal items so Dry Run preview is immediately meaningful
            selectedRelPaths = Set(session.entries.filter { $0.status != .equal }.map { $0.relPath })
        }
        syncToolbarFromConfig()
        rebuildViewModel(expandAll: true)
    }

    func focusSearchField() {
        window?.makeFirstResponder(searchField)
    }

    func recomputeNow() {
        guard let sess = dirSession else { return }
        _ = sess.reload()
        // Keep only still-existing selected paths, plus newly discovered diff items
        let validSet = Set(sess.entries.map { $0.relPath })
        selectedRelPaths = selectedRelPaths.intersection(validSet)
        if selectedRelPaths.isEmpty {
            selectedRelPaths = Set(sess.entries.filter { $0.status != .equal }.map { $0.relPath })
        }
        rebuildViewModel(expandAll: true)
    }

    func refreshAppearanceColors() {
        refreshSubtree(self)
        outlineView.reloadData()
        updateFilterButtonStyles()
        updateDryRunBar()
    }

    private func refreshSubtree(_ view: NSView) {
        view.needsDisplay = true
        if let tech = view as? TechStyledView {
            tech.refreshThemeAppearance()
        } else if let t = view as? ThemedBoxView {
            t.updateLayer()
        }
        for sub in view.subviews {
            refreshSubtree(sub)
        }
    }

    private func syncToolbarFromConfig() {
        guard let sess = dirSession else { return }
        if let idx = DirCompareStrategyOption.allCases.firstIndex(of: sess.config.strategy) {
            strategyPopup.selectItem(at: idx)
        }
        if let idx = DirSyncModeOption.allCases.firstIndex(of: syncMode) {
            syncModePopup.selectItem(at: idx)
        }
        let gitStr = sess.config.respectGitignore ? ".gitignore" : "无 gitignore"
        let dsStr = sess.config.excludeGlobs.contains(".DS_Store") ? " + .DS_Store" : ""
        filterMenuButton.updateLabel("过滤：\(gitStr)\(dsStr) ▾", symbol: "line.3.horizontal.decrease.circle", symbolSize: 11)
        leftRootButton.title = (sess.leftRoot as NSString).abbreviatingWithTildeInPath
        rightRootButton.title = (sess.rightRoot as NSString).abbreviatingWithTildeInPath
    }

    private func rebuildViewModel(expandAll: Bool) {
        guard let sess = dirSession else { return }
        treeRoots = sess.buildTree(statusFilter: statusFilter, searchQuery: searchQuery)
        outlineView.reloadData()
        if expandAll {
            outlineView.expandItem(nil, expandChildren: true)
        }

        let s = sess.summary
        let diffTotal = s.different_count + s.ignored_text_equal_count
        filterAllBtn.updateLabel("全部 \(s.total_files)")
        filterDiffBtn.updateLabel("不同 \(diffTotal)")
        filterLeftBtn.updateLabel("仅左 \(s.left_only_count)")
        filterRightBtn.updateLabel("仅右 \(s.right_only_count)")
        filterEqualBtn.updateLabel("相同 \(s.equal_count)")
        updateFilterButtonStyles()
        updateDryRunBar()

        let ignoredNote = (s.ignored_text_equal_count > 0) ? "   含 \(s.ignored_text_equal_count) 个仅忽略规则差异的文件" : ""
        statusLeftLabel.stringValue = "已选 \(selectedRelPaths.count) 项   双击打开文本比对\(ignoredNote)"
        selectedSummaryLabel.stringValue = "已勾选 \(selectedRelPaths.count) 项"
    }

    private func updateFilterButtonStyles() {
        let mapping: [(TechButton, DirEntryStatusKind?)] = [
            (filterAllBtn, nil),
            (filterDiffBtn, .different),
            (filterLeftBtn, .leftOnly),
            (filterRightBtn, .rightOnly),
            (filterEqualBtn, .equal)
        ]
        for (btn, kind) in mapping {
            let active = (statusFilter == kind)
            btn.state = active ? .on : .off
            btn.refreshThemeAppearance()
        }
    }

    private func updateDryRunBar() {
        guard let sess = dirSession else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        styleBadge(createBadge, bg: isDark ? 0x1F3A2A : 0xE6F6EA, fg: isDark ? 0x7FD99B : 0x1E6B35)
        styleBadge(overwriteBadge, bg: isDark ? 0x3D3420 : 0xFFF6DC, fg: isDark ? 0xF5C76A : 0x7A5200)
        styleBadge(deleteBadge, bg: isDark ? 0x3F2327 : 0xFDECEC, fg: isDark ? 0xFF9A9F : 0x9B1C22)

        currentDryRun = sess.buildDryRunPlan(selectedRelPaths: selectedRelPaths, mode: syncMode)
        dryRunTitleLabel.stringValue = "同步预览（Dry Run · \(syncMode.shortLabel)）"
        createBadge.stringValue = " 创建 \(currentDryRun.createCount) "
        overwriteBadge.stringValue = " 覆盖 \(currentDryRun.overwriteCount) "
        deleteBadge.stringValue = " 删除 \(currentDryRun.deleteCount)（入废纸篓） "

        let hasOps = !currentDryRun.actions.isEmpty
        detailBtn.isEnabled = hasOps
        executeBtn.isEnabled = hasOps
        executeBtn.customAccentColor = (currentDryRun.deleteCount > 0) ? ThemeTokens.deletedBar : nil
        executeBtn.refreshThemeAppearance()
        statusLeftLabel.stringValue = "已选 \(selectedRelPaths.count) 项   双击打开文本比对"
        selectedSummaryLabel.stringValue = "已勾选 \(selectedRelPaths.count) 项"
    }

    // MARK: - UI Setup

    private func setupUI() {
        let root = NSStackView()
        root.orientation = .vertical
        root.spacing = 0
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: topAnchor),
            root.bottomAnchor.constraint(equalTo: bottomAnchor),
            root.leadingAnchor.constraint(equalTo: leadingAnchor),
            root.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        let toolbar = makeToolbar()
        let pathbar = makePathbar()
        let filterBar = makeFilterBar()
        setupOutlineView()
        let dryRunBar = makeDryRunBar()
        let statusBar = makeStatusBar()

        for v in [toolbar, pathbar, filterBar, outlineScroll, dryRunBar, statusBar] {
            root.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        }
    }

    private func makeToolbar() -> NSView {
        let bar = ThemedBoxView(color: ThemeTokens.toolbarBackground)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 42).isActive = true

        strategyPopup.onSelectIndex = { [weak self] idx in
            guard let self, let sess = self.dirSession else { return }
            var cfg = sess.config
            cfg.strategy = DirCompareStrategyOption.allCases[max(0, min(DirCompareStrategyOption.allCases.count - 1, idx))]
            _ = sess.reload(config: cfg)
            self.syncToolbarFromConfig()
            self.rebuildViewModel(expandAll: true)
        }

        filterMenuButton.target = self
        filterMenuButton.action = #selector(showFilterMenu(_:))

        syncModePopup.onSelectIndex = { [weak self] idx in
            guard let self else { return }
            self.syncMode = DirSyncModeOption.allCases[max(0, min(DirSyncModeOption.allCases.count - 1, idx))]
            self.updateDryRunBar()
        }

        let recompareBtn = TechButton(title: "重新比对 ⌘R", symbol: "arrow.clockwise", symbolSize: 11, variant: .surface, height: 26, target: self, action: #selector(handleRecompare))

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [strategyPopup, filterMenuButton, syncModePopup, spacer, recompareBtn])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(stack)
        let sep = makeSeparator()
        bar.addSubview(sep)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
            stack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            sep.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            sep.bottomAnchor.constraint(equalTo: bar.bottomAnchor)
        ])
        return bar
    }

    private func makePathbar() -> NSView {
        let bar = ThemedBoxView(color: ThemeTokens.windowBackground)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 34).isActive = true

        let leftTag = NSTextField(labelWithString: "左侧")
        leftTag.font = NSFont.systemFont(ofSize: 11.5)
        leftTag.textColor = ThemeTokens.textSecondary

        leftRootButton.isBordered = false
        leftRootButton.font = ThemeTokens.lineNumberFont
        leftRootButton.alignment = .left
        leftRootButton.lineBreakMode = .byTruncatingMiddle
        leftRootButton.target = self
        leftRootButton.action = #selector(pickLeftDirectory)
        leftRootButton.toolTip = "点击更换左侧目录"

        let swapBtn = TechButton(title: "", symbol: "arrow.left.arrow.right", symbolSize: 11, variant: .surface, height: 22, target: self, action: #selector(swapDirectories))
        swapBtn.iconOnlyWidth = 26
        swapBtn.cornerRadiusValue = 6
        swapBtn.toolTip = "交换左右目录"

        let rightTag = NSTextField(labelWithString: "右侧")
        rightTag.font = NSFont.systemFont(ofSize: 11.5)
        rightTag.textColor = ThemeTokens.textSecondary

        rightRootButton.isBordered = false
        rightRootButton.font = ThemeTokens.lineNumberFont
        rightRootButton.alignment = .left
        rightRootButton.lineBreakMode = .byTruncatingMiddle
        rightRootButton.target = self
        rightRootButton.action = #selector(pickRightDirectory)
        rightRootButton.toolTip = "点击更换右侧目录"

        let leftBox = NSStackView(views: [leftTag, leftRootButton])
        leftBox.orientation = .horizontal
        leftBox.spacing = 6

        let rightBox = NSStackView(views: [rightTag, rightRootButton])
        rightBox.orientation = .horizontal
        rightBox.spacing = 6

        let row = NSStackView(views: [leftBox, swapBtn, rightBox])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(row)
        let sep = makeSeparator()
        bar.addSubview(sep)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
            row.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            leftBox.widthAnchor.constraint(equalTo: rightBox.widthAnchor),
            sep.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            sep.bottomAnchor.constraint(equalTo: bar.bottomAnchor)
        ])
        return bar
    }

    private func makeFilterBar() -> NSView {
        let bar = ThemedBoxView(color: ThemeTokens.windowBackground)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 38).isActive = true

        for (btn, tag) in [(filterAllBtn, 0), (filterDiffBtn, 1), (filterLeftBtn, 2), (filterRightBtn, 3), (filterEqualBtn, 4)] {
            btn.tag = tag
            btn.horizontalPadding = 8
            btn.cornerRadiusValue = 6
            btn.target = self
            btn.action = #selector(selectStatusFilter(_:))
        }
        let filterTrack = TechGroupTrack(views: [filterAllBtn, filterDiffBtn, filterLeftBtn, filterRightBtn, filterEqualBtn], spacing: 2, height: 28)

        let expandBtn = TechButton(title: "展开", symbol: "chevron.down.2", symbolSize: 10, variant: .ghost, height: 24, target: self, action: #selector(expandAllNodes))
        let collapseBtn = TechButton(title: "折叠", symbol: "chevron.up.2", symbolSize: 10, variant: .ghost, height: 24, target: self, action: #selector(collapseAllNodes))
        let treeTrack = TechGroupTrack(views: [expandBtn, collapseBtn], spacing: 2, height: 28)

        searchField.placeholderString = "按路径过滤…"
        searchField.controlSize = .small
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.widthAnchor.constraint(equalToConstant: 180).isActive = true

        selectedSummaryLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        selectedSummaryLabel.textColor = ThemeTokens.textSecondary

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [
            filterTrack,
            spacer,
            searchField, treeTrack, selectedSummaryLabel
        ])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(stack)
        let sep = makeSeparator()
        bar.addSubview(sep)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
            stack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            sep.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            sep.bottomAnchor.constraint(equalTo: bar.bottomAnchor)
        ])
        return bar
    }

    private func setupOutlineView() {
        outlineScroll.translatesAutoresizingMaskIntoConstraints = false
        outlineScroll.hasVerticalScroller = true
        outlineScroll.hasHorizontalScroller = true
        outlineScroll.drawsBackground = true
        outlineScroll.backgroundColor = ThemeTokens.windowBackground

        let selCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("sel"))
        selCol.title = "选"
        selCol.width = 30
        selCol.minWidth = 28
        selCol.maxWidth = 34
        selCol.resizingMask = .userResizingMask

        let statusCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("status"))
        statusCol.title = "状态"
        statusCol.width = 112
        statusCol.minWidth = 96
        statusCol.resizingMask = .userResizingMask

        let nameCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        nameCol.title = "名称"
        nameCol.width = 680
        nameCol.minWidth = 220
        nameCol.resizingMask = [.autoresizingMask, .userResizingMask]

        let lSizeCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("lsize"))
        lSizeCol.title = "左 大小"
        lSizeCol.width = 84
        lSizeCol.headerCell.alignment = .right
        lSizeCol.resizingMask = .userResizingMask

        let lMtimeCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("lmtime"))
        lMtimeCol.title = "左 修改时间"
        lMtimeCol.width = 112
        lMtimeCol.headerCell.alignment = .right
        lMtimeCol.resizingMask = .userResizingMask

        let rSizeCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("rsize"))
        rSizeCol.title = "右 大小"
        rSizeCol.width = 84
        rSizeCol.headerCell.alignment = .right
        rSizeCol.resizingMask = .userResizingMask

        let rMtimeCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("rmtime"))
        rMtimeCol.title = "右 修改时间"
        rMtimeCol.width = 112
        rMtimeCol.headerCell.alignment = .right
        rMtimeCol.resizingMask = .userResizingMask

        for col in [selCol, statusCol, nameCol, lSizeCol, lMtimeCol, rSizeCol, rMtimeCol] {
            outlineView.addTableColumn(col)
        }
        outlineView.outlineTableColumn = nameCol
        outlineView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outlineView.rowHeight = 28
        outlineView.usesAlternatingRowBackgroundColors = false
        outlineView.gridStyleMask = [.solidHorizontalGridLineMask]
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.doubleAction = #selector(handleDoubleClickRow)

        let ctxMenu = NSMenu(title: "条目操作")
        ctxMenu.addItem(withTitle: "打开文本比对", action: #selector(handleContextOpenDiff), keyEquivalent: "")
        ctxMenu.addItem(.separator())
        ctxMenu.addItem(withTitle: "在 Finder 中显示左侧", action: #selector(handleRevealLeft), keyEquivalent: "")
        ctxMenu.addItem(withTitle: "在 Finder 中显示右侧", action: #selector(handleRevealRight), keyEquivalent: "")
        for item in ctxMenu.items { item.target = self }
        outlineView.menu = ctxMenu

        outlineScroll.documentView = outlineView
    }

    private func makeDryRunBar() -> NSView {
        let bar = ThemedBoxView(color: ThemeTokens.toolbarBackground)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 44).isActive = true

        dryRunTitleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        styleBadge(createBadge, bg: 0xE6F6EA, fg: 0x1E6B35)
        styleBadge(overwriteBadge, bg: 0xFFF6DC, fg: 0x7A5200)
        styleBadge(deleteBadge, bg: 0xFDECEC, fg: 0x9B1C22)

        detailBtn.target = self
        detailBtn.action = #selector(openDryRunSheet)

        executeBtn.labelFont = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        executeBtn.horizontalPadding = 11
        executeBtn.target = self
        executeBtn.action = #selector(openDryRunSheet)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [dryRunTitleLabel, createBadge, overwriteBadge, deleteBadge, spacer, detailBtn, executeBtn])
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(stack)
        let sep = makeSeparator()
        bar.addSubview(sep)

        NSLayoutConstraint.activate([
            sep.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            sep.topAnchor.constraint(equalTo: bar.topAnchor),
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
            stack.centerYAnchor.constraint(equalTo: bar.centerYAnchor)
        ])
        return bar
    }

    private func makeStatusBar() -> NSView {
        let bar = ThemedBoxView(color: ThemeTokens.barBackground)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 26).isActive = true

        statusLeftLabel.font = NSFont.systemFont(ofSize: 11.5)
        statusLeftLabel.textColor = ThemeTokens.textSecondary
        statusRightLabel.font = NSFont.systemFont(ofSize: 11.5)
        statusRightLabel.textColor = ThemeTokens.textSecondary

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [statusLeftLabel, spacer, statusRightLabel])
        stack.orientation = .horizontal
        stack.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(stack)
        let sep = makeSeparator()
        bar.addSubview(sep)

        NSLayoutConstraint.activate([
            sep.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            sep.topAnchor.constraint(equalTo: bar.topAnchor),
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
            stack.centerYAnchor.constraint(equalTo: bar.centerYAnchor)
        ])
        return bar
    }

    private func makeSeparator() -> NSView {
        let sep = ThemedBoxView(color: ThemeTokens.separator)
        sep.translatesAutoresizingMaskIntoConstraints = false
        sep.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return sep
    }

    private func styleBadge(_ lbl: NSTextField, bg: UInt32, fg: UInt32) {
        lbl.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        lbl.textColor = ThemeTokens.hex(fg)
        lbl.wantsLayer = true
        lbl.layer?.backgroundColor = ThemeTokens.hex(bg).cgColor
        lbl.layer?.cornerRadius = 5
    }

    // MARK: - NSOutlineViewDataSource & Delegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let node = item as? DirTreeNode {
            return node.children.count
        }
        return treeRoots.count
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? DirTreeNode)?.isDirectory ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let node = item as? DirTreeNode {
            return node.children[index]
        }
        return treeRoots[index]
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? DirTreeNode, let colID = tableColumn?.identifier.rawValue else { return nil }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        switch colID {
        case "sel":
            let cb = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleNodeCheckbox(_:)))
            cb.state = checkboxState(for: node)
            cb.allowsMixedState = node.isDirectory
            cb.identifier = NSUserInterfaceItemIdentifier(node.relPath)
            return cb

        case "status":
            let container = NSView()
            let pill = NSTextField(labelWithString: "")
            pill.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
            pill.wantsLayer = true
            pill.layer?.cornerRadius = 5
            pill.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(pill)
            NSLayoutConstraint.activate([
                pill.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 2),
                pill.centerYAnchor.constraint(equalTo: container.centerYAnchor)
            ])

            if node.isDirectory {
                if node.totalNonEqualCount > 0 {
                    let expanded = outlineView.isItemExpanded(node)
                    pill.stringValue = expanded ? " ≠ \(node.totalNonEqualCount) 项 " : " ≠ 含差异(\(node.totalNonEqualCount)) "
                    pill.textColor = ThemeTokens.hex(isDark ? 0xF5C76A : 0x7A5200)
                    pill.layer?.backgroundColor = ThemeTokens.hex(isDark ? 0x3D3420 : 0xFFF6DC).cgColor
                } else {
                    pill.stringValue = " = 相同 "
                    pill.textColor = ThemeTokens.textSecondary
                    pill.layer?.backgroundColor = ThemeTokens.barBackground.cgColor
                }
            } else if let e = node.fileEntry {
                let caseTag = e.caseMismatch ? " Aa" : ""
                switch e.status {
                case .different:
                    pill.stringValue = " ≠ 不同\(caseTag) "
                    pill.textColor = ThemeTokens.hex(isDark ? 0xF5C76A : 0x7A5200)
                    pill.layer?.backgroundColor = ThemeTokens.hex(isDark ? 0x3D3420 : 0xFFF6DC).cgColor
                case .leftOnly:
                    pill.stringValue = " ◀ 仅左 "
                    pill.textColor = ThemeTokens.hex(isDark ? 0xFF9A9F : 0x9B1C22)
                    pill.layer?.backgroundColor = ThemeTokens.hex(isDark ? 0x3F2327 : 0xFDECEC).cgColor
                case .rightOnly:
                    pill.stringValue = " 仅右 ▶ "
                    pill.textColor = ThemeTokens.hex(isDark ? 0x7FD99B : 0x1E6B35)
                    pill.layer?.backgroundColor = ThemeTokens.hex(isDark ? 0x1F3A2A : 0xE6F6EA).cgColor
                case .textIgnoredEqual:
                    pill.stringValue = " ≈ 仅忽略差异 "
                    pill.textColor = ThemeTokens.accentFocus
                    pill.layer?.backgroundColor = ThemeTokens.hex(isDark ? 0x2A2E5C : 0xEEF0FD).cgColor
                case .equal:
                    pill.stringValue = " = 相同\(caseTag) "
                    pill.textColor = ThemeTokens.textSecondary
                    pill.layer?.backgroundColor = ThemeTokens.barBackground.cgColor
                }
            }
            return container

        case "name":
            let cell = NSTableCellView()
            let iconName = node.isDirectory ? "folder.fill" : (node.fileEntry?.isSymlink == true ? "link" : "doc.text")
            let img = NSImageView(image: NSImage(systemSymbolName: iconName, accessibilityDescription: nil) ?? NSImage())
            img.contentTintColor = node.isDirectory ? ThemeTokens.accentFocus : ThemeTokens.textSecondary
            img.translatesAutoresizingMaskIntoConstraints = false

            let suffix = (node.fileEntry?.isSymlink == true) ? " ↗" : ""
            let lbl = NSTextField(labelWithString: "\(node.name)\(suffix)")
            lbl.font = NSFont.systemFont(ofSize: 12.5, weight: node.isDirectory ? .semibold : .regular)
            lbl.textColor = ThemeTokens.textPrimary
            lbl.lineBreakMode = .byTruncatingTail
            lbl.translatesAutoresizingMaskIntoConstraints = false

            cell.addSubview(img)
            cell.addSubview(lbl)
            NSLayoutConstraint.activate([
                img.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                img.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                img.widthAnchor.constraint(equalToConstant: 15),
                lbl.leadingAnchor.constraint(equalTo: img.trailingAnchor, constant: 6),
                lbl.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                lbl.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            return cell

        case "lsize":
            return makeMetricCell(node.fileEntry.flatMap { $0.hasLeft ? formatSize($0.leftSize, isLink: $0.isSymlink) : "—" } ?? "", bold: false)

        case "lmtime":
            guard let e = node.fileEntry else { return makeMetricCell("", bold: false) }
            let isNewer = e.hasLeft && e.hasRight && e.leftMtimeSecs > e.rightMtimeSecs && e.status == .different
            return makeMetricCell(e.hasLeft ? formatTime(e.leftMtimeSecs) : "—", bold: isNewer)

        case "rsize":
            return makeMetricCell(node.fileEntry.flatMap { $0.hasRight ? formatSize($0.rightSize, isLink: $0.isSymlink) : "—" } ?? "", bold: false)

        case "rmtime":
            guard let e = node.fileEntry else { return makeMetricCell("", bold: false) }
            let isNewer = e.hasLeft && e.hasRight && e.rightMtimeSecs > e.leftMtimeSecs && e.status == .different
            return makeMetricCell(e.hasRight ? formatTime(e.rightMtimeSecs) : "—", bold: isNewer)

        default:
            return nil
        }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        if let item = notification.userInfo?["NSObject"] {
            outlineView.reloadItem(item, reloadChildren: false)
        }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        if let item = notification.userInfo?["NSObject"] {
            outlineView.reloadItem(item, reloadChildren: false)
        }
    }

    private func makeMetricCell(_ text: String, bold: Bool) -> NSView {
        let container = NSView()
        let lbl = NSTextField(labelWithString: text)
        lbl.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: bold ? .semibold : .regular)
        lbl.textColor = bold ? ThemeTokens.textPrimary : ThemeTokens.textSecondary
        lbl.alignment = .right
        lbl.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(lbl)
        NSLayoutConstraint.activate([
            lbl.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 2),
            lbl.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -4),
            lbl.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        return container
    }

    private func checkboxState(for node: DirTreeNode) -> NSControl.StateValue {
        if !node.isDirectory {
            return selectedRelPaths.contains(node.relPath) ? .on : .off
        }
        var paths: [String] = []
        node.collectAllFileRelPaths(into: &paths)
        guard !paths.isEmpty else { return .off }
        let selectedCount = paths.filter { selectedRelPaths.contains($0) }.count
        if selectedCount == 0 { return .off }
        if selectedCount == paths.count { return .on }
        return .mixed
    }

    private func findNode(relPath: String, in nodes: [DirTreeNode]) -> DirTreeNode? {
        for n in nodes {
            if n.relPath == relPath { return n }
            if let found = findNode(relPath: relPath, in: n.children) { return found }
        }
        return nil
    }

    // MARK: - Actions

    @objc private func toggleNodeCheckbox(_ sender: NSButton) {
        guard let rel = sender.identifier?.rawValue, let node = findNode(relPath: rel, in: treeRoots) else { return }
        var paths: [String] = []
        node.collectAllFileRelPaths(into: &paths)
        let shouldSelect = (sender.state == .on)
        for p in paths {
            if shouldSelect { selectedRelPaths.insert(p) } else { selectedRelPaths.remove(p) }
        }
        outlineView.reloadData()
        updateDryRunBar()
    }

    @objc private func handleDoubleClickRow() {
        let row = outlineView.clickedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? DirTreeNode else { return }
        if node.isDirectory {
            if outlineView.isItemExpanded(node) { outlineView.collapseItem(node) } else { outlineView.expandItem(node) }
            return
        }
        if let entry = node.fileEntry {
            onOpenFileDiff?(entry)
        }
    }

    @objc private func handleContextOpenDiff() {
        let row = (outlineView.clickedRow >= 0) ? outlineView.clickedRow : outlineView.selectedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? DirTreeNode, let entry = node.fileEntry else { return }
        onOpenFileDiff?(entry)
    }

    @objc private func handleRevealLeft() {
        let row = (outlineView.clickedRow >= 0) ? outlineView.clickedRow : outlineView.selectedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? DirTreeNode, let p = node.fileEntry?.leftAbsPath else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
    }

    @objc private func handleRevealRight() {
        let row = (outlineView.clickedRow >= 0) ? outlineView.clickedRow : outlineView.selectedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? DirTreeNode, let p = node.fileEntry?.rightAbsPath else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
    }

    @objc private func showFilterMenu(_ sender: NSButton) {
        guard let sess = dirSession else { return }
        let menu = NSMenu(title: "目录过滤规则")

        let gitItem = NSMenuItem(title: "遵循 .gitignore", action: #selector(toggleGitignore), keyEquivalent: "")
        gitItem.state = sess.config.respectGitignore ? .on : .off
        gitItem.target = self
        menu.addItem(gitItem)

        let recItem = NSMenuItem(title: "递归扫描子目录", action: #selector(toggleRecursive), keyEquivalent: "")
        recItem.state = sess.config.recursive ? .on : .off
        recItem.target = self
        menu.addItem(recItem)

        let wsItem = NSMenuItem(title: "文本二次校验时忽略全部空白", action: #selector(toggleTextWs), keyEquivalent: "")
        wsItem.state = sess.config.ignoreWhitespaceForTextCheck ? .on : .off
        wsItem.target = self
        menu.addItem(wsItem)

        menu.addItem(.separator())
        let editGlob = NSMenuItem(title: "编辑排除 Glob 列表…", action: #selector(editExcludeGlobs), keyEquivalent: "")
        editGlob.target = self
        menu.addItem(editGlob)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func toggleGitignore() {
        guard let sess = dirSession else { return }
        var cfg = sess.config
        cfg.respectGitignore.toggle()
        _ = sess.reload(config: cfg)
        syncToolbarFromConfig()
        rebuildViewModel(expandAll: true)
    }

    @objc private func toggleRecursive() {
        guard let sess = dirSession else { return }
        var cfg = sess.config
        cfg.recursive.toggle()
        _ = sess.reload(config: cfg)
        syncToolbarFromConfig()
        rebuildViewModel(expandAll: true)
    }

    @objc private func toggleTextWs() {
        guard let sess = dirSession else { return }
        var cfg = sess.config
        cfg.ignoreWhitespaceForTextCheck.toggle()
        _ = sess.reload(config: cfg)
        syncToolbarFromConfig()
        rebuildViewModel(expandAll: true)
    }

    @objc private func editExcludeGlobs() {
        guard let sess = dirSession else { return }
        let alert = NSAlert()
        alert.messageText = "目录过滤排除规则（Glob）"
        alert.informativeText = "用逗号或换行分隔要排除的目录/文件模式："
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 400, height: 26))
        field.stringValue = sess.config.excludeGlobs.joined(separator: ", ")
        alert.accessoryView = field
        alert.addButton(withTitle: "应用")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            let parts = field.stringValue
                .components(separatedBy: CharacterSet(charactersIn: ",\n"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            var cfg = sess.config
            cfg.excludeGlobs = parts
            _ = sess.reload(config: cfg)
            syncToolbarFromConfig()
            rebuildViewModel(expandAll: true)
        }
    }

    @objc private func selectStatusFilter(_ sender: NSButton) {
        switch sender.tag {
        case 1: statusFilter = .different
        case 2: statusFilter = .leftOnly
        case 3: statusFilter = .rightOnly
        case 4: statusFilter = .equal
        default: statusFilter = nil
        }
        rebuildViewModel(expandAll: true)
    }

    @objc private func expandAllNodes() { outlineView.expandItem(nil, expandChildren: true) }
    @objc private func collapseAllNodes() { outlineView.collapseItem(nil, collapseChildren: true) }
    @objc private func handleRecompare() { recomputeNow() }

    @objc private func pickLeftDirectory() { pickDirectory(isRight: false) }
    @objc private func pickRightDirectory() { pickDirectory(isRight: true) }

    private func pickDirectory(isRight: Bool) {
        guard let sess = dirSession else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = isRight ? "选择右侧比对目录" : "选择左侧比对目录"
        if panel.runModal() == .OK, let url = panel.url {
            if isRight {
                _ = sess.reload(rightRoot: url.path)
            } else {
                _ = sess.reload(leftRoot: url.path)
            }
            onRootsChanged?(sess.leftRoot, sess.rightRoot)
            selectedRelPaths = Set(sess.entries.filter { $0.status != .equal }.map { $0.relPath })
            syncToolbarFromConfig()
            rebuildViewModel(expandAll: true)
        }
    }

    @objc func swapDirectories() {
        guard let sess = dirSession else { return }
        let oldL = sess.leftRoot
        let oldR = sess.rightRoot
        _ = sess.reload(leftRoot: oldR, rightRoot: oldL)
        onRootsChanged?(sess.leftRoot, sess.rightRoot)
        selectedRelPaths = Set(sess.entries.filter { $0.status != .equal }.map { $0.relPath })
        syncToolbarFromConfig()
        rebuildViewModel(expandAll: true)
    }

    @objc private func openDryRunSheet() {
        updateDryRunBar()
        onRequestShowDryRun?(currentDryRun)
    }

    func controlTextDidChange(_ obj: Notification) {
        searchQuery = searchField.stringValue
        rebuildViewModel(expandAll: true)
    }

    // MARK: - Formatting Helpers

    private func formatSize(_ bytes: UInt64, isLink: Bool) -> String {
        if isLink { return "链接" }
        if bytes < 1024 { return "\(bytes) B" }
        return String(format: "%.1f KB", Double(bytes) / 1024.0)
    }

    private func formatTime(_ secs: UInt64) -> String {
        guard secs > 0 else { return "—" }
        return Self.dateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(secs)))
    }
}
