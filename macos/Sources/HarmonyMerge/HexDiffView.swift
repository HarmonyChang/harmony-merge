import AppKit
import Foundation

/// Read-only binary comparison session backing `HexDiffView` (16-byte rows, byte-level diff indexing).
final class HexDiffSession {
    static let maxInspectBytes = 16 * 1024 * 1024 // 16 MB safe cap for instant scan
    static let bytesPerRow = 16

    let leftPath: String
    let rightPath: String
    let leftData: Data
    let rightData: Data
    let leftTotalSize: Int
    let rightTotalSize: Int
    let truncated: Bool

    let totalRows: Int
    let diffRowIndices: [Int]
    let diffByteCount: Int

    init?(leftPath: String, rightPath: String) {
        guard let lRaw = try? Data(contentsOf: URL(fileURLWithPath: leftPath), options: .mappedIfSafe),
              let rRaw = try? Data(contentsOf: URL(fileURLWithPath: rightPath), options: .mappedIfSafe) else {
            return nil
        }
        self.leftPath = leftPath
        self.rightPath = rightPath
        self.leftTotalSize = lRaw.count
        self.rightTotalSize = rRaw.count
        self.truncated = (lRaw.count > Self.maxInspectBytes || rRaw.count > Self.maxInspectBytes)
        let lSlice = lRaw.count > Self.maxInspectBytes ? lRaw.prefix(Self.maxInspectBytes) : lRaw
        let rSlice = rRaw.count > Self.maxInspectBytes ? rRaw.prefix(Self.maxInspectBytes) : rRaw
        self.leftData = lSlice
        self.rightData = rSlice

        let maxLen = max(lSlice.count, rSlice.count)
        let rows = (maxLen + Self.bytesPerRow - 1) / Self.bytesPerRow
        self.totalRows = rows

        var dRows: [Int] = []
        var dBytes = 0
        lSlice.withUnsafeBytes { lBuf in
            rSlice.withUnsafeBytes { rBuf in
                let lp = lBuf.bindMemory(to: UInt8.self)
                let rp = rBuf.bindMemory(to: UInt8.self)
                for r in 0..<rows {
                    let base = r * Self.bytesPerRow
                    var rowHasDiff = false
                    for i in 0..<Self.bytesPerRow {
                        let idx = base + i
                        let hasL = idx < lp.count
                        let hasR = idx < rp.count
                        if !hasL && !hasR { break }
                        if hasL != hasR || lp[idx] != rp[idx] {
                            rowHasDiff = true
                            dBytes += 1
                        }
                    }
                    if rowHasDiff { dRows.append(r) }
                }
            }
        }
        self.diffRowIndices = dRows
        self.diffByteCount = dBytes
    }
}

/// Native macOS Hex Diff View for binary files (SPEC 2.1 & 2.3).
final class HexDiffView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private var session: HexDiffSession?
    private var onlyDiffRows: Bool = false
    private var currentDiffCursor: Int = 0

    private let leftPathLabel = NSTextField(labelWithString: "")
    private let rightPathLabel = NSTextField(labelWithString: "")
    private let diffSummaryLabel = NSTextField(labelWithString: "")
    private let onlyDiffCheckbox = NSButton(checkboxWithTitle: "仅显示差异行", target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "")

    private let scrollView = NSScrollView()
    private let tableView = NSTableView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    func bind(session: HexDiffSession) {
        self.session = session
        self.currentDiffCursor = 0
        refreshHeader()
        tableView.reloadData()
    }

    func refreshAppearanceColors() {
        refreshSubtree(self)
        tableView.reloadData()
    }

    private func refreshSubtree(_ view: NSView) {
        view.needsDisplay = true
        if let tech = view as? TechStyledView { tech.refreshThemeAppearance() }
        else if let t = view as? ThemedBoxView { t.updateLayer() }
        for sub in view.subviews { refreshSubtree(sub) }
    }

    private func displayedRowIndex(for tableRow: Int) -> Int {
        guard let s = session else { return tableRow }
        if onlyDiffRows {
            return tableRow < s.diffRowIndices.count ? s.diffRowIndices[tableRow] : 0
        }
        return tableRow
    }

    private func refreshHeader() {
        guard let s = session else { return }
        let lSize = ByteCountFormatter.string(fromByteCount: Int64(s.leftTotalSize), countStyle: .file)
        let rSize = ByteCountFormatter.string(fromByteCount: Int64(s.rightTotalSize), countStyle: .file)
        leftPathLabel.stringValue = "\((s.leftPath as NSString).abbreviatingWithTildeInPath)  (\(lSize))"
        rightPathLabel.stringValue = "\((s.rightPath as NSString).abbreviatingWithTildeInPath)  (\(rSize))"

        if s.diffByteCount == 0 {
            diffSummaryLabel.stringValue = "二进制字节完全一致"
            diffSummaryLabel.textColor = ThemeTokens.addedBar
        } else {
            diffSummaryLabel.stringValue = "差异 \(s.diffByteCount) 字节（\(s.diffRowIndices.count) 行）"
            diffSummaryLabel.textColor = ThemeTokens.modifiedBar
        }
        let truncNote = s.truncated ? " · 已按前 16 MB 展示" : ""
        statusLabel.stringValue = "十六进制只读视图（每行 16 字节）  |  共 \(s.totalRows) 行  |  差异行 \(s.diffRowIndices.count)\(truncNote)"
    }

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

        // Toolbar
        let toolbar = ThemedBoxView(color: ThemeTokens.toolbarBackground)
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        toolbar.heightAnchor.constraint(equalToConstant: 42).isActive = true

        let prevBtn = TechButton(title: "上一处字节差异", symbol: "chevron.up", symbolSize: 11, variant: .ghost, height: 24, target: self, action: #selector(jumpPrevDiff))
        let nextBtn = TechButton(title: "下一处字节差异", symbol: "chevron.down", symbolSize: 11, variant: .ghost, height: 24, target: self, action: #selector(jumpNextDiff))
        let navTrack = TechGroupTrack(views: [prevBtn, nextBtn], spacing: 2, height: 28)

        onlyDiffCheckbox.target = self
        onlyDiffCheckbox.action = #selector(toggleOnlyDiff(_:))

        diffSummaryLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let tbStack = NSStackView(views: [navTrack, onlyDiffCheckbox, spacer, diffSummaryLabel])
        tbStack.orientation = .horizontal
        tbStack.spacing = 10
        tbStack.translatesAutoresizingMaskIntoConstraints = false
        toolbar.addSubview(tbStack)
        let tbSep = makeSep()
        toolbar.addSubview(tbSep)
        NSLayoutConstraint.activate([
            tbStack.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: 14),
            tbStack.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor, constant: -14),
            tbStack.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            tbSep.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
            tbSep.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor),
            tbSep.bottomAnchor.constraint(equalTo: toolbar.bottomAnchor)
        ])

        // Pathbar
        let pathbar = ThemedBoxView(color: ThemeTokens.windowBackground)
        pathbar.translatesAutoresizingMaskIntoConstraints = false
        pathbar.heightAnchor.constraint(equalToConstant: 32).isActive = true
        leftPathLabel.font = ThemeTokens.lineNumberFont
        leftPathLabel.lineBreakMode = .byTruncatingMiddle
        leftPathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        rightPathLabel.font = ThemeTokens.lineNumberFont
        rightPathLabel.lineBreakMode = .byTruncatingMiddle
        rightPathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let lTag = NSTextField(labelWithString: "左")
        lTag.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        lTag.textColor = ThemeTokens.textSecondary
        let rTag = NSTextField(labelWithString: "右")
        rTag.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        rTag.textColor = ThemeTokens.textSecondary

        let pbStack = NSStackView(views: [lTag, leftPathLabel, rTag, rightPathLabel])
        pbStack.orientation = .horizontal
        pbStack.spacing = 8
        pbStack.translatesAutoresizingMaskIntoConstraints = false
        pathbar.addSubview(pbStack)
        let pbSep = makeSep()
        pathbar.addSubview(pbSep)
        NSLayoutConstraint.activate([
            pbStack.leadingAnchor.constraint(equalTo: pathbar.leadingAnchor, constant: 14),
            pbStack.trailingAnchor.constraint(equalTo: pathbar.trailingAnchor, constant: -14),
            pbStack.centerYAnchor.constraint(equalTo: pathbar.centerYAnchor),
            leftPathLabel.widthAnchor.constraint(equalTo: rightPathLabel.widthAnchor),
            pbSep.leadingAnchor.constraint(equalTo: pathbar.leadingAnchor),
            pbSep.trailingAnchor.constraint(equalTo: pathbar.trailingAnchor),
            pbSep.bottomAnchor.constraint(equalTo: pathbar.bottomAnchor)
        ])

        // Table
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = ThemeTokens.windowBackground
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let cols: [(String, String, CGFloat)] = [
            ("offset", "偏移量", 86),
            ("lhex", "左 · 十六进制 (00..0F)", 385),
            ("lascii", "左 · ASCII", 148),
            ("rhex", "右 · 十六进制 (00..0F)", 385),
            ("rascii", "右 · ASCII", 148)
        ]
        for (id, title, w) in cols {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = title
            c.width = w
            c.minWidth = 80
            tableView.addTableColumn(c)
        }
        tableView.rowHeight = 22
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.gridStyleMask = [.solidHorizontalGridLineMask]
        tableView.dataSource = self
        tableView.delegate = self
        scrollView.documentView = tableView

        // Status bar
        let statusBar = ThemedBoxView(color: ThemeTokens.barBackground)
        statusBar.translatesAutoresizingMaskIntoConstraints = false
        statusBar.heightAnchor.constraint(equalToConstant: 26).isActive = true
        statusLabel.font = NSFont.systemFont(ofSize: 11.5)
        statusLabel.textColor = ThemeTokens.textSecondary
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        let sbSep = makeSep()
        statusBar.addSubview(sbSep)
        statusBar.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            sbSep.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor),
            sbSep.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor),
            sbSep.topAnchor.constraint(equalTo: statusBar.topAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 14),
            statusLabel.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor)
        ])

        for v in [toolbar, pathbar, scrollView, statusBar] {
            root.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        }
    }

    private func makeSep() -> NSView {
        let s = ThemedBoxView(color: ThemeTokens.separator)
        s.translatesAutoresizingMaskIntoConstraints = false
        s.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return s
    }

    @objc private func toggleOnlyDiff(_ sender: NSButton) {
        onlyDiffRows = (sender.state == .on)
        tableView.reloadData()
    }

    @objc private func jumpNextDiff() {
        jumpDiff(delta: 1)
    }

    @objc private func jumpPrevDiff() {
        jumpDiff(delta: -1)
    }

    private func jumpDiff(delta: Int) {
        guard let s = session, !s.diffRowIndices.isEmpty else { return }
        currentDiffCursor = (currentDiffCursor + delta + s.diffRowIndices.count) % s.diffRowIndices.count
        let targetTableRow = onlyDiffRows ? currentDiffCursor : s.diffRowIndices[currentDiffCursor]
        tableView.selectRowIndexes(IndexSet(integer: targetTableRow), byExtendingSelection: false)
        tableView.scrollRowToVisible(targetTableRow)
    }

    // MARK: - NSTableViewDataSource & Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        guard let s = session else { return 0 }
        return onlyDiffRows ? s.diffRowIndices.count : s.totalRows
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let s = session, let id = tableColumn?.identifier.rawValue else { return nil }
        let realRow = displayedRowIndex(for: row)
        let baseOffset = realRow * HexDiffSession.bytesPerRow

        let container = NSView()
        let lbl = NSTextField(labelWithString: "")
        lbl.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        lbl.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(lbl)
        NSLayoutConstraint.activate([
            lbl.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
            lbl.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -4),
            lbl.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])

        switch id {
        case "offset":
            lbl.stringValue = String(format: "%08X", baseOffset)
            lbl.textColor = ThemeTokens.lineNumber
        case "lhex":
            lbl.attributedStringValue = buildHexAttributed(baseOffset: baseOffset, isRight: false, session: s)
        case "rhex":
            lbl.attributedStringValue = buildHexAttributed(baseOffset: baseOffset, isRight: true, session: s)
        case "lascii":
            lbl.attributedStringValue = buildAsciiAttributed(baseOffset: baseOffset, isRight: false, session: s)
        case "rascii":
            lbl.attributedStringValue = buildAsciiAttributed(baseOffset: baseOffset, isRight: true, session: s)
        default:
            break
        }
        return container
    }

    private func buildHexAttributed(baseOffset: Int, isRight: Bool, session s: HexDiffSession) -> NSAttributedString {
        let attr = NSMutableAttributedString()
        let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        let primaryData = isRight ? s.rightData : s.leftData
        let otherData = isRight ? s.leftData : s.rightData

        for i in 0..<HexDiffSession.bytesPerRow {
            let idx = baseOffset + i
            let sep = (i == 0) ? "" : (i == 8 ? "  " : " ")
            if !sep.isEmpty {
                attr.append(NSAttributedString(string: sep, attributes: [.font: font, .foregroundColor: ThemeTokens.textSecondary]))
            }
            if idx < primaryData.count {
                let byte = primaryData[idx]
                let hex = String(format: "%02X", byte)
                var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ThemeTokens.textPrimary]
                if idx >= otherData.count {
                    attrs[.backgroundColor] = isRight ? ThemeTokens.addedInline : ThemeTokens.deletedInline
                } else if otherData[idx] != byte {
                    attrs[.backgroundColor] = ThemeTokens.modifiedInline
                    attrs[.font] = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold)
                }
                attr.append(NSAttributedString(string: hex, attributes: attrs))
            } else {
                attr.append(NSAttributedString(string: "  ", attributes: [.font: font, .foregroundColor: ThemeTokens.textSecondary]))
            }
        }
        return attr
    }

    private func buildAsciiAttributed(baseOffset: Int, isRight: Bool, session s: HexDiffSession) -> NSAttributedString {
        let attr = NSMutableAttributedString()
        let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        let primaryData = isRight ? s.rightData : s.leftData
        let otherData = isRight ? s.leftData : s.rightData

        for i in 0..<HexDiffSession.bytesPerRow {
            let idx = baseOffset + i
            if idx < primaryData.count {
                let b = primaryData[idx]
                let ch = (b >= 0x20 && b <= 0x7E) ? String(UnicodeScalar(b)) : "."
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: (b >= 0x20 && b <= 0x7E) ? ThemeTokens.textPrimary : ThemeTokens.textSecondary
                ]
                if idx >= otherData.count {
                    attrs[.backgroundColor] = isRight ? ThemeTokens.addedInline : ThemeTokens.deletedInline
                } else if otherData[idx] != b {
                    attrs[.backgroundColor] = ThemeTokens.modifiedInline
                }
                attr.append(NSAttributedString(string: ch, attributes: attrs))
            } else {
                attr.append(NSAttributedString(string: " ", attributes: [.font: font]))
            }
        }
        return attr
    }
}
