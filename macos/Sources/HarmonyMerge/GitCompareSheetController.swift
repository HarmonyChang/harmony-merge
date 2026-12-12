import AppKit
import Foundation

/// Interactive Git Comparison & Conflict Resolution Sheet:
/// 1) Compare Working Tree against HEAD or any historical commit (file diff or directory diff)
/// 2) Compare any two commits / revisions
/// 3) Inspect unmerged Git conflicts (`git diff --diff-filter=U`) and launch Three-Way Merge directly.
final class GitCompareSheetController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    enum Mode: Int {
        case workingTreeVsCommit = 0
        case commitVsCommit = 1
        case unmergedConflicts = 2
    }

    private var repoRoot: String = ""
    private var commits: [GitCommitItem] = []
    private var changedFiles: [GitChangedFile] = []

    var onOpenTwoWayGitFile: ((_ leftText: String, _ leftTitle: String, _ rightPathOrText: String, _ rightIsFilePath: Bool, _ rightTitle: String, _ languageID: UInt32) -> Void)?
    var onOpenDirectoryDiff: ((_ leftDir: String, _ rightDir: String) -> Void)?
    var onOpenThreeWayMerge: ((_ baseText: String, _ leftText: String, _ rightText: String, _ baseLabel: String, _ leftLabel: String, _ rightLabel: String, _ outputPath: String) -> Void)?

    private let repoPathLabel = NSTextField(labelWithString: "未选择 Git 仓库")
    private let branchBadge = TechBadgePill(text: "", tintColor: ThemeTokens.accentFocus, showDot: true, height: 22)
    private let modeSegment = TechSegmentedControl(
        segments: [
            .init(title: "工作区 vs 历史提交", symbol: "doc.badge.clock", tooltip: "对比当前工作区与指定历史提交"),
            .init(title: "两个提交互比", symbol: "arrow.left.arrow.right", tooltip: "对比任意两次历史提交"),
            .init(title: "合并冲突 (三路合并)", symbol: "arrow.triangle.merge", tooltip: "查看未解决冲突并一键打开三路合并")
        ],
        height: 28,
        cornerRadius: 8
    )
    private let leftCommitLabel = NSTextField(labelWithString: "基准提交:")
    private let leftCommitPopup = TechDropdownChip(items: ["暂无提交"], selectedIndex: 0, variant: .surface, height: 26)
    private let rightCommitLabel = NSTextField(labelWithString: "目标提交:")
    private let rightCommitPopup = TechDropdownChip(items: ["暂无提交"], selectedIndex: 0, variant: .surface, height: 26)
    private let fileTable = NSTableView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let openFileBtn = TechButton(title: "打开比对", symbol: "arrow.right.circle.fill", symbolSize: 11.5, variant: .primaryGlow, height: 28)
    private let openDirBtn = TechButton(title: "整仓目录比对", symbol: "folder", symbolSize: 11, variant: .surface, height: 28)

    init(initialRepoHint: String?) {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 520),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "Git 仓库比对与冲突解决 — HarmonyMerge"
        win.center()
        super.init(window: win)
        buildUI()

        if let hint = initialRepoHint, let root = GitService.findRepoRoot(near: hint) {
            loadRepository(root)
        } else if let cwdRoot = GitService.findRepoRoot(near: FileManager.default.currentDirectoryPath) {
            loadRepository(cwdRoot)
        } else {
            refreshModeUI()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        content.wantsLayer = true

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 12
        root.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        ])

        // Header: Repo path + branch badge + Pick repo button
        let repoIcon = NSImageView(image: NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: "Git") ?? NSImage())
        repoIcon.contentTintColor = ThemeTokens.accentFocus

        repoPathLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        repoPathLabel.lineBreakMode = .byTruncatingMiddle
        repoPathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        branchBadge.isHidden = true

        let pickRepoBtn = TechButton(
            title: "选择 Git 仓库…",
            symbol: "folder.badge.gearshape",
            symbolSize: 11,
            variant: .surface,
            height: 26,
            target: self,
            action: #selector(pickRepoFolder)
        )

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let repoRow = NSStackView(views: [repoIcon, repoPathLabel, branchBadge, spacer, pickRepoBtn])
        repoRow.orientation = .horizontal
        repoRow.alignment = .centerY
        repoRow.spacing = 8

        // Mode segmented bar
        modeSegment.selectedSegment = 0
        modeSegment.onSelectionChanged = { [weak self] idx in
            self?.handleModeChanged(idx)
        }

        // Commit selector row
        leftCommitLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        leftCommitLabel.textColor = ThemeTokens.textSecondary
        rightCommitLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        rightCommitLabel.textColor = ThemeTokens.textSecondary
        leftCommitPopup.onSelectIndex = { [weak self] _ in self?.refreshChangedFiles() }
        rightCommitPopup.onSelectIndex = { [weak self] _ in self?.refreshChangedFiles() }
        leftCommitPopup.widthAnchor.constraint(lessThanOrEqualToConstant: 290).isActive = true
        rightCommitPopup.widthAnchor.constraint(lessThanOrEqualToConstant: 290).isActive = true

        let commitRow = NSStackView(views: [leftCommitLabel, leftCommitPopup, rightCommitLabel, rightCommitPopup])
        commitRow.orientation = .horizontal
        commitRow.alignment = .centerY
        commitRow.spacing = 8

        // Changed files table
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let stCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("status"))
        stCol.title = "状态"
        stCol.width = 76
        let pathCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("path"))
        pathCol.title = "文件路径"
        pathCol.width = 620
        pathCol.resizingMask = .autoresizingMask

        fileTable.addTableColumn(stCol)
        fileTable.addTableColumn(pathCol)
        fileTable.rowHeight = 26
        fileTable.usesAlternatingRowBackgroundColors = true
        fileTable.dataSource = self
        fileTable.delegate = self
        fileTable.doubleAction = #selector(openSelectedFileDiff)
        fileTable.target = self
        scroll.documentView = fileTable

        // Footer actions
        statusLabel.font = NSFont.systemFont(ofSize: 11.5)
        statusLabel.textColor = ThemeTokens.textSecondary

        openDirBtn.horizontalPadding = 11
        openDirBtn.target = self
        openDirBtn.action = #selector(openDirectoryComparison)

        openFileBtn.horizontalPadding = 13
        openFileBtn.keyEquivalent = "\r"
        openFileBtn.target = self
        openFileBtn.action = #selector(openSelectedFileDiff)

        let closeBtn = TechButton(title: "关闭", variant: .surface, height: 28, target: self, action: #selector(closeSheet))
        closeBtn.horizontalPadding = 12
        closeBtn.keyEquivalent = "\u{1b}"

        let fSpacer = NSView()
        fSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footerRow = NSStackView(views: [statusLabel, fSpacer, openDirBtn, closeBtn, openFileBtn])
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.spacing = 8

        for v in [repoRow, modeSegment, commitRow, scroll, footerRow] {
            root.addArrangedSubview(v)
        }
        repoRow.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -36).isActive = true
        commitRow.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -36).isActive = true
        scroll.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -36).isActive = true
        footerRow.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -36).isActive = true
    }

    func loadRepository(_ root: String) {
        self.repoRoot = root
        repoPathLabel.stringValue = (root as NSString).abbreviatingWithTildeInPath
        let branch = GitService.currentBranch(repoRoot: root)
        branchBadge.label.stringValue = branch
        branchBadge.isHidden = branch.isEmpty

        commits = GitService.recentCommits(repoRoot: root, limit: 40)
        let labels = commits.isEmpty ? ["暂无提交"] : commits.map(\.displayLabel)
        let defaultLeft = commits.count >= 2 ? 1 : 0
        leftCommitPopup.setItems(labels, selectedIndex: defaultLeft)
        rightCommitPopup.setItems(labels, selectedIndex: 0)

        // If repo currently has unmerged conflicts, jump straight to Conflict tab!
        let conflicts = GitService.unmergedConflictFiles(repoRoot: root)
        if !conflicts.isEmpty {
            modeSegment.selectedSegment = Mode.unmergedConflicts.rawValue
        } else if modeSegment.selectedSegment == Mode.workingTreeVsCommit.rawValue && !commits.isEmpty {
            leftCommitPopup.selectItem(at: 0) // HEAD
        }
        refreshModeUI()
    }

    func setMode(_ mode: Mode) {
        modeSegment.selectedSegment = mode.rawValue
        if mode == .workingTreeVsCommit, !commits.isEmpty {
            leftCommitPopup.selectItem(at: 0)
        }
        refreshModeUI()
    }

    @objc private func pickRepoFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "选择本地 Git 仓库目录"
        if panel.runModal() == .OK, let url = panel.url {
            if let root = GitService.findRepoRoot(near: url.path) {
                loadRepository(root)
            } else {
                statusLabel.stringValue = "所选目录不是有效的 Git 仓库"
            }
        }
    }

    private func handleModeChanged(_ selected: Int) {
        if selected == Mode.workingTreeVsCommit.rawValue, !commits.isEmpty {
            leftCommitPopup.selectItem(at: 0)
        } else if selected == Mode.commitVsCommit.rawValue, commits.count >= 2 {
            leftCommitPopup.selectItem(at: 1)
            rightCommitPopup.selectItem(at: 0)
        }
        refreshModeUI()
    }

    private func refreshModeUI() {
        let mode = Mode(rawValue: modeSegment.selectedSegment) ?? .workingTreeVsCommit
        switch mode {
        case .workingTreeVsCommit:
            leftCommitLabel.stringValue = "比对提交:"
            leftCommitLabel.isHidden = false
            leftCommitPopup.isHidden = false
            rightCommitLabel.isHidden = true
            rightCommitPopup.isHidden = true
            openFileBtn.updateLabel("打开文件比对", symbol: "arrow.right.circle.fill", symbolSize: 11.5)
            openDirBtn.isHidden = false
        case .commitVsCommit:
            leftCommitLabel.stringValue = "左侧提交:"
            leftCommitLabel.isHidden = false
            leftCommitPopup.isHidden = false
            rightCommitLabel.isHidden = false
            rightCommitPopup.isHidden = false
            openFileBtn.updateLabel("打开文件比对", symbol: "arrow.right.circle.fill", symbolSize: 11.5)
            openDirBtn.isHidden = false
        case .unmergedConflicts:
            leftCommitLabel.isHidden = true
            leftCommitPopup.isHidden = true
            rightCommitLabel.isHidden = true
            rightCommitPopup.isHidden = true
            openFileBtn.updateLabel("打开三路合并", symbol: "arrow.triangle.merge", symbolSize: 11.5)
            openDirBtn.isHidden = true
        }
        refreshChangedFiles()
    }

    private func refreshChangedFiles() {
        guard !repoRoot.isEmpty else {
            changedFiles = []
            fileTable.reloadData()
            statusLabel.stringValue = "请先选择一个本地 Git 仓库"
            return
        }
        let mode = Mode(rawValue: modeSegment.selectedSegment) ?? .workingTreeVsCommit
        switch mode {
        case .workingTreeVsCommit:
            let ref = selectedLeftCommitRef() ?? "HEAD"
            changedFiles = GitService.changedFilesAgainstWorkingTree(repoRoot: repoRoot, commitRef: ref)
            statusLabel.stringValue = changedFiles.isEmpty
                ? "工作区相对 \(ref.prefix(7)) 无文件差异"
                : "共 \(changedFiles.count) 个变更文件（双击打开文本比对，右侧为可编辑工作区文件）"
        case .commitVsCommit:
            guard let lRef = selectedLeftCommitRef(), let rRef = selectedRightCommitRef() else {
                changedFiles = []
                statusLabel.stringValue = "仓库提交不足"
                break
            }
            changedFiles = GitService.changedFilesBetweenCommits(repoRoot: repoRoot, leftRef: lRef, rightRef: rRef)
            statusLabel.stringValue = changedFiles.isEmpty
                ? "两次提交之间无差异"
                : "共 \(changedFiles.count) 个变更文件（\(lRef.prefix(7)) ↔ \(rRef.prefix(7))）"
        case .unmergedConflicts:
            changedFiles = GitService.unmergedConflictFiles(repoRoot: repoRoot)
            statusLabel.stringValue = changedFiles.isEmpty
                ? "当前工作区没有未解决的 Git 合并冲突"
                : "发现 \(changedFiles.count) 个未解决冲突文件，双击启动三路合并"
        }
        fileTable.reloadData()
        if !changedFiles.isEmpty {
            fileTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
    }

    private func selectedLeftCommitRef() -> String? {
        let idx = leftCommitPopup.selectedIndex
        guard idx >= 0 && idx < commits.count else { return nil }
        return commits[idx].fullHash
    }

    private func selectedRightCommitRef() -> String? {
        let idx = rightCommitPopup.selectedIndex
        guard idx >= 0 && idx < commits.count else { return nil }
        return commits[idx].fullHash
    }

    @objc func openSelectedFileDiff() {
        guard !repoRoot.isEmpty else { return }
        let row = fileTable.selectedRow
        guard row >= 0 && row < changedFiles.count else { return }
        let item = changedFiles[row]
        let mode = Mode(rawValue: modeSegment.selectedSegment) ?? .workingTreeVsCommit
        let langID = Self.guessLanguageID(path: item.path)

        switch mode {
        case .workingTreeVsCommit:
            let ref = selectedLeftCommitRef() ?? "HEAD"
            let shortRef = String(ref.prefix(7))
            let leftText = GitService.extractBlobText(repoRoot: repoRoot, spec: "\(ref):\(item.oldPath ?? item.path)") ?? ""
            let workPath = URL(fileURLWithPath: repoRoot).appendingPathComponent(item.path).path
            let fileExists = FileManager.default.fileExists(atPath: workPath)
            onOpenTwoWayGitFile?(
                leftText,
                "\(item.path) @ \(shortRef)",
                fileExists ? workPath : "",
                fileExists,
                "\(item.path)（工作区）",
                langID
            )
            closeSheet()

        case .commitVsCommit:
            guard let lRef = selectedLeftCommitRef(), let rRef = selectedRightCommitRef() else { return }
            let leftText = GitService.extractBlobText(repoRoot: repoRoot, spec: "\(lRef):\(item.oldPath ?? item.path)") ?? ""
            let rightText = GitService.extractBlobText(repoRoot: repoRoot, spec: "\(rRef):\(item.path)") ?? ""
            onOpenTwoWayGitFile?(
                leftText,
                "\(item.path) @ \(lRef.prefix(7))",
                rightText,
                false,
                "\(item.path) @ \(rRef.prefix(7))",
                langID
            )
            closeSheet()

        case .unmergedConflicts:
            let workPath = URL(fileURLWithPath: repoRoot).appendingPathComponent(item.path).path
            guard let stages = GitService.extractConflictStages(repoRoot: repoRoot, relPath: item.path) else {
                statusLabel.stringValue = "无法提取该文件的三路冲突暂存阶段"
                return
            }
            onOpenThreeWayMerge?(
                stages.base,
                stages.ours,
                stages.theirs,
                "BASE · \(item.path)",
                "OURS · \(item.path)",
                "THEIRS · \(item.path)",
                workPath
            )
            closeSheet()
        }
    }

    @objc private func openDirectoryComparison() {
        guard !repoRoot.isEmpty, !changedFiles.isEmpty else { return }
        let mode = Mode(rawValue: modeSegment.selectedSegment) ?? .workingTreeVsCommit
        let rels = changedFiles.map(\.path)
        switch mode {
        case .workingTreeVsCommit:
            let ref = selectedLeftCommitRef() ?? "HEAD"
            if let snap = GitService.materializeSnapshotDir(repoRoot: repoRoot, commitRef: ref, relPaths: rels) {
                onOpenDirectoryDiff?(snap, repoRoot)
                closeSheet()
            }
        case .commitVsCommit:
            guard let lRef = selectedLeftCommitRef(), let rRef = selectedRightCommitRef() else { return }
            if let lDir = GitService.materializeSnapshotDir(repoRoot: repoRoot, commitRef: lRef, relPaths: rels),
               let rDir = GitService.materializeSnapshotDir(repoRoot: repoRoot, commitRef: rRef, relPaths: rels) {
                onOpenDirectoryDiff?(lDir, rDir)
                closeSheet()
            }
        case .unmergedConflicts:
            break
        }
    }

    @objc private func closeSheet() {
        if let win = window, let parent = win.sheetParent {
            parent.endSheet(win)
        } else {
            window?.close()
        }
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        changedFiles.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = changedFiles[row]
        let cell = NSTextField(labelWithString: "")
        cell.lineBreakMode = .byTruncatingMiddle
        if tableColumn?.identifier.rawValue == "status" {
            cell.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold)
            switch item.status {
            case "M":
                cell.stringValue = "≠ 修改"
                cell.textColor = ThemeTokens.modifiedBar
            case "A", "?":
                cell.stringValue = "+ 新增"
                cell.textColor = ThemeTokens.addedBar
            case "D":
                cell.stringValue = "− 删除"
                cell.textColor = ThemeTokens.deletedBar
            case "U":
                cell.stringValue = "! 冲突"
                cell.textColor = ThemeTokens.conflictBar
            case "R":
                cell.stringValue = "→ 重命名"
                cell.textColor = ThemeTokens.accentFocus
            default:
                cell.stringValue = item.status
                cell.textColor = ThemeTokens.textSecondary
            }
        } else {
            cell.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            cell.stringValue = item.oldPath.map { "\($0) → \(item.path)" } ?? item.path
            cell.textColor = ThemeTokens.textPrimary
        }
        return cell
    }

    private static func guessLanguageID(path: String) -> UInt32 {
        switch URL(fileURLWithPath: path).pathExtension.lowercased() {
        case "java": return 1
        case "py": return 2
        case "json": return 3
        case "yaml", "yml": return 4
        case "sql": return 5
        case "md", "markdown": return 6
        default: return 0
        }
    }
}
