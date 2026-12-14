import AppKit
import CoreText
import OSLog

/// AppKit NSView backed by Apple Core Text (`CTLine` / `CTTypesetter`) line-virtualized rendering
/// and full `NSTextInputClient` + macOS 14+ `NSTextInsertionIndicator` editing support.
final class DiffTextView: NSView, NSTextInputClient {
    enum Side {
        case left
        case right
    }

    static let signposter = OSSignposter(subsystem: "com.harmonychang.harmony-merge", category: "DiffTextView")
    static let gutterWidth: CGFloat = 46.0
    static let textLeftPadding: CGFloat = 10.0
    static let maxShapedLineChars: Int = 2_000

    let side: Side
    weak var session: RustDiffSession?
    let heightIndex: RowHeightIndex

    var softWrapEnabled: Bool = false {
        didSet {
            if oldValue != softWrapEnabled {
                invalidateLayoutCache()
                updateDocumentSize()
                needsDisplay = true
            }
        }
    }

    var showInvisibles: Bool = false {
        didSet {
            if oldValue != showInvisibles {
                invalidateLayoutCache()
                needsDisplay = true
            }
        }
    }

    var tabWidth: Int = 4 {
        didSet {
            if oldValue != tabWidth {
                invalidateLayoutCache()
                needsDisplay = true
            }
        }
    }

    var focusedHunkIndex: Int = 0 {
        didSet {
            if oldValue != focusedHunkIndex {
                needsDisplay = true
            }
        }
    }

    var isReadOnly: Bool = false
    var searchMatchesByLine: [Int: [SearchMatchItem]] = [:] {
        didSet { needsDisplay = true }
    }
    var activeSearchMatch: SearchMatchItem? {
        didSet { needsDisplay = true }
    }

    var onEditApplied: ((Side) -> Void)?
    var onCaretChanged: ((Int, Int) -> Void)?
    var onSelectionChanged: ((Int, Int) -> Void)? // (selectedLineCount, selectedCharCount)
    var onCopied: ((Int, Int) -> Void)?           // (copiedLineCount, copiedCharCount)
    var onRowHeightsChanged: (() -> Void)?
    var onFileDropped: ((Side, String) -> Void)?
    var onRequestMergeHunk: ((Int, MergeDir) -> Void)?
    var onRequestMergeSelectedLines: ((ClosedRange<Int>, MergeDir) -> Void)?
    var onFocusSide: ((Side) -> Void)?

    // Phase 5: Manual Synchronization Links state & callbacks
    var pendingSyncAnchorLine: Int? {
        didSet { needsDisplay = true }
    }
    var pendingSyncAnchorDescription: (() -> String?)?
    var onStartSyncAnchor: ((Side, Int) -> Void)?
    var onCompleteSyncAnchor: ((Side, Int) -> Void)?
    var onRemoveSyncAnchor: ((Side, Int) -> Void)?
    var onClearAllSyncAnchors: (() -> Void)?

    // Caret, selection & IME marked text state (line-local UTF-16 columns)
    private(set) var caretRow: Int = 0
    private(set) var caretColUTF16: Int = 0
    private var selectionAnchorRow: Int?
    private var selectionAnchorColUTF16: Int?
    private var isAllSelected: Bool = false
    private var goalColUTF16: Int?
    private var isGutterLineDrag: Bool = false
    private var gutterAnchorRow: Int = 0
    private var dragAutoScrollTimer: Timer?
    private var lastDragWindowPoint: NSPoint?
    private var contextMenuRow: Int?
    private var markedTextStorage: String = ""
    private var markedSelectedRange: NSRange = NSRange(location: 0, length: 0)
    private var isDragHighlighted: Bool = false

    private let insertionIndicator = NSTextInsertionIndicator()

    private struct CacheKey: Hashable {
        let row: Int
        let wrapBucket: Int
        let isDark: Bool
        let themeRaw: String
        let fontSizeTenths: Int
        let showInvisibles: Bool
        let tabWidth: Int
        let textHash: Int
    }
    private struct CachedLine {
        let lines: [CTLine]
        let displayText: String
        let height: CGFloat
    }
    private var lineCache: [CacheKey: CachedLine] = [:]
    private var cacheOrder: [CacheKey] = []
    private let maxCacheEntries = 256

    private var visibleRowMap: [Int: RenderedRow] = [:]

    private(set) var lastDrawDurationMs: Double = 0
    private(set) var lastDrawnRowCount: Int = 0

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(side: Side, heightIndex: RowHeightIndex) {
        self.side = side
        self.heightIndex = heightIndex
        super.init(frame: NSRect(x: 0, y: 0, width: 560, height: 400))
        wantsLayer = true
        insertionIndicator.displayMode = .hidden
        insertionIndicator.color = ThemeTokens.accentFocus
        addSubview(insertionIndicator)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    deinit {
        dragAutoScrollTimer?.invalidate()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        let textRect = NSRect(x: Self.gutterWidth, y: bounds.minY, width: max(0, bounds.width - Self.gutterWidth), height: bounds.height)
        addCursorRect(textRect, cursor: .iBeam)
    }

    var hasActiveSelection: Bool {
        if isAllSelected { return (session?.totalUnifiedRows ?? 0) > 0 }
        guard let aRow = selectionAnchorRow, let aCol = selectionAnchorColUTF16 else { return false }
        return aRow != caretRow || aCol != caretColUTF16
    }

    func setSelection(anchorRow: Int, anchorCol: Int, headRow: Int, headCol: Int) {
        let maxRow = max(0, heightIndex.rowCount - 1)
        let clampedAnchorRow = max(0, min(maxRow, anchorRow))
        let clampedHeadRow = max(0, min(maxRow, headRow))
        let clampedAnchorCol = max(0, min(lineLengthUTF16(forRow: clampedAnchorRow), anchorCol))
        let clampedHeadCol = max(0, min(lineLengthUTF16(forRow: clampedHeadRow), headCol))
        isAllSelected = false
        selectionAnchorRow = clampedAnchorRow
        selectionAnchorColUTF16 = clampedAnchorCol
        caretRow = clampedHeadRow
        caretColUTF16 = clampedHeadCol
        goalColUTF16 = nil
        notifySelectionAndCaretChanged()
        updateCaretIndicator()
        needsDisplay = true
    }

    func extendSelection(toRow: Int, col: Int) {
        let maxRow = max(0, heightIndex.rowCount - 1)
        let targetRow = max(0, min(maxRow, toRow))
        let targetCol = max(0, min(lineLengthUTF16(forRow: targetRow), col))
        if selectionAnchorRow == nil || selectionAnchorColUTF16 == nil {
            selectionAnchorRow = caretRow
            selectionAnchorColUTF16 = caretColUTF16
        }
        isAllSelected = false
        caretRow = targetRow
        caretColUTF16 = targetCol
        notifySelectionAndCaretChanged()
        updateCaretIndicator()
        needsDisplay = true
    }

    func invalidateLayoutCache() {
        lineCache.removeAll(keepingCapacity: true)
        cacheOrder.removeAll(keepingCapacity: true)
        visibleRowMap.removeAll(keepingCapacity: true)
    }

    func updateDocumentSize() {
        let contentHeight = max(CGFloat(heightIndex.totalHeight), superview?.bounds.height ?? 400)
        let contentWidth = max(superview?.bounds.width ?? 560, 560)
        if abs(frame.size.height - contentHeight) > 0.5 || abs(frame.size.width - contentWidth) > 0.5 {
            setFrameSize(NSSize(width: contentWidth, height: contentHeight))
        }
    }

    func selectedUnifiedRowRange() -> ClosedRange<Int>? {
        if let anchor = selectionAnchorRow {
            return min(anchor, caretRow)...max(anchor, caretRow)
        }
        return caretRow...caretRow
    }

    override func becomeFirstResponder() -> Bool {
        onFocusSide?(side)
        updateCaretIndicator()
        return true
    }

    override func resignFirstResponder() -> Bool {
        insertionIndicator.displayMode = .hidden
        return true
    }

    // MARK: - Drag & Drop Files onto Pane

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard extractDraggedFilePath(sender) != nil else { return [] }
        isDragHighlighted = true
        needsDisplay = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDragHighlighted = false
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDragHighlighted = false
        needsDisplay = true
        guard let path = extractDraggedFilePath(sender) else { return false }
        onFileDropped?(side, path)
        return true
    }

    private func extractDraggedFilePath(_ sender: NSDraggingInfo) -> String? {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              let first = urls.first else {
            return nil
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: first.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        return first.path
    }

    // MARK: - Context Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        onFocusSide?(side)
        let pt = convert(event.locationInWindow, from: nil)
        let (row, col) = hitTest(point: pt)
        contextMenuRow = row

        // Preserve existing active selection when right-clicking inside it!
        let insideSelection: Bool
        if isAllSelected {
            insideSelection = true
        } else if let aRow = selectionAnchorRow, hasActiveSelection {
            let lo = min(aRow, caretRow)
            let hi = max(aRow, caretRow)
            insideSelection = (row >= lo && row <= hi)
        } else {
            insideSelection = false
        }
        if !insideSelection {
            isAllSelected = false
            caretRow = row
            caretColUTF16 = col
            selectionAnchorRow = nil
            selectionAnchorColUTF16 = nil
            notifySelectionAndCaretChanged()
            updateCaretIndicator()
            needsDisplay = true
        }

        let menu = NSMenu(title: "比对操作")

        // Quick Copy actions at top for instant accessibility
        if hasActiveSelection {
            let selRange = selectedUnifiedRowRange()
            let lineSpan = selRange.map { $0.upperBound - $0.lowerBound + 1 } ?? 1
            let copyTitle = lineSpan > 1 ? "复制选中内容（\(lineSpan) 行）" : "复制选中内容"
            let copyItem = NSMenuItem(title: copyTitle, action: #selector(copy(_:)), keyEquivalent: "")
            copyItem.target = self
            menu.addItem(copyItem)
        }

        if let rendered = currentOrFetchedRow(row),
           (side == .left ? rendered.leftLine : rendered.rightLine) != nil {
            let copyLineItem = NSMenuItem(title: "复制当前行", action: #selector(contextCopyCurrentLine(_:)), keyEquivalent: "")
            copyLineItem.tag = row
            copyLineItem.target = self
            menu.addItem(copyLineItem)
        }

        if let rendered = currentOrFetchedRow(row), let hunkIdx = rendered.hunkIndex {
            let copyHunkItem = NSMenuItem(title: "复制当前差异块", action: #selector(contextCopyHunk(_:)), keyEquivalent: "")
            copyHunkItem.tag = hunkIdx
            copyHunkItem.target = self
            menu.addItem(copyHunkItem)
        }

        let sideLabel = (side == .left) ? "左侧" : "右侧"
        let copyAllItem = NSMenuItem(title: "复制\(sideLabel)全文", action: #selector(contextCopyWholeSide(_:)), keyEquivalent: "")
        copyAllItem.target = self
        menu.addItem(copyAllItem)

        let selectAllItem = NSMenuItem(title: "全选\(sideLabel) (⌘A)", action: #selector(selectAll(_:)), keyEquivalent: "")
        selectAllItem.target = self
        menu.addItem(selectAllItem)

        if !isReadOnly {
            let pasteItem = NSMenuItem(title: "粘贴 (⌘V)", action: #selector(paste(_:)), keyEquivalent: "")
            pasteItem.target = self
            menu.addItem(pasteItem)
        }

        menu.addItem(.separator())

        if let rendered = currentOrFetchedRow(row), let hunkIdx = rendered.hunkIndex {
            let toRight = NSMenuItem(title: "合并当前差异块到右侧 (⌃⌥→)", action: #selector(contextMergeHunkRight(_:)), keyEquivalent: "")
            toRight.tag = hunkIdx
            toRight.target = self
            menu.addItem(toRight)

            let toLeft = NSMenuItem(title: "合并当前差异块到左侧 (⌃⌥←)", action: #selector(contextMergeHunkLeft(_:)), keyEquivalent: "")
            toLeft.tag = hunkIdx
            toLeft.target = self
            menu.addItem(toLeft)
            menu.addItem(.separator())
        }

        let selRight = NSMenuItem(title: "仅合并选中行到右侧", action: #selector(contextMergeSelectedRight(_:)), keyEquivalent: "")
        selRight.target = self
        menu.addItem(selRight)

        let selLeft = NSMenuItem(title: "仅合并选中行到左侧", action: #selector(contextMergeSelectedLeft(_:)), keyEquivalent: "")
        selLeft.target = self
        menu.addItem(selLeft)

        if let rendered = currentOrFetchedRow(row),
           let actualLine = (side == .left ? rendered.leftLine : rendered.rightLine) {
            menu.addItem(.separator())
            if let pendingDesc = pendingSyncAnchorDescription?() {
                let complete = NSMenuItem(
                    title: "建立对齐锚点：\(pendingDesc) ↔ \(sideLabel)第 \(actualLine + 1) 行",
                    action: #selector(contextCompleteSyncAnchor(_:)),
                    keyEquivalent: ""
                )
                complete.tag = actualLine
                complete.target = self
                menu.addItem(complete)
            }
            let start = NSMenuItem(
                title: "设为对齐锚点起点（\(sideLabel)第 \(actualLine + 1) 行）",
                action: #selector(contextStartSyncAnchor(_:)),
                keyEquivalent: ""
            )
            start.tag = actualLine
            start.target = self
            menu.addItem(start)

            let hasLinkHere = session?.syncLinks.contains {
                (side == .left ? $0.leftLine : $0.rightLine) == actualLine
            } ?? false
            if hasLinkHere {
                let rm = NSMenuItem(
                    title: "取消此行对齐锚点",
                    action: #selector(contextRemoveSyncAnchor(_:)),
                    keyEquivalent: ""
                )
                rm.tag = actualLine
                rm.target = self
                menu.addItem(rm)
            }
            if let totalLinks = session?.syncLinks.count, totalLinks > 0 {
                let clr = NSMenuItem(
                    title: "清除全部对齐锚点（共 \(totalLinks) 处）",
                    action: #selector(contextClearSyncAnchors(_:)),
                    keyEquivalent: ""
                )
                clr.target = self
                menu.addItem(clr)
            }
        }
        return menu
    }

    @objc private func contextCopyCurrentLine(_ sender: NSMenuItem) {
        copySingleRow(sender.tag)
    }

    @objc private func contextCopyHunk(_ sender: NSMenuItem) {
        copyHunk(hunkIndex: sender.tag)
    }

    @objc private func contextCopyWholeSide(_ sender: Any?) {
        copyWholeSide()
    }

    @objc private func contextMergeHunkRight(_ sender: NSMenuItem) {
        onRequestMergeHunk?(sender.tag, .leftToRight)
    }

    @objc private func contextMergeHunkLeft(_ sender: NSMenuItem) {
        onRequestMergeHunk?(sender.tag, .rightToLeft)
    }

    @objc private func contextMergeSelectedRight(_ sender: Any?) {
        if let range = selectedUnifiedRowRange() {
            onRequestMergeSelectedLines?(range, .leftToRight)
        }
    }

    @objc private func contextMergeSelectedLeft(_ sender: Any?) {
        if let range = selectedUnifiedRowRange() {
            onRequestMergeSelectedLines?(range, .rightToLeft)
        }
    }

    @objc private func contextStartSyncAnchor(_ sender: NSMenuItem) {
        onStartSyncAnchor?(side, sender.tag)
    }

    @objc private func contextCompleteSyncAnchor(_ sender: NSMenuItem) {
        onCompleteSyncAnchor?(side, sender.tag)
    }

    @objc private func contextRemoveSyncAnchor(_ sender: NSMenuItem) {
        onRemoveSyncAnchor?(side, sender.tag)
    }

    @objc private func contextClearSyncAnchors(_ sender: Any?) {
        onClearAllSyncAnchors?()
    }

    // MARK: - Core Text Virtualized Rendering

    override func draw(_ dirtyRect: NSRect) {
        let signpostID = Self.signposter.makeSignpostID()
        let state = Self.signposter.beginInterval("DiffTextView.draw", id: signpostID)
        let startTime = CFAbsoluteTimeGetCurrent()
        defer {
            lastDrawDurationMs = (CFAbsoluteTimeGetCurrent() - startTime) * 1000.0
            Self.signposter.endInterval("DiffTextView.draw", state)
        }

        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ThemeTokens.windowBackground.setFill()
        ctx.fill(dirtyRect)

        guard let session = session, session.totalUnifiedRows > 0 else {
            lastDrawnRowCount = 0
            drawEmptyStateGuide(ctx: ctx)
            drawDragOverlayIfNeeded(ctx: ctx)
            return
        }

        let firstRow = max(0, heightIndex.row(atY: Double(dirtyRect.minY)))
        let lastRow = min(session.totalUnifiedRows - 1, heightIndex.row(atY: Double(dirtyRect.maxY)) + 1)
        guard lastRow >= firstRow else {
            lastDrawnRowCount = 0
            return
        }

        let count = lastRow - firstRow + 1
        let fetchState = Self.signposter.beginInterval("RustBridge.fetchViewport", id: signpostID)
        let rows = session.fetchViewport(startRow: firstRow, count: count)
        Self.signposter.endInterval("RustBridge.fetchViewport", fetchState)

        lastDrawnRowCount = rows.count
        visibleRowMap.removeAll(keepingCapacity: true)

        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let wrapWidth = max(120.0, bounds.width - Self.gutterWidth - Self.textLeftPadding - 12.0)
        var anyHeightChanged = false

        for row in rows {
            visibleRowMap[row.unifiedRow] = row
            let y = CGFloat(heightIndex.yOffset(forRow: row.unifiedRow))
            let rowKind = (side == .left) ? row.leftKind : row.rightKind
            let lineNum = (side == .left) ? row.leftLine : row.rightLine
            let rawText = (side == .left) ? row.leftText : row.rightText
            let inlineSpans = (side == .left) ? row.leftInlineSpans : row.rightInlineSpans
            let syntaxSpans = (side == .left) ? row.leftSyntaxSpans : row.rightSyntaxSpans

            let composedText: String
            let markedRangeUTF16: NSRange?
            if row.unifiedRow == caretRow && !markedTextStorage.isEmpty {
                let ns = rawText as NSString
                let insertPos = min(max(0, caretColUTF16), ns.length)
                let prefix = ns.substring(to: insertPos)
                let suffix = ns.substring(from: insertPos)
                composedText = prefix + markedTextStorage + suffix
                markedRangeUTF16 = NSRange(location: insertPos, length: (markedTextStorage as NSString).length)
            } else {
                composedText = rawText
                markedRangeUTF16 = nil
            }

            let shaped = shapedLines(
                unifiedRow: row.unifiedRow,
                text: composedText,
                syntaxSpans: syntaxSpans,
                wrapWidth: wrapWidth,
                isDark: isDark
            )

            let expectedHeight = softWrapEnabled ? shaped.height : ThemeTokens.defaultRowHeight
            if softWrapEnabled && abs(Double(expectedHeight) - heightIndex.height(forRow: row.unifiedRow)) > 0.5 {
                let siblingText = (side == .left) ? row.rightText : row.leftText
                let siblingWrapped = estimateWrappedHeight(for: siblingText, wrapWidth: wrapWidth)
                let unifiedHeight = max(Double(expectedHeight), Double(siblingWrapped))
                heightIndex.setHeight(unifiedHeight, forRow: row.unifiedRow)
                anyHeightChanged = true
            }

            let rowHeight = CGFloat(heightIndex.height(forRow: row.unifiedRow))
            let rowRect = NSRect(x: 0, y: y, width: bounds.width, height: rowHeight)
            let isFocusedHunk = (row.hunkIndex != nil && row.hunkIndex == focusedHunkIndex)

            drawRowBackground(ctx: ctx, rect: rowRect, kind: rowKind, isFocusedHunk: isFocusedHunk)
            drawLineNumber(lineNum: lineNum, in: NSRect(x: 0, y: y, width: Self.gutterWidth - 10, height: ThemeTokens.defaultRowHeight))
            if let ln = lineNum {
                let isAnchored = session.syncLinks.contains { (side == .left ? $0.leftLine : $0.rightLine) == ln }
                let isPending = (pendingSyncAnchorLine == ln)
                if isAnchored || isPending {
                    drawSyncAnchorIndicator(ctx: ctx, rect: rowRect, isPending: isPending)
                }
            }

            if rowKind != 4 {
                drawInlineHighlights(
                    ctx: ctx,
                    shaped: shaped,
                    rowOriginY: y,
                    rowKind: rowKind,
                    spansUTF8: inlineSpans,
                    rawText: rawText
                )
                if let ln = lineNum, let matches = searchMatchesByLine[ln], !matches.isEmpty {
                    drawSearchHighlights(ctx: ctx, shaped: shaped, rowOriginY: y, rawText: rawText, matches: matches)
                }
                drawSelectionIfNeeded(ctx: ctx, shaped: shaped, unifiedRow: row.unifiedRow, rowOriginY: y)
                drawCoreTextLines(ctx: ctx, shaped: shaped, rowOriginY: y, markedRangeUTF16: markedRangeUTF16)
                if showInvisibles {
                    drawInvisibleMarkers(ctx: ctx, shaped: shaped, rowOriginY: y, rawText: rawText)
                }
            }
        }

        // Crisp 1px gutter separator separating line numbers from code content
        ThemeTokens.gutterSeparator.setFill()
        ctx.fill(NSRect(x: Self.gutterWidth, y: dirtyRect.minY, width: 1.0, height: dirtyRect.height))

        drawDragOverlayIfNeeded(ctx: ctx)

        if anyHeightChanged {
            DispatchQueue.main.async { [weak self] in
                self?.updateDocumentSize()
                self?.onRowHeightsChanged?()
            }
        }
        updateCaretIndicator()
    }

    private func drawEmptyStateGuide(ctx: CGContext) {
        let visible = enclosingScrollView?.documentVisibleRect ?? bounds
        let cardW = min(320.0, max(200.0, visible.width - 48))
        let cardH: CGFloat = 118
        let cardRect = NSRect(
            x: visible.midX - cardW * 0.5,
            y: visible.midY - cardH * 0.5 - 12,
            width: cardW,
            height: cardH
        )
        let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.saveGState()
        ThemeTokens.toolbarBackground.setFill()
        ctx.addPath(cardPath)
        ctx.fillPath()
        ThemeTokens.separator.setStroke()
        ctx.setLineWidth(1.25)
        ctx.setLineDash(phase: 0, lengths: [5, 4])
        ctx.addPath(cardPath)
        ctx.strokePath()
        ctx.restoreGState()

        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let sideName = (side == .left) ? "左侧缓冲区" : "右侧缓冲区"
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13.5, weight: .semibold),
            .foregroundColor: ThemeTokens.textPrimary,
            .paragraphStyle: para
        ]
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: ThemeTokens.textSecondary,
            .paragraphStyle: para
        ]
        let hintAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: ThemeTokens.accentFocus,
            .paragraphStyle: para
        ]

        ("\(sideName)为空" as NSString).draw(in: NSRect(x: cardRect.minX + 12, y: cardRect.minY + 22, width: cardRect.width - 24, height: 20), withAttributes: titleAttrs)
        ("点击此处按 ⌘V 粘贴文本，或直接拖入文件" as NSString).draw(in: NSRect(x: cardRect.minX + 12, y: cardRect.minY + 48, width: cardRect.width - 24, height: 20), withAttributes: subAttrs)
        ("自动忽略 CRLF/LF · 支持 ⌘Z 撤销 · 重启自动恢复" as NSString).draw(in: NSRect(x: cardRect.minX + 12, y: cardRect.minY + 76, width: cardRect.width - 24, height: 18), withAttributes: hintAttrs)
    }

    private func drawDragOverlayIfNeeded(ctx: CGContext) {
        guard isDragHighlighted else { return }
        let visible = enclosingScrollView?.documentVisibleRect ?? bounds
        ThemeTokens.selectionFill.setFill()
        ctx.fill(visible)
        ThemeTokens.accentFocus.setStroke()
        ctx.setLineWidth(2.5)
        ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.stroke(visible.insetBy(dx: 4, dy: 4))
        ctx.setLineDash(phase: 0, lengths: [])
    }

    private func drawRowBackground(ctx: CGContext, rect: NSRect, kind: UInt32, isFocusedHunk: Bool) {
        let barW: CGFloat = isFocusedHunk ? 4.0 : 3.0
        // Keep the vertical semantic edge bar on the outer left edge only so the center connector ribbon flows seamlessly into the right pane.
        let showOuterEdgeBar = (side == .left)
        switch kind {
        case 1:
            (isFocusedHunk ? ThemeTokens.addedFocusedRow : ThemeTokens.addedRow).setFill()
            ctx.fill(rect)
            if showOuterEdgeBar {
                ThemeTokens.addedBar.setFill()
                ctx.fill(NSRect(x: 0, y: rect.minY, width: barW, height: rect.height))
            }
            if ThemeTokens.isColorblindMode {
                drawColorblindMarker("+", color: ThemeTokens.addedBar, y: rect.minY)
            }
        case 2:
            (isFocusedHunk ? ThemeTokens.deletedFocusedRow : ThemeTokens.deletedRow).setFill()
            ctx.fill(rect)
            if showOuterEdgeBar {
                ThemeTokens.deletedBar.setFill()
                ctx.fill(NSRect(x: 0, y: rect.minY, width: barW, height: rect.height))
            }
            if ThemeTokens.isColorblindMode {
                drawColorblindMarker("−", color: ThemeTokens.deletedBar, y: rect.minY)
            }
        case 3:
            (isFocusedHunk ? ThemeTokens.modifiedFocusedRow : ThemeTokens.modifiedRow).setFill()
            ctx.fill(rect)
            if showOuterEdgeBar {
                ThemeTokens.modifiedBar.setFill()
                ctx.fill(NSRect(x: 0, y: rect.minY, width: barW, height: rect.height))
            }
            if ThemeTokens.isColorblindMode {
                drawColorblindMarker("~", color: ThemeTokens.modifiedBar, y: rect.minY)
            }
        case 4:
            ThemeTokens.fillerBase.setFill()
            ctx.fill(rect)
            ctx.saveGState()
            ctx.clip(to: rect)
            ThemeTokens.fillerStripe.setStroke()
            ctx.setLineWidth(1.25)
            var x = rect.minX - rect.height
            while x < rect.maxX + rect.height {
                ctx.move(to: CGPoint(x: x, y: rect.maxY))
                ctx.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
                x += 11.0
            }
            ctx.strokePath()
            ctx.restoreGState()
        default:
            break
        }
    }

    private func drawColorblindMarker(_ symbol: String, color: NSColor, y: CGFloat) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .bold),
            .foregroundColor: color
        ]
        (symbol as NSString).draw(at: NSPoint(x: 6, y: y + 4), withAttributes: attrs)
    }

    private func drawSyncAnchorIndicator(ctx: CGContext, rect: NSRect, isPending: Bool) {
        ctx.saveGState()
        let color = isPending ? ThemeTokens.modifiedBar : ThemeTokens.accentFocus
        // Crisp dashed alignment hairline at top of anchored row
        color.withAlphaComponent(isPending ? 0.8 : 0.65).setStroke()
        ctx.setLineWidth(1.25)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.move(to: CGPoint(x: 0, y: rect.minY + 0.75))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + 0.75))
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])

        // Luminous diamond pin inside the left edge of gutter
        let cx: CGFloat = 9.0
        let cy = rect.minY + ThemeTokens.defaultRowHeight * 0.5
        let r: CGFloat = 4.0
        ctx.move(to: CGPoint(x: cx, y: cy - r))
        ctx.addLine(to: CGPoint(x: cx + r, y: cy))
        ctx.addLine(to: CGPoint(x: cx, y: cy + r))
        ctx.addLine(to: CGPoint(x: cx - r, y: cy))
        ctx.closePath()
        color.setFill()
        ctx.fillPath()
        ctx.restoreGState()
    }

    private func drawLineNumber(lineNum: Int?, in rect: NSRect) {
        guard let num = lineNum else { return }
        let str = "\(num + 1)" as NSString
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .right
        let attrs: [NSAttributedString.Key: Any] = [
            .font: ThemeTokens.lineNumberFont,
            .foregroundColor: ThemeTokens.lineNumber,
            .paragraphStyle: paragraph
        ]
        str.draw(in: NSRect(x: rect.minX, y: rect.minY + 4, width: rect.width, height: 18), withAttributes: attrs)
    }

    private func drawInlineHighlights(
        ctx: CGContext,
        shaped: CachedLine,
        rowOriginY: CGFloat,
        rowKind: UInt32,
        spansUTF8: [SpanUTF8],
        rawText: String
    ) {
        guard !spansUTF8.isEmpty, let firstCTLine = shaped.lines.first else { return }
        let fillColor: NSColor = (rowKind == 1) ? ThemeTokens.addedInline : (rowKind == 2 ? ThemeTokens.deletedInline : ThemeTokens.modifiedInline)
        let borderColor: NSColor = ((rowKind == 1) ? ThemeTokens.addedBar : (rowKind == 2 ? ThemeTokens.deletedBar : ThemeTokens.modifiedBar)).withAlphaComponent(0.28)

        let textOriginX = Self.gutterWidth + Self.textLeftPadding
        let utf8 = rawText.utf8
        for span in spansUTF8 {
            guard span.start < utf8.count else { continue }
            let endByte = min(span.start + span.len, utf8.count)
            let u16Start = utf8OffsetToUTF16(rawText, byteOffset: span.start)
            let u16End = utf8OffsetToUTF16(rawText, byteOffset: endByte)
            guard u16End > u16Start else { continue }

            let x1 = CTLineGetOffsetForStringIndex(firstCTLine, u16Start, nil)
            let x2 = CTLineGetOffsetForStringIndex(firstCTLine, u16End, nil)
            let highlightRect = NSRect(x: textOriginX + x1 - 1, y: rowOriginY + 2.5, width: max(4, x2 - x1 + 2), height: ThemeTokens.defaultRowHeight - 5)
            let pill = CGPath(roundedRect: highlightRect, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
            fillColor.setFill()
            ctx.addPath(pill)
            ctx.fillPath()
            borderColor.setStroke()
            ctx.setLineWidth(0.75)
            ctx.addPath(pill)
            ctx.strokePath()
        }
    }

    private func drawSearchHighlights(
        ctx: CGContext,
        shaped: CachedLine,
        rowOriginY: CGFloat,
        rawText: String,
        matches: [SearchMatchItem]
    ) {
        guard let firstCTLine = shaped.lines.first else { return }
        let textOriginX = Self.gutterWidth + Self.textLeftPadding
        for m in matches {
            let u16Start = utf8OffsetToUTF16(rawText, byteOffset: m.byteStart)
            let u16End = utf8OffsetToUTF16(rawText, byteOffset: m.byteStart + m.byteLen)
            guard u16End > u16Start else { continue }
            let x1 = CTLineGetOffsetForStringIndex(firstCTLine, u16Start, nil)
            let x2 = CTLineGetOffsetForStringIndex(firstCTLine, u16End, nil)
            let rect = NSRect(x: textOriginX + x1, y: rowOriginY + 2, width: max(3, x2 - x1), height: ThemeTokens.defaultRowHeight - 4)
            let isActive = (m == activeSearchMatch)
            (isActive ? ThemeTokens.hex(0xF5A623, alpha: 0.65) : ThemeTokens.hex(0xF5A623, alpha: 0.28)).setFill()
            ctx.fill(rect)
            if isActive {
                ThemeTokens.accentFocus.setStroke()
                ctx.setLineWidth(1.5)
                ctx.stroke(rect)
            }
        }
    }

    private func drawInvisibleMarkers(ctx: CGContext, shaped: CachedLine, rowOriginY: CGFloat, rawText: String) {
        guard let firstCTLine = shaped.lines.first else { return }
        let textOriginX = Self.gutterWidth + Self.textLeftPadding
        let markerColor = ThemeTokens.textSecondary.withAlphaComponent(0.45)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: ThemeTokens.lineNumberFont,
            .foregroundColor: markerColor
        ]

        var u16Index = 0
        for ch in rawText.prefix(Self.maxShapedLineChars) {
            if ch == " " {
                let x = CTLineGetOffsetForStringIndex(firstCTLine, u16Index, nil)
                ("·" as NSString).draw(at: NSPoint(x: textOriginX + x + 1, y: rowOriginY + 4), withAttributes: attrs)
            } else if ch == "\t" {
                let x = CTLineGetOffsetForStringIndex(firstCTLine, u16Index, nil)
                ("→" as NSString).draw(at: NSPoint(x: textOriginX + x + 1, y: rowOriginY + 4), withAttributes: attrs)
            }
            u16Index += ch.utf16.count
        }
        // End-of-line marker
        let endX = CTLineGetOffsetForStringIndex(firstCTLine, u16Index, nil)
        ("↵" as NSString).draw(at: NSPoint(x: textOriginX + endX + 2, y: rowOriginY + 4), withAttributes: attrs)
    }

    private func drawSelectionIfNeeded(ctx: CGContext, shaped: CachedLine, unifiedRow: Int, rowOriginY: CGFloat) {
        let loRow: Int
        let loCol: Int
        let hiRow: Int
        let hiCol: Int

        if isAllSelected, let session = session, session.totalUnifiedRows > 0 {
            loRow = 0
            loCol = 0
            hiRow = session.totalUnifiedRows - 1
            hiCol = Int.max
        } else if let anchorRow = selectionAnchorRow, let anchorCol = selectionAnchorColUTF16 {
            guard anchorRow != caretRow || anchorCol != caretColUTF16 else { return }
            if anchorRow < caretRow || (anchorRow == caretRow && anchorCol <= caretColUTF16) {
                (loRow, loCol, hiRow, hiCol) = (anchorRow, anchorCol, caretRow, caretColUTF16)
            } else {
                (loRow, loCol, hiRow, hiCol) = (caretRow, caretColUTF16, anchorRow, anchorCol)
            }
        } else {
            return
        }

        guard unifiedRow >= loRow && unifiedRow <= hiRow else { return }

        let lineLen = (shaped.displayText as NSString).length
        let startCol: Int
        let endCol: Int
        if loRow == hiRow {
            startCol = min(loCol, lineLen)
            endCol = min(hiCol, lineLen)
        } else if unifiedRow == loRow {
            startCol = min(loCol, lineLen)
            endCol = lineLen
        } else if unifiedRow == hiRow {
            startCol = 0
            endCol = min(hiCol, lineLen)
        } else {
            startCol = 0
            endCol = lineLen
        }

        let textOriginX = Self.gutterWidth + Self.textLeftPadding
        let lineAdvance: CGFloat = 22.0
        ThemeTokens.selectionFill.setFill()

        // Empty line inside a multi-line selection still gets a clean visual selection stub
        if lineLen == 0 {
            if loRow < hiRow && unifiedRow < hiRow {
                ctx.fill(NSRect(x: textOriginX, y: rowOriginY + 1, width: 10, height: ThemeTokens.defaultRowHeight - 2))
            }
            return
        }

        let extendsPastLineEnd = (loRow < hiRow && unifiedRow < hiRow)
        guard endCol > startCol || extendsPastLineEnd else { return }

        for (idx, ctLine) in shaped.lines.enumerated() {
            let cfRange = CTLineGetStringRange(ctLine)
            let segStart = cfRange.location
            let segEnd = cfRange.location + cfRange.length
            let subStart = max(startCol, segStart)
            let subEnd = min(endCol, segEnd)
            let isLastWrappedLine = (idx == shaped.lines.count - 1)
            guard subEnd > subStart || (extendsPastLineEnd && isLastWrappedLine && startCol <= segEnd) else { continue }

            let x1 = CTLineGetOffsetForStringIndex(ctLine, min(max(subStart, segStart), segEnd), nil)
            let x2 = CTLineGetOffsetForStringIndex(ctLine, min(max(subEnd, segStart), segEnd), nil)
            let extraTail: CGFloat = (extendsPastLineEnd && isLastWrappedLine) ? 8.0 : 0.0
            let lineY = rowOriginY + CGFloat(idx) * lineAdvance + 1
            let lineH = (idx == 0 && shaped.lines.count == 1) ? (ThemeTokens.defaultRowHeight - 2) : (lineAdvance - 1)
            ctx.fill(NSRect(x: textOriginX + x1, y: lineY, width: max(4, x2 - x1 + extraTail), height: lineH))
        }
    }

    private func drawCoreTextLines(
        ctx: CGContext,
        shaped: CachedLine,
        rowOriginY: CGFloat,
        markedRangeUTF16: NSRange?
    ) {
        let textOriginX = Self.gutterWidth + Self.textLeftPadding
        let lineAdvance: CGFloat = 22.0

        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1.0, y: -1.0)
        for (idx, ctLine) in shaped.lines.enumerated() {
            let baselineY = rowOriginY + 16.5 + CGFloat(idx) * lineAdvance
            ctx.textPosition = CGPoint(x: textOriginX, y: baselineY)
            CTLineDraw(ctLine, ctx)

            if idx == 0, let mRange = markedRangeUTF16, mRange.length > 0 {
                let x1 = CTLineGetOffsetForStringIndex(ctLine, mRange.location, nil)
                let x2 = CTLineGetOffsetForStringIndex(ctLine, mRange.location + mRange.length, nil)
                ThemeTokens.markedUnderline.setStroke()
                ctx.setLineWidth(1.5)
                ctx.move(to: CGPoint(x: textOriginX + x1, y: baselineY + 3))
                ctx.addLine(to: CGPoint(x: textOriginX + x2, y: baselineY + 3))
                ctx.strokePath()
            }
        }
        ctx.restoreGState()
    }

    private func shapedLines(
        unifiedRow: Int,
        text: String,
        syntaxSpans: [SpanUTF8],
        wrapWidth: CGFloat,
        isDark: Bool
    ) -> CachedLine {
        let wrapBucket = softWrapEnabled ? Int(wrapWidth / 8.0) : 0
        var hasher = Hasher()
        hasher.combine(text)
        hasher.combine(syntaxSpans.count)
        let key = CacheKey(
            row: unifiedRow,
            wrapBucket: wrapBucket,
            isDark: isDark,
            themeRaw: "\(ThemeTokens.activeTheme.rawValue)-\(ThemeTokens.isColorblindMode)",
            fontSizeTenths: Int((ThemeTokens.codeFontSize * 10).rounded()),
            showInvisibles: showInvisibles,
            tabWidth: tabWidth,
            textHash: hasher.finalize()
        )

        if let cached = lineCache[key] {
            return cached
        }

        let displayText: String
        let truncated: Bool
        if text.utf8.count > Self.maxShapedLineChars {
            let prefix = String(text.prefix(Self.maxShapedLineChars))
            displayText = prefix + " … [\(text.utf8.count) B]"
            truncated = true
        } else {
            displayText = text
            truncated = false
        }

        let paragraph = NSMutableParagraphStyle()
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: ThemeTokens.codeFont]).width
        paragraph.defaultTabInterval = max(12.0, spaceWidth * CGFloat(tabWidth))
        paragraph.tabStops = []

        let attr = NSMutableAttributedString(
            string: displayText,
            attributes: [
                .font: ThemeTokens.codeFont,
                .foregroundColor: ThemeTokens.textPrimary,
                .paragraphStyle: paragraph
            ]
        )

        if !truncated && !syntaxSpans.isEmpty {
            let totalU16 = attr.length
            for span in syntaxSpans {
                let color: NSColor
                switch span.kind {
                case 1: color = ThemeTokens.syntaxKeyword
                case 2: color = ThemeTokens.syntaxString
                case 3: color = ThemeTokens.syntaxComment
                default: continue
                }
                let u16Start = utf8OffsetToUTF16(displayText, byteOffset: span.start)
                let u16End = utf8OffsetToUTF16(displayText, byteOffset: span.start + span.len)
                if u16Start < totalU16 && u16End > u16Start {
                    let range = NSRange(location: u16Start, length: min(u16End, totalU16) - u16Start)
                    attr.addAttribute(.foregroundColor, value: color, range: range)
                }
            }
        }

        var lines: [CTLine] = []
        if softWrapEnabled && attr.length > 0 {
            let typesetter = CTTypesetterCreateWithAttributedString(attr)
            var idx = 0
            while idx < attr.length {
                let breakLen = max(1, CTTypesetterSuggestLineBreak(typesetter, idx, Double(wrapWidth)))
                let ctLine = CTTypesetterCreateLine(typesetter, CFRange(location: idx, length: breakLen))
                lines.append(ctLine)
                idx += breakLen
                if lines.count >= 16 { break }
            }
        } else {
            lines.append(CTLineCreateWithAttributedString(attr))
        }

        let visualHeight = max(ThemeTokens.defaultRowHeight, CGFloat(lines.count) * 22.0 + 2.0)
        let entry = CachedLine(lines: lines, displayText: displayText, height: visualHeight)

        if cacheOrder.count >= maxCacheEntries {
            let evicted = cacheOrder.removeFirst()
            lineCache.removeValue(forKey: evicted)
        }
        lineCache[key] = entry
        cacheOrder.append(key)
        return entry
    }

    private func estimateWrappedHeight(for text: String, wrapWidth: CGFloat) -> CGFloat {
        guard softWrapEnabled, !text.isEmpty else { return ThemeTokens.defaultRowHeight }
        let charWidth: CGFloat = 7.6
        let charsPerLine = max(16, Int(wrapWidth / charWidth))
        let count = min(text.count, Self.maxShapedLineChars)
        let wrappedLines = min(16, max(1, (count + charsPerLine - 1) / charsPerLine))
        return max(ThemeTokens.defaultRowHeight, CGFloat(wrappedLines) * 22.0 + 2.0)
    }

    private func utf8OffsetToUTF16(_ s: String, byteOffset: Int) -> Int {
        let clamped = min(max(0, byteOffset), s.utf8.count)
        let idx = s.utf8.index(s.utf8.startIndex, offsetBy: clamped)
        let validIdx = s.index(idx, offsetBy: 0, limitedBy: s.endIndex) ?? s.endIndex
        return s.utf16.distance(from: s.utf16.startIndex, to: validIdx)
    }

    // MARK: - Caret & Mouse Selection

    func updateCaretIndicator() {
        // Show caret indicator in read-only panes too (dimmed) so users always see their Shift+Click anchor!
        guard window?.firstResponder === self else {
            insertionIndicator.displayMode = .hidden
            return
        }
        insertionIndicator.color = isReadOnly ? ThemeTokens.textSecondary.withAlphaComponent(0.75) : ThemeTokens.accentFocus
        let rect = caretLocalRect()
        insertionIndicator.frame = NSRect(x: rect.minX, y: rect.minY + 3, width: 2.0, height: ThemeTokens.defaultRowHeight - 6)
        insertionIndicator.displayMode = .automatic
    }

    func caretLocalRect() -> NSRect {
        let y = CGFloat(heightIndex.yOffset(forRow: caretRow))
        let textOriginX = Self.gutterWidth + Self.textLeftPadding
        var xOffset: CGFloat = 0
        var subLineOffsetY: CGFloat = 0
        if let shaped = cachedOrShapedLine(forRow: caretRow) {
            let lineLen = (shaped.displayText as NSString).length
            let clampedCol = min(max(0, caretColUTF16), lineLen)
            for (idx, ctLine) in shaped.lines.enumerated() {
                let r = CTLineGetStringRange(ctLine)
                let isLast = (idx == shaped.lines.count - 1)
                if (clampedCol >= r.location && clampedCol < r.location + r.length) || isLast {
                    xOffset = CTLineGetOffsetForStringIndex(ctLine, clampedCol, nil)
                    subLineOffsetY = CGFloat(idx) * 22.0
                    break
                }
            }
        }
        return NSRect(x: textOriginX + xOffset, y: y + subLineOffsetY, width: 2.0, height: ThemeTokens.defaultRowHeight)
    }

    override func mouseDown(with event: NSEvent) {
        stopDragAutoScroll()
        window?.makeFirstResponder(self)
        onFocusSide?(side)
        isAllSelected = false
        goalColUTF16 = nil

        let pt = convert(event.locationInWindow, from: nil)
        let (row, col) = hitTest(point: pt)
        let isShift = event.modifierFlags.contains(.shift)

        // Line-number gutter click / Shift+Click: instant whole-line selection
        if pt.x <= Self.gutterWidth {
            isGutterLineDrag = true
            if isShift {
                let anchorRow = selectionAnchorRow ?? caretRow
                gutterAnchorRow = anchorRow
                applyGutterLineSelection(fromRow: anchorRow, toRow: row)
            } else {
                gutterAnchorRow = row
                applyGutterLineSelection(fromRow: row, toRow: row)
            }
            notifySelectionAndCaretChanged()
            updateCaretIndicator()
            needsDisplay = true
            return
        }

        isGutterLineDrag = false
        if isShift {
            // Preserve existing anchor (or anchor at previous caret) and extend across screens!
            if selectionAnchorRow == nil || selectionAnchorColUTF16 == nil {
                selectionAnchorRow = caretRow
                selectionAnchorColUTF16 = caretColUTF16
            }
            caretRow = row
            caretColUTF16 = col
        } else if event.clickCount == 2 {
            let (wStart, wEnd) = wordRangeUTF16(inRow: row, aroundCol: col)
            selectionAnchorRow = row
            selectionAnchorColUTF16 = wStart
            caretRow = row
            caretColUTF16 = wEnd
        } else if event.clickCount >= 3 {
            let len = lineLengthUTF16(forRow: row)
            selectionAnchorRow = row
            selectionAnchorColUTF16 = 0
            caretRow = row
            caretColUTF16 = len
        } else {
            caretRow = row
            caretColUTF16 = col
            selectionAnchorRow = row
            selectionAnchorColUTF16 = col
        }

        notifySelectionAndCaretChanged()
        updateCaretIndicator()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        isAllSelected = false
        goalColUTF16 = nil
        lastDragWindowPoint = event.locationInWindow
        updateSelectionForDrag(windowPoint: event.locationInWindow)

        let pt = convert(event.locationInWindow, from: nil)
        let vis = visibleRect
        if pt.y < vis.minY + 12 || pt.y > vis.maxY - 12 || pt.x < vis.minX + 12 || pt.x > vis.maxX - 12 {
            startDragAutoScrollIfNeeded()
        } else {
            stopDragAutoScroll()
        }
    }

    override func mouseUp(with event: NSEvent) {
        stopDragAutoScroll()
        isGutterLineDrag = false
        lastDragWindowPoint = nil
        super.mouseUp(with: event)
    }

    private func updateSelectionForDrag(windowPoint: NSPoint) {
        let pt = convert(windowPoint, from: nil)
        let (row, col) = hitTest(point: pt)
        if isGutterLineDrag {
            applyGutterLineSelection(fromRow: gutterAnchorRow, toRow: row)
        } else {
            if selectionAnchorRow == nil || selectionAnchorColUTF16 == nil {
                selectionAnchorRow = caretRow
                selectionAnchorColUTF16 = caretColUTF16
            }
            caretRow = row
            caretColUTF16 = col
        }
        notifySelectionAndCaretChanged()
        updateCaretIndicator()
        needsDisplay = true
    }

    private func startDragAutoScrollIfNeeded() {
        guard dragAutoScrollTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.handleDragAutoScrollTick()
        }
        RunLoop.main.add(timer, forMode: .common)
        dragAutoScrollTimer = timer
    }

    private func stopDragAutoScroll() {
        dragAutoScrollTimer?.invalidate()
        dragAutoScrollTimer = nil
    }

    private func handleDragAutoScrollTick() {
        guard (NSEvent.pressedMouseButtons & 1) != 0,
              let winPt = lastDragWindowPoint,
              let scrollView = enclosingScrollView else {
            stopDragAutoScroll()
            return
        }
        let clipView = scrollView.contentView
        let vis = clipView.bounds
        let pt = convert(winPt, from: nil)

        var dy: CGFloat = 0
        if pt.y > vis.maxY - 10 {
            let overshoot = max(1, pt.y - (vis.maxY - 10))
            dy = min(96, max(5, overshoot * 0.42))
        } else if pt.y < vis.minY + 10 {
            let overshoot = max(1, (vis.minY + 10) - pt.y)
            dy = -min(96, max(5, overshoot * 0.42))
        }

        var dx: CGFloat = 0
        if pt.x > vis.maxX - 10 {
            dx = min(40, max(4, (pt.x - (vis.maxX - 10)) * 0.35))
        } else if pt.x < vis.minX + 10 && vis.minX > 0 {
            dx = -min(40, max(4, ((vis.minX + 10) - pt.x) * 0.35))
        }

        if dy != 0 || dx != 0 {
            let maxY = max(0, bounds.height - vis.height)
            let maxX = max(0, bounds.width - vis.width)
            let targetY = min(maxY, max(0, vis.origin.y + dy))
            let targetX = min(maxX, max(0, vis.origin.x + dx))
            if abs(targetY - vis.origin.y) > 0.25 || abs(targetX - vis.origin.x) > 0.25 {
                scroll(NSPoint(x: targetX, y: targetY))
                updateSelectionForDrag(windowPoint: winPt)
            }
        }
    }

    private func applyGutterLineSelection(fromRow: Int, toRow: Int) {
        let maxRow = max(0, heightIndex.rowCount - 1)
        let aRow = max(0, min(maxRow, fromRow))
        let hRow = max(0, min(maxRow, toRow))
        if hRow >= aRow {
            selectionAnchorRow = aRow
            selectionAnchorColUTF16 = 0
            caretRow = hRow
            caretColUTF16 = lineLengthUTF16(forRow: hRow)
        } else {
            selectionAnchorRow = aRow
            selectionAnchorColUTF16 = lineLengthUTF16(forRow: aRow)
            caretRow = hRow
            caretColUTF16 = 0
        }
    }

    private func hitTest(point: NSPoint) -> (Int, Int) {
        let maxRow = max(0, heightIndex.rowCount - 1)
        let clampedY = max(0, point.y)
        let row = max(0, min(maxRow, heightIndex.row(atY: Double(clampedY))))
        let textOriginX = Self.gutterWidth + Self.textLeftPadding
        var col = 0
        if let shaped = cachedOrShapedLine(forRow: row), !shaped.lines.isEmpty {
            let rowOriginY = CGFloat(heightIndex.yOffset(forRow: row))
            let lineIdx = softWrapEnabled
                ? max(0, min(shaped.lines.count - 1, Int(floor(max(0, clampedY - rowOriginY) / 22.0))))
                : 0
            let ctLine = shaped.lines[lineIdx]
            let relX = max(0, point.x - textOriginX)
            let idx = CTLineGetStringIndexForPosition(ctLine, CGPoint(x: relX, y: 12))
            if idx != kCFNotFound {
                col = min(idx, (shaped.displayText as NSString).length)
            }
        }
        return (row, col)
    }

    private func cachedOrShapedLine(forRow unifiedRow: Int) -> CachedLine? {
        guard let row = currentOrFetchedRow(unifiedRow) else { return nil }
        let rawText = (side == .left) ? row.leftText : row.rightText
        let syntaxSpans = (side == .left) ? row.leftSyntaxSpans : row.rightSyntaxSpans
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let wrapWidth = max(120.0, bounds.width - Self.gutterWidth - Self.textLeftPadding - 12.0)
        return shapedLines(
            unifiedRow: unifiedRow,
            text: rawText,
            syntaxSpans: syntaxSpans,
            wrapWidth: wrapWidth,
            isDark: isDark
        )
    }

    // MARK: - Keyboard, Edit Actions & NSTextInputClient

    override func keyDown(with event: NSEvent) {
        let state = Self.signposter.beginInterval("DiffTextView.keyDown")
        defer { Self.signposter.endInterval("DiffTextView.keyDown", state) }
        interpretKeyEvents([event])
    }

    @objc func copy(_ sender: Any?) {
        guard let selected = selectedTextString(), !selected.isEmpty else { return }
        writeToPasteboardAndNotify(selected)
    }

    func copySingleRow(_ unifiedRow: Int) {
        guard let row = currentOrFetchedRow(unifiedRow),
              (side == .left ? row.leftLine : row.rightLine) != nil else { return }
        let text = (side == .left) ? row.leftText : row.rightText
        writeToPasteboardAndNotify(text)
    }

    func copyHunk(hunkIndex: Int) {
        guard let session = session, hunkIndex >= 0, hunkIndex < session.hunks.count else { return }
        let hunk = session.hunks[hunkIndex]
        let startRow = Int(hunk.unifiedStart)
        let count = Int(hunk.unifiedCount)
        guard count > 0 else { return }
        var lines: [String] = []
        var offset = 0
        while offset < count {
            let chunk = min(4_096, count - offset)
            let rows = session.fetchViewport(startRow: startRow + offset, count: chunk)
            for r in rows {
                let hasLine = (side == .left) ? (r.leftLine != nil) : (r.rightLine != nil)
                if hasLine {
                    lines.append((side == .left) ? r.leftText : r.rightText)
                }
            }
            offset += chunk
        }
        guard !lines.isEmpty else { return }
        writeToPasteboardAndNotify(lines.joined(separator: "\n"))
    }

    func copyWholeSide() {
        guard let text = session?.fullText(isRight: side == .right), !text.isEmpty else { return }
        writeToPasteboardAndNotify(text)
    }

    private func writeToPasteboardAndNotify(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        let lineCount = text.components(separatedBy: "\n").count
        onCopied?(lineCount, text.count)
    }

    @objc func cut(_ sender: Any?) {
        guard !isReadOnly else { NSSound.beep(); return }
        copy(sender)
        if selectedBufferRange() != nil {
            insertText("", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }

    @objc func paste(_ sender: Any?) {
        guard !isReadOnly else { NSSound.beep(); return }
        guard let str = NSPasteboard.general.string(forType: .string), !str.isEmpty else { return }
        insertText(str, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    @objc override func selectAll(_ sender: Any?) {
        guard let session = session, session.totalUnifiedRows > 0 else { return }
        isAllSelected = true
        selectionAnchorRow = 0
        selectionAnchorColUTF16 = 0
        caretRow = session.totalUnifiedRows - 1
        caretColUTF16 = currentLineLengthUTF16()
        goalColUTF16 = nil
        notifySelectionAndCaretChanged()
        updateCaretIndicator()
        needsDisplay = true
    }

    func selectedTextString() -> String? {
        if isAllSelected {
            return session?.fullText(isRight: side == .right)
        }
        guard let anchorRow = selectionAnchorRow,
              let anchorCol = selectionAnchorColUTF16 else { return nil }
        if anchorRow == caretRow && anchorCol == caretColUTF16 { return nil }

        let (loRow, loCol, hiRow, hiCol): (Int, Int, Int, Int)
        if anchorRow < caretRow || (anchorRow == caretRow && anchorCol <= caretColUTF16) {
            (loRow, loCol, hiRow, hiCol) = (anchorRow, anchorCol, caretRow, caretColUTF16)
        } else {
            (loRow, loCol, hiRow, hiCol) = (caretRow, caretColUTF16, anchorRow, anchorCol)
        }

        if loRow == hiRow {
            guard let row = currentOrFetchedRow(loRow),
                  (side == .left ? row.leftLine : row.rightLine) != nil else { return nil }
            let text = ((side == .left) ? row.leftText : row.rightText) as NSString
            let lo = max(0, min(loCol, text.length))
            let hi = max(lo, min(hiCol, text.length))
            guard hi > lo else { return nil }
            return text.substring(with: NSRange(location: lo, length: hi - lo))
        }

        guard let session = session else { return nil }
        let totalSpan = hiRow - loRow + 1
        var parts: [String] = []
        parts.reserveCapacity(min(totalSpan, 4_096))

        var offset = 0
        while offset < totalSpan {
            let chunk = min(4_096, totalSpan - offset)
            let rows = session.fetchViewport(startRow: loRow + offset, count: chunk)
            for r in rows {
                let hasLine = (side == .left) ? (r.leftLine != nil) : (r.rightLine != nil)
                guard hasLine else { continue }
                let ns = ((side == .left) ? r.leftText : r.rightText) as NSString
                if r.unifiedRow == loRow {
                    let start = max(0, min(loCol, ns.length))
                    parts.append(ns.substring(from: start))
                } else if r.unifiedRow == hiRow {
                    let end = max(0, min(hiCol, ns.length))
                    parts.append(ns.substring(to: end))
                } else {
                    parts.append(ns as String)
                }
            }
            offset += chunk
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: "\n")
    }

    private func selectedBufferRange() -> (startLine: Int, startCol: Int, endLine: UInt32, endCol: Int)? {
        if isAllSelected {
            return (0, 0, UInt32.max, 0)
        }
        guard let session = session,
              let anchorRow = selectionAnchorRow,
              let anchorCol = selectionAnchorColUTF16 else { return nil }
        if anchorRow == caretRow && anchorCol == caretColUTF16 { return nil }

        let (loRow, loCol, hiRow, hiCol): (Int, Int, Int, Int)
        if anchorRow < caretRow || (anchorRow == caretRow && anchorCol <= caretColUTF16) {
            (loRow, loCol, hiRow, hiCol) = (anchorRow, anchorCol, caretRow, caretColUTF16)
        } else {
            (loRow, loCol, hiRow, hiCol) = (caretRow, caretColUTF16, anchorRow, anchorCol)
        }

        if loRow == hiRow {
            guard let row = currentOrFetchedRow(loRow),
                  let realLine = (side == .left) ? row.leftLine : row.rightLine else { return nil }
            return (realLine, loCol, UInt32(realLine), hiCol)
        }

        let spanCount = min(hiRow - loRow + 1, 100_000)
        let rows = session.fetchViewport(startRow: loRow, count: spanCount)
        var firstReal: (uRow: Int, line: Int)?
        var lastReal: (uRow: Int, line: Int, lenU16: Int)?
        for r in rows {
            if let ln = (side == .left) ? r.leftLine : r.rightLine {
                if firstReal == nil { firstReal = (r.unifiedRow, ln) }
                let txt = (side == .left) ? r.leftText : r.rightText
                lastReal = (r.unifiedRow, ln, (txt as NSString).length)
            }
        }
        guard let first = firstReal, let last = lastReal else { return nil }
        let startCol = (first.uRow == loRow) ? loCol : 0
        let endCol = (last.uRow == hiRow) ? hiCol : last.lenU16
        return (first.line, startCol, UInt32(last.line), endCol)
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard !isReadOnly, let session = session else {
            if isReadOnly { NSSound.beep() }
            return
        }
        let inserted: String
        if let s = string as? String {
            inserted = s
        } else if let attr = string as? NSAttributedString {
            inserted = attr.string
        } else {
            return
        }

        let wasAllSelected = isAllSelected
        let wasEmptySide = session.fullText(isRight: side == .right).isEmpty
        markedTextStorage = ""
        markedSelectedRange = NSRange(location: 0, length: 0)

        let selRange = selectedBufferRange()
        let insertStart: Int

        if let range = selRange {
            insertStart = range.startCol
            session.applyRangeEdit(
                isRight: side == .right,
                startLine: range.startLine,
                startUTF16: range.startCol,
                endLine: range.endLine,
                endUTF16: range.endCol,
                inserted: inserted
            ) { [weak self] in
                guard let self else { return }
                self.invalidateLayoutCache()
                self.onEditApplied?(self.side)
            }
        } else {
            let targetLine: Int
            if let row = currentOrFetchedRow(caretRow), let realLine = (side == .left) ? row.leftLine : row.rightLine {
                targetLine = realLine
            } else {
                // Empty buffer or filler row -> insert at line 0
                targetLine = 0
            }

            let deleteLen: Int
            if replacementRange.location != NSNotFound {
                insertStart = replacementRange.location
                deleteLen = replacementRange.length
            } else {
                insertStart = caretColUTF16
                deleteLen = 0
            }

            session.applyLineEdit(
                isRight: side == .right,
                lineIndex: targetLine,
                utf16Start: insertStart,
                utf16DeletedLen: deleteLen,
                inserted: inserted
            ) { [weak self] in
                guard let self else { return }
                self.invalidateLayoutCache()
                self.onEditApplied?(self.side)
            }
        }

        isAllSelected = false
        selectionAnchorRow = nil
        selectionAnchorColUTF16 = nil

        if inserted.contains("\n") || inserted.contains("\r") {
            if wasAllSelected || wasEmptySide {
                caretRow = 0
                caretColUTF16 = 0
            } else {
                let tail = inserted.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r" }).last ?? ""
                caretRow = min(max(0, session.totalUnifiedRows - 1), caretRow)
                caretColUTF16 = (String(tail) as NSString).length
            }
        } else {
            caretColUTF16 = insertStart + (inserted as NSString).length
        }

        invalidateLayoutCache()
        onEditApplied?(side)
        onCaretChanged?(caretRow, caretColUTF16)
        updateCaretIndicator()
        needsDisplay = true
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard !isReadOnly else { return }
        if let s = string as? String {
            markedTextStorage = s
        } else if let attr = string as? NSAttributedString {
            markedTextStorage = attr.string
        } else {
            markedTextStorage = ""
        }
        markedSelectedRange = selectedRange
        needsDisplay = true
    }

    func unmarkText() {
        markedTextStorage = ""
        markedSelectedRange = NSRange(location: 0, length: 0)
        needsDisplay = true
    }

    func selectedRange() -> NSRange {
        if let anchorRow = selectionAnchorRow, let anchorCol = selectionAnchorColUTF16, anchorRow == caretRow {
            return NSRange(location: min(anchorCol, caretColUTF16), length: abs(caretColUTF16 - anchorCol))
        }
        return NSRange(location: caretColUTF16, length: 0)
    }

    func markedRange() -> NSRange {
        if markedTextStorage.isEmpty {
            return NSRange(location: NSNotFound, length: 0)
        }
        return NSRange(location: caretColUTF16, length: (markedTextStorage as NSString).length)
    }

    func hasMarkedText() -> Bool {
        !markedTextStorage.isEmpty
    }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard let row = currentOrFetchedRow(caretRow) else { return nil }
        let ns = ((side == .left) ? row.leftText : row.rightText) as NSString
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: ns.length))
        actualRange?.pointee = clamped
        guard clamped.length > 0 else { return nil }
        return NSAttributedString(string: ns.substring(with: clamped))
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        [.underlineStyle, .foregroundColor, .backgroundColor]
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        actualRange?.pointee = range
        let localRect = caretLocalRect()
        let windowRect = convert(localRect, to: nil)
        return window?.convertToScreen(windowRect) ?? windowRect
    }

    func characterIndex(for point: NSPoint) -> Int {
        guard let window = window else { return 0 }
        let windowPoint = window.convertPoint(fromScreen: point)
        let localPoint = convert(windowPoint, from: nil)
        return hitTest(point: localPoint).1
    }

    override func doCommand(by selector: Selector) {
        switch selector {
        // Horizontal movement & Shift-selection
        case #selector(NSResponder.moveLeft(_:)):
            moveHorizontal(delta: -1, extend: false)
        case #selector(NSResponder.moveLeftAndModifySelection(_:)):
            moveHorizontal(delta: -1, extend: true)
        case #selector(NSResponder.moveRight(_:)):
            moveHorizontal(delta: +1, extend: false)
        case #selector(NSResponder.moveRightAndModifySelection(_:)):
            moveHorizontal(delta: +1, extend: true)

        // Word-wise movement & Shift-selection (⌥← / ⌥→ / ⌥⇧← / ⌥⇧→)
        case #selector(NSResponder.moveWordLeft(_:)),
             #selector(NSResponder.moveWordBackward(_:)):
            moveWord(direction: -1, extend: false)
        case #selector(NSResponder.moveWordLeftAndModifySelection(_:)),
             #selector(NSResponder.moveWordBackwardAndModifySelection(_:)):
            moveWord(direction: -1, extend: true)
        case #selector(NSResponder.moveWordRight(_:)),
             #selector(NSResponder.moveWordForward(_:)):
            moveWord(direction: +1, extend: false)
        case #selector(NSResponder.moveWordRightAndModifySelection(_:)),
             #selector(NSResponder.moveWordForwardAndModifySelection(_:)):
            moveWord(direction: +1, extend: true)

        // Line start / end movement & Shift-selection (⌘← / ⌘→ / ⌘⇧← / ⌘⇧→)
        case #selector(NSResponder.moveToBeginningOfLine(_:)),
             #selector(NSResponder.moveToLeftEndOfLine(_:)):
            moveCaret(toRow: caretRow, col: 0, extend: false, preserveGoalCol: false)
        case #selector(NSResponder.moveToBeginningOfLineAndModifySelection(_:)),
             #selector(NSResponder.moveToLeftEndOfLineAndModifySelection(_:)):
            moveCaret(toRow: caretRow, col: 0, extend: true, preserveGoalCol: false)
        case #selector(NSResponder.moveToEndOfLine(_:)),
             #selector(NSResponder.moveToRightEndOfLine(_:)):
            moveCaret(toRow: caretRow, col: currentLineLengthUTF16(), extend: false, preserveGoalCol: false)
        case #selector(NSResponder.moveToEndOfLineAndModifySelection(_:)),
             #selector(NSResponder.moveToRightEndOfLineAndModifySelection(_:)):
            moveCaret(toRow: caretRow, col: currentLineLengthUTF16(), extend: true, preserveGoalCol: false)

        // Vertical line movement & Shift-selection (↑ / ↓ / ⇧↑ / ⇧↓)
        case #selector(NSResponder.moveUp(_:)):
            moveVertical(rowDelta: -1, extend: false)
        case #selector(NSResponder.moveUpAndModifySelection(_:)):
            moveVertical(rowDelta: -1, extend: true)
        case #selector(NSResponder.moveDown(_:)):
            moveVertical(rowDelta: +1, extend: false)
        case #selector(NSResponder.moveDownAndModifySelection(_:)):
            moveVertical(rowDelta: +1, extend: true)

        // Page Up / Page Down & Shift-selection
        case #selector(NSResponder.pageUp(_:)),
             #selector(NSResponder.scrollPageUp(_:)):
            moveVertical(rowDelta: -visiblePageRowCount(), extend: false)
        case #selector(NSResponder.pageUpAndModifySelection(_:)):
            moveVertical(rowDelta: -visiblePageRowCount(), extend: true)
        case #selector(NSResponder.pageDown(_:)),
             #selector(NSResponder.scrollPageDown(_:)):
            moveVertical(rowDelta: +visiblePageRowCount(), extend: false)
        case #selector(NSResponder.pageDownAndModifySelection(_:)):
            moveVertical(rowDelta: +visiblePageRowCount(), extend: true)

        // Document start / end & Shift-selection (⌘↑ / ⌘↓ / ⌘⇧↑ / ⌘⇧↓)
        case #selector(NSResponder.moveToBeginningOfDocument(_:)):
            moveCaret(toRow: 0, col: 0, extend: false, preserveGoalCol: false)
        case #selector(NSResponder.moveToBeginningOfDocumentAndModifySelection(_:)):
            moveCaret(toRow: 0, col: 0, extend: true, preserveGoalCol: false)
        case #selector(NSResponder.moveToEndOfDocument(_:)):
            let last = max(0, heightIndex.rowCount - 1)
            moveCaret(toRow: last, col: lineLengthUTF16(forRow: last), extend: false, preserveGoalCol: false)
        case #selector(NSResponder.moveToEndOfDocumentAndModifySelection(_:)):
            let last = max(0, heightIndex.rowCount - 1)
            moveCaret(toRow: last, col: lineLengthUTF16(forRow: last), extend: true, preserveGoalCol: false)

        case #selector(NSResponder.cancelOperation(_:)):
            if hasActiveSelection {
                clearSelectionAndRefresh()
            } else {
                super.doCommand(by: selector)
            }

        case #selector(NSResponder.deleteBackward(_:)):
            guard !isReadOnly, let session = session else {
                if isReadOnly { NSSound.beep() }
                return
            }
            if selectedBufferRange() != nil {
                insertText("", replacementRange: NSRange(location: NSNotFound, length: 0))
                return
            }
            guard caretColUTF16 > 0,
                  let row = currentOrFetchedRow(caretRow),
                  let realLine = (side == .left) ? row.leftLine : row.rightLine else {
                return
            }
            session.applyLineEdit(isRight: side == .right, lineIndex: realLine, utf16Start: caretColUTF16 - 1, utf16DeletedLen: 1, inserted: "") { [weak self] in
                guard let self else { return }
                self.invalidateLayoutCache()
                self.onEditApplied?(self.side)
            }
            caretColUTF16 -= 1
            invalidateLayoutCache()
            onEditApplied?(side)
            clearSelectionAndRefresh()
        case #selector(NSResponder.insertNewline(_:)):
            insertText("\n", replacementRange: NSRange(location: NSNotFound, length: 0))
            caretRow = min(max(0, heightIndex.rowCount - 1), caretRow + 1)
            caretColUTF16 = 0
            clearSelectionAndRefresh()
        default:
            super.doCommand(by: selector)
        }
    }

    private func moveHorizontal(delta: Int, extend: Bool) {
        if !extend && hasActiveSelection,
           let aRow = selectionAnchorRow, let aCol = selectionAnchorColUTF16 {
            // Standard macOS behavior: Left collapses to start of selection, Right collapses to end
            let (loRow, loCol, hiRow, hiCol) = (aRow < caretRow || (aRow == caretRow && aCol <= caretColUTF16))
                ? (aRow, aCol, caretRow, caretColUTF16)
                : (caretRow, caretColUTF16, aRow, aCol)
            if delta < 0 {
                moveCaret(toRow: loRow, col: loCol, extend: false, preserveGoalCol: false)
            } else {
                moveCaret(toRow: hiRow, col: hiCol, extend: false, preserveGoalCol: false)
            }
            return
        }

        if delta < 0 {
            if caretColUTF16 > 0 {
                moveCaret(toRow: caretRow, col: caretColUTF16 - 1, extend: extend, preserveGoalCol: false)
            } else if caretRow > 0 {
                let prevRow = caretRow - 1
                moveCaret(toRow: prevRow, col: lineLengthUTF16(forRow: prevRow), extend: extend, preserveGoalCol: false)
            }
        } else {
            let lineLen = currentLineLengthUTF16()
            if caretColUTF16 < lineLen {
                moveCaret(toRow: caretRow, col: caretColUTF16 + 1, extend: extend, preserveGoalCol: false)
            } else if caretRow + 1 < heightIndex.rowCount {
                moveCaret(toRow: caretRow + 1, col: 0, extend: extend, preserveGoalCol: false)
            }
        }
    }

    private func moveVertical(rowDelta: Int, extend: Bool) {
        let stickyCol = goalColUTF16 ?? caretColUTF16
        let maxRow = max(0, heightIndex.rowCount - 1)
        let targetRow = max(0, min(maxRow, caretRow + rowDelta))
        let targetCol = min(lineLengthUTF16(forRow: targetRow), stickyCol)
        goalColUTF16 = stickyCol
        moveCaret(toRow: targetRow, col: targetCol, extend: extend, preserveGoalCol: true)
    }

    private func moveWord(direction: Int, extend: Bool) {
        guard let row = currentOrFetchedRow(caretRow) else { return }
        let text = ((side == .left) ? row.leftText : row.rightText) as NSString
        let len = text.length
        var idx = max(0, min(len, caretColUTF16))

        if direction < 0 {
            if idx == 0 {
                if caretRow > 0 {
                    let prevRow = caretRow - 1
                    moveCaret(toRow: prevRow, col: lineLengthUTF16(forRow: prevRow), extend: extend, preserveGoalCol: false)
                }
                return
            }
            while idx > 0 && isWhitespaceUnit(text.character(at: idx - 1)) { idx -= 1 }
            if idx > 0 {
                let targetClass = charClass(text.character(at: idx - 1))
                while idx > 0 && charClass(text.character(at: idx - 1)) == targetClass { idx -= 1 }
            }
            moveCaret(toRow: caretRow, col: idx, extend: extend, preserveGoalCol: false)
        } else {
            if idx >= len {
                if caretRow + 1 < heightIndex.rowCount {
                    moveCaret(toRow: caretRow + 1, col: 0, extend: extend, preserveGoalCol: false)
                }
                return
            }
            let targetClass = charClass(text.character(at: idx))
            while idx < len && charClass(text.character(at: idx)) == targetClass { idx += 1 }
            while idx < len && isWhitespaceUnit(text.character(at: idx)) { idx += 1 }
            moveCaret(toRow: caretRow, col: idx, extend: extend, preserveGoalCol: false)
        }
    }

    private func moveCaret(toRow: Int, col: Int, extend: Bool, preserveGoalCol: Bool) {
        let maxRow = max(0, heightIndex.rowCount - 1)
        let clampedRow = max(0, min(maxRow, toRow))
        let clampedCol = max(0, min(lineLengthUTF16(forRow: clampedRow), col))

        if extend {
            if selectionAnchorRow == nil || selectionAnchorColUTF16 == nil {
                selectionAnchorRow = caretRow
                selectionAnchorColUTF16 = caretColUTF16
            }
            isAllSelected = false
        } else {
            isAllSelected = false
            selectionAnchorRow = nil
            selectionAnchorColUTF16 = nil
        }

        caretRow = clampedRow
        caretColUTF16 = clampedCol
        if !preserveGoalCol {
            goalColUTF16 = nil
        }

        ensureCaretVisible()
        notifySelectionAndCaretChanged()
        updateCaretIndicator()
        needsDisplay = true
    }

    private func visiblePageRowCount() -> Int {
        let visH = enclosingScrollView?.contentView.bounds.height ?? 480
        return max(5, Int(floor(visH / max(16.0, ThemeTokens.defaultRowHeight))) - 2)
    }

    private func ensureCaretVisible() {
        guard let scrollView = enclosingScrollView else { return }
        let vis = scrollView.contentView.bounds
        let rowY = CGFloat(heightIndex.yOffset(forRow: caretRow))
        let rowH = CGFloat(heightIndex.height(forRow: caretRow))
        let pad: CGFloat = 24
        if rowY < vis.minY {
            scroll(NSPoint(x: vis.origin.x, y: max(0, rowY - pad)))
        } else if rowY + rowH > vis.maxY {
            let maxY = max(0, bounds.height - vis.height)
            scroll(NSPoint(x: vis.origin.x, y: min(maxY, rowY + rowH - vis.height + pad)))
        }
    }

    private func wordRangeUTF16(inRow row: Int, aroundCol col: Int) -> (Int, Int) {
        guard let rendered = currentOrFetchedRow(row) else { return (0, 0) }
        let text = ((side == .left) ? rendered.leftText : rendered.rightText) as NSString
        let len = text.length
        guard len > 0 else { return (0, 0) }
        let probe = min(max(0, col), len - 1)
        let cls = charClass(text.character(at: probe))
        var start = probe
        var end = probe + 1
        while start > 0 && charClass(text.character(at: start - 1)) == cls { start -= 1 }
        while end < len && charClass(text.character(at: end)) == cls { end += 1 }
        return (start, end)
    }

    private func isWhitespaceUnit(_ u: unichar) -> Bool {
        u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0D
    }

    private func charClass(_ u: unichar) -> Int {
        if isWhitespaceUnit(u) { return 0 }
        // ASCII word chars [A-Za-z0-9_]
        if (u >= 0x30 && u <= 0x39) || (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || u == 0x5F {
            return 1
        }
        // CJK Unified Ideographs & common Chinese characters
        if u >= 0x4E00 && u <= 0x9FFF {
            return 2
        }
        return 3
    }

    private func currentOrFetchedRow(_ unifiedRow: Int) -> RenderedRow? {
        if let cached = visibleRowMap[unifiedRow] {
            return cached
        }
        return session?.fetchViewport(startRow: unifiedRow, count: 1).first
    }

    private func lineLengthUTF16(forRow unifiedRow: Int) -> Int {
        guard let row = currentOrFetchedRow(unifiedRow) else { return 0 }
        let text = (side == .left) ? row.leftText : row.rightText
        return (text as NSString).length
    }

    private func currentLineLengthUTF16() -> Int {
        lineLengthUTF16(forRow: caretRow)
    }

    private func notifySelectionAndCaretChanged() {
        onCaretChanged?(caretRow, caretColUTF16)
        if isAllSelected, let total = session?.totalUnifiedRows, total > 0 {
            onSelectionChanged?(total, 0)
        } else if let aRow = selectionAnchorRow, let aCol = selectionAnchorColUTF16, (aRow != caretRow || aCol != caretColUTF16) {
            let spanRows = abs(caretRow - aRow) + 1
            let charEstimate = (aRow == caretRow) ? abs(caretColUTF16 - aCol) : 0
            onSelectionChanged?(spanRows, charEstimate)
        } else {
            onSelectionChanged?(0, 0)
        }
    }

    private func clearSelectionAndRefresh() {
        isAllSelected = false
        selectionAnchorRow = nil
        selectionAnchorColUTF16 = nil
        goalColUTF16 = nil
        ensureCaretVisible()
        notifySelectionAndCaretChanged()
        updateCaretIndicator()
        needsDisplay = true
    }

    func scrollToRow(_ row: Int) {
        let y = CGFloat(heightIndex.yOffset(forRow: row))
        scroll(NSPoint(x: 0, y: max(0, y - 60)))
    }
}
