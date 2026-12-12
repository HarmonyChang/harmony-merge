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
        let pt = convert(event.locationInWindow, from: nil)
        let (row, _) = hitTest(point: pt)
        caretRow = row
        let menu = NSMenu(title: "比对操作")

        if let rendered = visibleRowMap[row], let hunkIdx = rendered.hunkIndex {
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

        if let rendered = visibleRowMap[row],
           let actualLine = (side == .left ? rendered.leftLine : rendered.rightLine) {
            menu.addItem(.separator())
            let sideLabel = (side == .left) ? "左侧" : "右侧"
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

        menu.addItem(.separator())
        let copyItem = NSMenuItem(title: "复制", action: #selector(copy(_:)), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)

        if !isReadOnly {
            let pasteItem = NSMenuItem(title: "粘贴", action: #selector(paste(_:)), keyEquivalent: "")
            pasteItem.target = self
            menu.addItem(pasteItem)
        }
        return menu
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
        guard let anchorRow = selectionAnchorRow,
              let anchorCol = selectionAnchorColUTF16,
              let firstCTLine = shaped.lines.first else { return }

        let loRow = min(anchorRow, caretRow)
        let hiRow = max(anchorRow, caretRow)
        guard unifiedRow >= loRow && unifiedRow <= hiRow else { return }

        let startCol: Int
        let endCol: Int
        let lineLen = (shaped.displayText as NSString).length
        if loRow == hiRow {
            startCol = min(anchorCol, caretColUTF16)
            endCol = max(anchorCol, caretColUTF16)
        } else if unifiedRow == loRow {
            startCol = (anchorRow < caretRow) ? anchorCol : caretColUTF16
            endCol = lineLen
        } else if unifiedRow == hiRow {
            startCol = 0
            endCol = (anchorRow < caretRow) ? caretColUTF16 : anchorCol
        } else {
            startCol = 0
            endCol = lineLen
        }
        guard endCol > startCol else { return }

        let textOriginX = Self.gutterWidth + Self.textLeftPadding
        let x1 = CTLineGetOffsetForStringIndex(firstCTLine, min(startCol, lineLen), nil)
        let x2 = CTLineGetOffsetForStringIndex(firstCTLine, min(endCol, lineLen), nil)
        ThemeTokens.selectionFill.setFill()
        ctx.fill(NSRect(x: textOriginX + x1, y: rowOriginY + 1, width: max(4, x2 - x1), height: ThemeTokens.defaultRowHeight - 2))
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
        guard window?.firstResponder === self && !isReadOnly else {
            insertionIndicator.displayMode = .hidden
            return
        }
        let rect = caretLocalRect()
        insertionIndicator.frame = NSRect(x: rect.minX, y: rect.minY + 3, width: 2.0, height: ThemeTokens.defaultRowHeight - 6)
        insertionIndicator.displayMode = .automatic
    }

    func caretLocalRect() -> NSRect {
        let y = CGFloat(heightIndex.yOffset(forRow: caretRow))
        let textOriginX = Self.gutterWidth + Self.textLeftPadding
        var xOffset: CGFloat = 0
        if let row = visibleRowMap[caretRow] {
            let text = (side == .left) ? row.leftText : row.rightText
            let attr = NSAttributedString(string: String(text.prefix(Self.maxShapedLineChars)), attributes: [.font: ThemeTokens.codeFont])
            let ctLine = CTLineCreateWithAttributedString(attr)
            let clampedCol = min(max(0, caretColUTF16), attr.length)
            xOffset = CTLineGetOffsetForStringIndex(ctLine, clampedCol, nil)
        }
        return NSRect(x: textOriginX + xOffset, y: y, width: 2.0, height: ThemeTokens.defaultRowHeight)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onFocusSide?(side)
        isAllSelected = false
        let pt = convert(event.locationInWindow, from: nil)
        let (row, col) = hitTest(point: pt)
        caretRow = row
        caretColUTF16 = col
        selectionAnchorRow = row
        selectionAnchorColUTF16 = col
        onCaretChanged?(row, col)
        updateCaretIndicator()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        isAllSelected = false
        let pt = convert(event.locationInWindow, from: nil)
        let (row, col) = hitTest(point: pt)
        caretRow = row
        caretColUTF16 = col
        onCaretChanged?(row, col)
        updateCaretIndicator()
        needsDisplay = true
    }

    private func hitTest(point: NSPoint) -> (Int, Int) {
        let row = max(0, min(max(0, heightIndex.rowCount - 1), heightIndex.row(atY: Double(point.y))))
        let textOriginX = Self.gutterWidth + Self.textLeftPadding
        var col = 0
        if let rendered = visibleRowMap[row] {
            let text = (side == .left) ? rendered.leftText : rendered.rightText
            let attr = NSAttributedString(string: String(text.prefix(Self.maxShapedLineChars)), attributes: [.font: ThemeTokens.codeFont])
            let ctLine = CTLineCreateWithAttributedString(attr)
            let relX = max(0, point.x - textOriginX)
            let idx = CTLineGetStringIndexForPosition(ctLine, CGPoint(x: relX, y: 12))
            if idx != kCFNotFound {
                col = idx
            }
        }
        return (row, col)
    }

    // MARK: - Keyboard, Edit Actions & NSTextInputClient

    override func keyDown(with event: NSEvent) {
        let state = Self.signposter.beginInterval("DiffTextView.keyDown")
        defer { Self.signposter.endInterval("DiffTextView.keyDown", state) }
        interpretKeyEvents([event])
    }

    @objc func copy(_ sender: Any?) {
        guard let selected = selectedTextString(), !selected.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selected, forType: .string)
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
        needsDisplay = true
    }

    private func selectedTextString() -> String? {
        if isAllSelected {
            return session?.fullText(isRight: side == .right)
        }
        guard let anchorRow = selectionAnchorRow,
              let anchorCol = selectionAnchorColUTF16 else { return nil }
        if anchorRow == caretRow, let row = visibleRowMap[caretRow] {
            let text = ((side == .left) ? row.leftText : row.rightText) as NSString
            let lo = min(anchorCol, caretColUTF16)
            let hi = min(max(anchorCol, caretColUTF16), text.length)
            guard hi > lo else { return nil }
            return text.substring(with: NSRange(location: lo, length: hi - lo))
        }
        guard let session = session else { return nil }
        let loRow = min(anchorRow, caretRow)
        let hiRow = max(anchorRow, caretRow)
        let rows = session.fetchViewport(startRow: loRow, count: min(hiRow - loRow + 1, 5_000))
        return rows.compactMap { r -> String? in
            let hasLine = (side == .left) ? (r.leftLine != nil) : (r.rightLine != nil)
            guard hasLine else { return nil }
            return (side == .left) ? r.leftText : r.rightText
        }.joined(separator: "\n")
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
        case #selector(NSResponder.moveLeft(_:)):
            caretColUTF16 = max(0, caretColUTF16 - 1)
            clearSelectionAndRefresh()
        case #selector(NSResponder.moveRight(_:)):
            caretColUTF16 = min(currentLineLengthUTF16(), caretColUTF16 + 1)
            clearSelectionAndRefresh()
        case #selector(NSResponder.moveWordLeft(_:)):
            caretColUTF16 = max(0, caretColUTF16 - 4)
            clearSelectionAndRefresh()
        case #selector(NSResponder.moveWordRight(_:)):
            caretColUTF16 = min(currentLineLengthUTF16(), caretColUTF16 + 4)
            clearSelectionAndRefresh()
        case #selector(NSResponder.moveUp(_:)):
            caretRow = max(0, caretRow - 1)
            clearSelectionAndRefresh()
        case #selector(NSResponder.moveDown(_:)):
            caretRow = min(max(0, heightIndex.rowCount - 1), caretRow + 1)
            clearSelectionAndRefresh()
        case #selector(NSResponder.moveToBeginningOfDocument(_:)):
            caretRow = 0
            caretColUTF16 = 0
            scrollToRow(0)
            clearSelectionAndRefresh()
        case #selector(NSResponder.moveToEndOfDocument(_:)):
            caretRow = max(0, heightIndex.rowCount - 1)
            caretColUTF16 = 0
            scrollToRow(caretRow)
            clearSelectionAndRefresh()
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

    private func currentOrFetchedRow(_ unifiedRow: Int) -> RenderedRow? {
        if let cached = visibleRowMap[unifiedRow] {
            return cached
        }
        return session?.fetchViewport(startRow: unifiedRow, count: 1).first
    }

    private func currentLineLengthUTF16() -> Int {
        guard let row = currentOrFetchedRow(caretRow) else { return 0 }
        let text = (side == .left) ? row.leftText : row.rightText
        return (text as NSString).length
    }

    private func clearSelectionAndRefresh() {
        isAllSelected = false
        selectionAnchorRow = nil
        selectionAnchorColUTF16 = nil
        onCaretChanged?(caretRow, caretColUTF16)
        updateCaretIndicator()
        needsDisplay = true
    }

    func scrollToRow(_ row: Int) {
        let y = CGFloat(heightIndex.yOffset(forRow: row))
        scroll(NSPoint(x: 0, y: max(0, y - 60)))
    }
}
