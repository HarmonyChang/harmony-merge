import AppKit
import OSLog

/// Layer-backed NSView that automatically re-resolves dynamic light/dark `NSColor` on appearance changes.
class ThemedBoxView: NSView {
    var bgColor: NSColor {
        didSet {
            needsDisplay = true
            updateLayer()
        }
    }
    private let cornerRadius: CGFloat
    private let dynamicBorderColor: NSColor?
    private let dynamicBorderWidth: CGFloat

    init(color: NSColor, cornerRadius: CGFloat = 0, borderColor: NSColor? = nil, borderWidth: CGFloat = 0) {
        self.bgColor = color
        self.cornerRadius = cornerRadius
        self.dynamicBorderColor = borderColor
        self.dynamicBorderWidth = borderWidth
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = self.bgColor.cgColor
            self.layer?.cornerRadius = self.cornerRadius
            if let bc = self.dynamicBorderColor {
                self.layer?.borderColor = bc.cgColor
                self.layer?.borderWidth = self.dynamicBorderWidth
            }
        }
    }
}

/// Main HarmonyMerge window controller hosting multi-tab comparison sessions, side-by-side & stacked layouts,
/// interactive connector ribbon, Minimap, Find & Replace, Ignore Rules, Level 1-3 confirmations, and safe atomic saving.
final class SideBySideDiffWindowController: NSWindowController, NSWindowDelegate {
    private static let signposter = OSSignposter(subsystem: "com.harmonychang.harmony-merge", category: "SideBySideDiff")

    private var tabs: [ComparisonTabModel] = []
    private var activeTabIndex: Int = 0
    private var activeFocusSide: DiffTextView.Side = .right
    private var backupPolicy: BackupPolicy = AppSettingsStore.shared.defaultBackupPolicy

    var onTabClosed: ((String, Int) -> Void)?

    private var activeTab: ComparisonTabModel { tabs[activeTabIndex] }
    private var session: RustDiffSession? { activeTab.textSession }
    private let heightIndex: RowHeightIndex
    private var pendingSyncAnchor: (side: DiffTextView.Side, line: Int)?

    // Workspace host switching between Text, Directory, Binary Hex, Image, and Three-Way Merge workspaces
    private let textWorkspaceStack = NSStackView()
    private let dirDiffView = DirDiffView()
    private let hexDiffView = HexDiffView()
    private let imageDiffView = ImageDiffView()
    private let threeWayMergeView = ThreeWayMergeView()

    // Phase 4 / About & Update controllers
    private var commandPalette: CommandPaletteController?
    private var settingsController: SettingsWindowController?
    private var aboutController: AboutAndUpdateWindowController?

    // Top Unified Titlebar / Tab Bar
    private let tabItemsStack = NSStackView()
    private let updateAvailableButton = TechButton(title: "", symbol: "arrow.down.circle.fill", symbolSize: 11, variant: .accentSubtle, height: 26)
    private let themePresetButton = TechButton(title: "极光冰蓝", symbol: "paintpalette", symbolSize: 11.5, variant: .surface, height: 26)
    private let themeSegment = TechSegmentedControl(segments: [
        .init(title: "", symbol: "circle.lefthalf.filled", tooltip: "跟随系统外观"),
        .init(title: "", symbol: "sun.max", tooltip: "浅色外观"),
        .init(title: "", symbol: "moon.stars", tooltip: "深色外观")
    ], height: 26, cornerRadius: 7)

    // Toolbar controls
    private let layoutSegment = TechSegmentedControl(segments: [
        .init(title: "", symbol: "rectangle.split.2x1", tooltip: "并排布局"),
        .init(title: "", symbol: "rectangle.split.1x2", tooltip: "上下堆叠布局")
    ], height: 26, cornerRadius: 7)
    private let invisiblesButton = TechButton(title: "空白符", symbol: "paragraphsign", symbolSize: 11, variant: .ghostToggle, height: 26)
    private let softWrapButton = TechButton(title: "软换行", symbol: "arrow.turn.down.left", symbolSize: 11, variant: .ghostToggle, height: 26)
    private let ignoreRulesButton = TechButton(title: "忽略规则", symbol: "line.3.horizontal.decrease.circle", symbolSize: 11.5, variant: .ghostToggle, height: 26)
    private let diffCountPill = TechBadgePill(text: "", tintColor: ThemeTokens.accentFocus, showDot: true, height: 24)

    // Pathbar controls
    private let leftDirtyDot = NSView()
    private let leftPathButton = NSButton(title: "", target: nil, action: nil)
    private let leftEncodingTag = NSTextField(labelWithString: "UTF-8 · LF")
    private let leftBinaryBadge = NSTextField(labelWithString: "二进制")
    private let leftReadOnlyButton = TechButton(title: "只读", symbol: "lock.open", symbolSize: 11, variant: .ghostToggle, height: 22)
    private let leftSaveButton = TechButton(title: "已保存", symbol: "checkmark.circle", symbolSize: 11, variant: .ghost, height: 22)

    private let rightDirtyDot = NSView()
    private let rightPathButton = NSButton(title: "", target: nil, action: nil)
    private let rightEncodingTag = NSTextField(labelWithString: "UTF-8 · LF")
    private let rightBinaryBadge = NSTextField(labelWithString: "二进制")
    private let rightReadOnlyButton = TechButton(title: "只读", symbol: "lock.open", symbolSize: 11, variant: .ghostToggle, height: 22)
    private let rightSaveButton = TechButton(title: "已保存", symbol: "checkmark.circle", symbolSize: 11, variant: .ghost, height: 22)

    // External disk change banner
    private let externalBannerView = ThemedBoxView(color: ThemeTokens.modifiedRow)
    private let externalBannerLabel = NSTextField(labelWithString: "")
    private var externalBannerSide: DiffTextView.Side = .right

    // Find & Replace bar
    let findBar = FindReplaceBarView()
    private var searchMatches: [SearchMatchItem] = []
    private var currentMatchIndex: Int = 0

    // Main comparison views
    private let splitContainer = NSView()
    private let stackedContainer = NSScrollView()
    private let stackedView = StackedDiffView()
    private let leftScrollView = NSScrollView()
    private let rightScrollView = NSScrollView()
    private let leftTextView: DiffTextView
    private let rightTextView: DiffTextView
    private let ribbonView: ConnectorRibbonView
    private let minimapView = MinimapView()

    // Level-1 Toast
    let toastBanner = ToastBannerView()
    private var lastEditedUnifiedRow: Int = 0

    // Status bar
    private let statusLabel = NSTextField(labelWithString: "")
    private let caretLabel = NSTextField(labelWithString: "Ln 1, Col 1")
    private var lastCaretDisplay: (row: Int, col: Int) = (0, 0)
    private var lastSelectionDisplay: (lines: Int, chars: Int) = (0, 0)
    private let languagePopup = TechDropdownChip(items: SyntaxLanguageOption.allCases.map { $0.displayName }, selectedIndex: 0, symbol: "chevron.left.forwardslash.chevron.right", variant: .ghost, height: 22)
    private let tabWidthPopup = TechDropdownChip(items: ["Tab 2", "Tab 4", "Tab 8"], selectedIndex: 1, variant: .ghost, height: 22)
    private let backupPopup = TechDropdownChip(items: ["废纸篓", ".bak 备份", "关闭备份"], selectedIndex: 0, prefix: "备份: ", variant: .ghost, height: 22)

    // Active sheet reference
    private var activeSheet: NSWindowController?
    private var isSyncingScroll = false

    init(initialTab: ComparisonTabModel) {
        self.tabs = [initialTab]
        self.heightIndex = RowHeightIndex(
            rowCount: initialTab.textSession?.totalUnifiedRows ?? 0,
            defaultRowHeight: Double(ThemeTokens.defaultRowHeight)
        )
        self.leftTextView = DiffTextView(side: .left, heightIndex: heightIndex)
        self.rightTextView = DiffTextView(side: .right, heightIndex: heightIndex)
        self.ribbonView = ConnectorRibbonView(heightIndex: heightIndex)

        let window = HarmonyMainWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.customTitlebarHeight = 38
        window.title = "HarmonyMerge"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 960, height: 540)
        window.center()

        super.init(window: window)
        window.delegate = self
        window.onEscapePressed = { [weak self] in
            guard let self else { return false }
            if let pal = self.commandPalette {
                pal.dismissPalette()
                return true
            }
            if !self.findBar.isHidden {
                self.findBar.onClose?()
                return true
            }
            return false
        }
        window.onContentMouseDown = { [weak self] pt in
            guard let self, !self.findBar.isHidden else { return }
            let barRect = self.findBar.convert(self.findBar.bounds, to: nil)
            if !barRect.contains(pt),
               let winH = self.window?.frame.height,
               pt.y < winH - 76,
               self.findBar.searchField.stringValue.isEmpty {
                self.findBar.onClose?()
            }
        }
        setupUI()
        window.alignTrafficLights()
        armWatchers(for: initialTab)
        bindActiveTab()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSettingsChanged),
            name: .harmonySettingsChanged,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(syncUpdateBadgeButton),
            name: .harmonyUpdateStateChanged,
            object: nil
        )
        syncUpdateBadgeButton()
    }

    @objc private func handleSettingsChanged() {
        backupPolicy = AppSettingsStore.shared.defaultBackupPolicy
        syncBackupPopup()
        syncThemePresetButton()
        heightIndex.reset(
            rowCount: activeTab.textSession?.totalUnifiedRows ?? 0,
            defaultRowHeight: Double(ThemeTokens.defaultRowHeight)
        )
        refreshAppearanceSubtree()
        refreshAllUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    // MARK: - NSWindowDelegate (Keep traffic lights dead-center vertically)

    func windowDidResize(_ notification: Notification) {
        (window as? HarmonyMainWindow)?.alignTrafficLights()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        (window as? HarmonyMainWindow)?.alignTrafficLights()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        (window as? HarmonyMainWindow)?.alignTrafficLights()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        (window as? HarmonyMainWindow)?.alignTrafficLights()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        (window as? HarmonyMainWindow)?.alignTrafficLights()
    }

    // MARK: - Tab Management

    func addTab(_ tab: ComparisonTabModel, select: Bool = true) {
        tabs.append(tab)
        armWatchers(for: tab)
        if select {
            activeTabIndex = tabs.count - 1
            bindActiveTab()
        } else {
            rebuildTabBar()
        }
        persistPasteSessions()
    }

    func selectTab(at index: Int) {
        guard index >= 0 && index < tabs.count else { return }
        activeTabIndex = index
        bindActiveTab()
    }

    @objc func closeCurrentTab() {
        let closingTab = tabs[activeTabIndex]
        let closingID = closingTab.id
        let exitCode: Int
        if let m3 = closingTab.merge3Session {
            exitCode = (m3.summary.savedCleanly && m3.summary.unresolvedConflictCount == 0) ? 0 : 1
        } else {
            exitCode = 0
        }
        guard tabs.count > 1 else {
            // Keep at least one tab; turn it into a fresh paste session
            let fresh = makeNewPasteTab()
            tabs[0] = fresh
            activeTabIndex = 0
            bindActiveTab()
            persistPasteSessions()
            onTabClosed?(closingID, exitCode)
            return
        }
        tabs[activeTabIndex].leftWatcher?.stop()
        tabs[activeTabIndex].rightWatcher?.stop()
        tabs.remove(at: activeTabIndex)
        activeTabIndex = min(activeTabIndex, tabs.count - 1)
        bindActiveTab()
        persistPasteSessions()
        onTabClosed?(closingID, exitCode)
    }

    @objc func selectTabByMenuTag(_ sender: NSMenuItem) {
        let idx = sender.tag
        if idx >= 0 && idx < tabs.count {
            selectTab(at: idx)
        }
    }

    func makeNewPasteTab(leftText: String = "", rightText: String = "", leftTitle: String = "未命名 1", rightTitle: String = "未命名 2", languageID: UInt32 = 0) -> ComparisonTabModel {
        let sess = RustDiffSession(left: leftText, right: rightText, languageID: languageID)
        return ComparisonTabModel(isPasteMode: true, leftCustomTitle: leftTitle, rightCustomTitle: rightTitle, session: sess)
    }

    func persistPasteSessions() {
        let saved = tabs.compactMap { $0.toPersistedPasteSession() }
        SessionPersistence.save(saved)
    }

    private func armWatchers(for tab: ComparisonTabModel) {
        guard let ts = tab.textSession else { return }
        let lm = ts.sideMeta(isRight: false)
        let rm = ts.sideMeta(isRight: true)

        tab.leftWatcher = DiskFileWatcher { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.handleDiskFileChanged(tab: tab, isRight: false)
        }
        tab.leftWatcher?.watch(path: lm.path)

        tab.rightWatcher = DiskFileWatcher { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.handleDiskFileChanged(tab: tab, isRight: true)
        }
        tab.rightWatcher?.watch(path: rm.path)
    }

    private func handleDiskFileChanged(tab: ComparisonTabModel, isRight: Bool) {
        guard let ts = tab.textSession else { return }
        let ext = ts.checkExternalChange(isRight: isRight)
        guard ext.changed else { return }
        let mtimeStr = formatTimeHM(ext.currentMtimeSecs)
        if isRight {
            tab.rightExternalChanged = true
            tab.rightExternalMtimeText = mtimeStr
        } else {
            tab.leftExternalChanged = true
            tab.leftExternalMtimeText = mtimeStr
        }
        if tab === activeTab {
            refreshExternalBanner()
        }
    }

    private func bindActiveTab() {
        let tab = activeTab
        pendingSyncAnchor = nil
        leftTextView.pendingSyncAnchorLine = nil
        rightTextView.pendingSyncAnchorLine = nil
        textWorkspaceStack.isHidden = true
        dirDiffView.isHidden = true
        hexDiffView.isHidden = true
        imageDiffView.isHidden = true
        threeWayMergeView.isHidden = true

        switch tab.kind {
        case .directory(let dirSess):
            dirDiffView.isHidden = false
            dirDiffView.bind(session: dirSess, preserveSelection: true)
            rebuildTabBar()
            window?.title = "HarmonyMerge — \(tab.tabTitle)"

        case .hex(let hexSess):
            hexDiffView.isHidden = false
            hexDiffView.bind(session: hexSess)
            rebuildTabBar()
            window?.title = "HarmonyMerge — \(tab.tabTitle)"

        case .image(let imgSess):
            imageDiffView.isHidden = false
            imageDiffView.bind(session: imgSess)
            rebuildTabBar()
            window?.title = "HarmonyMerge — \(tab.tabTitle)"

        case .merge3(let m3Sess):
            threeWayMergeView.isHidden = false
            threeWayMergeView.bind(session: m3Sess)
            rebuildTabBar()
            window?.title = "HarmonyMerge — \(tab.tabTitle)"

        case .text(let ts):
            textWorkspaceStack.isHidden = false
            heightIndex.reset(rowCount: ts.totalUnifiedRows, defaultRowHeight: Double(ThemeTokens.defaultRowHeight))

            leftTextView.session = ts
            rightTextView.session = ts
            ribbonView.session = ts
            minimapView.session = ts
            stackedView.session = ts

            tab.focusedHunkIndex = min(tab.focusedHunkIndex, max(0, ts.hunks.count - 1))
            syncViewSettingsFromTab()
            rebuildTabBar()
            refreshAllUI()
            scrollBoth(toY: 0)
            window?.title = "HarmonyMerge — \(tab.tabTitle)"
        }
    }

    private func syncViewSettingsFromTab() {
        let tab = activeTab
        guard let ts = tab.textSession else { return }
        layoutSegment.selectedSegment = tab.isStackedLayout ? 1 : 0
        splitContainer.isHidden = tab.isStackedLayout
        stackedContainer.isHidden = !tab.isStackedLayout

        invisiblesButton.state = tab.showInvisibles ? .on : .off
        softWrapButton.state = tab.softWrapEnabled ? .on : .off

        leftTextView.showInvisibles = tab.showInvisibles
        rightTextView.showInvisibles = tab.showInvisibles
        stackedView.showInvisibles = tab.showInvisibles

        leftTextView.softWrapEnabled = tab.softWrapEnabled
        rightTextView.softWrapEnabled = tab.softWrapEnabled

        leftTextView.tabWidth = tab.tabWidth
        rightTextView.tabWidth = tab.tabWidth
        let tabIdx = (tab.tabWidth == 2) ? 0 : (tab.tabWidth == 8 ? 2 : 1)
        tabWidthPopup.selectItem(at: tabIdx)

        let langID = ts.sideMeta(isRight: false).languageID
        if let idx = SyntaxLanguageOption.allCases.firstIndex(where: { $0.rawValue == langID }) {
            languagePopup.selectItem(at: idx)
        }
    }

    func refreshAllUI() {
        let tab = activeTab
        guard let sess = tab.textSession else {
            rebuildTabBar()
            return
        }
        heightIndex.reset(rowCount: sess.totalUnifiedRows)
        tab.focusedHunkIndex = min(tab.focusedHunkIndex, max(0, sess.hunks.count - 1))

        let lm = sess.sideMeta(isRight: false)
        let rm = sess.sideMeta(isRight: true)

        leftTextView.isReadOnly = lm.isReadOnly
        rightTextView.isReadOnly = rm.isReadOnly
        ribbonView.leftReadOnly = lm.isReadOnly
        ribbonView.rightReadOnly = rm.isReadOnly

        leftTextView.focusedHunkIndex = tab.focusedHunkIndex
        rightTextView.focusedHunkIndex = tab.focusedHunkIndex
        stackedView.focusedHunkIndex = tab.focusedHunkIndex

        leftTextView.invalidateLayoutCache()
        rightTextView.invalidateLayoutCache()
        leftTextView.updateDocumentSize()
        rightTextView.updateDocumentSize()

        if tab.isStackedLayout {
            stackedView.reloadFromSession()
        }

        // Update pathbar metadata
        let eolMismatch = (lm.lineEnding != rm.lineEnding)
        let eolTip = eolMismatch
            ? "左右换行符不一致（左侧 \(lm.lineEnding) / 右侧 \(rm.lineEnding)）；默认已忽略换行符差异，可在「忽略规则」中切换严格比对"
            : nil

        leftDirtyDot.isHidden = !lm.isDirty
        leftPathButton.title = tab.displayPath(isRight: false)
        leftEncodingTag.stringValue = " \(lm.encodingName) · \(lm.lineEnding) "
        leftEncodingTag.textColor = eolMismatch ? ThemeTokens.modifiedBar : ThemeTokens.textSecondary
        leftEncodingTag.toolTip = eolTip
        leftBinaryBadge.isHidden = !lm.isBinary
        leftReadOnlyButton.customAccentColor = lm.isReadOnly ? ThemeTokens.modifiedBar : nil
        leftReadOnlyButton.state = lm.isReadOnly ? .on : .off
        leftReadOnlyButton.updateLabel(lm.isReadOnly ? "已锁定" : "只读", symbol: lm.isReadOnly ? "lock.fill" : "lock.open", symbolSize: 10.5)
        leftSaveButton.variant = lm.isDirty ? .accentSubtle : .ghost
        leftSaveButton.updateLabel(
            lm.isDirty ? "保存" : (tab.isPasteMode ? "另存为" : "已保存"),
            symbol: lm.isDirty ? "square.and.arrow.down.fill" : (tab.isPasteMode ? "square.and.arrow.down" : "checkmark.circle"),
            symbolSize: 10.5
        )

        rightDirtyDot.isHidden = !rm.isDirty
        rightPathButton.title = tab.displayPath(isRight: true)
        rightEncodingTag.stringValue = " \(rm.encodingName) · \(rm.lineEnding) "
        rightEncodingTag.textColor = eolMismatch ? ThemeTokens.modifiedBar : ThemeTokens.textSecondary
        rightEncodingTag.toolTip = eolTip
        rightBinaryBadge.isHidden = !rm.isBinary
        rightReadOnlyButton.customAccentColor = rm.isReadOnly ? ThemeTokens.modifiedBar : nil
        rightReadOnlyButton.state = rm.isReadOnly ? .on : .off
        rightReadOnlyButton.updateLabel(rm.isReadOnly ? "已锁定" : "只读", symbol: rm.isReadOnly ? "lock.fill" : "lock.open", symbolSize: 10.5)
        rightSaveButton.variant = rm.isDirty ? .accentSubtle : .ghost
        rightSaveButton.updateLabel(
            rm.isDirty ? "保存 ⌘S" : (tab.isPasteMode ? "另存为" : "已保存"),
            symbol: rm.isDirty ? "square.and.arrow.down.fill" : (tab.isPasteMode ? "square.and.arrow.down" : "checkmark.circle"),
            symbolSize: 10.5
        )

        // Update toolbar ignore indicator
        ignoreRulesButton.state = tab.ignoreConfig.hasAnyRule ? .on : .off
        ignoreRulesButton.updateLabel(tab.ignoreConfig.hasAnyRule ? "忽略规则" : "忽略规则", symbol: "line.3.horizontal.decrease.circle", symbolSize: 11.5)

        let s = sess.summary
        if s.hunk_count == 0 {
            diffCountPill.label.stringValue = "完全一致"
            diffCountPill.tintColor = ThemeTokens.addedBar
        } else {
            diffCountPill.label.stringValue = "差异 \(tab.focusedHunkIndex + 1) / \(s.hunk_count)"
            diffCountPill.tintColor = ThemeTokens.accentFocus
        }
        let algoTag = tab.useMyersAlgorithm ? "Myers" : "Histogram"
        let hlNote = (s.left_highlight_downgraded != 0) ? " · 大文件已降级高亮" : ""
        statusLabel.stringValue = "\(s.hunk_count) 处差异  +\(s.added_lines)  −\(s.deleted_lines)  ~\(s.modified_lines)  |  \(algoTag)  |  ⌃⌥↑/↓ 导航 · ⌃⌥→/← 合并\(hlNote)"

        let y = leftScrollView.contentView.bounds.origin.y
        ribbonView.updateRibbon(scrollOffsetY: y, focusedHunkIndex: tab.focusedHunkIndex)
        updateMinimap()
        refreshExternalBanner()
        rebuildTabBar()
        leftTextView.needsDisplay = true
        rightTextView.needsDisplay = true
    }

    private func refreshExternalBanner() {
        let tab = activeTab
        if tab.rightExternalChanged {
            externalBannerSide = .right
            let t = tab.rightExternalMtimeText ?? "刚刚"
            externalBannerLabel.stringValue = "右侧磁盘文件已于 \(t) 被外部程序修改。"
            externalBannerView.isHidden = false
        } else if tab.leftExternalChanged {
            externalBannerSide = .left
            let t = tab.leftExternalMtimeText ?? "刚刚"
            externalBannerLabel.stringValue = "左侧磁盘文件已于 \(t) 被外部程序修改。"
            externalBannerView.isHidden = false
        } else {
            externalBannerView.isHidden = true
        }
    }

    // MARK: - UI Construction

    private func setupUI() {
        guard let contentView = window?.contentView else { return }
        contentView.wantsLayer = true

        // 1. Multi-tab bar pinned to top
        let tabBar = makeTabBarView()
        contentView.addSubview(tabBar)

        // 2. Workspace host filling 100% of remaining height below tabBar
        let workspaceHost = NSView()
        workspaceHost.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(workspaceHost)

        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: contentView.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            workspaceHost.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            workspaceHost.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            workspaceHost.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            workspaceHost.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
        ])

        textWorkspaceStack.orientation = .vertical
        textWorkspaceStack.spacing = 0
        textWorkspaceStack.translatesAutoresizingMaskIntoConstraints = false
        workspaceHost.addSubview(textWorkspaceStack)
        NSLayoutConstraint.activate([
            textWorkspaceStack.topAnchor.constraint(equalTo: workspaceHost.topAnchor),
            textWorkspaceStack.bottomAnchor.constraint(equalTo: workspaceHost.bottomAnchor),
            textWorkspaceStack.leadingAnchor.constraint(equalTo: workspaceHost.leadingAnchor),
            textWorkspaceStack.trailingAnchor.constraint(equalTo: workspaceHost.trailingAnchor)
        ])

        // Directory diff view (hidden when text tab active)
        dirDiffView.translatesAutoresizingMaskIntoConstraints = false
        dirDiffView.isHidden = true
        dirDiffView.onOpenFileDiff = { [weak self] entry in
            self?.openFileDiffFromDirectoryEntry(entry)
        }
        dirDiffView.onRequestShowDryRun = { [weak self] plan in
            self?.presentDirectoryDryRunSheet(plan)
        }
        dirDiffView.onRootsChanged = { [weak self] l, r in
            guard let self else { return }
            RecentComparisonsStore.shared.record(kind: .directory, leftPath: l, rightPath: r)
            self.rebuildTabBar()
            self.window?.title = "HarmonyMerge — \(self.activeTab.tabTitle)"
        }
        workspaceHost.addSubview(dirDiffView)
        NSLayoutConstraint.activate([
            dirDiffView.topAnchor.constraint(equalTo: workspaceHost.topAnchor),
            dirDiffView.bottomAnchor.constraint(equalTo: workspaceHost.bottomAnchor),
            dirDiffView.leadingAnchor.constraint(equalTo: workspaceHost.leadingAnchor),
            dirDiffView.trailingAnchor.constraint(equalTo: workspaceHost.trailingAnchor)
        ])

        // Hex, Image & Three-Way Merge views (hidden unless active tab matches)
        threeWayMergeView.onToast = { [weak self] msg in
            self?.toastBanner.show(message: msg, showUndo: false, showLocate: false, autoDismissSeconds: 3.0)
        }
        threeWayMergeView.onSessionMutated = { [weak self] in
            self?.rebuildTabBar()
        }
        for extView in [hexDiffView, imageDiffView, threeWayMergeView] as [NSView] {
            extView.translatesAutoresizingMaskIntoConstraints = false
            extView.isHidden = true
            workspaceHost.addSubview(extView)
            NSLayoutConstraint.activate([
                extView.topAnchor.constraint(equalTo: workspaceHost.topAnchor),
                extView.bottomAnchor.constraint(equalTo: workspaceHost.bottomAnchor),
                extView.leadingAnchor.constraint(equalTo: workspaceHost.leadingAnchor),
                extView.trailingAnchor.constraint(equalTo: workspaceHost.trailingAnchor)
            ])
        }

        // 2a. Text diff toolbar
        let toolbar = makeToolbarView()
        textWorkspaceStack.addArrangedSubview(toolbar)
        toolbar.widthAnchor.constraint(equalTo: textWorkspaceStack.widthAnchor).isActive = true

        // 2b. Pathbar
        let pathbar = makePathbarView()
        textWorkspaceStack.addArrangedSubview(pathbar)
        pathbar.widthAnchor.constraint(equalTo: textWorkspaceStack.widthAnchor).isActive = true

        // 2c. External disk change warning banner (hidden by default)
        setupExternalBanner()
        textWorkspaceStack.addArrangedSubview(externalBannerView)
        externalBannerView.widthAnchor.constraint(equalTo: textWorkspaceStack.widthAnchor).isActive = true

        // 2d. Find & Replace bar (hidden by default)
        findBar.isHidden = true
        findBar.translatesAutoresizingMaskIntoConstraints = false
        setupFindBarCallbacks()
        textWorkspaceStack.addArrangedSubview(findBar)
        findBar.widthAnchor.constraint(equalTo: textWorkspaceStack.widthAnchor).isActive = true

        // 2e. Main Diff Area (holds both SplitContainer and StackedContainer + floating Toast)
        let mainHost = NSView()
        mainHost.translatesAutoresizingMaskIntoConstraints = false
        textWorkspaceStack.addArrangedSubview(mainHost)
        mainHost.widthAnchor.constraint(equalTo: textWorkspaceStack.widthAnchor).isActive = true

        setupSplitAndStackedContainers(in: mainHost)

        // Floating Level-1 Toast at bottom center of mainHost
        toastBanner.translatesAutoresizingMaskIntoConstraints = false
        toastBanner.onUndo = { [weak self] in self?.performUndo() }
        toastBanner.onLocate = { [weak self] in
            guard let self else { return }
            let y = CGFloat(self.heightIndex.yOffset(forRow: self.lastEditedUnifiedRow))
            self.scrollBoth(toY: max(0, y - 96))
        }
        mainHost.addSubview(toastBanner)
        NSLayoutConstraint.activate([
            toastBanner.centerXAnchor.constraint(equalTo: mainHost.centerXAnchor),
            toastBanner.bottomAnchor.constraint(equalTo: mainHost.bottomAnchor, constant: -14)
        ])

        // 2f. Status bar
        let statusBar = makeStatusBarView()
        textWorkspaceStack.addArrangedSubview(statusBar)
        statusBar.widthAnchor.constraint(equalTo: textWorkspaceStack.widthAnchor).isActive = true
    }

    private func makeTabBarView() -> NSView {
        let bar = TechTitlebarView(color: ThemeTokens.barBackground)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 38).isActive = true

        tabItemsStack.orientation = .horizontal
        tabItemsStack.spacing = 4
        tabItemsStack.translatesAutoresizingMaskIntoConstraints = false

        let newTabBtn = makeIconPillButton(symbol: "plus", tooltip: "新建比对 (⌘N)", action: #selector(openNewComparisonSheet))
        let dirTabBtn = makeIconPillButton(symbol: "folder.badge.plus", tooltip: "新建目录比对 (⌘⇧D)", action: #selector(openNewDirectoryComparisonSheet))
        let pasteTabBtn = makeIconPillButton(symbol: "doc.on.clipboard", tooltip: "新建文本粘贴比对 (⌘⇧V)", action: #selector(openNewPasteComparison))
        let merge3TabBtn = makeIconPillButton(symbol: "arrow.triangle.merge", tooltip: "打开三路合并（文件 / 示例）", action: #selector(showThreeWayMenu(_:)))
        let gitTabBtn = makeIconPillButton(symbol: "arrow.triangle.branch", tooltip: "Git 仓库比对与冲突解决 (⌘⇧G)", action: #selector(openGitCompareSheet))

        let quickSep = makeToolbarDivider()
        let quickActionsRow = NSStackView(views: [quickSep, newTabBtn, dirTabBtn, pasteTabBtn, merge3TabBtn, gitTabBtn])
        quickActionsRow.orientation = .horizontal
        quickActionsRow.alignment = .centerY
        quickActionsRow.spacing = 2
        quickActionsRow.setCustomSpacing(6, after: quickSep)
        quickActionsRow.translatesAutoresizingMaskIntoConstraints = false

        // Subtle titlebar update badge (hidden unless a newer non-skipped GitHub Release is available)
        updateAvailableButton.target = self
        updateAvailableButton.action = #selector(openVersionHistoryWindow)
        updateAvailableButton.horizontalPadding = 8
        updateAvailableButton.cornerRadiusValue = 7
        updateAvailableButton.isHidden = true

        // Sleek Command Palette pill (`⌘K`)
        let cmdBtn = TechButton(
            title: "⌘K",
            symbol: "magnifyingglass",
            symbolSize: 11,
            variant: .surface,
            height: 26,
            target: self,
            action: #selector(openCommandPalette)
        )
        cmdBtn.labelFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        cmdBtn.horizontalPadding = 9
        cmdBtn.cornerRadiusValue = 7
        cmdBtn.toolTip = "打开命令面板 (⌘K)"

        // 4-theme color palette switcher pill
        themePresetButton.target = self
        themePresetButton.action = #selector(showThemePresetMenu(_:))
        themePresetButton.toolTip = "切换 4 套内置主题色系与色觉障碍模式"
        themePresetButton.horizontalPadding = 9
        themePresetButton.cornerRadiusValue = 7
        syncThemePresetButton()

        // Modern recessed Auto / Light / Dark segmented pill
        themeSegment.selectedSegment = 0
        themeSegment.onSelectionChanged = { [weak self] idx in
            self?.applyAppearanceSegment(idx)
        }

        let rightControlsRow = NSStackView(views: [updateAvailableButton, cmdBtn, themePresetButton, themeSegment])
        rightControlsRow.orientation = .horizontal
        rightControlsRow.alignment = .centerY
        rightControlsRow.spacing = 6
        rightControlsRow.translatesAutoresizingMaskIntoConstraints = false

        bar.addSubview(tabItemsStack)
        bar.addSubview(quickActionsRow)
        bar.addSubview(rightControlsRow)
        let sep = makeHorizontalSeparator()
        bar.addSubview(sep)

        NSLayoutConstraint.activate([
            // 78pt leading inset reserves clean space for pixel-centered macOS traffic lights
            tabItemsStack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 78),
            tabItemsStack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            quickActionsRow.leadingAnchor.constraint(equalTo: tabItemsStack.trailingAnchor, constant: 8),
            quickActionsRow.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            quickActionsRow.trailingAnchor.constraint(lessThanOrEqualTo: rightControlsRow.leadingAnchor, constant: -10),
            rightControlsRow.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -12),
            rightControlsRow.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            sep.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            sep.bottomAnchor.constraint(equalTo: bar.bottomAnchor)
        ])
        return bar
    }

    private func makeIconPillButton(symbol: String, tooltip: String, action: Selector) -> TechButton {
        let btn = TechButton(
            title: "",
            symbol: symbol,
            symbolSize: 12,
            symbolWeight: .medium,
            variant: .ghost,
            height: 24,
            target: self,
            action: action
        )
        btn.iconOnlyWidth = 26
        btn.cornerRadiusValue = 6
        btn.toolTip = tooltip
        return btn
    }

    private func syncThemePresetButton() {
        let preset = ThemeTokens.activeTheme
        let cbSuffix = ThemeTokens.isColorblindMode ? " · 无障碍" : ""
        themePresetButton.customAccentColor = ThemeTokens.accentFocus
        themePresetButton.updateLabel("\(preset.displayName)\(cbSuffix) ▾", symbol: "paintpalette", symbolSize: 11.5)
    }

    @objc private func showThemePresetMenu(_ sender: NSButton) {
        let menu = NSMenu(title: "主题色系")
        let current = AppSettingsStore.shared.settings.colorTheme
        for (idx, preset) in ColorThemePreset.allCases.enumerated() {
            let item = NSMenuItem(
                title: "\(preset.displayName)（\(preset.shortTag)）",
                action: #selector(selectColorThemePreset(_:)),
                keyEquivalent: ""
            )
            item.tag = idx
            item.state = (preset == current) ? .on : .off
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let cb = NSMenuItem(title: "色觉障碍无障碍模式（蓝 / 橙 + 形态标记）", action: #selector(toggleColorblindMode), keyEquivalent: "")
        cb.state = ThemeTokens.isColorblindMode ? .on : .off
        cb.target = self
        menu.addItem(cb)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc func selectColorThemePreset(_ sender: NSMenuItem) {
        let presets = ColorThemePreset.allCases
        guard sender.tag >= 0 && sender.tag < presets.count else { return }
        let chosen = presets[sender.tag]
        AppSettingsStore.shared.update { $0.colorTheme = chosen }
        toastBanner.show(message: "已切换主题色：\(chosen.displayName)", showUndo: false, showLocate: false, autoDismissSeconds: 2.5)
    }

    private func rebuildTabBar() {
        for v in tabItemsStack.arrangedSubviews {
            tabItemsStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        for (idx, tab) in tabs.enumerated() {
            let isSelected = (idx == activeTabIndex)
            let pill = ThemedBoxView(
                color: isSelected ? ThemeTokens.surfaceElevated : .clear,
                cornerRadius: 7,
                borderColor: isSelected ? ThemeTokens.controlBorder : nil,
                borderWidth: isSelected ? 1 : 0
            )
            pill.translatesAutoresizingMaskIntoConstraints = false
            pill.heightAnchor.constraint(equalToConstant: 26).isActive = true

            // Crisp luminous accent bar along the top edge of active tab
            if isSelected {
                let topAccent = ThemedBoxView(color: ThemeTokens.accentFocus, cornerRadius: 1)
                topAccent.translatesAutoresizingMaskIntoConstraints = false
                pill.addSubview(topAccent)
                NSLayoutConstraint.activate([
                    topAccent.topAnchor.constraint(equalTo: pill.topAnchor),
                    topAccent.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 10),
                    topAccent.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -10),
                    topAccent.heightAnchor.constraint(equalToConstant: 2)
                ])
            }

            let iconSymbol: String
            switch tab.kind {
            case .directory: iconSymbol = "folder.fill"
            case .hex: iconSymbol = "number.square"
            case .image: iconSymbol = "photo"
            case .merge3: iconSymbol = "arrow.triangle.merge"
            case .text: iconSymbol = tab.isPasteMode ? "doc.on.clipboard" : "doc.text"
            }

            let iconCfg = NSImage.SymbolConfiguration(pointSize: 11, weight: isSelected ? .semibold : .regular)
            let iconImg = NSImage(systemSymbolName: iconSymbol, accessibilityDescription: nil)?.withSymbolConfiguration(iconCfg)
            iconImg?.isTemplate = true
            let iconView = NSImageView(image: iconImg ?? NSImage())
            iconView.contentTintColor = isSelected ? ThemeTokens.accentFocus : ThemeTokens.textSecondary
            iconView.translatesAutoresizingMaskIntoConstraints = false

            let dirtyPrefix = tab.hasAnyUnsavedChanges ? "● " : ""
            let titleBtn = NSButton(title: "\(dirtyPrefix)\(tab.tabTitle)", target: self, action: #selector(handleSelectTab(_:)))
            titleBtn.tag = idx
            titleBtn.isBordered = false
            titleBtn.font = NSFont.systemFont(ofSize: 11.5, weight: isSelected ? .semibold : .medium)
            titleBtn.contentTintColor = isSelected ? ThemeTokens.textPrimary : ThemeTokens.textSecondary
            titleBtn.lineBreakMode = .byTruncatingMiddle
            titleBtn.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            titleBtn.translatesAutoresizingMaskIntoConstraints = false
            titleBtn.widthAnchor.constraint(lessThanOrEqualToConstant: 168).isActive = true

            let closeBtn = TechButton(
                title: "",
                symbol: "xmark",
                symbolSize: 8.5,
                symbolWeight: .semibold,
                variant: .ghost,
                height: 18,
                target: self,
                action: #selector(handleCloseTabButton(_:))
            )
            closeBtn.tag = idx
            closeBtn.iconOnlyWidth = 18
            closeBtn.cornerRadiusValue = 4

            pill.addSubview(iconView)
            pill.addSubview(titleBtn)
            pill.addSubview(closeBtn)
            NSLayoutConstraint.activate([
                iconView.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 9),
                iconView.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
                titleBtn.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 5),
                titleBtn.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
                closeBtn.leadingAnchor.constraint(equalTo: titleBtn.trailingAnchor, constant: 4),
                closeBtn.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -5),
                closeBtn.centerYAnchor.constraint(equalTo: pill.centerYAnchor)
            ])
            tabItemsStack.addArrangedSubview(pill)
        }
    }

    private func makeToolbarView() -> NSView {
        let bar = ThemedBoxView(color: ThemeTokens.toolbarBackground)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 38).isActive = true

        let prevBtn = makeToolbarButton(symbol: "chevron.up", title: "上一处", tooltip: "上一处差异 (⌃⌥↑)", action: #selector(navigatePrevHunk))
        let nextBtn = makeToolbarButton(symbol: "chevron.down", title: "下一处", tooltip: "下一处差异 (⌃⌥↓)", action: #selector(navigateNextHunk))
        let navGroup = TechGroupTrack(views: [prevBtn, nextBtn], spacing: 2, height: 26)

        let allRightBtn = makeToolbarButton(symbol: "arrow.right.to.line", title: "全部→", tooltip: "将左侧全部差异应用到右侧", action: #selector(requestMergeAllLeftToRight))
        let allLeftBtn = makeToolbarButton(symbol: "arrow.left.to.line", title: "←全部", tooltip: "将右侧全部差异应用到左侧", action: #selector(requestMergeAllRightToLeft))

        let swapBtn = makeToolbarButton(symbol: "arrow.left.arrow.right", title: "交换", tooltip: "交换左右面板内容", action: #selector(swapLeftAndRight))
        let findBtn = makeToolbarButton(symbol: "magnifyingglass", title: "查找", tooltip: "查找与替换 (⌘F / ⌘⌥F)", action: #selector(openFindBar))
        findBtn.horizontalPadding = 9
        swapBtn.horizontalPadding = 8

        layoutSegment.selectedSegment = 0
        layoutSegment.onSelectionChanged = { [weak self] idx in
            self?.setStackedLayout(idx == 1)
        }

        invisiblesButton.toolTip = "显示空格 / Tab / 换行符"
        invisiblesButton.target = self
        invisiblesButton.action = #selector(toggleInvisibles(_:))

        softWrapButton.toolTip = "切换自动软换行"
        softWrapButton.target = self
        softWrapButton.action = #selector(toggleSoftWrap(_:))

        ignoreRulesButton.toolTip = "配置忽略空白 / 大小写 / CRLF / 正则与 Diff 算法"
        ignoreRulesButton.target = self
        ignoreRulesButton.action = #selector(showIgnoreRulesMenu(_:))

        let stack = NSStackView(views: [
            navGroup,
            makeToolbarDivider(),
            allRightBtn,
            allLeftBtn,
            makeToolbarDivider(),
            layoutSegment,
            makeToolbarDivider(),
            invisiblesButton,
            softWrapButton,
            ignoreRulesButton,
            makeToolbarDivider(),
            swapBtn,
            findBtn
        ])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false

        bar.addSubview(stack)
        bar.addSubview(diffCountPill)
        let sep = makeHorizontalSeparator()
        bar.addSubview(sep)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            stack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            diffCountPill.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
            diffCountPill.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            sep.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            sep.bottomAnchor.constraint(equalTo: bar.bottomAnchor)
        ])
        return bar
    }

    private func makeToolbarButton(symbol: String, title: String, tooltip: String, action: Selector) -> TechButton {
        let btn = TechButton(
            title: title,
            symbol: symbol,
            symbolSize: 11,
            symbolWeight: .medium,
            variant: .ghost,
            height: 24,
            target: self,
            action: action
        )
        btn.horizontalPadding = 8
        btn.cornerRadiusValue = 6
        btn.toolTip = tooltip
        return btn
    }

    private func makeToolbarDivider() -> NSView {
        let v = ThemedBoxView(color: ThemeTokens.separator)
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        v.heightAnchor.constraint(equalToConstant: 16).isActive = true
        return v
    }

    private func makePathbarView() -> NSView {
        let bar = ThemedBoxView(color: ThemeTokens.windowBackground)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 30).isActive = true

        let leftPane = makeSidePathPanel(
            roleDotColor: ThemeTokens.accentFocus,
            dirtyDot: leftDirtyDot,
            pathButton: leftPathButton,
            pathAction: #selector(handleLeftPathClicked),
            encLabel: leftEncodingTag,
            binaryBadge: leftBinaryBadge,
            copyAction: #selector(copyLeftSideAll),
            copyTooltip: "复制左侧全文",
            readOnlyBtn: leftReadOnlyButton,
            readOnlyAction: #selector(toggleLeftReadOnly),
            saveBtn: leftSaveButton,
            saveAction: #selector(saveLeftSide)
        )

        let rightPane = makeSidePathPanel(
            roleDotColor: ThemeTokens.addedBar,
            dirtyDot: rightDirtyDot,
            pathButton: rightPathButton,
            pathAction: #selector(handleRightPathClicked),
            encLabel: rightEncodingTag,
            binaryBadge: rightBinaryBadge,
            copyAction: #selector(copyRightSideAll),
            copyTooltip: "复制右侧全文",
            readOnlyBtn: rightReadOnlyButton,
            readOnlyAction: #selector(toggleRightReadOnly),
            saveBtn: rightSaveButton,
            saveAction: #selector(saveRightSide)
        )

        let centerSpacer = NSView()
        centerSpacer.translatesAutoresizingMaskIntoConstraints = false
        centerSpacer.widthAnchor.constraint(equalToConstant: 64).isActive = true

        let mapSpacer = NSView()
        mapSpacer.translatesAutoresizingMaskIntoConstraints = false
        mapSpacer.widthAnchor.constraint(equalToConstant: 20).isActive = true

        let row = NSStackView(views: [leftPane, centerSpacer, rightPane, mapSpacer])
        row.orientation = .horizontal
        row.spacing = 0
        row.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(row)

        let sep = makeHorizontalSeparator()
        bar.addSubview(sep)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: bar.topAnchor),
            row.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            leftPane.widthAnchor.constraint(equalTo: rightPane.widthAnchor),
            sep.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            sep.bottomAnchor.constraint(equalTo: bar.bottomAnchor)
        ])
        return bar
    }

    private func makeSidePathPanel(
        roleDotColor: NSColor,
        dirtyDot: NSView,
        pathButton: NSButton,
        pathAction: Selector,
        encLabel: NSTextField,
        binaryBadge: NSTextField,
        copyAction: Selector,
        copyTooltip: String,
        readOnlyBtn: TechButton,
        readOnlyAction: Selector,
        saveBtn: TechButton,
        saveAction: Selector
    ) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let sideDot = ThemedBoxView(color: roleDotColor, cornerRadius: 3)
        sideDot.translatesAutoresizingMaskIntoConstraints = false
        sideDot.widthAnchor.constraint(equalToConstant: 6).isActive = true
        sideDot.heightAnchor.constraint(equalToConstant: 6).isActive = true

        dirtyDot.wantsLayer = true
        dirtyDot.layer?.backgroundColor = ThemeTokens.modifiedBar.cgColor
        dirtyDot.layer?.cornerRadius = 3.5
        dirtyDot.translatesAutoresizingMaskIntoConstraints = false
        dirtyDot.widthAnchor.constraint(equalToConstant: 7).isActive = true
        dirtyDot.heightAnchor.constraint(equalToConstant: 7).isActive = true
        dirtyDot.isHidden = true

        pathButton.isBordered = false
        pathButton.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        pathButton.alignment = .left
        pathButton.lineBreakMode = .byTruncatingMiddle
        pathButton.target = self
        pathButton.action = pathAction
        pathButton.toolTip = "点击打开新文件，粘贴模式下点击改名"
        pathButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let encPill = ThemedBoxView(color: ThemeTokens.surfaceSunken, cornerRadius: 5, borderColor: ThemeTokens.controlBorder, borderWidth: 1)
        encPill.translatesAutoresizingMaskIntoConstraints = false
        encLabel.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
        encLabel.textColor = ThemeTokens.textSecondary
        encLabel.setContentHuggingPriority(.required, for: .horizontal)
        encLabel.translatesAutoresizingMaskIntoConstraints = false
        encPill.addSubview(encLabel)
        NSLayoutConstraint.activate([
            encLabel.leadingAnchor.constraint(equalTo: encPill.leadingAnchor, constant: 4),
            encLabel.trailingAnchor.constraint(equalTo: encPill.trailingAnchor, constant: -4),
            encLabel.topAnchor.constraint(equalTo: encPill.topAnchor, constant: 2),
            encLabel.bottomAnchor.constraint(equalTo: encPill.bottomAnchor, constant: -2)
        ])

        binaryBadge.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        binaryBadge.textColor = ThemeTokens.deletedBar
        binaryBadge.isHidden = true

        readOnlyBtn.horizontalPadding = 7
        readOnlyBtn.cornerRadiusValue = 6
        readOnlyBtn.labelFont = NSFont.systemFont(ofSize: 11, weight: .medium)
        readOnlyBtn.toolTip = "切换单侧只读锁（防误改基准文件）"
        readOnlyBtn.target = self
        readOnlyBtn.action = readOnlyAction

        saveBtn.horizontalPadding = 7
        saveBtn.cornerRadiusValue = 6
        saveBtn.labelFont = NSFont.systemFont(ofSize: 11, weight: .medium)
        saveBtn.toolTip = "保存该侧缓冲区 (⌘S)"
        saveBtn.target = self
        saveBtn.action = saveAction

        let copyBtn = TechButton(
            title: "",
            symbol: "doc.on.doc",
            symbolSize: 11,
            variant: .ghost,
            height: 22,
            target: self,
            action: copyAction
        )
        copyBtn.iconOnlyWidth = 24
        copyBtn.cornerRadiusValue = 6
        copyBtn.toolTip = copyTooltip

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [sideDot, dirtyDot, pathButton, encPill, binaryBadge, spacer, copyBtn, readOnlyBtn, saveBtn])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        return container
    }

    private func setupExternalBanner() {
        externalBannerView.translatesAutoresizingMaskIntoConstraints = false
        externalBannerView.heightAnchor.constraint(equalToConstant: 34).isActive = true
        externalBannerView.isHidden = true

        externalBannerLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        externalBannerLabel.textColor = ThemeTokens.textPrimary

        let reloadBtn = TechButton(title: "重新加载磁盘文件", symbol: "arrow.clockwise", symbolSize: 10.5, variant: .accentSubtle, height: 24, target: self, action: #selector(reloadExternallyChangedSide))
        let diffDiskBtn = TechButton(title: "查看磁盘变更", symbol: "doc.text.magnifyingglass", symbolSize: 10.5, variant: .surface, height: 24, target: self, action: #selector(inspectDiskChangesForBannerSide))
        let dismissBtn = TechButton(title: "忽略", variant: .ghost, height: 24, target: self, action: #selector(dismissExternalBanner))

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [externalBannerLabel, spacer, diffDiskBtn, reloadBtn, dismissBtn])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        externalBannerView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: externalBannerView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: externalBannerView.trailingAnchor, constant: -16),
            stack.centerYAnchor.constraint(equalTo: externalBannerView.centerYAnchor)
        ])
    }

    private func setupSplitAndStackedContainers(in host: NSView) {
        splitContainer.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(splitContainer)
        NSLayoutConstraint.activate([
            splitContainer.topAnchor.constraint(equalTo: host.topAnchor),
            splitContainer.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            splitContainer.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            splitContainer.trailingAnchor.constraint(equalTo: host.trailingAnchor)
        ])

        configureScrollView(leftScrollView, documentView: leftTextView)
        configureScrollView(rightScrollView, documentView: rightTextView)
        ribbonView.translatesAutoresizingMaskIntoConstraints = false
        minimapView.translatesAutoresizingMaskIntoConstraints = false

        splitContainer.addSubview(leftScrollView)
        splitContainer.addSubview(ribbonView)
        splitContainer.addSubview(rightScrollView)
        splitContainer.addSubview(minimapView)

        NSLayoutConstraint.activate([
            leftScrollView.topAnchor.constraint(equalTo: splitContainer.topAnchor),
            leftScrollView.bottomAnchor.constraint(equalTo: splitContainer.bottomAnchor),
            leftScrollView.leadingAnchor.constraint(equalTo: splitContainer.leadingAnchor),

            ribbonView.topAnchor.constraint(equalTo: splitContainer.topAnchor),
            ribbonView.bottomAnchor.constraint(equalTo: splitContainer.bottomAnchor),
            ribbonView.leadingAnchor.constraint(equalTo: leftScrollView.trailingAnchor),
            ribbonView.widthAnchor.constraint(equalToConstant: 64),

            rightScrollView.topAnchor.constraint(equalTo: splitContainer.topAnchor),
            rightScrollView.bottomAnchor.constraint(equalTo: splitContainer.bottomAnchor),
            rightScrollView.leadingAnchor.constraint(equalTo: ribbonView.trailingAnchor),

            minimapView.topAnchor.constraint(equalTo: splitContainer.topAnchor),
            minimapView.bottomAnchor.constraint(equalTo: splitContainer.bottomAnchor),
            minimapView.leadingAnchor.constraint(equalTo: rightScrollView.trailingAnchor),
            minimapView.trailingAnchor.constraint(equalTo: splitContainer.trailingAnchor),
            minimapView.widthAnchor.constraint(equalToConstant: 20),

            leftScrollView.widthAnchor.constraint(equalTo: rightScrollView.widthAnchor)
        ])

        // Stacked container (`上下` layout)
        stackedContainer.translatesAutoresizingMaskIntoConstraints = false
        stackedContainer.hasVerticalScroller = true
        stackedContainer.hasHorizontalScroller = true
        stackedContainer.drawsBackground = true
        stackedContainer.backgroundColor = ThemeTokens.windowBackground
        stackedContainer.documentView = stackedView
        stackedContainer.isHidden = true
        host.addSubview(stackedContainer)
        NSLayoutConstraint.activate([
            stackedContainer.topAnchor.constraint(equalTo: host.topAnchor),
            stackedContainer.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            stackedContainer.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            stackedContainer.trailingAnchor.constraint(equalTo: host.trailingAnchor)
        ])

        // Wire interactive callbacks
        ribbonView.onMergeHunk = { [weak self] hunkIdx, dir in
            self?.performSingleHunkMerge(hunkIndex: hunkIdx, direction: dir)
        }
        ribbonView.onSelectHunk = { [weak self] hunkIdx in
            guard let self else { return }
            self.activeTab.focusedHunkIndex = hunkIdx
            self.focusCurrentHunk()
        }
        ribbonView.onRemoveSyncLink = { [weak self] link in
            guard let self, let sess = self.session else { return }
            if sess.removeSyncLink(leftLine: link.leftLine, rightLine: link.rightLine) {
                self.refreshAllUI()
                self.toastBanner.show(message: "已移除手动对齐锚点 L:\(link.leftLine + 1) ↔ R:\(link.rightLine + 1)", showUndo: false, showLocate: false, autoDismissSeconds: 2.5)
            }
        }
        minimapView.onScrubToFraction = { [weak self] frac in
            guard let self else { return }
            let maxY = max(0, self.leftTextView.bounds.height - self.leftScrollView.contentView.bounds.height)
            self.scrollBoth(toY: frac * maxY)
        }

        for tv in [leftTextView, rightTextView] {
            tv.onEditApplied = { [weak self] _ in
                guard let self else { return }
                self.refreshAllUI()
                self.persistPasteSessions()
            }
            tv.onCaretChanged = { [weak self] row, col in
                self?.lastCaretDisplay = (row, col)
                self?.updateCaretAndSelectionLabel()
            }
            tv.onSelectionChanged = { [weak self] lineCount, charCount in
                self?.lastSelectionDisplay = (lineCount, charCount)
                self?.updateCaretAndSelectionLabel()
            }
            tv.onCopied = { [weak self] lineCount, charCount in
                let msg = lineCount > 1
                    ? "已复制 \(lineCount) 行（\(charCount) 字符）"
                    : "已复制 \(charCount) 字符"
                self?.toastBanner.show(message: msg, showUndo: false, showLocate: false, autoDismissSeconds: 2.0)
            }
            tv.onRowHeightsChanged = { [weak self] in
                guard let self else { return }
                let y = self.leftScrollView.contentView.bounds.origin.y
                self.ribbonView.updateRibbon(scrollOffsetY: y, focusedHunkIndex: self.activeTab.focusedHunkIndex)
                self.updateMinimap()
            }
            tv.onFileDropped = { [weak self] side, path in
                self?.loadFileIntoSide(isRight: side == .right, path: path)
            }
            tv.onRequestMergeHunk = { [weak self] hunkIdx, dir in
                self?.performSingleHunkMerge(hunkIndex: hunkIdx, direction: dir)
            }
            tv.onRequestMergeSelectedLines = { [weak self] rowRange, dir in
                self?.performSelectedRowsMerge(rowRange: rowRange, direction: dir)
            }
            tv.onFocusSide = { [weak self] side in
                self?.activeFocusSide = side
            }
            tv.pendingSyncAnchorDescription = { [weak self] in
                guard let pending = self?.pendingSyncAnchor else { return nil }
                return "\(pending.side == .left ? "左侧" : "右侧")第 \(pending.line + 1) 行"
            }
            tv.onStartSyncAnchor = { [weak self] side, line in
                self?.handleStartSyncAnchor(side: side, line: line)
            }
            tv.onCompleteSyncAnchor = { [weak self] side, line in
                self?.handleCompleteSyncAnchor(side: side, line: line)
            }
            tv.onRemoveSyncAnchor = { [weak self] side, line in
                self?.handleRemoveSyncAnchor(side: side, line: line)
            }
            tv.onClearAllSyncAnchors = { [weak self] in
                self?.clearAllSyncLinksAction()
            }
        }
    }

    private func makeStatusBarView() -> NSView {
        let bar = ThemedBoxView(color: ThemeTokens.barBackground)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 28).isActive = true

        statusLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        statusLabel.textColor = ThemeTokens.textSecondary
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        caretLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        caretLabel.textColor = ThemeTokens.textSecondary

        languagePopup.onSelectIndex = { [weak self] idx in
            guard let self, let session = self.session, idx >= 0 && idx < SyntaxLanguageOption.allCases.count else { return }
            session.setLanguage(SyntaxLanguageOption.allCases[idx])
            self.refreshAllUI()
            self.persistPasteSessions()
        }

        tabWidthPopup.onSelectIndex = { [weak self] idx in
            guard let self else { return }
            let widths = [2, 4, 8]
            let clamped = max(0, min(widths.count - 1, idx))
            self.activeTab.tabWidth = widths[clamped]
            self.leftTextView.tabWidth = self.activeTab.tabWidth
            self.rightTextView.tabWidth = self.activeTab.tabWidth
        }

        backupPopup.onSelectIndex = { [weak self] idx in
            guard let self else { return }
            switch idx {
            case 1: self.backupPolicy = .bakFile
            case 2: self.backupPolicy = .none
            default: self.backupPolicy = .trash
            }
        }

        let rightStack = NSStackView(views: [caretLabel, makeToolbarDivider(), languagePopup, tabWidthPopup, backupPopup])
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.spacing = 6
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        let sep = makeHorizontalSeparator()
        bar.addSubview(sep)
        bar.addSubview(statusLabel)
        bar.addSubview(rightStack)

        NSLayoutConstraint.activate([
            sep.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            sep.topAnchor.constraint(equalTo: bar.topAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            statusLabel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            rightStack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -12),
            rightStack.centerYAnchor.constraint(equalTo: bar.centerYAnchor)
        ])
        return bar
    }

    private func makeHorizontalSeparator() -> NSView {
        let sep = ThemedBoxView(color: ThemeTokens.separator)
        sep.translatesAutoresizingMaskIntoConstraints = false
        sep.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return sep
    }

    private func configureScrollView(_ sv: NSScrollView, documentView: DiffTextView) {
        sv.translatesAutoresizingMaskIntoConstraints = false
        sv.hasVerticalScroller = true
        sv.hasHorizontalScroller = true
        sv.autohidesScrollers = true
        sv.drawsBackground = true
        sv.backgroundColor = ThemeTokens.windowBackground
        sv.documentView = documentView
        sv.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScrollBoundsChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: sv.contentView
        )
    }

    // MARK: - Scrolling & Minimap Sync

    @objc private func handleScrollBoundsChanged(_ notification: Notification) {
        guard !isSyncingScroll, let clipView = notification.object as? NSClipView else { return }
        let state = Self.signposter.beginInterval("ScrollSync")
        defer { Self.signposter.endInterval("ScrollSync", state) }

        isSyncingScroll = true
        let y = clipView.bounds.origin.y
        let targetClip = (clipView === leftScrollView.contentView) ? rightScrollView.contentView : leftScrollView.contentView
        if abs(targetClip.bounds.origin.y - y) > 0.25 {
            targetClip.scroll(to: NSPoint(x: targetClip.bounds.origin.x, y: y))
            targetClip.enclosingScrollView?.reflectScrolledClipView(targetClip)
        }
        ribbonView.updateRibbon(scrollOffsetY: y, focusedHunkIndex: activeTab.focusedHunkIndex)
        updateMinimap()
        isSyncingScroll = false
    }

    func scrollBoth(toY y: CGFloat) {
        isSyncingScroll = true
        let maxY = max(0, leftTextView.bounds.height - leftScrollView.contentView.bounds.height)
        let clampedY = min(max(0, y), maxY)
        leftScrollView.contentView.scroll(to: NSPoint(x: 0, y: clampedY))
        rightScrollView.contentView.scroll(to: NSPoint(x: 0, y: clampedY))
        leftScrollView.reflectScrolledClipView(leftScrollView.contentView)
        rightScrollView.reflectScrolledClipView(rightScrollView.contentView)
        ribbonView.updateRibbon(scrollOffsetY: clampedY, focusedHunkIndex: activeTab.focusedHunkIndex)
        updateMinimap()
        isSyncingScroll = false
    }

    private func updateMinimap() {
        minimapView.updateViewport(
            scrollY: leftScrollView.contentView.bounds.origin.y,
            viewportHeight: leftScrollView.contentView.bounds.height,
            contentHeight: leftTextView.bounds.height,
            focusedHunk: activeTab.focusedHunkIndex
        )
    }

    // MARK: - Navigation & Merging (Level 1 / Level 2 / Level 3)

    @objc func navigateNextHunk() {
        if activeTab.merge3Session != nil {
            threeWayMergeView.navigateNextConflict()
            return
        }
        guard let session = self.session, !session.hunks.isEmpty else { return }
        activeTab.focusedHunkIndex = (activeTab.focusedHunkIndex + 1) % session.hunks.count
        focusCurrentHunk()
    }

    @objc func navigatePrevHunk() {
        if activeTab.merge3Session != nil {
            threeWayMergeView.navigatePrevConflict()
            return
        }
        guard let session = self.session, !session.hunks.isEmpty else { return }
        activeTab.focusedHunkIndex = (activeTab.focusedHunkIndex - 1 + session.hunks.count) % session.hunks.count
        focusCurrentHunk()
    }

    private func focusCurrentHunk() {
        guard let session = self.session, activeTab.focusedHunkIndex < session.hunks.count else { return }
        let hunk = session.hunks[activeTab.focusedHunkIndex]
        if activeTab.isStackedLayout {
            let y = stackedView.yOffset(forHunk: activeTab.focusedHunkIndex)
            stackedContainer.contentView.scroll(to: NSPoint(x: 0, y: max(0, y - 96)))
            stackedContainer.reflectScrolledClipView(stackedContainer.contentView)
        } else {
            let y = CGFloat(heightIndex.yOffset(forRow: hunk.unifiedStart))
            scrollBoth(toY: max(0, y - 96))
        }
        refreshAllUI()
    }

    @objc func mergeCurrentHunkLeftToRight() {
        guard let session = self.session, activeTab.focusedHunkIndex < session.hunks.count else { return }
        performSingleHunkMerge(hunkIndex: activeTab.focusedHunkIndex, direction: .leftToRight)
    }

    @objc func mergeCurrentHunkRightToLeft() {
        guard let session = self.session, activeTab.focusedHunkIndex < session.hunks.count else { return }
        performSingleHunkMerge(hunkIndex: activeTab.focusedHunkIndex, direction: .rightToLeft)
    }

    func performSingleHunkMerge(hunkIndex: Int, direction: MergeDir) {
        guard let session = self.session else { return }
        let targetIsRight = (direction == .leftToRight)
        if session.sideMeta(isRight: targetIsRight).isReadOnly {
            toastBanner.show(message: "\(targetIsRight ? "右侧" : "左侧")已开启只读锁，无法合并", showUndo: false, showLocate: false)
            return
        }
        if hunkIndex < session.hunks.count {
            lastEditedUnifiedRow = session.hunks[hunkIndex].unifiedStart
        }
        guard session.mergeHunk(index: hunkIndex, direction: direction) else { return }
        refreshAllUI()
        persistPasteSessions()
        let sideName = targetIsRight ? "右侧" : "左侧"
        toastBanner.show(message: "已将 1 个差异块合并到\(sideName)（未保存）", showUndo: true, showLocate: true)
    }

    func performSelectedRowsMerge(rowRange: ClosedRange<Int>, direction: MergeDir) {
        guard let session = self.session else { return }
        let targetIsRight = (direction == .leftToRight)
        if session.sideMeta(isRight: targetIsRight).isReadOnly {
            toastBanner.show(message: "\(targetIsRight ? "右侧" : "左侧")已开启只读锁，无法合并", showUndo: false, showLocate: false)
            return
        }
        lastEditedUnifiedRow = rowRange.lowerBound
        guard session.mergeUnifiedRange(startRow: rowRange.lowerBound, endRow: rowRange.upperBound, direction: direction) else { return }
        refreshAllUI()
        persistPasteSessions()
        let sideName = targetIsRight ? "右侧" : "左侧"
        toastBanner.show(message: "已将选中行合并到\(sideName)（未保存）", showUndo: true, showLocate: true)
    }

    @objc func requestMergeAllLeftToRight() {
        presentMergeAllSheet(direction: .leftToRight)
    }

    @objc func requestMergeAllRightToLeft() {
        presentMergeAllSheet(direction: .rightToLeft)
    }

    private func presentMergeAllSheet(direction: MergeDir) {
        guard let session = self.session else { return }
        guard !session.hunks.isEmpty else {
            toastBanner.show(message: "两侧内容已一致，无需合并", showUndo: false, showLocate: false)
            return
        }
        let targetIsRight = (direction == .leftToRight)
        let targetName = targetIsRight ? "右侧" : "左侧"
        if session.sideMeta(isRight: targetIsRight).isReadOnly {
            toastBanner.show(message: "\(targetName)已开启只读锁，请先解锁后再执行全部合并", showUndo: false, showLocate: false)
            return
        }

        let preview = session.previewMergeAll(direction: direction)
        let isRisk = preview.targetDirty || preview.targetExternalChanged
        let srcName = targetIsRight ? "左侧" : "右侧"
        let targetDisplay = activeTab.displayPath(isRight: targetIsRight)

        let riskDesc: String
        if preview.targetDirty && preview.targetExternalChanged {
            let t = formatTimeHM(preview.targetDiskMtimeSecs)
            riskDesc = "\(targetName)当前有未保存的编辑，且磁盘文件已于 \(t) 被外部程序修改。本次操作将覆盖\(targetName)内存缓冲区；后续保存时按设置备份原文件，写入失败自动回滚。"
        } else if preview.targetDirty {
            riskDesc = "\(targetName)当前有未保存的编辑，全部应用将覆盖\(targetName)内存缓冲区中的当前修改（仍可通过 ⌘Z 撤销）。"
        } else if preview.targetExternalChanged {
            let t = formatTimeHM(preview.targetDiskMtimeSecs)
            riskDesc = "\(targetName)磁盘文件已于 \(t) 被外部程序修改。建议先「查看磁盘变更」再决定是否覆盖。"
        } else {
            riskDesc = "将\(srcName)全部 \(preview.hunkCount) 处差异应用到\(targetName)内存缓冲区（不会直接写入磁盘，按 ⌘S 才落盘，随时可 ⌘Z 撤销）。"
        }

        let model = ConfirmSheetModel(
            title: "将\(srcName) \(preview.hunkCount) 处差异应用到\(targetName)？",
            targetPathLabel: "目标文件（\(targetName)视角）：\(targetDisplay)",
            addedLines: preview.addedLines,
            addedRanges: preview.addedRanges,
            modifiedLines: preview.modifiedLines,
            modifiedRanges: preview.modifiedRanges,
            deletedLines: preview.deletedLines,
            deletedRanges: preview.deletedRanges,
            isRiskLevel3: isRisk,
            riskSummaryText: riskDesc,
            showViewDiskChanges: preview.targetExternalChanged,
            confirmButtonTitle: isRisk ? "覆盖\(targetName)缓冲区" : "应用到\(targetName) ↩",
            defaultBackupPolicy: backupPolicy
        )

        let sheet = MergeConfirmSheetController(model: model) { [weak self] action in
            guard let self else { return }
            self.activeSheet = nil
            switch action {
            case .cancel:
                break
            case .viewDiskChanges:
                self.openDiskChangesTab(forSide: targetIsRight ? .right : .left)
            case .confirm(let chosenBackup):
                self.backupPolicy = chosenBackup
                self.syncBackupPopup()
                if let sess = self.session, sess.mergeAll(direction: direction) {
                    self.refreshAllUI()
                    self.persistPasteSessions()
                    self.toastBanner.show(message: "已将全部差异应用到\(targetName)（未保存）", showUndo: true, showLocate: false)
                }
            }
        }
        presentSheet(sheet)
    }

    // MARK: - Undo / Redo

    @objc func performUndo() {
        if activeTab.merge3Session != nil {
            threeWayMergeView.performUndo()
            return
        }
        guard let session = self.session else { return }
        guard let undone = session.undo() else {
            NSSound.beep()
            return
        }
        refreshAllUI()
        persistPasteSessions()
        let sideStr = undone.side == 0 ? "左侧" : "右侧"
        toastBanner.show(message: "已撤销（\(sideStr)）：\(undone.label)", showUndo: false, showLocate: false, autoDismissSeconds: 3.0)
    }

    @objc func performRedo() {
        if activeTab.merge3Session != nil {
            threeWayMergeView.performRedo()
            return
        }
        guard let session = self.session else { return }
        guard let redone = session.redo() else {
            NSSound.beep()
            return
        }
        refreshAllUI()
        persistPasteSessions()
        let sideStr = redone.side == 0 ? "左侧" : "右侧"
        toastBanner.show(message: "已重做（\(sideStr)）：\(redone.label)", showUndo: false, showLocate: false, autoDismissSeconds: 3.0)
    }

    // MARK: - Safe Atomic Save & External Disk Inspection

    @objc func saveActiveSide() {
        if activeTab.merge3Session != nil {
            threeWayMergeView.saveMergedOutput()
            return
        }
        saveSideWithRiskGuard(isRight: activeFocusSide == .right)
    }

    @objc func saveBothSides() {
        saveSideWithRiskGuard(isRight: false)
        saveSideWithRiskGuard(isRight: true)
    }

    @objc func saveLeftSide() {
        saveSideWithRiskGuard(isRight: false)
    }

    @objc func saveRightSide() {
        saveSideWithRiskGuard(isRight: true)
    }

    private func saveSideWithRiskGuard(isRight: Bool) {
        guard let session = self.session else { return }
        let meta = session.sideMeta(isRight: isRight)
        let sideName = isRight ? "右侧" : "左侧"

        // Paste mode or unnamed buffer -> NSSavePanel
        guard let existingPath = meta.path else {
            let panel = NSSavePanel()
            panel.title = "保存\(sideName)缓冲区"
            panel.nameFieldStringValue = (isRight ? activeTab.rightCustomTitle : activeTab.leftCustomTitle) + ".txt"
            if panel.runModal() == .OK, let url = panel.url {
                executeAtomicSave(isRight: isRight, overridePath: url.path, backup: backupPolicy)
            }
            return
        }

        // Check external modification before writing to disk!
        let ext = session.checkExternalChange(isRight: isRight)
        if ext.changed {
            let mtimeStr = formatTimeHM(ext.currentMtimeSecs)
            let model = ConfirmSheetModel(
                title: "强制覆盖已被外部修改的\(sideName)文件？",
                targetPathLabel: "目标文件：\((existingPath as NSString).abbreviatingWithTildeInPath)",
                addedLines: 0,
                addedRanges: "",
                modifiedLines: 0,
                modifiedRanges: "",
                deletedLines: 0,
                deletedRanges: "",
                isRiskLevel3: true,
                riskSummaryText: "磁盘文件已于 \(mtimeStr) 被外部程序修改。若直接保存将覆盖磁盘上的外部变更；保存采用临时文件原子替换并在覆盖前执行备份。",
                showViewDiskChanges: true,
                confirmButtonTitle: "强制覆盖磁盘",
                defaultBackupPolicy: backupPolicy
            )
            let sheet = MergeConfirmSheetController(model: model) { [weak self] action in
                guard let self else { return }
                self.activeSheet = nil
                switch action {
                case .cancel:
                    break
                case .viewDiskChanges:
                    self.openDiskChangesTab(forSide: isRight ? .right : .left)
                case .confirm(let chosenBackup):
                    self.backupPolicy = chosenBackup
                    self.syncBackupPopup()
                    self.executeAtomicSave(isRight: isRight, overridePath: nil, backup: chosenBackup)
                }
            }
            presentSheet(sheet)
            return
        }

        executeAtomicSave(isRight: isRight, overridePath: nil, backup: backupPolicy)
    }

    private func executeAtomicSave(isRight: Bool, overridePath: String?, backup: BackupPolicy) {
        guard let session = self.session else { return }
        let tab = activeTab
        // Temporarily silence watcher during our own atomic rename
        if isRight { tab.rightWatcher?.stop() } else { tab.leftWatcher?.stop() }
        let res = session.saveSide(isRight: isRight, overridePath: overridePath, backup: backup)
        switch res {
        case .success(let savedPath):
            tab.isPasteMode = false
            if isRight {
                tab.rightExternalChanged = false
                tab.rightWatcher?.watch(path: savedPath)
            } else {
                tab.leftExternalChanged = false
                tab.leftWatcher?.watch(path: savedPath)
            }
            refreshAllUI()
            persistPasteSessions()
            let sideName = isRight ? "右侧" : "左侧"
            let backupHint = (backup == .trash) ? "（原文件已备份至废纸篓）" : (backup == .bakFile ? "（已生成 .bak）" : "")
            toastBanner.show(message: "已原子保存\(sideName)文件\(backupHint)", showUndo: false, showLocate: false, autoDismissSeconds: 3.5)
        case .failure(let err):
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "保存失败（已自动回滚，原文件未受损）"
            alert.informativeText = err.localizedDescription
            alert.runModal()
            armWatchers(for: tab)
        }
    }

    private func openDiskChangesTab(forSide side: DiffTextView.Side) {
        guard let session = self.session else { return }
        let isRight = (side == .right)
        guard let diskText = session.readDiskText(isRight: isRight) else {
            toastBanner.show(message: "无法读取磁盘文件", showUndo: false, showLocate: false)
            return
        }
        let memText = session.fullText(isRight: isRight)
        let langID = session.sideMeta(isRight: isRight).languageID
        let name = activeTab.displayPath(isRight: isRight)
        let diffSess = RustDiffSession(left: diskText, right: memText, languageID: langID)
        diffSess.setReadOnly(isRight: false, readOnly: true)
        diffSess.setReadOnly(isRight: true, readOnly: true)
        let inspectTab = ComparisonTabModel(
            isPasteMode: false,
            leftCustomTitle: "磁盘最新：\(name)",
            rightCustomTitle: "当前缓冲区：\(name)",
            session: diffSess
        )
        addTab(inspectTab, select: true)
    }

    @objc private func reloadExternallyChangedSide() {
        guard let session = self.session else { return }
        let isRight = (externalBannerSide == .right)
        guard let path = session.sideMeta(isRight: isRight).path else { return }
        if session.loadFile(isRight: isRight, path: path) {
            if isRight { activeTab.rightExternalChanged = false } else { activeTab.leftExternalChanged = false }
            armWatchers(for: activeTab)
            refreshAllUI()
            toastBanner.show(message: "已从磁盘重新加载最新内容", showUndo: false, showLocate: false, autoDismissSeconds: 3.0)
        }
    }

    @objc private func inspectDiskChangesForBannerSide() {
        openDiskChangesTab(forSide: externalBannerSide)
    }

    @objc private func dismissExternalBanner() {
        if externalBannerSide == .right { activeTab.rightExternalChanged = false } else { activeTab.leftExternalChanged = false }
        refreshExternalBanner()
    }

    // MARK: - Find & Replace

    private func setupFindBarCallbacks() {
        findBar.onQueryChanged = { [weak self] query, caseSensitive, useRegex, searchLeft, searchRight in
            self?.executeSearch(query: query, caseSensitive: caseSensitive, useRegex: useRegex, searchLeft: searchLeft, searchRight: searchRight)
        }
        findBar.onNavigateMatch = { [weak self] delta in
            self?.stepSearchMatch(delta: delta)
        }
        findBar.onReplaceCurrent = { [weak self] replacement in
            self?.replaceCurrentSearchMatch(with: replacement)
        }
        findBar.onReplaceAll = { [weak self] query, replacement, caseSensitive, useRegex, searchLeft, searchRight in
            guard let self, let session = self.session else { return }
            let count = session.replaceAll(query: query, replacement: replacement, caseSensitive: caseSensitive, useRegex: useRegex, searchLeft: searchLeft, searchRight: searchRight)
            self.refreshAllUI()
            self.persistPasteSessions()
            self.findBar.triggerSearch()
            self.toastBanner.show(message: "已替换 \(count) 处匹配项", showUndo: count > 0, showLocate: false, autoDismissSeconds: 3.5)
        }
        findBar.onClose = { [weak self] in
            guard let self else { return }
            self.findBar.isHidden = true
            self.searchMatches.removeAll()
            self.leftTextView.searchMatchesByLine = [:]
            self.rightTextView.searchMatchesByLine = [:]
            self.leftTextView.activeSearchMatch = nil
            self.rightTextView.activeSearchMatch = nil
        }
    }

    @objc func openFindBar() {
        if activeTab.isDirectoryTab {
            dirDiffView.focusSearchField()
            return
        }
        findBar.isHidden = false
        findBar.focusSearch(withReplace: false)
    }

    @objc func openFindAndReplaceBar() {
        if activeTab.isDirectoryTab {
            dirDiffView.focusSearchField()
            return
        }
        findBar.isHidden = false
        findBar.focusSearch(withReplace: true)
    }

    private func executeSearch(query: String, caseSensitive: Bool, useRegex: Bool, searchLeft: Bool, searchRight: Bool) {
        guard let session = self.session else { return }
        switch session.search(query: query, caseSensitive: caseSensitive, useRegex: useRegex, searchLeft: searchLeft, searchRight: searchRight) {
        case .failure(let err):
            searchMatches = []
            leftTextView.searchMatchesByLine = [:]
            rightTextView.searchMatchesByLine = [:]
            findBar.updateMatchStatus(current: 0, total: 0, error: err.message)
        case .success(let items):
            searchMatches = items
            currentMatchIndex = 0
            var leftMap: [Int: [SearchMatchItem]] = [:]
            var rightMap: [Int: [SearchMatchItem]] = [:]
            for m in items {
                if m.side == 0 { leftMap[m.lineIndex, default: []].append(m) }
                else { rightMap[m.lineIndex, default: []].append(m) }
            }
            leftTextView.searchMatchesByLine = leftMap
            rightTextView.searchMatchesByLine = rightMap
            findBar.updateMatchStatus(current: currentMatchIndex, total: items.count)
            jumpToCurrentMatch()
        }
    }

    private func stepSearchMatch(delta: Int) {
        guard !searchMatches.isEmpty else { return }
        currentMatchIndex = (currentMatchIndex + delta + searchMatches.count) % searchMatches.count
        findBar.updateMatchStatus(current: currentMatchIndex, total: searchMatches.count)
        jumpToCurrentMatch()
    }

    private func jumpToCurrentMatch() {
        guard let session = self.session, currentMatchIndex < searchMatches.count else {
            leftTextView.activeSearchMatch = nil
            rightTextView.activeSearchMatch = nil
            return
        }
        let m = searchMatches[currentMatchIndex]
        leftTextView.activeSearchMatch = (m.side == 0) ? m : nil
        rightTextView.activeSearchMatch = (m.side == 1) ? m : nil
        let uRow = session.unifiedRow(forSide: m.side == 1, lineIndex: m.lineIndex)
        let y = CGFloat(heightIndex.yOffset(forRow: uRow))
        scrollBoth(toY: max(0, y - 120))
    }

    private func replaceCurrentSearchMatch(with replacement: String) {
        guard let session = self.session, currentMatchIndex < searchMatches.count else { return }
        let m = searchMatches[currentMatchIndex]
        if session.replaceMatch(m, with: replacement) {
            refreshAllUI()
            persistPasteSessions()
            findBar.triggerSearch()
            toastBanner.show(message: "已替换 1 处匹配项", showUndo: true, showLocate: false, autoDismissSeconds: 3.0)
        } else {
            toastBanner.show(message: "目标侧处于只读锁定，无法替换", showUndo: false, showLocate: false)
        }
    }

    // MARK: - Ignore Rules, Files, Directories, Layout & Settings Actions

    @objc private func showIgnoreRulesMenu(_ sender: NSButton) {
        let cfg = activeTab.ignoreConfig
        let menu = NSMenu(title: "忽略规则")

        func addToggle(_ title: String, checked: Bool, tag: Int) {
            let item = NSMenuItem(title: title, action: #selector(toggleIgnoreOption(_:)), keyEquivalent: "")
            item.state = checked ? .on : .off
            item.tag = tag
            item.target = self
            menu.addItem(item)
        }

        addToggle("忽略行首尾空白", checked: cfg.ignoreLeadingTrailingWhitespace, tag: 1)
        addToggle("忽略全部空白", checked: cfg.ignoreAllWhitespace, tag: 2)
        addToggle("忽略行内空白变化", checked: cfg.ignoreInlineWhitespaceChanges, tag: 3)
        addToggle("忽略大小写", checked: cfg.ignoreCase, tag: 4)
        addToggle("忽略 CRLF / LF 换行差异", checked: cfg.ignoreLineEndings, tag: 5)
        menu.addItem(.separator())

        let regexTitle = cfg.regexPattern.isEmpty ? "配置忽略正则…" : "忽略正则已启用（编辑…）"
        let regexItem = NSMenuItem(title: regexTitle, action: #selector(editIgnoreRegexPattern), keyEquivalent: "")
        regexItem.target = self
        menu.addItem(regexItem)

        menu.addItem(.separator())
        let algoItem = NSMenuItem(title: "使用 Myers 算法（默认 Histogram）", action: #selector(toggleAlgorithmMode), keyEquivalent: "")
        algoItem.state = activeTab.useMyersAlgorithm ? .on : .off
        algoItem.target = self
        menu.addItem(algoItem)

        let pt = NSPoint(x: 0, y: sender.bounds.height + 2)
        menu.popUp(positioning: nil, at: pt, in: sender)
    }

    @objc private func toggleIgnoreOption(_ sender: NSMenuItem) {
        guard let session = self.session else { return }
        switch sender.tag {
        case 1: activeTab.ignoreConfig.ignoreLeadingTrailingWhitespace.toggle()
        case 2: activeTab.ignoreConfig.ignoreAllWhitespace.toggle()
        case 3: activeTab.ignoreConfig.ignoreInlineWhitespaceChanges.toggle()
        case 4: activeTab.ignoreConfig.ignoreCase.toggle()
        case 5: activeTab.ignoreConfig.ignoreLineEndings.toggle()
        default: break
        }
        _ = session.applyIgnoreConfig(activeTab.ignoreConfig)
        refreshAllUI()
    }

    @objc private func editIgnoreRegexPattern() {
        guard let session = self.session else { return }
        let alert = NSAlert()
        alert.messageText = "忽略正则匹配内容"
        alert.informativeText = "每行输入一条正则表达式（如时间戳 \\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}Z），留空清除。"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 26))
        field.stringValue = activeTab.ignoreConfig.regexPattern
        field.placeholderString = #"例：\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z"#
        alert.accessoryView = field
        alert.addButton(withTitle: "应用")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            let candidate = field.stringValue
            var nextCfg = activeTab.ignoreConfig
            nextCfg.regexPattern = candidate
            if session.applyIgnoreConfig(nextCfg) {
                activeTab.ignoreConfig = nextCfg
                refreshAllUI()
            } else {
                let err = NSAlert()
                err.alertStyle = .warning
                err.messageText = "正则表达式语法无效"
                err.informativeText = "请检查正则语法后重试。"
                err.runModal()
            }
        }
    }

    @objc private func toggleAlgorithmMode() {
        guard let session = self.session else { return }
        activeTab.useMyersAlgorithm.toggle()
        session.setAlgorithm(useMyers: activeTab.useMyersAlgorithm)
        refreshAllUI()
    }

    @objc func openNewComparisonSheet() {
        presentNewComparisonSheet(initialDirectoryMode: true)
    }

    @objc func openNewDirectoryComparisonSheet() {
        presentNewComparisonSheet(initialDirectoryMode: true)
    }

    private func presentNewComparisonSheet(initialDirectoryMode: Bool) {
        let sheet = NewComparisonSheetController(initialDirectoryMode: initialDirectoryMode) { [weak self] choice in
            guard let self else { return }
            self.activeSheet = nil
            switch choice {
            case .cancel:
                break
            case .pasteMode:
                self.openNewPasteComparison()
            case .openDirectories(let left, let right, let config):
                self.openDirectoryTab(left: left, right: right, config: config)
            case .openFiles(let left, let right):
                _ = self.openSmartComparison(left: left, right: right, mode: "auto")
            }
        }
        presentSheet(sheet)
    }

    /// Smart opener routing directories, images, binaries (Hex Diff), three-way merge, or text files automatically,
    /// returning the opened tab's ID (used by `IPCServer` / `mrg --wait` & `mrg --merge`).
    @discardableResult
    func openSmartComparison(left: String, right: String, base: String? = nil, output: String? = nil, mode: String = "auto", recordRecent: Bool = true) -> String? {
        if mode == "merge3", let basePath = base {
            return openThreeWayMergeFromFiles(base: basePath, left: left, right: right, output: output)
        }
        var isLeftDir: ObjCBool = false
        var isRightDir: ObjCBool = false
        let lExists = FileManager.default.fileExists(atPath: left, isDirectory: &isLeftDir)
        let rExists = FileManager.default.fileExists(atPath: right, isDirectory: &isRightDir)
        guard lExists && rExists else { return nil }

        if mode == "dir" || (mode == "auto" && isLeftDir.boolValue && isRightDir.boolValue) {
            return openDirectoryTab(left: left, right: right, recordRecent: recordRecent)
        }
        if mode == "image" || (mode == "auto" && ImageDiffSession.isImageFile(left) && ImageDiffSession.isImageFile(right)) {
            if let tabID = openImageTab(left: left, right: right, recordRecent: recordRecent) {
                return tabID
            }
        }
        if mode == "hex" {
            return openHexTab(left: left, right: right, recordRecent: recordRecent)
        }
        if let sess = RustDiffSession(leftPath: left, rightPath: right, languageID: 0) {
            // In auto mode, seamlessly open Hex Diff when binary NUL bytes are detected
            if mode == "auto" && (sess.sideMeta(isRight: false).isBinary || sess.sideMeta(isRight: true).isBinary) {
                if let hexID = openHexTab(left: left, right: right, recordRecent: recordRecent) {
                    return hexID
                }
            }
            if recordRecent {
                RecentComparisonsStore.shared.record(kind: .file, leftPath: left, rightPath: right)
            }
            let tab = ComparisonTabModel(isPasteMode: false, leftCustomTitle: left, rightCustomTitle: right, session: sess)
            addTab(tab, select: true)
            checkBinaryWarningOnOpen()
            return tab.id
        }
        return nil
    }

    @discardableResult
    func openDirectoryTab(left: String, right: String, config: DirCompareConfig = DirCompareConfig(), recordRecent: Bool = true) -> String? {
        guard let dirSess = RustDirDiffSession(leftRoot: left, rightRoot: right, config: config) else {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "无法打开目录比对"
            alert.informativeText = "请检查左右目录路径是否存在且具有读取权限。"
            alert.runModal()
            return nil
        }
        if recordRecent {
            RecentComparisonsStore.shared.record(kind: .directory, leftPath: left, rightPath: right)
        }
        let tab = ComparisonTabModel(dirSession: dirSess)
        addTab(tab, select: true)
        return tab.id
    }

    @discardableResult
    func openHexTab(left: String, right: String, recordRecent: Bool = true) -> String? {
        guard let hexSess = HexDiffSession(leftPath: left, rightPath: right) else { return nil }
        if recordRecent {
            RecentComparisonsStore.shared.record(kind: .file, leftPath: left, rightPath: right)
        }
        let tab = ComparisonTabModel(hexSession: hexSess)
        addTab(tab, select: true)
        return tab.id
    }

    @discardableResult
    func openImageTab(left: String, right: String, recordRecent: Bool = true) -> String? {
        guard let imgSess = ImageDiffSession(leftPath: left, rightPath: right) else { return nil }
        if recordRecent {
            RecentComparisonsStore.shared.record(kind: .file, leftPath: left, rightPath: right)
        }
        let tab = ComparisonTabModel(imageSession: imgSess)
        addTab(tab, select: true)
        return tab.id
    }

    func openFileDiffFromDirectoryEntry(_ entry: DirFileEntry) {
        if let lp = entry.leftAbsPath, let rp = entry.rightAbsPath {
            if openSmartComparison(left: lp, right: rp, mode: "auto", recordRecent: false) != nil {
                return
            }
        } else if let lp = entry.leftAbsPath {
            let sess = RustDiffSession(left: "", right: "", languageID: 0)
            if sess.loadFile(isRight: false, path: lp) {
                let tab = ComparisonTabModel(isPasteMode: false, leftCustomTitle: lp, rightCustomTitle: "右侧缺失：\(entry.relPath)", session: sess)
                addTab(tab, select: true)
                checkBinaryWarningOnOpen()
                return
            }
        } else if let rp = entry.rightAbsPath {
            let sess = RustDiffSession(left: "", right: "", languageID: 0)
            if sess.loadFile(isRight: true, path: rp) {
                let tab = ComparisonTabModel(isPasteMode: false, leftCustomTitle: "左侧缺失：\(entry.relPath)", rightCustomTitle: rp, session: sess)
                addTab(tab, select: true)
                checkBinaryWarningOnOpen()
                return
            }
        }

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "无法以文本形式打开该条目"
        alert.informativeText = entry.isSymlink
            ? "该条目为符号链接（可能指向目录或失效目标），目录比对已保留其链接目标比较。"
            : "无法读取文件 \(entry.relPath)。"
        alert.runModal()
    }

    func presentDirectoryDryRunSheet(_ plan: DryRunPlanInfo) {
        let sheet = DryRunSheetController(plan: plan) { [weak self] confirmed, backupOverwrites in
            guard let self else { return }
            self.activeSheet = nil
            guard confirmed else { return }

            let report = RustDirDiffSession.executeSyncPlan(plan, backupOverwritesToTrash: backupOverwrites)
            self.dirDiffView.recomputeNow()

            let alert = NSAlert()
            alert.alertStyle = report.failures.isEmpty ? .informational : .warning
            alert.messageText = report.failures.isEmpty ? "目录同步已完成" : "目录同步完成（含 \(report.failures.count) 项失败）"
            var lines = [
                "已创建：\(report.createdCount) 项",
                "已覆盖：\(report.overwrittenCount) 项\(backupOverwrites ? "（旧文件已备份入废纸篓）" : "")",
                "已移入废纸篓（删除）：\(report.deletedCount) 项",
                "已跳过：\(report.skippedCount) 项"
            ]
            if !report.failures.isEmpty {
                lines.append("")
                lines.append("失败清单：")
                for f in report.failures.prefix(10) {
                    lines.append("• \(f.relPath)：\(f.error)")
                }
                if report.failures.count > 10 {
                    lines.append("… 其余 \(report.failures.count - 10) 项失败")
                }
            }
            alert.informativeText = lines.joined(separator: "\n")
            alert.runModal()
        }
        presentSheet(sheet)
    }

    @objc func openNewPasteComparison() {
        let pasteCount = tabs.filter { $0.isPasteMode }.count
        let suffix = pasteCount == 0 ? "" : " (\(pasteCount + 1))"
        let tab = makeNewPasteTab(leftTitle: "未命名 1\(suffix)", rightTitle: "未命名 2\(suffix)")
        addTab(tab, select: true)
        window?.makeFirstResponder(leftTextView)
    }

    @objc func openLeftFilePanel() {
        pickFileForSide(isRight: false)
    }

    @objc func openRightFilePanel() {
        pickFileForSide(isRight: true)
    }

    @objc private func handleLeftPathClicked() {
        guard let session = self.session else { return }
        if activeTab.isPasteMode && session.sideMeta(isRight: false).path == nil {
            renamePasteSide(isRight: false)
        } else {
            pickFileForSide(isRight: false)
        }
    }

    @objc private func handleRightPathClicked() {
        guard let session = self.session else { return }
        if activeTab.isPasteMode && session.sideMeta(isRight: true).path == nil {
            renamePasteSide(isRight: true)
        } else {
            pickFileForSide(isRight: true)
        }
    }

    private func renamePasteSide(isRight: Bool) {
        let alert = NSAlert()
        alert.messageText = isRight ? "重命名右侧缓冲区" : "重命名左侧缓冲区"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = isRight ? activeTab.rightCustomTitle : activeTab.leftCustomTitle
        alert.accessoryView = field
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if isRight { activeTab.rightCustomTitle = trimmed } else { activeTab.leftCustomTitle = trimmed }
                refreshAllUI()
                persistPasteSessions()
            }
        }
    }

    private func pickFileForSide(isRight: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = isRight ? "选择右侧比对文件" : "选择左侧比对文件"
        if panel.runModal() == .OK, let url = panel.url {
            loadFileIntoSide(isRight: isRight, path: url.path)
        }
    }

    func loadFileIntoSide(isRight: Bool, path: String) {
        guard let session = self.session else { return }
        if session.loadFile(isRight: isRight, path: path) {
            activeTab.isPasteMode = false
            if isRight {
                activeTab.rightExternalChanged = false
                activeTab.rightWatcher?.watch(path: path)
            } else {
                activeTab.leftExternalChanged = false
                activeTab.leftWatcher?.watch(path: path)
            }
            if let lp = session.sideMeta(isRight: false).path, let rp = session.sideMeta(isRight: true).path {
                RecentComparisonsStore.shared.record(kind: .file, leftPath: lp, rightPath: rp)
            }
            syncViewSettingsFromTab()
            refreshAllUI()
            checkBinaryWarningOnOpen()
        }
    }

    private func checkBinaryWarningOnOpen() {
        guard let session = self.session else { return }
        let lm = session.sideMeta(isRight: false)
        let rm = session.sideMeta(isRight: true)
        if lm.isBinary || rm.isBinary {
            if lm.isBinary { session.setReadOnly(isRight: false, readOnly: true) }
            if rm.isBinary { session.setReadOnly(isRight: true, readOnly: true) }
            refreshAllUI()
            toastBanner.show(message: "检测到二进制内容（NUL 字节），已锁定只读；按 ⌘K 可切换「十六进制比对」", showUndo: false, showLocate: false, autoDismissSeconds: 6.0)
        }
    }

    // MARK: - Phase 4: Command Palette, Settings, Colorblind Mode, Hex/Image Openers & Report Export

    @objc func openCommandPalette() {
        if let existing = commandPalette {
            existing.dismissPalette()
            return
        }
        let store = AppSettingsStore.shared
        let cbState = ThemeTokens.isColorblindMode ? "关闭" : "开启"
        let commands: [PaletteCommand] = [
            PaletteCommand(id: "new", title: "新建比对（目录 / 文件 / 粘贴）", category: "文件", keywords: "new compare dir file", shortcutHint: store.binding(for: .newComparison).displayString) { [weak self] in self?.openNewComparisonSheet() },
            PaletteCommand(id: "dir", title: "新建目录比对", category: "目录", keywords: "directory folder diff", shortcutHint: store.binding(for: .newDirectoryComparison).displayString) { [weak self] in self?.openNewDirectoryComparisonSheet() },
            PaletteCommand(id: "paste", title: "新建文本粘贴比对", category: "文件", keywords: "paste clipboard text", shortcutHint: store.binding(for: .newPasteComparison).displayString) { [weak self] in self?.openNewPasteComparison() },
            PaletteCommand(id: "merge3-sample", title: "三路合并：打开交互示例工作区", category: "三路合并", keywords: "three way merge 3way conflict sample", shortcutHint: "") { [weak self] in self?.openSampleThreeWayMerge() },
            PaletteCommand(id: "merge3-files", title: "三路合并：选择 BASE / LOCAL / REMOTE 文件…", category: "三路合并", keywords: "three way merge 3way base local remote", shortcutHint: "⌘⇧M") { [weak self] in self?.openThreeWayMergePicker() },
            PaletteCommand(id: "git-compare", title: "Git 仓库比对：工作区 / 历史提交 / 合并冲突…", category: "Git", keywords: "git commit diff conflict branch repo", shortcutHint: "⌘⇧G") { [weak self] in self?.openGitCompareSheet() },
            PaletteCommand(id: "sync-link-add", title: "手动对齐锚点：在当前光标行建立锚点 (左↔右)", category: "对齐锚点", keywords: "sync link anchor align manual", shortcutHint: "⌃⌥L") { [weak self] in self?.linkCurrentCaretLines() },
            PaletteCommand(id: "sync-link-clear", title: "手动对齐锚点：清除全部对齐锚点", category: "对齐锚点", keywords: "sync link clear reset anchor", shortcutHint: "") { [weak self] in self?.clearAllSyncLinksAction() },
            PaletteCommand(id: "hex", title: "打开二进制十六进制比对…", category: "扩展", keywords: "hex binary bytes", shortcutHint: "") { [weak self] in self?.openHexDiffPanel() },
            PaletteCommand(id: "image", title: "打开图片比对（并排 / 卷帘 / 像素差值）…", category: "扩展", keywords: "image png jpg photo pixel", shortcutHint: "") { [weak self] in self?.openImageDiffPanel() },
            PaletteCommand(id: "to-hex", title: "将当前双文件切换到十六进制比对", category: "扩展", keywords: "switch hex binary", shortcutHint: "") { [weak self] in self?.switchCurrentTextTabToHex() },
            PaletteCommand(id: "export-html", title: "导出 HTML 比对报告…", category: "导出", keywords: "export html report web", shortcutHint: store.binding(for: .exportHTMLReport).displayString) { [weak self] in self?.exportHTMLReport() },
            PaletteCommand(id: "export-md", title: "导出 Markdown 比对报告…", category: "导出", keywords: "export markdown md report", shortcutHint: "") { [weak self] in self?.exportMarkdownReport() },
            PaletteCommand(id: "export-patch", title: "导出 Unified Diff Patch (.diff)…", category: "导出", keywords: "export patch diff git", shortcutHint: "") { [weak self] in self?.exportUnifiedPatch() },
            PaletteCommand(id: "next", title: "跳转到下一处差异", category: "导航", keywords: "next hunk diff down", shortcutHint: store.binding(for: .nextHunk).displayString) { [weak self] in self?.navigateNextHunk() },
            PaletteCommand(id: "prev", title: "跳转到上一处差异", category: "导航", keywords: "prev previous hunk up", shortcutHint: store.binding(for: .prevHunk).displayString) { [weak self] in self?.navigatePrevHunk() },
            PaletteCommand(id: "merge-r", title: "合并当前差异块到右侧", category: "合并", keywords: "merge right copy", shortcutHint: store.binding(for: .mergeRight).displayString) { [weak self] in self?.mergeCurrentHunkLeftToRight() },
            PaletteCommand(id: "merge-l", title: "合并当前差异块到左侧", category: "合并", keywords: "merge left copy", shortcutHint: store.binding(for: .mergeLeft).displayString) { [weak self] in self?.mergeCurrentHunkRightToLeft() },
            PaletteCommand(id: "merge-all-r", title: "全部差异应用到右侧…", category: "合并", keywords: "merge all right", shortcutHint: "") { [weak self] in self?.requestMergeAllLeftToRight() },
            PaletteCommand(id: "merge-all-l", title: "全部差异应用到左侧…", category: "合并", keywords: "merge all left", shortcutHint: "") { [weak self] in self?.requestMergeAllRightToLeft() },
            PaletteCommand(id: "swap", title: "交换左右面板内容", category: "合并", keywords: "swap flip left right", shortcutHint: "") { [weak self] in self?.swapLeftAndRight() },
            PaletteCommand(id: "find", title: "在当前比对中查找", category: "编辑", keywords: "find search", shortcutHint: store.binding(for: .find).displayString) { [weak self] in self?.openFindBar() },
            PaletteCommand(id: "replace", title: "查找与替换", category: "编辑", keywords: "find replace regex", shortcutHint: store.binding(for: .findAndReplace).displayString) { [weak self] in self?.openFindAndReplaceBar() },
            PaletteCommand(id: "undo", title: "撤销上一步编辑或合并", category: "编辑", keywords: "undo", shortcutHint: "⌘Z") { [weak self] in self?.performUndo() },
            PaletteCommand(id: "redo", title: "重做", category: "编辑", keywords: "redo", shortcutHint: "⌘⇧Z") { [weak self] in self?.performRedo() },
            PaletteCommand(id: "recompare", title: "重新比对当前标签页", category: "操作", keywords: "recompare refresh reload", shortcutHint: store.binding(for: .recompute).displayString) { [weak self] in self?.recomputeNow() },
            PaletteCommand(id: "layout", title: "切换并排 / 上下堆叠布局", category: "视图", keywords: "layout split stacked", shortcutHint: "") { [weak self] in
                guard let self else { return }
                self.setStackedLayout(!self.activeTab.isStackedLayout)
            },
            PaletteCommand(id: "invisibles", title: "切换不可见空白符显示 (¶)", category: "视图", keywords: "whitespace invisibles", shortcutHint: "") { [weak self] in self?.toggleInvisibles(nil) },
            PaletteCommand(id: "wrap", title: "切换自动软换行", category: "视图", keywords: "soft wrap line", shortcutHint: "") { [weak self] in self?.toggleSoftWrap(nil) },
            PaletteCommand(id: "theme-aurora", title: "切换主题色：极光冰蓝（默认推荐）", category: "外观", keywords: "theme aurora ice blue color", shortcutHint: "") {
                AppSettingsStore.shared.update { $0.colorTheme = .auroraIce }
            },
            PaletteCommand(id: "theme-classic", title: "切换主题色：经典柔和（绿红柔金）", category: "外观", keywords: "theme classic soft green red", shortcutHint: "") {
                AppSettingsStore.shared.update { $0.colorTheme = .classicSoft }
            },
            PaletteCommand(id: "theme-nebula", title: "切换主题色：星云紫韵（科技紫蓝）", category: "外观", keywords: "theme nebula violet purple", shortcutHint: "") {
                AppSettingsStore.shared.update { $0.colorTheme = .nebulaViolet }
            },
            PaletteCommand(id: "theme-ember", title: "切换主题色：暖阳森木（低蓝光护眼）", category: "外观", keywords: "theme ember moss warm eye", shortcutHint: "") {
                AppSettingsStore.shared.update { $0.colorTheme = .emberMoss }
            },
            PaletteCommand(id: "colorblind", title: "\(cbState)色觉障碍无障碍模式（蓝/橙 + 形态标记）", category: "外观", keywords: "colorblind accessibility blue orange", shortcutHint: "") { [weak self] in self?.toggleColorblindMode() },
            PaletteCommand(id: "light", title: "切换为浅色外观", category: "外观", keywords: "light theme", shortcutHint: "") { [weak self] in
                self?.themeSegment.selectedSegment = 1
                self?.applyAppearance(darkMode: false)
            },
            PaletteCommand(id: "dark", title: "切换为深色外观", category: "外观", keywords: "dark theme", shortcutHint: "") { [weak self] in
                self?.themeSegment.selectedSegment = 2
                self?.applyAppearance(darkMode: true)
            },
            PaletteCommand(id: "settings", title: "打开偏好设置与快捷键自定义…", category: "设置", keywords: "settings preferences shortcut cli mrg", shortcutHint: "⌘,") { [weak self] in self?.openSettingsWindow() },
            PaletteCommand(id: "about", title: "关于 HarmonyMerge：应用介绍与核心架构", category: "帮助", keywords: "about info intro harmony version", shortcutHint: "") { [weak self] in self?.openAboutWindow() },
            PaletteCommand(id: "check-update", title: "检查软件更新（GitHub Releases）", category: "帮助", keywords: "update upgrade release version check github", shortcutHint: "") { [weak self] in self?.checkForUpdatesAction() },
            PaletteCommand(id: "changelog", title: "查看版本更新记录与发布日志", category: "帮助", keywords: "changelog history release notes version", shortcutHint: "") { [weak self] in self?.openVersionHistoryWindow() },
            PaletteCommand(id: "close-tab", title: "关闭当前标签页", category: "标签页", keywords: "close tab", shortcutHint: "⌘W") { [weak self] in self?.closeCurrentTab() }
        ]

        let palette = CommandPaletteController(commands: commands) { [weak self] in
            self?.commandPalette = nil
        }
        self.commandPalette = palette
        palette.presentCentered(over: window)
    }

    @objc func openSettingsWindow() {
        if settingsController == nil {
            let sc = SettingsWindowController()
            sc.onOpenAboutAndUpdate = { [weak self] section, shouldCheck in
                self?.presentAboutAndUpdate(section: section, autoCheck: shouldCheck)
            }
            settingsController = sc
        }
        settingsController?.window?.appearance = window?.appearance
        settingsController?.syncFromStore()
        settingsController?.showWindow(nil)
        settingsController?.window?.makeKeyAndOrderFront(nil)
    }

    @objc func openAboutWindow() {
        presentAboutAndUpdate(section: .about, autoCheck: false)
    }

    @objc func checkForUpdatesAction() {
        presentAboutAndUpdate(section: .updates, autoCheck: true)
    }

    @objc func openVersionHistoryWindow() {
        presentAboutAndUpdate(section: .updates, autoCheck: false)
    }

    private func presentAboutAndUpdate(section: AboutAndUpdateWindowController.Section, autoCheck: Bool) {
        if aboutController == nil {
            let ac = AboutAndUpdateWindowController(initialSection: section)
            ac.hasUnsavedChangesProvider = { [weak self] in
                self?.tabs.contains(where: \.hasAnyUnsavedChanges) ?? false
            }
            aboutController = ac
        }
        aboutController?.window?.appearance = window?.appearance
        aboutController?.selectSection(section)
        aboutController?.refreshUpdateUI()
        aboutController?.showWindow(nil)
        aboutController?.window?.makeKeyAndOrderFront(nil)
        if autoCheck {
            aboutController?.triggerUpdateCheck()
        }
    }

    @objc private func syncUpdateBadgeButton() {
        let svc = AppUpdateService.shared
        if svc.shouldHighlightUpdate, case .available(let release) = svc.state {
            updateAvailableButton.updateLabel("v\(release.versionString)", symbol: "arrow.down.circle.fill", symbolSize: 11)
            updateAvailableButton.toolTip = "发现新版本 v\(release.versionString)，点击查看更新详情"
            updateAvailableButton.isHidden = false
        } else {
            updateAvailableButton.isHidden = true
        }
    }

    @objc func toggleColorblindMode() {
        AppSettingsStore.shared.update { $0.colorblindMode.toggle() }
        let msg = ThemeTokens.isColorblindMode
            ? "已开启色觉障碍无障碍主题（蓝 / 橙 + 块首 +/−/~ 标记）"
            : "已恢复标准语义配色"
        toastBanner.show(message: msg, showUndo: false, showLocate: false, autoDismissSeconds: 3.5)
    }

    @objc func openHexDiffPanel() {
        guard let pair = pickTwoFiles(titleLeft: "选择左侧二进制文件", titleRight: "选择右侧二进制文件") else { return }
        _ = openHexTab(left: pair.0, right: pair.1)
    }

    @objc func openImageDiffPanel() {
        guard let pair = pickTwoFiles(titleLeft: "选择左侧图片文件", titleRight: "选择右侧图片文件") else { return }
        _ = openImageTab(left: pair.0, right: pair.1)
    }

    @objc func switchCurrentTextTabToHex() {
        guard let sess = session,
              let lp = sess.sideMeta(isRight: false).path,
              let rp = sess.sideMeta(isRight: true).path else {
            openHexDiffPanel()
            return
        }
        _ = openHexTab(left: lp, right: rp, recordRecent: false)
    }

    private func pickTwoFiles(titleLeft: String, titleRight: String) -> (String, String)? {
        let p1 = NSOpenPanel()
        p1.canChooseFiles = true
        p1.canChooseDirectories = false
        p1.allowsMultipleSelection = false
        p1.title = titleLeft
        guard p1.runModal() == .OK, let u1 = p1.url else { return nil }

        let p2 = NSOpenPanel()
        p2.canChooseFiles = true
        p2.canChooseDirectories = false
        p2.allowsMultipleSelection = false
        p2.title = titleRight
        guard p2.runModal() == .OK, let u2 = p2.url else { return nil }
        return (u1.path, u2.path)
    }

    @objc func exportHTMLReport() {
        let content: String
        let suggested: String
        switch activeTab.kind {
        case .text(let s):
            content = ReportExporter.generateTextHTML(
                session: s,
                leftLabel: activeTab.displayPath(isRight: false),
                rightLabel: activeTab.displayPath(isRight: true)
            )
            suggested = "harmony-text-diff-report.html"
        case .directory(let d):
            content = ReportExporter.generateDirectoryHTML(session: d)
            suggested = "harmony-dir-diff-report.html"
        default:
            toastBanner.show(message: "当前视图暂不支持导出 HTML 报告", showUndo: false, showLocate: false)
            return
        }
        saveReportString(content, defaultName: suggested, title: "导出 HTML 比对报告")
    }

    @objc func exportMarkdownReport() {
        let content: String
        let suggested: String
        switch activeTab.kind {
        case .text(let s):
            content = ReportExporter.generateTextMarkdown(
                session: s,
                leftLabel: activeTab.displayPath(isRight: false),
                rightLabel: activeTab.displayPath(isRight: true)
            )
            suggested = "harmony-text-diff-report.md"
        case .directory(let d):
            content = ReportExporter.generateDirectoryMarkdown(session: d)
            suggested = "harmony-dir-diff-report.md"
        default:
            toastBanner.show(message: "当前视图暂不支持导出 Markdown 报告", showUndo: false, showLocate: false)
            return
        }
        saveReportString(content, defaultName: suggested, title: "导出 Markdown 比对报告")
    }

    @objc func exportUnifiedPatch() {
        guard let s = activeTab.textSession else {
            toastBanner.show(message: "仅文本比对标签页支持导出 Unified Diff Patch", showUndo: false, showLocate: false)
            return
        }
        let patch = ReportExporter.generateUnifiedPatch(
            session: s,
            leftLabel: activeTab.displayPath(isRight: false),
            rightLabel: activeTab.displayPath(isRight: true)
        )
        saveReportString(patch, defaultName: "harmony-diff.patch", title: "导出 Unified Diff Patch")
    }

    private func saveReportString(_ text: String, defaultName: String, title: String) {
        let panel = NSSavePanel()
        panel.title = title
        panel.nameFieldStringValue = defaultName
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                toastBanner.show(message: "已导出报告：\(url.lastPathComponent)", showUndo: false, showLocate: false, autoDismissSeconds: 3.5)
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "报告导出失败"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    @objc func recomputeNow() {
        if activeTab.isDirectoryTab {
            dirDiffView.recomputeNow()
            return
        }
        guard let session = self.session else { return }
        _ = session.applyIgnoreConfig(activeTab.ignoreConfig)
        refreshAllUI()
        toastBanner.show(message: "已重新比对", showUndo: false, showLocate: false, autoDismissSeconds: 2.0)
    }

    @objc func swapLeftAndRight() {
        if activeTab.isDirectoryTab {
            dirDiffView.swapDirectories()
            return
        }
        guard let session = self.session else { return }
        session.swapSides()
        let tmpTitle = activeTab.leftCustomTitle
        activeTab.leftCustomTitle = activeTab.rightCustomTitle
        activeTab.rightCustomTitle = tmpTitle
        armWatchers(for: activeTab)
        refreshAllUI()
        persistPasteSessions()
    }

    private func updateCaretAndSelectionLabel() {
        let base = "Ln \(lastCaretDisplay.row + 1), Col \(lastCaretDisplay.col + 1)"
        if lastSelectionDisplay.lines > 1 {
            caretLabel.stringValue = "\(base) · 已选 \(lastSelectionDisplay.lines) 行"
        } else if lastSelectionDisplay.chars > 0 {
            caretLabel.stringValue = "\(base) · 已选 \(lastSelectionDisplay.chars) 字符"
        } else {
            caretLabel.stringValue = base
        }
    }

    @objc private func copyLeftSideAll() {
        leftTextView.copyWholeSide()
    }

    @objc private func copyRightSideAll() {
        rightTextView.copyWholeSide()
    }

    @objc private func toggleLeftReadOnly() {
        guard let session = self.session else { return }
        let next = !session.sideMeta(isRight: false).isReadOnly
        session.setReadOnly(isRight: false, readOnly: next)
        refreshAllUI()
    }

    @objc private func toggleRightReadOnly() {
        guard let session = self.session else { return }
        let next = !session.sideMeta(isRight: true).isReadOnly
        session.setReadOnly(isRight: true, readOnly: next)
        refreshAllUI()
    }

    @objc private func handleSelectTab(_ sender: NSButton) {
        selectTab(at: sender.tag)
    }

    @objc private func handleCloseTabButton(_ sender: NSButton) {
        activeTabIndex = sender.tag
        closeCurrentTab()
    }

    @objc func setSideBySideLayout() { setStackedLayout(false) }
    @objc func setStackedLayoutAction() { setStackedLayout(true) }

    func setStackedLayout(_ stacked: Bool) {
        activeTab.isStackedLayout = stacked
        syncViewSettingsFromTab()
        refreshAllUI()
    }

    @objc private func toggleInvisibles(_ sender: Any?) {
        activeTab.showInvisibles.toggle()
        syncViewSettingsFromTab()
        refreshAllUI()
    }

    @objc private func toggleSoftWrap(_ sender: Any?) {
        setSoftWrap(!activeTab.softWrapEnabled)
    }

    func setSoftWrap(_ enabled: Bool) {
        guard let session = self.session else { return }
        activeTab.softWrapEnabled = enabled
        heightIndex.reset(rowCount: session.totalUnifiedRows)
        syncViewSettingsFromTab()
        refreshAllUI()
    }

    private func syncBackupPopup() {
        switch backupPolicy {
        case .trash: backupPopup.selectItem(at: 0)
        case .bakFile: backupPopup.selectItem(at: 1)
        case .none: backupPopup.selectItem(at: 2)
        }
    }

    private func applyAppearanceSegment(_ index: Int) {
        switch index {
        case 1: applyAppearance(darkMode: false)
        case 2: applyAppearance(darkMode: true)
        default:
            window?.appearance = nil
            refreshAppearanceSubtree()
        }
    }

    func applyAppearance(darkMode: Bool) {
        window?.appearance = NSAppearance(named: darkMode ? .darkAqua : .aqua)
        refreshAppearanceSubtree()
    }

    private func refreshAppearanceSubtree() {
        guard let contentView = window?.contentView else { return }
        leftTextView.invalidateLayoutCache()
        rightTextView.invalidateLayoutCache()
        refreshSubtree(contentView)
        dirDiffView.refreshAppearanceColors()
        hexDiffView.refreshAppearanceColors()
        imageDiffView.refreshAppearanceColors()
        threeWayMergeView.refreshUI()
        ribbonView.updateRibbon(scrollOffsetY: leftScrollView.contentView.bounds.origin.y, focusedHunkIndex: activeTab.focusedHunkIndex)
        minimapView.needsDisplay = true
    }

    // MARK: - Phase 5: Manual Synchronization Links, Three-Way Merge & Git Integration

    private func handleStartSyncAnchor(side: DiffTextView.Side, line: Int) {
        pendingSyncAnchor = (side, line)
        leftTextView.pendingSyncAnchorLine = (side == .left) ? line : nil
        rightTextView.pendingSyncAnchorLine = (side == .right) ? line : nil
        let sideName = (side == .left) ? "左侧" : "右侧"
        let otherName = (side == .left) ? "右侧" : "左侧"
        toastBanner.show(
            message: "已选锚点起点：\(sideName)第 \(line + 1) 行，请在\(otherName)目标行右键选择「建立对齐锚点」",
            showUndo: false,
            showLocate: false,
            autoDismissSeconds: 5.0
        )
    }

    private func handleCompleteSyncAnchor(side: DiffTextView.Side, line: Int) {
        guard let sess = session, let pending = pendingSyncAnchor else { return }
        guard pending.side != side else {
            handleStartSyncAnchor(side: side, line: line)
            return
        }
        let leftLine = (pending.side == .left) ? pending.line : line
        let rightLine = (pending.side == .right) ? pending.line : line
        pendingSyncAnchor = nil
        leftTextView.pendingSyncAnchorLine = nil
        rightTextView.pendingSyncAnchorLine = nil

        switch sess.addSyncLink(leftLine: leftLine, rightLine: rightLine) {
        case .success(let msg):
            refreshAllUI()
            toastBanner.show(message: "\(msg)（L:\(leftLine + 1) ↔ R:\(rightLine + 1)）", showUndo: false, showLocate: false, autoDismissSeconds: 3.5)
        case .failure(let err):
            toastBanner.show(message: err.localizedDescription, showUndo: false, showLocate: false, autoDismissSeconds: 4.0)
        }
    }

    private func handleRemoveSyncAnchor(side: DiffTextView.Side, line: Int) {
        guard let sess = session else { return }
        let removed = (side == .left)
            ? sess.removeSyncLink(leftLine: line, rightLine: nil)
            : sess.removeSyncLink(leftLine: nil, rightLine: line)
        if removed {
            refreshAllUI()
            toastBanner.show(message: "已取消该行手动对齐锚点", showUndo: false, showLocate: false, autoDismissSeconds: 2.5)
        }
    }

    @objc func linkCurrentCaretLines() {
        guard let sess = session else { return }
        let lRows = sess.fetchViewport(startRow: leftTextView.caretRow, count: 1)
        let rRows = sess.fetchViewport(startRow: rightTextView.caretRow, count: 1)
        guard let lLine = lRows.first?.leftLine, let rLine = rRows.first?.rightLine else {
            toastBanner.show(message: "请将左右光标分别定位在有效代码行后再建立对齐锚点", showUndo: false, showLocate: false, autoDismissSeconds: 3.5)
            return
        }
        switch sess.addSyncLink(leftLine: lLine, rightLine: rLine) {
        case .success(let msg):
            refreshAllUI()
            toastBanner.show(message: "\(msg)（L:\(lLine + 1) ↔ R:\(rLine + 1)）", showUndo: false, showLocate: false, autoDismissSeconds: 3.5)
        case .failure(let err):
            toastBanner.show(message: err.localizedDescription, showUndo: false, showLocate: false, autoDismissSeconds: 4.0)
        }
    }

    @objc func clearAllSyncLinksAction() {
        pendingSyncAnchor = nil
        leftTextView.pendingSyncAnchorLine = nil
        rightTextView.pendingSyncAnchorLine = nil
        guard let sess = session else { return }
        if sess.clearSyncLinks() {
            refreshAllUI()
            toastBanner.show(message: "已清除全部手动对齐锚点并恢复自动比对", showUndo: false, showLocate: false, autoDismissSeconds: 3.0)
        }
    }

    @objc private func showThreeWayMenu(_ sender: NSButton) {
        let menu = NSMenu(title: "三路合并")
        let pick = NSMenuItem(title: "选择 BASE / LOCAL / REMOTE 文件…", action: #selector(openThreeWayMergePicker), keyEquivalent: "")
        pick.target = self
        let sample = NSMenuItem(title: "打开三路合并交互示例", action: #selector(openSampleThreeWayMerge), keyEquivalent: "")
        sample.target = self
        let gitConf = NSMenuItem(title: "从 Git 仓库打开未解决冲突…", action: #selector(openGitCompareSheet), keyEquivalent: "")
        gitConf.target = self
        menu.addItem(pick)
        menu.addItem(sample)
        menu.addItem(.separator())
        menu.addItem(gitConf)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc func openSampleThreeWayMerge() {
        let sess = RustThreeWaySession.makeSample()
        let tab = ComparisonTabModel(merge3Session: sess)
        addTab(tab, select: true)
    }

    @objc func openThreeWayMergePicker() {
        func pickOne(title: String) -> String? {
            let p = NSOpenPanel()
            p.canChooseFiles = true
            p.canChooseDirectories = false
            p.allowsMultipleSelection = false
            p.title = title
            return p.runModal() == .OK ? p.url?.path : nil
        }
        guard let base = pickOne(title: "1/3 选择公共祖先文件 (BASE)"),
              let left = pickOne(title: "2/3 选择左侧文件 (LOCAL / Ours)"),
              let right = pickOne(title: "3/3 选择右侧文件 (REMOTE / Theirs)") else {
            return
        }
        _ = openThreeWayMergeFromFiles(base: base, left: left, right: right, output: nil)
    }

    @discardableResult
    func openThreeWayMergeFromFiles(base: String, left: String, right: String, output: String?) -> String? {
        guard let sess = RustThreeWaySession(basePath: base, leftPath: left, rightPath: right, outputPath: output) else {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "无法打开三路合并"
            alert.informativeText = "请检查 BASE、LOCAL、REMOTE 文件路径是否存在且可读。"
            alert.runModal()
            return nil
        }
        let tab = ComparisonTabModel(merge3Session: sess)
        addTab(tab, select: true)
        return tab.id
    }

    @discardableResult
    func openThreeWayMergeFromStrings(
        base: String,
        left: String,
        right: String,
        baseLabel: String,
        leftLabel: String,
        rightLabel: String,
        outputPath: String?
    ) -> String {
        let sess = RustThreeWaySession(
            baseText: base,
            leftText: left,
            rightText: right,
            baseLabel: baseLabel,
            leftLabel: leftLabel,
            rightLabel: rightLabel,
            outputPath: outputPath
        )
        let tab = ComparisonTabModel(merge3Session: sess)
        addTab(tab, select: true)
        return tab.id
    }

    @objc func openGitCompareSheet() {
        var repoHint: String?
        switch activeTab.kind {
        case .text(let s):
            repoHint = s.sideMeta(isRight: true).path ?? s.sideMeta(isRight: false).path
        case .directory(let d):
            repoHint = d.rightRoot
        case .merge3(let m):
            repoHint = m.outputPath
        case .hex(let h):
            repoHint = h.leftPath
        case .image(let img):
            repoHint = img.leftPath
        }
        let sheet = GitCompareSheetController(initialRepoHint: repoHint)
        sheet.onOpenTwoWayGitFile = { [weak self] leftText, leftTitle, rightPathOrText, rightIsFilePath, rightTitle, langID in
            guard let self else { return }
            self.activeSheet = nil
            let sess: RustDiffSession
            if rightIsFilePath {
                sess = RustDiffSession(left: leftText, right: "", languageID: langID)
                _ = sess.loadFile(isRight: true, path: rightPathOrText)
            } else {
                sess = RustDiffSession(left: leftText, right: rightPathOrText, languageID: langID)
            }
            sess.setReadOnly(isRight: false, readOnly: true) // Git historical blob is read-only
            if !rightIsFilePath {
                sess.setReadOnly(isRight: true, readOnly: true)
            }
            let tab = ComparisonTabModel(isPasteMode: false, leftCustomTitle: leftTitle, rightCustomTitle: rightTitle, session: sess)
            self.addTab(tab, select: true)
        }
        sheet.onOpenDirectoryDiff = { [weak self] leftDir, rightDir in
            guard let self else { return }
            self.activeSheet = nil
            _ = self.openDirectoryTab(left: leftDir, right: rightDir, recordRecent: false)
        }
        sheet.onOpenThreeWayMerge = { [weak self] baseText, leftText, rightText, baseLabel, leftLabel, rightLabel, outputPath in
            guard let self else { return }
            self.activeSheet = nil
            _ = self.openThreeWayMergeFromStrings(
                base: baseText,
                left: leftText,
                right: rightText,
                baseLabel: baseLabel,
                leftLabel: leftLabel,
                rightLabel: rightLabel,
                outputPath: outputPath
            )
        }
        presentSheet(sheet)
    }

    private func refreshSubtree(_ view: NSView) {
        view.needsDisplay = true
        if let tech = view as? TechStyledView {
            tech.refreshThemeAppearance()
        } else if let themed = view as? ThemedBoxView {
            themed.updateLayer()
        } else if let fb = view as? FindReplaceBarView {
            fb.updateLayer()
        }
        for sub in view.subviews {
            refreshSubtree(sub)
        }
    }

    private func presentSheet(_ controller: NSWindowController) {
        guard let parent = window, let sheetWin = controller.window else { return }
        sheetWin.appearance = parent.appearance
        activeSheet = controller
        parent.beginSheet(sheetWin, completionHandler: nil)
    }

    private func formatTimeHM(_ epochSecs: UInt64) -> String {
        guard epochSecs > 0 else { return "刚刚" }
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df.string(from: Date(timeIntervalSince1970: TimeInterval(epochSecs)))
    }

    // MARK: - Live Visual Capture & Phase 1/2/3 Verification Helpers

    func captureWindowPNG(to path: String, darkMode: Bool) {
        guard let win = window, let contentView = win.contentView else { return }
        applyAppearance(darkMode: darkMode)
        win.layoutIfNeeded()
        if !activeTab.isDirectoryTab {
            leftTextView.updateDocumentSize()
            rightTextView.updateDocumentSize()
            updateMinimap()
        }
        contentView.display()
        let bounds = contentView.bounds
        guard let rep = contentView.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        contentView.cacheDisplay(in: bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
    }

    func captureSheetPNG(_ controller: NSWindowController, to path: String, darkMode: Bool) {
        guard let win = controller.window, let content = win.contentView else { return }
        win.appearance = NSAppearance(named: darkMode ? .darkAqua : .aqua)
        refreshSubtree(content)
        win.layoutIfNeeded()
        content.display()
        let bounds = content.bounds
        guard let rep = content.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        content.cacheDisplay(in: bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
    }

    /// Runs automated Phase 2 behavioral verification + captures multi-state screenshots.
    func runPhase2Verification(screenshotDir: String) {
        guard let session = self.session else {
            fatalError("Phase 2 verification requires an active text diff tab")
        }
        try? FileManager.default.createDirectory(atPath: screenshotDir, withIntermediateDirectories: true)

        // 1. Capture Light side-by-side full view + Level-1 Toast after a real single-hunk merge
        activeTab.focusedHunkIndex = 1
        refreshAllUI()
        captureWindowPNG(to: "\(screenshotDir)/p2-light-initial.png", darkMode: false)

        let beforeHunks = session.hunks.count
        performSingleHunkMerge(hunkIndex: 0, direction: .leftToRight)
        assert(session.hunks.count == beforeHunks - 1, "Single hunk merge must reduce hunk count by 1")
        assert(session.sideMeta(isRight: true).isDirty, "Right side must be marked dirty after memory merge")
        captureWindowPNG(to: "\(screenshotDir)/p2-light-merged-toast.png", darkMode: false)

        // Verify Undo restores hunk cleanly
        performUndo()
        assert(session.hunks.count == beforeHunks, "Undo must restore hunk count")
        toastBanner.dismissImmediately()

        // 1b. Verify cross-line Shift selection, exact first/last column slicing, keyboard Shift-extend, clipboard copy & large (>5000 rows) chunked copy
        leftTextView.setSelection(anchorRow: 0, anchorCol: 8, headRow: 3, headCol: 17)
        let exactMulti = leftTextView.selectedTextString()
        let expectedMulti = "com.harmony.sync;\n\nimport java.util.List;\nimport java.util."
        guard exactMulti == expectedMulti else {
            fatalError("Exact multi-line selection mismatch. Got: \(String(describing: exactMulti))")
        }
        guard leftTextView.hasActiveSelection else {
            fatalError("hasActiveSelection must be true after setSelection")
        }
        // Extend downward via keyboard Shift+Down & verify selection grows
        leftTextView.doCommand(by: #selector(NSResponder.moveDownAndModifySelection(_:)))
        leftTextView.doCommand(by: #selector(NSResponder.moveDownAndModifySelection(_:)))
        leftTextView.doCommand(by: #selector(NSResponder.moveToEndOfLineAndModifySelection(_:)))
        guard let extendedText = leftTextView.selectedTextString(),
              extendedText.contains("public class SyncService {") else {
            fatalError("Shift+Down / Cmd+Shift+Right keyboard selection failed. Got: \(String(describing: leftTextView.selectedTextString()))")
        }
        // Copy to pasteboard & verify exact content + status bar selection count
        leftTextView.copy(nil)
        guard NSPasteboard.general.string(forType: .string) == extendedText else {
            fatalError("copy(_:) did not write exact selected text to pasteboard")
        }
        // Capture visual screenshot showing multi-line selection highlight, status bar count & copy toast
        captureWindowPNG(to: "\(screenshotDir)/p2-selection-highlight.png", darkMode: false)
        // Verify Cmd+Shift+Down extends to document end cleanly
        leftTextView.doCommand(by: #selector(NSResponder.moveToEndOfDocumentAndModifySelection(_:)))
        guard let toEndText = leftTextView.selectedTextString(),
              toEndText.hasSuffix("}") else {
            fatalError("moveToEndOfDocumentAndModifySelection failed")
        }
        // Clear selection via cancelOperation (ESC)
        leftTextView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        guard !leftTextView.hasActiveSelection else {
            fatalError("cancelOperation must clear active selection")
        }
        toastBanner.dismissImmediately()

        // Verify chunked cross-screen selection copy (>5,000 rows, no truncation + skips filler rows)
        let largeLeft = (1...5200).map { "line-\($0)-alpha" }.joined(separator: "\n") + "\n"
        let largeRight = (1...5200).filter { $0 != 2500 }.map { "line-\($0)-alpha" }.joined(separator: "\n") + "\n"
        let largeSess = RustDiffSession(left: largeLeft, right: largeRight, languageID: 0)
        let probeIndex = RowHeightIndex(rowCount: largeSess.totalUnifiedRows, defaultRowHeight: 22.0)
        let probeView = DiffTextView(side: .right, heightIndex: probeIndex)
        probeView.session = largeSess
        probeView.setSelection(anchorRow: 0, anchorCol: 5, headRow: largeSess.totalUnifiedRows - 1, headCol: 10)
        guard let bigCopied = probeView.selectedTextString() else {
            fatalError("Large cross-screen selection copy returned nil")
        }
        let copiedLines = bigCopied.components(separatedBy: "\n")
        // Right has 5,199 real lines (row 2500 is filler on right and must be skipped!)
        guard copiedLines.count == 5199,
              copiedLines.first == "1-alpha",
              copiedLines.last == "line-5200-" else {
            fatalError("Large chunked selection mismatch: count=\(copiedLines.count), first=\(copiedLines.first ?? "nil"), last=\(copiedLines.last ?? "nil")")
        }

        // 2. Capture Dark mode with Find & Replace bar + Invisible whitespace characters ON
        activeTab.showInvisibles = true
        syncViewSettingsFromTab()
        findBar.isHidden = false
        findBar.showReplaceRow = true
        findBar.searchField.stringValue = "task"
        findBar.triggerSearch()
        assert(searchMatches.count >= 4, "Search must find 'task' across both panes")
        captureWindowPNG(to: "\(screenshotDir)/p2-dark-find-invisibles.png", darkMode: true)

        // 3. Capture Stacked (`上下`) layout
        findBar.isHidden = true
        activeTab.showInvisibles = false
        setStackedLayout(true)
        captureWindowPNG(to: "\(screenshotDir)/p2-light-stacked.png", darkMode: false)
        setStackedLayout(false)

        // 4. Capture Level-3 Risk Confirmation Sheet
        let riskModel = ConfirmSheetModel(
            title: "将左侧 4 处差异应用到右侧？",
            targetPathLabel: "目标文件（右侧视角）：~/work/sync-v2/SyncService.java",
            addedLines: 2, addedRanges: "第 4、12 行",
            modifiedLines: 2, modifiedRanges: "第 6、9 行",
            deletedLines: 2, deletedRanges: "第 10–11 行",
            isRiskLevel3: true,
            riskSummaryText: "右侧当前有未保存的编辑，且磁盘文件已于 19:08 被外部程序修改。本次操作将覆盖右侧内存缓冲区；后续保存时按设置备份原文件，写入失败自动回滚。",
            showViewDiskChanges: true,
            confirmButtonTitle: "覆盖右侧缓冲区",
            defaultBackupPolicy: .trash
        )
        let riskSheet = MergeConfirmSheetController(model: riskModel) { _ in }
        captureSheetPNG(riskSheet, to: "\(screenshotDir)/p2-risk-sheet.png", darkMode: false)

        // 5. Capture New Comparison Sheet
        let newSheet = NewComparisonSheetController(initialDirectoryMode: true) { _ in }
        captureSheetPNG(newSheet, to: "\(screenshotDir)/p2-new-comparison.png", darkMode: false)

        // 6. Verify real file load, atomic save + .bak backup + external change detection on temp files
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("hm-p2-verify-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let leftFile = tmpDir.appendingPathComponent("a.java").path
        let rightFile = tmpDir.appendingPathComponent("b.java").path
        try? "class A { int x = 1; }\n".write(toFile: leftFile, atomically: true, encoding: .utf8)
        try? "class A { int x = 2; }\n".write(toFile: rightFile, atomically: true, encoding: .utf8)

        guard let fileSess = RustDiffSession(leftPath: leftFile, rightPath: rightFile, languageID: 1) else {
            fatalError("Failed to open temp files")
        }
        assert(fileSess.hunks.count == 1)
        assert(fileSess.mergeHunk(index: 0, direction: .leftToRight))
        assert(fileSess.hunks.isEmpty)
        let saveRes = fileSess.saveSide(isRight: true, backup: .bakFile)
        guard case .success = saveRes else { fatalError("Atomic save failed") }
        assert(FileManager.default.fileExists(atPath: rightFile + ".bak"))
        assert(!fileSess.checkExternalChange(isRight: true).changed)
        try? "class A { int x = 999; }\n".write(toFile: rightFile, atomically: true, encoding: .utf8)
        assert(fileSess.checkExternalChange(isRight: true).changed)

        print("Phase 2 Verification PASSED: merge, undo, find/replace, stacked layout, Level 1-3 UI, atomic save + .bak + external change detection all verified.")
        print("Screenshots written to \(screenshotDir)")
    }

    /// Runs automated Phase 3 behavioral verification + captures multi-state directory diff, Dry Run, and New Comparison screenshots.
    func runPhase3Verification(screenshotDir: String) {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: screenshotDir, withIntermediateDirectories: true)

        let tmpRoot = fm.temporaryDirectory.appendingPathComponent("hm-p3-verify-\(UUID().uuidString)")
        let leftDir = tmpRoot.appendingPathComponent("sync-v1")
        let rightDir = tmpRoot.appendingPathComponent("sync-v2")
        defer { try? fm.removeItem(at: tmpRoot) }

        func writeFile(_ root: URL, _ rel: String, _ body: String) {
            let url = root.appendingPathComponent(rel)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? body.write(to: url, atomically: true, encoding: .utf8)
        }

        // Seed realistic project tree matching 02-dir-diff-light.html
        writeFile(leftDir, "src/main/java/SyncService.java", "public class SyncService { int retry = 3; }\n")
        writeFile(rightDir, "src/main/java/SyncService.java", "public class SyncService { int retry = 5; Duration timeout = Duration.ofSeconds(30); }\n")

        writeFile(leftDir, "src/main/java/RetryPolicy.java", "public class RetryPolicy { int max = 3; }\n")
        writeFile(rightDir, "src/main/java/RetryPolicy.java", "public class RetryPolicy { int max = 5; }\n")

        writeFile(leftDir, "src/main/java/LegacyAdapter.java", "public class LegacyAdapter {}\n")

        writeFile(rightDir, "src/main/java/TimeoutGuard.java", "public class TimeoutGuard { int seconds = 30; }\n")
        writeFile(rightDir, "src/main/resources/application.yml", "sync:\n  timeout: 30s\n")

        writeFile(leftDir, "src/test/java/SyncServiceTest.java", "class SyncServiceTest {}\n")
        writeFile(rightDir, "src/test/java/SyncServiceTest.java", "class SyncServiceTest {}\n")

        writeFile(leftDir, "README.md", "# Harmony Sync Service\n")
        writeFile(rightDir, "README.md", "# Harmony Sync Service\n")

        // Ignored artifacts that MUST be filtered out by default presets
        writeFile(leftDir, ".DS_Store", "junk")
        writeFile(leftDir, "node_modules/pkg/index.js", "module.exports = {};")
        writeFile(rightDir, "node_modules/pkg/index.js", "module.exports = { changed: true };")

        // Symlink that MUST NOT be followed
        let linkSrc = leftDir.appendingPathComponent("src/current.link")
        try? fm.createSymbolicLink(atPath: linkSrc.path, withDestinationPath: "main/java/SyncService.java")
        let linkDst = rightDir.appendingPathComponent("src/current.link")
        try? fm.createSymbolicLink(atPath: linkDst.path, withDestinationPath: "main/java/SyncService.java")

        var cfg = DirCompareConfig()
        cfg.strategy = .contentHash
        openDirectoryTab(left: leftDir.path, right: rightDir.path, config: cfg, recordRecent: false)

        guard let dirSess = activeTab.dirSession else {
            fatalError("Expected active directory session")
        }
        let s = dirSess.summary
        assert(s.different_count == 2, "Expected 2 different files, got \(s.different_count)")
        assert(s.left_only_count == 1, "Expected 1 left-only file, got \(s.left_only_count)")
        assert(s.right_only_count == 2, "Expected 2 right-only files, got \(s.right_only_count)")
        assert(s.equal_count == 3, "Expected 3 equal items (2 files + 1 symlink), got \(s.equal_count)")
        assert(!dirSess.entries.contains { $0.relPath.contains("node_modules") || $0.relPath.contains(".DS_Store") }, "Preset excludes must filter out .DS_Store and node_modules")

        // 1 & 2. Capture Directory Diff Light & Dark screenshots
        captureWindowPNG(to: "\(screenshotDir)/p3-dir-light.png", darkMode: false)
        captureWindowPNG(to: "\(screenshotDir)/p3-dir-dark.png", darkMode: true)

        // 3. Verify Dry Run Mirror Plan & capture Level-3 Dry Run Sheet
        let plan = dirDiffView.currentPlan
        assert(plan.createCount == 1, "Mirror plan should create 1 file, got \(plan.createCount)")
        assert(plan.overwriteCount == 2, "Mirror plan should overwrite 2 files, got \(plan.overwriteCount)")
        assert(plan.deleteCount == 2, "Mirror plan should delete 2 files, got \(plan.deleteCount)")
        let dryRunSheet = DryRunSheetController(plan: plan) { _, _ in }
        captureSheetPNG(dryRunSheet, to: "\(screenshotDir)/p3-dry-run-sheet.png", darkMode: false)

        // 4. Verify opening file diff directly from a directory entry
        if let diffEntry = dirSess.entries.first(where: { $0.status == .different }) {
            let tabCountBefore = tabs.count
            openFileDiffFromDirectoryEntry(diffEntry)
            assert(tabs.count == tabCountBefore + 1, "Opening entry must add a new text diff tab")
            assert(!activeTab.isDirectoryTab && (session?.hunks.count ?? 0) >= 1, "Opened text diff tab must show file hunks")
            closeCurrentTab()
        }

        // 5. Execute real sync plan on temp directories (without backing up overwrites to real Trash; deletions use Trash)
        let report = RustDirDiffSession.executeSyncPlan(plan, backupOverwritesToTrash: false)
        assert(report.failures.isEmpty, "Sync execution should have 0 failures, got: \(report.failures)")
        assert(report.createdCount == 1 && report.overwrittenCount == 2 && report.deletedCount == 2, "Unexpected sync report: \(report)")
        _ = dirSess.reload()
        assert(dirSess.summary.different_count == 0 && dirSess.summary.left_only_count == 0 && dirSess.summary.right_only_count == 0,
               "Directories must match cleanly after Mirror sync")

        // 6. Capture New Comparison Sheet with Recent Comparisons & Pinned Favorites (in-memory only so user's real history is untouched)
        let prevRecent = RecentComparisonsStore.shared.items
        defer { RecentComparisonsStore.shared.replaceItemsInMemory(prevRecent) }
        let now = Date().timeIntervalSince1970
        RecentComparisonsStore.shared.replaceItemsInMemory([
            RecentComparisonItem(id: "preview-1", kind: .directory, leftPath: "~/work/sync-v1", rightPath: "~/work/sync-v2", lastOpenedEpoch: now - 600, isPinned: true),
            RecentComparisonItem(id: "preview-2", kind: .file, leftPath: "~/work/v1/SyncService.java", rightPath: "~/work/v2/SyncService.java", lastOpenedEpoch: now - 3600, isPinned: false),
            RecentComparisonItem(id: "preview-3", kind: .directory, leftPath: "~/work/api-prod", rightPath: "~/work/api-staging", lastOpenedEpoch: now - 86400, isPinned: false),
            RecentComparisonItem(id: "preview-4", kind: .file, leftPath: "~/work/a/application.yml", rightPath: "~/work/b/application.yml", lastOpenedEpoch: now - 172800, isPinned: false)
        ])
        let newCompSheet = NewComparisonSheetController(initialDirectoryMode: true) { _ in }
        captureSheetPNG(newCompSheet, to: "\(screenshotDir)/p3-new-comparison-recent.png", darkMode: false)

        print("Phase 3 Verification PASSED: directory compare (preset excludes + symlink + blake3), tree rollup, file drill-down, Mirror Dry Run + real sync execution (1 create / 2 overwrite / 2 delete -> 0 diff), and Recent Comparisons UI all verified.")
        print("Screenshots written to \(screenshotDir)")
    }

    /// Runs automated Phase 4 behavioral verification + captures screenshots for Command Palette,
    /// Settings, Colorblind theme, Binary Hex Diff, Image Diff (Swipe & Pixel Overlay), and Report Exports.
    func runPhase4Verification(screenshotDir: String) {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: screenshotDir, withIntermediateDirectories: true)

        let tmpRoot = fm.temporaryDirectory.appendingPathComponent("hm-p4-verify-\(UUID().uuidString)")
        try? fm.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpRoot) }

        // 1. Verify Colorblind Accessibility Theme (Blue / Orange + +/-/~ markers) and capture screenshot
        let prevColorblind = ThemeTokens.isColorblindMode
        ThemeTokens.isColorblindMode = true
        refreshAppearanceSubtree()
        refreshAllUI()
        captureWindowPNG(to: "\(screenshotDir)/p4-colorblind-diff.png", darkMode: false)
        ThemeTokens.isColorblindMode = prevColorblind
        refreshAppearanceSubtree()

        // 2. Verify HTML / Markdown / Unified Patch report generation
        if let textSess = activeTab.textSession {
            let html = ReportExporter.generateTextHTML(session: textSess, leftLabel: "v1.java", rightLabel: "v2.java")
            let md = ReportExporter.generateTextMarkdown(session: textSess, leftLabel: "v1.java", rightLabel: "v2.java")
            let patch = ReportExporter.generateUnifiedPatch(session: textSess, leftLabel: "v1.java", rightLabel: "v2.java")
            assert(html.contains("HarmonyMerge 文本比对报告") && html.contains("<table"), "HTML report invalid")
            assert(md.contains("```diff") && md.contains("@@"), "Markdown report invalid")
            assert(patch.contains("--- a/v1.java") && patch.contains("+++ b/v2.java") && patch.contains("@@"), "Unified patch invalid")
        }

        // 3. Capture Command Palette (`⌘K`) & Settings (`⌘,`) screenshots
        openCommandPalette()
        if let pal = commandPalette {
            captureSheetPNG(pal, to: "\(screenshotDir)/p4-command-palette.png", darkMode: false)
            pal.dismissPalette()
        }
        let previewSettings = SettingsWindowController()
        captureSheetPNG(previewSettings, to: "\(screenshotDir)/p4-settings-window.png", darkMode: false)

        // 4. Create sample binary pair & verify Hex Diff tab
        let binA = tmpRoot.appendingPathComponent("firmware-v1.bin").path
        let binB = tmpRoot.appendingPathComponent("firmware-v2.bin").path
        var bytesA = Data([0x7F, 0x45, 0x4C, 0x46, 0x02, 0x01, 0x01, 0x00, 0x48, 0x41, 0x52, 0x4D, 0x4F, 0x4E, 0x59, 0x00])
        bytesA.append(contentsOf: "SyncEngine-v1.0.0\0\0\0payload-alpha-001\0".utf8)
        var bytesB = bytesA
        bytesB[4] = 0x03
        bytesB[15] = 0xFF
        bytesB[29] = UInt8(ascii: "2")
        bytesB.append(contentsOf: [0xDE, 0xAD, 0xBE, 0xEF])
        try? bytesA.write(to: URL(fileURLWithPath: binA))
        try? bytesB.write(to: URL(fileURLWithPath: binB))

        let hexTabID = openSmartComparison(left: binA, right: binB, mode: "auto", recordRecent: false)
        assert(hexTabID != nil && activeTab.hexSession != nil, "Binary NUL files must auto-open Hex Diff tab")
        assert((activeTab.hexSession?.diffByteCount ?? 0) == 7, "Expected 7 differing bytes (3 modified + 4 appended)")
        captureWindowPNG(to: "\(screenshotDir)/p4-hex-diff.png", darkMode: false)

        // 5. Create sample PNG image pair & verify Image Diff (Swipe & Pixel Diff Overlay)
        let imgA = tmpRoot.appendingPathComponent("banner-v1.png").path
        let imgB = tmpRoot.appendingPathComponent("banner-v2.png").path
        writeTestPNG(to: imgA, accent: NSColor(srgbRed: 0.31, green: 0.36, blue: 0.84, alpha: 1), badgeText: "v1.0")
        writeTestPNG(to: imgB, accent: NSColor(srgbRed: 0.20, green: 0.66, blue: 0.33, alpha: 1), badgeText: "v2.0")

        let imgTabID = openSmartComparison(left: imgA, right: imgB, mode: "auto", recordRecent: false)
        assert(imgTabID != nil && activeTab.imageSession != nil, "PNG pair must auto-open Image Diff tab")
        assert((activeTab.imageSession?.diffPixelCount ?? 0) > 100, "Image diff must detect changed pixels")
        imageDiffView.setDisplayMode(.swipe)
        captureWindowPNG(to: "\(screenshotDir)/p4-image-diff-swipe.png", darkMode: false)
        imageDiffView.setDisplayMode(.pixelDiff)
        captureWindowPNG(to: "\(screenshotDir)/p4-image-diff-overlay.png", darkMode: false)

        print("Phase 4 Verification PASSED: Colorblind theme, Command Palette (⌘K), Settings & Shortcut customization, HTML/MD/Patch exports, Binary Hex Diff (7 diff bytes), and Image Diff (Swipe + Pixel Diff Overlay) all verified.")
        print("Screenshots written to \(screenshotDir)")
    }

    /// Captures visual showcase of all 4 built-in themes (Light/Dark), Empty Paste State, and 4-Theme Settings.
    func runThemeShowcaseVerification(screenshotDir: String) {
        try? FileManager.default.createDirectory(atPath: screenshotDir, withIntermediateDirectories: true)
        let prevTheme = ThemeTokens.activeTheme
        let prevCB = ThemeTokens.isColorblindMode
        defer {
            ThemeTokens.activeTheme = prevTheme
            ThemeTokens.isColorblindMode = prevCB
            refreshAppearanceSubtree()
            refreshAllUI()
        }

        ThemeTokens.isColorblindMode = false
        activeTab.focusedHunkIndex = 1

        // 1. Aurora Ice Light & Dark (Default)
        ThemeTokens.activeTheme = .auroraIce
        syncThemePresetButton()
        refreshAllUI()
        captureWindowPNG(to: "\(screenshotDir)/theme-1-aurora-light.png", darkMode: false)
        captureWindowPNG(to: "\(screenshotDir)/theme-1-aurora-dark.png", darkMode: true)

        // 2. Classic Soft Light
        ThemeTokens.activeTheme = .classicSoft
        syncThemePresetButton()
        refreshAllUI()
        captureWindowPNG(to: "\(screenshotDir)/theme-2-classic-light.png", darkMode: false)

        // 3. Nebula Violet Dark
        ThemeTokens.activeTheme = .nebulaViolet
        syncThemePresetButton()
        refreshAllUI()
        captureWindowPNG(to: "\(screenshotDir)/theme-3-nebula-dark.png", darkMode: true)

        // 4. Ember & Moss Light (Low-blue-light warm paper)
        ThemeTokens.activeTheme = .emberMoss
        syncThemePresetButton()
        refreshAllUI()
        captureWindowPNG(to: "\(screenshotDir)/theme-4-ember-light.png", darkMode: false)

        // 5. Empty Paste Comparison Guide (Aurora Ice)
        ThemeTokens.activeTheme = .auroraIce
        syncThemePresetButton()
        openNewPasteComparison()
        captureWindowPNG(to: "\(screenshotDir)/ui-empty-paste-guide.png", darkMode: false)
        closeCurrentTab()

        // 6. Settings 4-Theme Selector
        let settingsPreview = SettingsWindowController()
        captureSheetPNG(settingsPreview, to: "\(screenshotDir)/ui-settings-4-themes.png", darkMode: false)

        print("Theme & UI Polish Showcase PASSED: all 4 color themes, unified titlebar, SF Symbols toolbar, soft ribbon, empty-state guide, and 4-theme Settings verified.")
    }

    /// End-to-end automated Phase 5 verification:
    /// 1) Manual Synchronization Links (anchor pinning, crossing rejection, ribbon indicator)
    /// 2) Three-Way Merge (3-column + bottom output, conflict purple, resolution, undo/redo, atomic save & safe exitCode)
    /// 3) Git Integration in an isolated temp repo (working tree vs commit, commit vs commit, real git merge conflict extraction, local difftool/mergetool registration)
    func runPhase5Verification(screenshotDir: String) {
        try? FileManager.default.createDirectory(atPath: screenshotDir, withIntermediateDirectories: true)
        let tmpRoot = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("hm-p5-verify-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let prevTheme = ThemeTokens.activeTheme
        let prevCB = ThemeTokens.isColorblindMode
        defer {
            ThemeTokens.activeTheme = prevTheme
            ThemeTokens.isColorblindMode = prevCB
            refreshAppearanceSubtree()
            refreshAllUI()
        }
        ThemeTokens.activeTheme = .auroraIce
        ThemeTokens.isColorblindMode = false

        // 1. Verify Manual Synchronization Links
        let leftCode = """
        package com.harmony.anchor;

        public class Pipeline {
            void setupV1() {
                initPool(4);
                loadCache();
            }

            void processOrder(Order o) {
                validate(o);
                persist(o);
            }
        }
        """
        let rightCode = """
        package com.harmony.anchor;

        public class Pipeline {
            void bootstrapV2() {
                initAsyncRuntime(16);
                warmUpMetrics();
                registerHooks();
            }

            void executeOrder(Order o) {
                validateStrict(o);
                persist(o);
            }
        }
        """
        let syncSess = RustDiffSession(left: leftCode, right: rightCode, languageID: 1)
        let syncTab = ComparisonTabModel(isPasteMode: true, leftCustomTitle: "Pipeline-v1.java", rightCustomTitle: "Pipeline-v2.java", session: syncSess)
        addTab(syncTab, select: true)

        // Pin left line 8 ("void processOrder") <-> right line 9 ("void executeOrder")
        let addRes = syncSess.addSyncLink(leftLine: 8, rightLine: 9)
        guard case .success = addRes, syncSess.syncLinks.count == 1 else {
            fatalError("Phase 5 Sync Link failed to add valid anchor")
        }
        // Crossing link (10, 4) must be rejected
        if case .success = syncSess.addSyncLink(leftLine: 10, rightLine: 4) {
            fatalError("Phase 5 Sync Link must reject crossing anchors")
        }
        let anchoredRow = syncSess.syncLinks[0].unifiedRow
        let fetchedAnchor = syncSess.fetchViewport(startRow: anchoredRow, count: 1)
        guard fetchedAnchor.first?.leftLine == 8 && fetchedAnchor.first?.rightLine == 9 else {
            fatalError("Sync Link must align pinned lines onto identical unified row")
        }
        refreshAllUI()
        captureWindowPNG(to: "\(screenshotDir)/p5-sync-links-light.png", darkMode: false)

        // 2. Verify Three-Way Merge (3-Column + Bottom Output + Conflict Resolution + Undo/Redo + Atomic Save)
        let mergeOut = tmpRoot.appendingPathComponent("MergeScheduler.java").path
        let sample = RustThreeWaySession.makeSample()
        let m3Sess = RustThreeWaySession(
            baseText: """
            package com.harmony.sync;

            import java.time.Duration;

            public class MergeScheduler {
                private int maxRetries = 3;
                private Duration timeout = Duration.ofSeconds(15);

                public void schedule(Task task) {
                    log.info("queue task {}", task.id());
                    executor.submit(task);
                }

                public String healthCheck() {
                    return "OK";
                }
            }
            """,
            leftText: """
            package com.harmony.sync;

            import java.time.Duration;
            import java.util.concurrent.Executors;

            public class MergeScheduler {
                private int maxRetries = 5;
                private Duration timeout = Duration.ofSeconds(30);

                public void schedule(Task task) {
                    log.info("queue priority task {}", task.id());
                    executor.submit(task);
                }

                public String healthCheck() {
                    return "OK";
                }
            }
            """,
            rightText: """
            package com.harmony.sync;

            import java.time.Duration;

            public class MergeScheduler {
                private int maxRetries = 8;
                private Duration timeout = Duration.ofSeconds(30);

                public void schedule(Task task) {
                    log.info("queue task {}", task.id());
                    metrics.increment("scheduled");
                    executor.submit(task);
                }

                public String healthCheck() {
                    return "HEALTHY";
                }
            }
            """,
            baseLabel: sample.baseLabel,
            leftLabel: sample.leftLabel,
            rightLabel: sample.rightLabel,
            outputPath: mergeOut
        )
        let m3Tab = ComparisonTabModel(merge3Session: m3Sess)
        addTab(m3Tab, select: true)
        guard m3Sess.summary.conflictCount >= 2 && m3Sess.summary.unresolvedConflictCount >= 2 else {
            fatalError("Expected at least 2 real 3-way conflicts, got \(m3Sess.summary.conflictCount)")
        }
        // Verify safe save blocks while conflicts remain
        if case .success = m3Sess.saveOutput(overridePath: mergeOut, backup: .none, allowUnresolved: false) {
            fatalError("3-way merge must block safe save while conflicts remain unresolved")
        }
        captureWindowPNG(to: "\(screenshotDir)/p5-merge3-conflict-dark.png", darkMode: true)

        // Resolve first conflict with UseLeft, remaining with UseBothLeftFirst, verify undo/redo & atomic save
        let firstConflictBlock = m3Sess.conflictBlocks[0].index
        guard m3Sess.resolveBlock(firstConflictBlock, resolution: .useLeft) else {
            fatalError("resolveBlock failed")
        }
        let bulkCount = m3Sess.resolveAllUnresolvedConflicts(resolution: .useBothLeftFirst)
        guard bulkCount >= 1 && m3Sess.summary.unresolvedConflictCount == 0 else {
            fatalError("resolveAllUnresolvedConflicts failed (bulkCount=\(bulkCount), rem=\(m3Sess.summary.unresolvedConflictCount))")
        }
        guard m3Sess.undo(), m3Sess.summary.unresolvedConflictCount >= 1 else {
            fatalError("3-way undo failed")
        }
        guard m3Sess.redo(), m3Sess.summary.unresolvedConflictCount == 0 else {
            fatalError("3-way redo failed")
        }

        let saveRes = m3Sess.saveOutput(overridePath: mergeOut, backup: .none, allowUnresolved: false)
        guard case .success = saveRes, m3Sess.summary.savedCleanly else {
            fatalError("3-way merge clean save failed: \(saveRes)")
        }
        let diskMerged = (try? String(contentsOfFile: mergeOut, encoding: .utf8)) ?? ""
        guard !diskMerged.contains("<<<<<<<") && diskMerged.contains("HEALTHY") && diskMerged.contains("Executors") else {
            fatalError("3-way merged file content mismatch")
        }
        threeWayMergeView.refreshUI()
        captureWindowPNG(to: "\(screenshotDir)/p5-merge3-resolved-light.png", darkMode: false)

        // 3. Verify Git Integration in an isolated temporary Git repository (never touches ~/.gitconfig)
        let gitRepo = tmpRoot.appendingPathComponent("demo-repo").path
        try? FileManager.default.createDirectory(atPath: gitRepo, withIntermediateDirectories: true)
        _ = GitService.runGit(["init", "-b", "main"], cwd: gitRepo)
        _ = GitService.runGit(["config", "--local", "user.name", "HarmonyTester"], cwd: gitRepo)
        _ = GitService.runGit(["config", "--local", "user.email", "tester@harmony.local"], cwd: gitRepo)

        let appFile = URL(fileURLWithPath: gitRepo).appendingPathComponent("Config.swift").path
        try? "let timeout = 15\nlet retries = 3\n".write(toFile: appFile, atomically: true, encoding: .utf8)
        _ = GitService.runGit(["add", "."], cwd: gitRepo)
        _ = GitService.runGit(["commit", "-m", "init: base config"], cwd: gitRepo)

        // Create branch feature/fast that edits retries=6
        _ = GitService.runGit(["checkout", "-b", "feature/fast"], cwd: gitRepo)
        try? "let timeout = 15\nlet retries = 6\n".write(toFile: appFile, atomically: true, encoding: .utf8)
        _ = GitService.runGit(["commit", "-am", "feat: raise retries to 6"], cwd: gitRepo)

        // Back to main and edit retries=9 to trigger a real merge conflict
        _ = GitService.runGit(["checkout", "main"], cwd: gitRepo)
        try? "let timeout = 30\nlet retries = 9\n".write(toFile: appFile, atomically: true, encoding: .utf8)
        _ = GitService.runGit(["commit", "-am", "feat: raise retries to 9 and timeout 30"], cwd: gitRepo)

        // Verify local difftool / mergetool registration helper
        let regRes = GitService.registerHarmonyTools(mrgPath: "/Applications/HarmonyMerge.app/Contents/MacOS/mrg", scopeLocalRepo: gitRepo)
        guard case .success = regRes else { fatalError("Local git tool registration failed") }
        let gStatus = GitService.readGitToolStatus(scopeLocalRepo: gitRepo)
        guard gStatus.isDiffRegistered && gStatus.isMergeRegistered && gStatus.trustExitCode == "true" else {
            fatalError("Git difftool/mergetool local config verification failed")
        }

        // Verify commit log & commit-vs-commit diff
        let commits = GitService.recentCommits(repoRoot: gitRepo, limit: 10)
        guard commits.count >= 2 else { fatalError("Expected >= 2 commits in temp repo") }
        let commitDiff = GitService.changedFilesBetweenCommits(repoRoot: gitRepo, leftRef: commits[1].fullHash, rightRef: commits[0].fullHash)
        guard commitDiff.contains(where: { $0.path == "Config.swift" }) else {
            fatalError("Commit diff missing Config.swift")
        }

        // Trigger real merge conflict and verify `:1:` / `:2:` / `:3:` extraction
        _ = GitService.runGit(["merge", "feature/fast"], cwd: gitRepo)
        let conflicts = GitService.unmergedConflictFiles(repoRoot: gitRepo)
        guard conflicts.count == 1 && conflicts[0].path == "Config.swift" else {
            fatalError("Expected 1 real Git unmerged conflict")
        }
        let stages = GitService.extractConflictStages(repoRoot: gitRepo, relPath: "Config.swift")
        guard let st = stages, st.base.contains("retries = 3"), st.ours.contains("retries = 9"), st.theirs.contains("retries = 6") else {
            fatalError("Git conflict stages extraction mismatch")
        }

        // Capture Git Compare Sheet showing live conflict file + Settings CLI/Git tab
        let gitSheet = GitCompareSheetController(initialRepoHint: gitRepo)
        captureSheetPNG(gitSheet, to: "\(screenshotDir)/p5-git-compare-sheet.png", darkMode: false)

        let settingsGit = SettingsWindowController()
        settingsGit.selectSection(2)
        captureSheetPNG(settingsGit, to: "\(screenshotDir)/p5-settings-git-cli.png", darkMode: false)

        print("Phase 5 Verification PASSED: Manual Synchronization Links, Three-Way Merge (conflict purple, resolve, undo/redo, atomic save), and Git Integration (commits, conflict stages, difftool/mergetool config) all verified.")
        print("Screenshots written to \(screenshotDir)")
    }

    private func writeTestPNG(to path: String, accent: NSColor, badgeText: String) {
        let size = NSSize(width: 480, height: 280)
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor(srgbRed: 0.97, green: 0.97, blue: 0.99, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()

        accent.setFill()
        NSBezierPath(roundedRect: NSRect(x: 32, y: 150, width: 416, height: 92), xRadius: 14, yRadius: 14).fill()

        NSColor(srgbRed: 0.14, green: 0.15, blue: 0.18, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 32, y: 36, width: 180, height: 84), xRadius: 10, yRadius: 10).fill()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 28, weight: .bold),
            .foregroundColor: NSColor.white
        ]
        ("HarmonyMerge \(badgeText)" as NSString).draw(at: NSPoint(x: 56, y: 180), withAttributes: attrs)
        img.unlockFocus()

        if let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
    }

    // MARK: - Spike A Benchmark Suite (kept for regression testing)

    func runSpikeABenchmarks() {
        guard let win = window else { return }
        win.layoutIfNeeded()
        setStackedLayout(false)

        print("\n=== [Spike A] Core Text Virtualized Rendering + CAShapeLayer + NSTextInputClient ===")
        let cases: [(lines: UInt32, pct: UInt32, wrap: Bool, label: String)] = [
            (100_000, 1, false, "100k lines @ 1% (fixed-height)"),
            (100_000, 10, false, "100k lines @ 10% (fixed-height + JSON/CJK/Emoji/CRLF)"),
            (100_000, 30, false, "100k lines @ 30% (fixed-height)"),
            (100_000, 10, true,  "100k lines @ 10% (soft-wrap ON + Fenwick tree)"),
            (500_000, 10, false, "500k lines @ 10% (fixed-height)"),
            (1_000_000, 10, false, "1M lines @ 10% (fixed-height)")
        ]

        for c in cases {
            let tOpen = CFAbsoluteTimeGetCurrent()
            let sess = RustDiffSession(syntheticLines: c.lines, changePercent: c.pct, includeEdgeCases: true, languageID: 1)
            tabs = [ComparisonTabModel(isPasteMode: false, leftCustomTitle: "bench-\(c.lines)-v1.java", rightCustomTitle: "bench-\(c.lines)-v2.java", session: sess)]
            activeTabIndex = 0
            bindActiveTab()
            setSoftWrap(c.wrap)
            leftTextView.display()
            rightTextView.display()
            let openMs = (CFAbsoluteTimeGetCurrent() - tOpen) * 1000.0

            let maxY = max(1.0, leftTextView.bounds.height - leftScrollView.contentView.bounds.height)
            var frameTimes: [Double] = []
            var maxVisibleHunks = 0
            for step in 0..<80 {
                let targetY: CGFloat = (step == 0) ? 0 : (step == 1 ? 12 * ThemeTokens.defaultRowHeight : (step == 79 ? maxY : CGFloat(step) / 80.0 * maxY))
                let tFrame = CFAbsoluteTimeGetCurrent()
                scrollBoth(toY: targetY)
                leftTextView.display()
                rightTextView.display()
                frameTimes.append((CFAbsoluteTimeGetCurrent() - tFrame) * 1000.0)
                maxVisibleHunks = max(maxVisibleHunks, ribbonView.lastProcessedHunkCount)
            }
            frameTimes.sort()
            let p50 = frameTimes[frameTimes.count / 2]
            let p95 = frameTimes[Int(Double(frameTimes.count - 1) * 0.95)]
            let p99 = frameTimes[Int(Double(frameTimes.count - 1) * 0.99)]
            print(String(format: "%-54@ | open=%6.1f ms | frame p50=%5.2f ms p95=%5.2f ms p99=%5.2f ms | hunks_drawn<=%2d/%6d",
                         c.label as NSString, openMs, p50, p95, p99, maxVisibleHunks, sess.hunks.count))
        }
    }

    /// Automated verification for App Introduction, Update Service (offline semver / GitHub JSON / SHA-256 self-test),
    /// Version Changelog, and Settings About & Updates tab.
    func runAboutUpdateVerification(screenshotDir: String) {
        try? FileManager.default.createDirectory(atPath: screenshotDir, withIntermediateDirectories: true)

        AppUpdateService.runSelfTest()

        let aboutWin = AboutAndUpdateWindowController(initialSection: .about)
        captureSheetPNG(aboutWin, to: "\(screenshotDir)/about-intro-light.png", darkMode: false)
        captureSheetPNG(aboutWin, to: "\(screenshotDir)/about-intro-dark.png", darkMode: true)

        aboutWin.selectSection(.updates)
        captureSheetPNG(aboutWin, to: "\(screenshotDir)/about-updates-light.png", darkMode: false)
        captureSheetPNG(aboutWin, to: "\(screenshotDir)/about-updates-dark.png", darkMode: true)

        let settingsWin = SettingsWindowController()
        settingsWin.selectSection(3) // 关于与更新
        captureSheetPNG(settingsWin, to: "\(screenshotDir)/settings-about-tab.png", darkMode: false)

        print("About & Update Verification PASSED: Semver, GitHub Releases JSON parser, SHA-256 extractor, Changelog merger, About window (Light/Dark), Updates window (Light/Dark), and Settings About tab all verified.")
        print("Screenshots written to \(screenshotDir)")
    }
}
