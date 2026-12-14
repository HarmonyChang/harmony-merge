import AppKit
import CoreText
import Foundation

// MARK: - Core Text Virtualized Column View (Left / Base / Right)

final class Merge3ColumnTextView: NSView {
    enum ColumnRole {
        case left
        case base
        case right
    }

    static let gutterWidth: CGFloat = 48.0
    static let textInsetX: CGFloat = 10.0

    let role: ColumnRole
    weak var session: RustThreeWaySession? {
        didSet {
            updateDocumentSize()
            needsDisplay = true
        }
    }
    var focusedBlockIndex: Int = -1 {
        didSet { needsDisplay = true }
    }
    var onSelectBlock: ((Int) -> Void)?

    private var caretRow: Int = 0
    private var caretColUTF16: Int = 0
    private var anchorRow: Int?
    private var anchorColUTF16: Int?
    private var isAllSelected: Bool = false
    private var dragTimer: Timer?
    private var lastDragWindowPt: NSPoint?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(role: ColumnRole) {
        self.role = role
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 300))
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    deinit {
        dragTimer?.invalidate()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(NSRect(x: Self.gutterWidth, y: bounds.minY, width: max(0, bounds.width - Self.gutterWidth), height: bounds.height), cursor: .iBeam)
    }

    func updateDocumentSize() {
        let rows = max(1, session?.summary.totalUnifiedRows ?? 1)
        let rowH = ThemeTokens.defaultRowHeight
        let minH = enclosingScrollView?.contentView.bounds.height ?? 240
        let minW = enclosingScrollView?.contentView.bounds.width ?? 320
        let totalH = max(minH, CGFloat(rows) * rowH + 20)
        setFrameSize(NSSize(width: max(minW, 920), height: totalH))
    }

    private func rowText(at row: Int) -> (text: String, isFiller: Bool, blockIndex: Int)? {
        guard let session, row >= 0, row < session.summary.totalUnifiedRows else { return nil }
        guard let item = session.fetchViewportRows(startRow: row, endRow: row + 1).first else { return nil }
        switch role {
        case .left: return (item.leftText, item.leftIsFiller, item.blockIndex)
        case .base: return (item.baseText, item.baseIsFiller, item.blockIndex)
        case .right: return (item.rightText, item.rightIsFiller, item.blockIndex)
        }
    }

    private func hitTest(point: NSPoint) -> (row: Int, col: Int, blockIndex: Int?) {
        guard let session, session.summary.totalUnifiedRows > 0 else { return (0, 0, nil) }
        let maxRow = session.summary.totalUnifiedRows - 1
        let row = min(maxRow, max(0, Int(floor(max(0, point.y) / ThemeTokens.defaultRowHeight))))
        guard let info = rowText(at: row) else { return (row, 0, nil) }
        if info.isFiller || info.text.isEmpty { return (row, 0, info.blockIndex) }
        let attr = NSAttributedString(string: info.text, attributes: [.font: ThemeTokens.codeFont])
        let ctLine = CTLineCreateWithAttributedString(attr)
        let localX = max(0, point.x - (Self.gutterWidth + Self.textInsetX))
        let idx = CTLineGetStringIndexForPosition(ctLine, CGPoint(x: localX, y: 0))
        let col = max(0, min((info.text as NSString).length, idx == kCFNotFound ? 0 : idx))
        return (row, col, info.blockIndex)
    }

    override func mouseDown(with event: NSEvent) {
        stopDragScroll()
        window?.makeFirstResponder(self)
        let pt = convert(event.locationInWindow, from: nil)
        let hit = hitTest(point: pt)
        if let blk = hit.blockIndex {
            onSelectBlock?(blk)
        }
        isAllSelected = false
        let isShift = event.modifierFlags.contains(.shift)

        if pt.x <= Self.gutterWidth {
            let lineLen = ((rowText(at: hit.row)?.text ?? "") as NSString).length
            if isShift {
                let aRow = anchorRow ?? caretRow
                if hit.row >= aRow {
                    anchorRow = aRow; anchorColUTF16 = 0
                    caretRow = hit.row; caretColUTF16 = lineLen
                } else {
                    anchorRow = aRow; anchorColUTF16 = ((rowText(at: aRow)?.text ?? "") as NSString).length
                    caretRow = hit.row; caretColUTF16 = 0
                }
            } else {
                anchorRow = hit.row; anchorColUTF16 = 0
                caretRow = hit.row; caretColUTF16 = lineLen
            }
        } else if isShift {
            if anchorRow == nil || anchorColUTF16 == nil {
                anchorRow = caretRow; anchorColUTF16 = caretColUTF16
            }
            caretRow = hit.row; caretColUTF16 = hit.col
        } else if event.clickCount >= 2 {
            let lineLen = ((rowText(at: hit.row)?.text ?? "") as NSString).length
            anchorRow = hit.row; anchorColUTF16 = 0
            caretRow = hit.row; caretColUTF16 = lineLen
        } else {
            anchorRow = hit.row; anchorColUTF16 = hit.col
            caretRow = hit.row; caretColUTF16 = hit.col
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        isAllSelected = false
        lastDragWindowPt = event.locationInWindow
        let pt = convert(event.locationInWindow, from: nil)
        let hit = hitTest(point: pt)
        if anchorRow == nil || anchorColUTF16 == nil {
            anchorRow = caretRow; anchorColUTF16 = caretColUTF16
        }
        caretRow = hit.row; caretColUTF16 = hit.col
        needsDisplay = true

        let vis = visibleRect
        if pt.y < vis.minY + 12 || pt.y > vis.maxY - 12 {
            startDragScroll()
        } else {
            stopDragScroll()
        }
    }

    override func mouseUp(with event: NSEvent) {
        stopDragScroll()
        lastDragWindowPt = nil
        super.mouseUp(with: event)
    }

    private func startDragScroll() {
        guard dragTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self, (NSEvent.pressedMouseButtons & 1) != 0,
                  let winPt = self.lastDragWindowPt, let sv = self.enclosingScrollView else {
                self?.stopDragScroll()
                return
            }
            let vis = sv.contentView.bounds
            let pt = self.convert(winPt, from: nil)
            var dy: CGFloat = 0
            if pt.y > vis.maxY - 10 { dy = min(84, max(5, (pt.y - (vis.maxY - 10)) * 0.42)) }
            else if pt.y < vis.minY + 10 { dy = -min(84, max(5, ((vis.minY + 10) - pt.y) * 0.42)) }
            if dy != 0 {
                let targetY = min(max(0, self.bounds.height - vis.height), max(0, vis.origin.y + dy))
                self.scroll(NSPoint(x: vis.origin.x, y: targetY))
                let updatedHit = self.hitTest(point: self.convert(winPt, from: nil))
                self.caretRow = updatedHit.row
                self.caretColUTF16 = updatedHit.col
                self.needsDisplay = true
            }
        }
        RunLoop.main.add(t, forMode: .common)
        dragTimer = t
    }

    private func stopDragScroll() {
        dragTimer?.invalidate()
        dragTimer = nil
    }

    override func keyDown(with event: NSEvent) {
        interpretKeyEvents([event])
    }

    override func doCommand(by selector: Selector) {
        guard let session, session.summary.totalUnifiedRows > 0 else { return }
        let maxRow = session.summary.totalUnifiedRows - 1
        func step(row: Int, col: Int, extend: Bool) {
            if extend {
                if anchorRow == nil || anchorColUTF16 == nil { anchorRow = caretRow; anchorColUTF16 = caretColUTF16 }
                isAllSelected = false
            } else {
                isAllSelected = false; anchorRow = nil; anchorColUTF16 = nil
            }
            caretRow = max(0, min(maxRow, row))
            let len = ((rowText(at: caretRow)?.text ?? "") as NSString).length
            caretColUTF16 = max(0, min(len, col))
            let rowY = CGFloat(caretRow) * ThemeTokens.defaultRowHeight
            scrollToVisible(NSRect(x: 0, y: max(0, rowY - 16), width: 40, height: ThemeTokens.defaultRowHeight + 32))
            needsDisplay = true
        }
        switch selector {
        case #selector(NSResponder.moveUp(_:)): step(row: caretRow - 1, col: caretColUTF16, extend: false)
        case #selector(NSResponder.moveUpAndModifySelection(_:)): step(row: caretRow - 1, col: caretColUTF16, extend: true)
        case #selector(NSResponder.moveDown(_:)): step(row: caretRow + 1, col: caretColUTF16, extend: false)
        case #selector(NSResponder.moveDownAndModifySelection(_:)): step(row: caretRow + 1, col: caretColUTF16, extend: true)
        case #selector(NSResponder.moveLeft(_:)): step(row: caretRow, col: caretColUTF16 - 1, extend: false)
        case #selector(NSResponder.moveLeftAndModifySelection(_:)): step(row: caretRow, col: caretColUTF16 - 1, extend: true)
        case #selector(NSResponder.moveRight(_:)): step(row: caretRow, col: caretColUTF16 + 1, extend: false)
        case #selector(NSResponder.moveRightAndModifySelection(_:)): step(row: caretRow, col: caretColUTF16 + 1, extend: true)
        case #selector(NSResponder.moveToBeginningOfLine(_:)),
             #selector(NSResponder.moveToLeftEndOfLine(_:)):
            step(row: caretRow, col: 0, extend: false)
        case #selector(NSResponder.moveToBeginningOfLineAndModifySelection(_:)),
             #selector(NSResponder.moveToLeftEndOfLineAndModifySelection(_:)):
            step(row: caretRow, col: 0, extend: true)
        case #selector(NSResponder.moveToEndOfLine(_:)),
             #selector(NSResponder.moveToRightEndOfLine(_:)):
            let lineLen = ((rowText(at: caretRow)?.text ?? "") as NSString).length
            step(row: caretRow, col: lineLen, extend: false)
        case #selector(NSResponder.moveToEndOfLineAndModifySelection(_:)),
             #selector(NSResponder.moveToRightEndOfLineAndModifySelection(_:)):
            let lineLen = ((rowText(at: caretRow)?.text ?? "") as NSString).length
            step(row: caretRow, col: lineLen, extend: true)
        case #selector(NSResponder.moveToBeginningOfDocument(_:)): step(row: 0, col: 0, extend: false)
        case #selector(NSResponder.moveToBeginningOfDocumentAndModifySelection(_:)): step(row: 0, col: 0, extend: true)
        case #selector(NSResponder.moveToEndOfDocument(_:)):
            let endLen = ((rowText(at: maxRow)?.text ?? "") as NSString).length
            step(row: maxRow, col: endLen, extend: false)
        case #selector(NSResponder.moveToEndOfDocumentAndModifySelection(_:)):
            let endLen = ((rowText(at: maxRow)?.text ?? "") as NSString).length
            step(row: maxRow, col: endLen, extend: true)
        default:
            super.doCommand(by: selector)
        }
    }

    @objc override func selectAll(_ sender: Any?) {
        guard let session, session.summary.totalUnifiedRows > 0 else { return }
        isAllSelected = true
        anchorRow = 0; anchorColUTF16 = 0
        caretRow = session.summary.totalUnifiedRows - 1
        caretColUTF16 = ((rowText(at: caretRow)?.text ?? "") as NSString).length
        needsDisplay = true
    }

    @objc func copy(_ sender: Any?) {
        guard let text = selectedTextString(), !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func selectedTextString() -> String? {
        guard let session, session.summary.totalUnifiedRows > 0 else { return nil }
        let loRow: Int, loCol: Int, hiRow: Int, hiCol: Int
        if isAllSelected {
            loRow = 0; loCol = 0; hiRow = session.summary.totalUnifiedRows - 1; hiCol = Int.max
        } else if let aRow = anchorRow, let aCol = anchorColUTF16, (aRow != caretRow || aCol != caretColUTF16) {
            if aRow < caretRow || (aRow == caretRow && aCol <= caretColUTF16) {
                (loRow, loCol, hiRow, hiCol) = (aRow, aCol, caretRow, caretColUTF16)
            } else {
                (loRow, loCol, hiRow, hiCol) = (caretRow, caretColUTF16, aRow, aCol)
            }
        } else {
            return nil
        }

        var parts: [String] = []
        var cur = loRow
        while cur <= hiRow {
            let end = min(hiRow + 1, cur + 4_096)
            let rows = session.fetchViewportRows(startRow: cur, endRow: end)
            for item in rows {
                let (txt, isFiller): (String, Bool)
                switch role {
                case .left: (txt, isFiller) = (item.leftText, item.leftIsFiller)
                case .base: (txt, isFiller) = (item.baseText, item.baseIsFiller)
                case .right: (txt, isFiller) = (item.rightText, item.rightIsFiller)
                }
                guard !isFiller else { continue }
                let ns = txt as NSString
                if loRow == hiRow {
                    let s = max(0, min(loCol, ns.length))
                    let e = max(s, min(hiCol, ns.length))
                    if e > s { parts.append(ns.substring(with: NSRange(location: s, length: e - s))) }
                } else if item.unifiedRow == loRow {
                    parts.append(ns.substring(from: max(0, min(loCol, ns.length))))
                } else if item.unifiedRow == hiRow {
                    parts.append(ns.substring(to: max(0, min(hiCol, ns.length))))
                } else {
                    parts.append(txt)
                }
            }
            cur = end
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        let menu = NSMenu()
        let copyItem = NSMenuItem(title: "复制选中内容 (⌘C)", action: #selector(copy(_:)), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)
        let allItem = NSMenuItem(title: "全选此栏 (⌘A)", action: #selector(selectAll(_:)), keyEquivalent: "")
        allItem.target = self
        menu.addItem(allItem)
        return menu
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ThemeTokens.windowBackground.setFill()
        ctx.fill(dirtyRect)

        guard let session, session.summary.totalUnifiedRows > 0 else { return }
        let rowH = ThemeTokens.defaultRowHeight
        let startRow = max(0, Int(floor(dirtyRect.minY / rowH)))
        let endRow = min(session.summary.totalUnifiedRows, Int(ceil(dirtyRect.maxY / rowH)) + 1)
        guard startRow < endRow else { return }

        let rows = session.fetchViewportRows(startRow: startRow, endRow: endRow)
        let codeFont = ThemeTokens.codeFont
        let textPrimary = ThemeTokens.textPrimary
        let textSec = ThemeTokens.lineNumber
        let lineNumPara = NSMutableParagraphStyle()
        lineNumPara.alignment = .right

        for item in rows {
            let y = CGFloat(item.unifiedRow) * rowH
            let rect = NSRect(x: 0, y: y, width: bounds.width, height: rowH)
            let isFocused = (item.blockIndex == focusedBlockIndex)

            let (lineNum, text, isFiller): (Int?, String, Bool)
            switch role {
            case .left:
                (lineNum, text, isFiller) = (item.leftLine, item.leftText, item.leftIsFiller)
            case .base:
                (lineNum, text, isFiller) = (item.baseLine, item.baseText, item.baseIsFiller)
            case .right:
                (lineNum, text, isFiller) = (item.rightLine, item.rightText, item.rightIsFiller)
            }

            drawRowBg(ctx: ctx, rect: rect, item: item, isFiller: isFiller, isFocused: isFocused)

            if let ln = lineNum {
                let numStr = "\(ln + 1)" as NSString
                let numAttrs: [NSAttributedString.Key: Any] = [
                    .font: ThemeTokens.lineNumberFont,
                    .foregroundColor: textSec,
                    .paragraphStyle: lineNumPara
                ]
                numStr.draw(in: NSRect(x: 0, y: y + 4, width: Self.gutterWidth - 8, height: 18), withAttributes: numAttrs)
            }

            if !isFiller && !text.isEmpty {
                let attr = NSAttributedString(
                    string: text,
                    attributes: [
                        .font: codeFont,
                        .foregroundColor: textPrimary
                    ]
                )
                let ctLine = CTLineCreateWithAttributedString(attr)
                drawColumnSelection(ctx: ctx, ctLine: ctLine, unifiedRow: item.unifiedRow, lineLen: (text as NSString).length, y: y, rowH: rowH)
                ctx.saveGState()
                ctx.textMatrix = .identity
                ctx.translateBy(x: Self.gutterWidth + Self.textInsetX, y: y + rowH - 6.5)
                ctx.scaleBy(x: 1.0, y: -1.0)
                CTLineDraw(ctLine, ctx)
                ctx.restoreGState()
            } else if !isFiller {
                drawColumnSelection(ctx: ctx, ctLine: nil, unifiedRow: item.unifiedRow, lineLen: 0, y: y, rowH: rowH)
            }
        }

        // 1px crisp gutter vertical divider
        ThemeTokens.gutterSeparator.setFill()
        ctx.fill(NSRect(x: Self.gutterWidth, y: dirtyRect.minY, width: 1.0, height: dirtyRect.height))
    }

    private func drawColumnSelection(ctx: CGContext, ctLine: CTLine?, unifiedRow: Int, lineLen: Int, y: CGFloat, rowH: CGFloat) {
        let loRow: Int, loCol: Int, hiRow: Int, hiCol: Int
        if isAllSelected, let total = session?.summary.totalUnifiedRows, total > 0 {
            loRow = 0; loCol = 0; hiRow = total - 1; hiCol = Int.max
        } else if let aRow = anchorRow, let aCol = anchorColUTF16, (aRow != caretRow || aCol != caretColUTF16) {
            if aRow < caretRow || (aRow == caretRow && aCol <= caretColUTF16) {
                (loRow, loCol, hiRow, hiCol) = (aRow, aCol, caretRow, caretColUTF16)
            } else {
                (loRow, loCol, hiRow, hiCol) = (caretRow, caretColUTF16, aRow, aCol)
            }
        } else {
            return
        }
        guard unifiedRow >= loRow && unifiedRow <= hiRow else { return }
        let startCol = (unifiedRow == loRow) ? min(loCol, lineLen) : 0
        let endCol = (unifiedRow == hiRow) ? min(hiCol, lineLen) : lineLen
        let textX = Self.gutterWidth + Self.textInsetX
        ThemeTokens.selectionFill.setFill()
        if let ctLine, endCol > startCol {
            let x1 = CTLineGetOffsetForStringIndex(ctLine, startCol, nil)
            let x2 = CTLineGetOffsetForStringIndex(ctLine, endCol, nil)
            let tail: CGFloat = (loRow < hiRow && unifiedRow < hiRow) ? 8 : 0
            ctx.fill(NSRect(x: textX + x1, y: y + 1, width: max(4, x2 - x1 + tail), height: rowH - 2))
        } else if loRow < hiRow && unifiedRow < hiRow {
            ctx.fill(NSRect(x: textX, y: y + 1, width: 10, height: rowH - 2))
        }
    }

    private func drawRowBg(ctx: CGContext, rect: NSRect, item: Merge3RowItem, isFiller: Bool, isFocused: Bool) {
        if isFiller {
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
            return
        }

        let barW: CGFloat = isFocused ? 4.0 : 3.0
        switch item.blockKind {
        case .equal:
            break
        case .conflict:
            let unresolved = (item.resolution == .unresolved)
            let fill = unresolved
                ? (isFocused ? ThemeTokens.conflictFocusedRow : ThemeTokens.conflictRow)
                : (isFocused ? ThemeTokens.addedFocusedRow : ThemeTokens.addedRow)
            let bar = unresolved ? ThemeTokens.conflictBar : ThemeTokens.addedBar
            fill.setFill()
            ctx.fill(rect)
            bar.setFill()
            ctx.fill(NSRect(x: 0, y: rect.minY, width: barW, height: rect.height))
            if ThemeTokens.isColorblindMode && unresolved {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .bold),
                    .foregroundColor: bar
                ]
                ("!" as NSString).draw(at: NSPoint(x: 5, y: rect.minY + 4), withAttributes: attrs)
            }
        case .leftOnly:
            let relevant = (role == .left || role == .base)
            if relevant {
                let fill = isFocused ? ThemeTokens.modifiedFocusedRow : ThemeTokens.modifiedRow
                fill.setFill()
                ctx.fill(rect)
                ThemeTokens.modifiedBar.setFill()
                ctx.fill(NSRect(x: 0, y: rect.minY, width: barW, height: rect.height))
            }
        case .rightOnly:
            let relevant = (role == .right || role == .base)
            if relevant {
                let fill = isFocused ? ThemeTokens.addedFocusedRow : ThemeTokens.addedRow
                fill.setFill()
                ctx.fill(rect)
                ThemeTokens.addedBar.setFill()
                ctx.fill(NSRect(x: 0, y: rect.minY, width: barW, height: rect.height))
            }
        case .bothSame:
            let fill = isFocused ? ThemeTokens.addedFocusedRow : ThemeTokens.addedRow
            fill.setFill()
            ctx.fill(rect)
            ThemeTokens.addedBar.setFill()
            ctx.fill(NSRect(x: 0, y: rect.minY, width: barW, height: rect.height))
        }
    }
}

// MARK: - Core Text Editable Merged Output View (`NSTextInputClient`)

final class Merge3OutputTextView: NSView, NSTextInputClient {
    static let gutterWidth: CGFloat = 52.0
    static let textInsetX: CGFloat = 10.0

    weak var session: RustThreeWaySession? {
        didSet {
            updateDocumentSize()
            needsDisplay = true
        }
    }
    var focusedBlockIndex: Int = -1 {
        didSet { needsDisplay = true }
    }

    private(set) var caretLine: Int = 0
    private(set) var caretColUTF16: Int = 0
    private var anchorLine: Int?
    private var anchorColUTF16: Int?
    private var isAllSelected: Bool = false
    private var dragTimer: Timer?
    private var lastDragWindowPt: NSPoint?
    private var markedTextStorage: String = ""
    private let insertionIndicator = NSTextInsertionIndicator()

    var onSelectBlock: ((Int) -> Void)?
    var onOutputEdited: (() -> Void)?
    var onRequestEditBlockCustom: ((Int) -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        insertionIndicator.displayMode = .hidden
        addSubview(insertionIndicator)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    deinit {
        dragTimer?.invalidate()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(NSRect(x: Self.gutterWidth, y: bounds.minY, width: max(0, bounds.width - Self.gutterWidth), height: bounds.height), cursor: .iBeam)
    }

    func updateDocumentSize() {
        let lines = max(1, session?.summary.totalOutputLines ?? 1)
        let rowH = ThemeTokens.defaultRowHeight
        let minH = enclosingScrollView?.contentView.bounds.height ?? 180
        let minW = enclosingScrollView?.contentView.bounds.width ?? 800
        setFrameSize(NSSize(width: max(minW, 1100), height: max(minH, CGFloat(lines) * rowH + 24)))
    }

    override func becomeFirstResponder() -> Bool {
        updateCaretIndicator()
        return true
    }

    override func resignFirstResponder() -> Bool {
        insertionIndicator.displayMode = .hidden
        return true
    }

    private func hitTestOutput(point: NSPoint) -> (line: Int, col: Int, blockIndex: Int?) {
        guard let session, session.summary.totalOutputLines > 0 else { return (0, 0, nil) }
        let line = min(session.summary.totalOutputLines - 1, max(0, Int(floor(max(0, point.y) / ThemeTokens.defaultRowHeight))))
        let fetched = session.fetchOutputLines(startLine: line, endLine: line + 1)
        if let item = fetched.first {
            let attr = NSAttributedString(string: item.text, attributes: [.font: ThemeTokens.codeFont])
            let ctLine = CTLineCreateWithAttributedString(attr)
            let localX = max(0, point.x - (Self.gutterWidth + Self.textInsetX))
            let idx = CTLineGetStringIndexForPosition(ctLine, CGPoint(x: localX, y: 0))
            let col = max(0, min((item.text as NSString).length, idx == kCFNotFound ? 0 : idx))
            return (line, col, item.blockIndex)
        }
        return (line, 0, nil)
    }

    override func mouseDown(with event: NSEvent) {
        stopDragScroll()
        window?.makeFirstResponder(self)
        guard let session, session.summary.totalOutputLines > 0 else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let hit = hitTestOutput(point: pt)
        if let blk = hit.blockIndex {
            onSelectBlock?(blk)
            if event.clickCount == 2 && !event.modifierFlags.contains(.shift) && pt.x > Self.gutterWidth {
                onRequestEditBlockCustom?(blk)
            }
        }
        isAllSelected = false
        let isShift = event.modifierFlags.contains(.shift)
        if isShift {
            if anchorLine == nil || anchorColUTF16 == nil {
                anchorLine = caretLine
                anchorColUTF16 = caretColUTF16
            }
            caretLine = hit.line
            caretColUTF16 = hit.col
        } else if pt.x <= Self.gutterWidth {
            let len = ((session.fetchOutputLines(startLine: hit.line, endLine: hit.line + 1).first?.text ?? "") as NSString).length
            anchorLine = hit.line; anchorColUTF16 = 0
            caretLine = hit.line; caretColUTF16 = len
        } else {
            anchorLine = hit.line; anchorColUTF16 = hit.col
            caretLine = hit.line; caretColUTF16 = hit.col
        }
        updateCaretIndicator()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        isAllSelected = false
        lastDragWindowPt = event.locationInWindow
        let pt = convert(event.locationInWindow, from: nil)
        let hit = hitTestOutput(point: pt)
        if anchorLine == nil || anchorColUTF16 == nil {
            anchorLine = caretLine; anchorColUTF16 = caretColUTF16
        }
        caretLine = hit.line; caretColUTF16 = hit.col
        updateCaretIndicator()
        needsDisplay = true

        let vis = visibleRect
        if pt.y < vis.minY + 12 || pt.y > vis.maxY - 12 {
            startDragScroll()
        } else {
            stopDragScroll()
        }
    }

    override func mouseUp(with event: NSEvent) {
        stopDragScroll()
        lastDragWindowPt = nil
        super.mouseUp(with: event)
    }

    private func startDragScroll() {
        guard dragTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self, (NSEvent.pressedMouseButtons & 1) != 0,
                  let winPt = self.lastDragWindowPt, let sv = self.enclosingScrollView else {
                self?.stopDragScroll()
                return
            }
            let vis = sv.contentView.bounds
            let pt = self.convert(winPt, from: nil)
            var dy: CGFloat = 0
            if pt.y > vis.maxY - 10 { dy = min(84, max(5, (pt.y - (vis.maxY - 10)) * 0.42)) }
            else if pt.y < vis.minY + 10 { dy = -min(84, max(5, ((vis.minY + 10) - pt.y) * 0.42)) }
            if dy != 0 {
                let targetY = min(max(0, self.bounds.height - vis.height), max(0, vis.origin.y + dy))
                self.scroll(NSPoint(x: vis.origin.x, y: targetY))
                let hit = self.hitTestOutput(point: self.convert(winPt, from: nil))
                self.caretLine = hit.line; self.caretColUTF16 = hit.col
                self.updateCaretIndicator()
                self.needsDisplay = true
            }
        }
        RunLoop.main.add(t, forMode: .common)
        dragTimer = t
    }

    private func stopDragScroll() {
        dragTimer?.invalidate()
        dragTimer = nil
    }

    @objc override func selectAll(_ sender: Any?) {
        guard let session, session.summary.totalOutputLines > 0 else { return }
        isAllSelected = true
        anchorLine = 0; anchorColUTF16 = 0
        caretLine = session.summary.totalOutputLines - 1
        caretColUTF16 = ((currentLineItem()?.text ?? "") as NSString).length
        updateCaretIndicator()
        needsDisplay = true
    }

    @objc func copy(_ sender: Any?) {
        guard let session, session.summary.totalOutputLines > 0 else { return }
        let loLine: Int, loCol: Int, hiLine: Int, hiCol: Int
        if isAllSelected {
            loLine = 0; loCol = 0; hiLine = session.summary.totalOutputLines - 1; hiCol = Int.max
        } else if let aLine = anchorLine, let aCol = anchorColUTF16, (aLine != caretLine || aCol != caretColUTF16) {
            if aLine < caretLine || (aLine == caretLine && aCol <= caretColUTF16) {
                (loLine, loCol, hiLine, hiCol) = (aLine, aCol, caretLine, caretColUTF16)
            } else {
                (loLine, loCol, hiLine, hiCol) = (caretLine, caretColUTF16, aLine, aCol)
            }
        } else {
            return
        }
        var parts: [String] = []
        var cur = loLine
        while cur <= hiLine {
            let end = min(hiLine + 1, cur + 4_096)
            for item in session.fetchOutputLines(startLine: cur, endLine: end) {
                let ns = item.text as NSString
                if loLine == hiLine {
                    let s = max(0, min(loCol, ns.length))
                    let e = max(s, min(hiCol, ns.length))
                    if e > s { parts.append(ns.substring(with: NSRange(location: s, length: e - s))) }
                } else if item.lineIndex == loLine {
                    parts.append(ns.substring(from: max(0, min(loCol, ns.length))))
                } else if item.lineIndex == hiLine {
                    parts.append(ns.substring(to: max(0, min(hiCol, ns.length))))
                } else {
                    parts.append(item.text)
                }
            }
            cur = end
        }
        guard !parts.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(parts.joined(separator: "\n"), forType: .string)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        let menu = NSMenu()
        let copyItem = NSMenuItem(title: "复制选中内容 (⌘C)", action: #selector(copy(_:)), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)
        let allItem = NSMenuItem(title: "全选合并结果 (⌘A)", action: #selector(selectAll(_:)), keyEquivalent: "")
        allItem.target = self
        menu.addItem(allItem)
        return menu
    }

    override func keyDown(with event: NSEvent) {
        interpretKeyEvents([event])
    }

    private func currentLineItem() -> Merge3OutputLineItem? {
        guard let session, caretLine >= 0, caretLine < session.summary.totalOutputLines else { return nil }
        return session.fetchOutputLines(startLine: caretLine, endLine: caretLine + 1).first
    }

    private func updateCaretIndicator() {
        guard window?.firstResponder === self, let item = currentLineItem() else {
            insertionIndicator.displayMode = .hidden
            return
        }
        let attr = NSAttributedString(string: item.text, attributes: [.font: ThemeTokens.codeFont])
        let ctLine = CTLineCreateWithAttributedString(attr)
        let clamped = min((item.text as NSString).length, max(0, caretColUTF16))
        let xOff = CTLineGetOffsetForStringIndex(ctLine, clamped, nil)
        let rowH = ThemeTokens.defaultRowHeight
        insertionIndicator.frame = NSRect(
            x: Self.gutterWidth + Self.textInsetX + xOff,
            y: CGFloat(caretLine) * rowH + 3,
            width: 2.0,
            height: rowH - 6
        )
        insertionIndicator.displayMode = .automatic
    }

    // MARK: - NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard let session, let item = currentLineItem() else { return }
        let inserted: String
        if let s = string as? String { inserted = s }
        else if let a = string as? NSAttributedString { inserted = a.string }
        else { return }

        markedTextStorage = ""
        let ns = item.text as NSString
        let safeCol = min(ns.length, max(0, caretColUTF16))
        let cleanInsert = inserted.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
        let updated = ns.replacingCharacters(in: NSRange(location: safeCol, length: 0), with: cleanInsert)
        if session.editOutputLine(caretLine, newText: updated) {
            caretColUTF16 = safeCol + (cleanInsert as NSString).length
            onOutputEdited?()
            updateCaretIndicator()
            needsDisplay = true
        }
    }

    override func deleteBackward(_ sender: Any?) {
        guard let session, let item = currentLineItem(), caretColUTF16 > 0 else { return }
        let ns = item.text as NSString
        let safeCol = min(ns.length, caretColUTF16)
        let charRange = ns.rangeOfComposedCharacterSequence(at: safeCol - 1)
        let updated = ns.replacingCharacters(in: charRange, with: "")
        if session.editOutputLine(caretLine, newText: updated) {
            caretColUTF16 = charRange.location
            onOutputEdited?()
            updateCaretIndicator()
            needsDisplay = true
        }
    }

    private func moveOutputCaret(line: Int, col: Int, extend: Bool) {
        let maxLine = max(0, (session?.summary.totalOutputLines ?? 1) - 1)
        if extend {
            if anchorLine == nil || anchorColUTF16 == nil { anchorLine = caretLine; anchorColUTF16 = caretColUTF16 }
            isAllSelected = false
        } else {
            isAllSelected = false; anchorLine = nil; anchorColUTF16 = nil
        }
        caretLine = max(0, min(maxLine, line))
        let len = (currentLineItem()?.text as NSString?)?.length ?? 0
        caretColUTF16 = max(0, min(len, col))
        let rowY = CGFloat(caretLine) * ThemeTokens.defaultRowHeight
        scrollToVisible(NSRect(x: 0, y: max(0, rowY - 16), width: 40, height: ThemeTokens.defaultRowHeight + 32))
        updateCaretIndicator()
        needsDisplay = true
    }

    override func moveLeft(_ sender: Any?) { moveOutputCaret(line: caretLine, col: caretColUTF16 - 1, extend: false) }
    override func moveLeftAndModifySelection(_ sender: Any?) { moveOutputCaret(line: caretLine, col: caretColUTF16 - 1, extend: true) }
    override func moveRight(_ sender: Any?) { moveOutputCaret(line: caretLine, col: caretColUTF16 + 1, extend: false) }
    override func moveRightAndModifySelection(_ sender: Any?) { moveOutputCaret(line: caretLine, col: caretColUTF16 + 1, extend: true) }
    override func moveUp(_ sender: Any?) { moveOutputCaret(line: caretLine - 1, col: caretColUTF16, extend: false) }
    override func moveUpAndModifySelection(_ sender: Any?) { moveOutputCaret(line: caretLine - 1, col: caretColUTF16, extend: true) }
    override func moveDown(_ sender: Any?) { moveOutputCaret(line: caretLine + 1, col: caretColUTF16, extend: false) }
    override func moveDownAndModifySelection(_ sender: Any?) { moveOutputCaret(line: caretLine + 1, col: caretColUTF16, extend: true) }
    override func moveToBeginningOfLine(_ sender: Any?) { moveOutputCaret(line: caretLine, col: 0, extend: false) }
    override func moveToLeftEndOfLine(_ sender: Any?) { moveOutputCaret(line: caretLine, col: 0, extend: false) }
    override func moveToBeginningOfLineAndModifySelection(_ sender: Any?) { moveOutputCaret(line: caretLine, col: 0, extend: true) }
    override func moveToLeftEndOfLineAndModifySelection(_ sender: Any?) { moveOutputCaret(line: caretLine, col: 0, extend: true) }
    override func moveToEndOfLine(_ sender: Any?) { moveOutputCaret(line: caretLine, col: (currentLineItem()?.text as NSString?)?.length ?? 0, extend: false) }
    override func moveToRightEndOfLine(_ sender: Any?) { moveOutputCaret(line: caretLine, col: (currentLineItem()?.text as NSString?)?.length ?? 0, extend: false) }
    override func moveToEndOfLineAndModifySelection(_ sender: Any?) { moveOutputCaret(line: caretLine, col: (currentLineItem()?.text as NSString?)?.length ?? 0, extend: true) }
    override func moveToRightEndOfLineAndModifySelection(_ sender: Any?) { moveOutputCaret(line: caretLine, col: (currentLineItem()?.text as NSString?)?.length ?? 0, extend: true) }
    override func moveToBeginningOfDocument(_ sender: Any?) { moveOutputCaret(line: 0, col: 0, extend: false) }
    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) { moveOutputCaret(line: 0, col: 0, extend: true) }
    override func moveToEndOfDocument(_ sender: Any?) {
        let last = max(0, (session?.summary.totalOutputLines ?? 1) - 1)
        moveOutputCaret(line: last, col: Int.max / 2, extend: false)
    }
    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) {
        let last = max(0, (session?.summary.totalOutputLines ?? 1) - 1)
        moveOutputCaret(line: last, col: Int.max / 2, extend: true)
    }

    override func doCommand(by selector: Selector) {
        if responds(to: selector) {
            perform(selector, with: nil)
        }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if let s = string as? String { markedTextStorage = s }
        else if let a = string as? NSAttributedString { markedTextStorage = a.string }
        needsDisplay = true
    }
    func unmarkText() { markedTextStorage = ""; needsDisplay = true }
    func selectedRange() -> NSRange { NSRange(location: caretColUTF16, length: 0) }
    func markedRange() -> NSRange { markedTextStorage.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: caretColUTF16, length: (markedTextStorage as NSString).length) }
    func hasMarkedText() -> Bool { !markedTextStorage.isEmpty }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let rowH = ThemeTokens.defaultRowHeight
        let local = NSRect(x: Self.gutterWidth + Self.textInsetX, y: CGFloat(caretLine) * rowH, width: 2, height: rowH)
        let inWin = convert(local, to: nil)
        return window?.convertToScreen(inWin) ?? local
    }
    func characterIndex(for point: NSPoint) -> Int { caretColUTF16 }

    // MARK: - Draw

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ThemeTokens.windowBackground.setFill()
        ctx.fill(dirtyRect)

        guard let session, session.summary.totalOutputLines > 0 else { return }
        let rowH = ThemeTokens.defaultRowHeight
        let startLine = max(0, Int(floor(dirtyRect.minY / rowH)))
        let endLine = min(session.summary.totalOutputLines, Int(ceil(dirtyRect.maxY / rowH)) + 1)
        guard startLine < endLine else { return }

        let lines = session.fetchOutputLines(startLine: startLine, endLine: endLine)
        let codeFont = ThemeTokens.codeFont
        let textPrimary = ThemeTokens.textPrimary
        let textSec = ThemeTokens.lineNumber
        let para = NSMutableParagraphStyle()
        para.alignment = .right

        for item in lines {
            let y = CGFloat(item.lineIndex) * rowH
            let rect = NSRect(x: 0, y: y, width: bounds.width, height: rowH)
            let isFocused = (item.blockIndex == focusedBlockIndex)
            let barW: CGFloat = isFocused ? 4.0 : 3.0

            if item.blockKind == .conflict {
                let unresolved = (item.resolution == .unresolved)
                let fill = unresolved
                    ? (isFocused ? ThemeTokens.conflictFocusedRow : ThemeTokens.conflictRow)
                    : (isFocused ? ThemeTokens.addedFocusedRow : ThemeTokens.addedRow)
                let bar = unresolved ? ThemeTokens.conflictBar : ThemeTokens.addedBar
                fill.setFill()
                ctx.fill(rect)
                bar.setFill()
                ctx.fill(NSRect(x: 0, y: rect.minY, width: barW, height: rect.height))
            } else if item.blockKind != .equal {
                let fill = isFocused ? ThemeTokens.modifiedFocusedRow : ThemeTokens.modifiedRow.withAlphaComponent(0.55)
                fill.setFill()
                ctx.fill(rect)
                ThemeTokens.addedBar.withAlphaComponent(0.75).setFill()
                ctx.fill(NSRect(x: 0, y: rect.minY, width: barW, height: rect.height))
            }

            let numStr = "\(item.lineIndex + 1)" as NSString
            numStr.draw(
                in: NSRect(x: 0, y: y + 4, width: Self.gutterWidth - 8, height: 18),
                withAttributes: [
                    .font: ThemeTokens.lineNumberFont,
                    .foregroundColor: textSec,
                    .paragraphStyle: para
                ]
            )

            let isMarker = item.text.hasPrefix("<<<<<<<") || item.text == "=======" || item.text.hasPrefix(">>>>>>>")
            let attr = NSAttributedString(
                string: item.text,
                attributes: [
                    .font: isMarker ? NSFont.monospacedSystemFont(ofSize: ThemeTokens.codeFontSize, weight: .semibold) : codeFont,
                    .foregroundColor: isMarker ? ThemeTokens.conflictBar : textPrimary
                ]
            )
            let ctLine = CTLineCreateWithAttributedString(attr)
            drawOutputSelection(ctx: ctx, ctLine: ctLine, lineIndex: item.lineIndex, lineLen: (item.text as NSString).length, y: y, rowH: rowH)
            ctx.saveGState()
            ctx.textMatrix = .identity
            ctx.translateBy(x: Self.gutterWidth + Self.textInsetX, y: y + rowH - 6.5)
            ctx.scaleBy(x: 1.0, y: -1.0)
            CTLineDraw(ctLine, ctx)
            ctx.restoreGState()
        }

        ThemeTokens.gutterSeparator.setFill()
        ctx.fill(NSRect(x: Self.gutterWidth, y: dirtyRect.minY, width: 1.0, height: dirtyRect.height))
        updateCaretIndicator()
    }

    private func drawOutputSelection(ctx: CGContext, ctLine: CTLine, lineIndex: Int, lineLen: Int, y: CGFloat, rowH: CGFloat) {
        let loLine: Int, loCol: Int, hiLine: Int, hiCol: Int
        if isAllSelected, let total = session?.summary.totalOutputLines, total > 0 {
            loLine = 0; loCol = 0; hiLine = total - 1; hiCol = Int.max
        } else if let aLine = anchorLine, let aCol = anchorColUTF16, (aLine != caretLine || aCol != caretColUTF16) {
            if aLine < caretLine || (aLine == caretLine && aCol <= caretColUTF16) {
                (loLine, loCol, hiLine, hiCol) = (aLine, aCol, caretLine, caretColUTF16)
            } else {
                (loLine, loCol, hiLine, hiCol) = (caretLine, caretColUTF16, aLine, aCol)
            }
        } else {
            return
        }
        guard lineIndex >= loLine && lineIndex <= hiLine else { return }
        let startCol = (lineIndex == loLine) ? min(loCol, lineLen) : 0
        let endCol = (lineIndex == hiLine) ? min(hiCol, lineLen) : lineLen
        let textX = Self.gutterWidth + Self.textInsetX
        ThemeTokens.selectionFill.setFill()
        if endCol > startCol {
            let x1 = CTLineGetOffsetForStringIndex(ctLine, startCol, nil)
            let x2 = CTLineGetOffsetForStringIndex(ctLine, endCol, nil)
            let tail: CGFloat = (loLine < hiLine && lineIndex < hiLine) ? 8 : 0
            ctx.fill(NSRect(x: textX + x1, y: y + 1, width: max(4, x2 - x1 + tail), height: rowH - 2))
        } else if loLine < hiLine && lineIndex < hiLine {
            ctx.fill(NSRect(x: textX, y: y + 1, width: 10, height: rowH - 2))
        }
    }
}

// MARK: - Complete Three-Way Merge Workspace View

final class ThreeWayMergeView: NSView {
    private(set) var session: RustThreeWaySession?
    private var focusedConflictIdx: Int = 0
    private var isSyncingScroll = false

    var onToast: ((String) -> Void)?
    var onSessionMutated: (() -> Void)?

    // Toolbar controls
    private let conflictStatusPill = TechBadgePill(text: "无冲突", tintColor: ThemeTokens.addedBar, showDot: true, height: 24)
    private let saveBtn = TechButton(title: "保存结果 ⌘S", symbol: "square.and.arrow.down.fill", symbolSize: 11, variant: .primaryGlow, height: 26)
    private let undoBtn = TechButton(title: "撤销", symbol: "arrow.uturn.backward", symbolSize: 11, variant: .ghost, height: 24)
    private let bulkBtn = TechButton(title: "批量解决 ▾", symbol: "wand.and.stars", symbolSize: 11, variant: .surface, height: 26)

    // Pane headers
    private let leftHeaderLabel = NSTextField(labelWithString: "LOCAL")
    private let baseHeaderLabel = NSTextField(labelWithString: "BASE")
    private let rightHeaderLabel = NSTextField(labelWithString: "REMOTE")
    private let outputHeaderLabel = NSTextField(labelWithString: "合并结果")
    private let outputDirtyDot = NSTextField(labelWithString: "●")
    private let focusedConflictBadge = NSTextField(labelWithString: "")

    // 3 synchronized top scrollviews + 1 bottom output scrollview
    private let leftScroll = NSScrollView()
    private let baseScroll = NSScrollView()
    private let rightScroll = NSScrollView()
    private let outputScroll = NSScrollView()

    private let leftView = Merge3ColumnTextView(role: .left)
    private let baseView = Merge3ColumnTextView(role: .base)
    private let rightView = Merge3ColumnTextView(role: .right)
    private let outputView = Merge3OutputTextView(frame: .zero)

    private let verticalSplit = NSSplitView()
    private var didSetInitialSplit = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        buildUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func layout() {
        super.layout()
        if !didSetInitialSplit && verticalSplit.bounds.height > 260 {
            didSetInitialSplit = true
            verticalSplit.setPosition(round(verticalSplit.bounds.height * 0.56), ofDividerAt: 0)
        }
    }

    private func buildUI() {
        let toolbar = makeToolbar()
        addSubview(toolbar)

        // Top 3-column container (separator bg fills the 1px gaps cleanly across Light/Dark themes)
        let topContainer = ThemedBoxView(color: ThemeTokens.separator)
        topContainer.translatesAutoresizingMaskIntoConstraints = false
        let colsStack = NSStackView()
        colsStack.orientation = .horizontal
        colsStack.distribution = .fillEqually
        colsStack.spacing = 1
        colsStack.translatesAutoresizingMaskIntoConstraints = false
        topContainer.addSubview(colsStack)
        NSLayoutConstraint.activate([
            colsStack.topAnchor.constraint(equalTo: topContainer.topAnchor),
            colsStack.bottomAnchor.constraint(equalTo: topContainer.bottomAnchor),
            colsStack.leadingAnchor.constraint(equalTo: topContainer.leadingAnchor),
            colsStack.trailingAnchor.constraint(equalTo: topContainer.trailingAnchor)
        ])

        colsStack.addArrangedSubview(makeColumnPanel(
            roleBadge: "LOCAL · Ours",
            badgeColor: ThemeTokens.accentFocus,
            pathLabel: leftHeaderLabel,
            scroll: leftScroll,
            docView: leftView
        ))
        colsStack.addArrangedSubview(makeColumnPanel(
            roleBadge: "BASE · 祖先",
            badgeColor: ThemeTokens.textSecondary,
            pathLabel: baseHeaderLabel,
            scroll: baseScroll,
            docView: baseView
        ))
        colsStack.addArrangedSubview(makeColumnPanel(
            roleBadge: "REMOTE · Theirs",
            badgeColor: ThemeTokens.addedBar,
            pathLabel: rightHeaderLabel,
            scroll: rightScroll,
            docView: rightView
        ))

        // Bottom Merged Output panel
        let bottomContainer = makeOutputPanel()

        verticalSplit.isVertical = false
        verticalSplit.dividerStyle = .thin
        verticalSplit.translatesAutoresizingMaskIntoConstraints = false
        verticalSplit.addArrangedSubview(topContainer)
        verticalSplit.addArrangedSubview(bottomContainer)
        verticalSplit.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        verticalSplit.setHoldingPriority(.defaultLow, forSubviewAt: 1)

        addSubview(verticalSplit)
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: trailingAnchor),

            verticalSplit.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            verticalSplit.bottomAnchor.constraint(equalTo: bottomAnchor),
            verticalSplit.leadingAnchor.constraint(equalTo: leadingAnchor),
            verticalSplit.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        setupScrollSync()
        setupCallbacks()
    }

    private func makeToolbar() -> NSView {
        let bar = ThemedBoxView(color: ThemeTokens.toolbarBackground)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 42).isActive = true

        let prevBtn = makeBtn(symbol: "chevron.up", title: "上一冲突", tip: "跳转到上一处冲突 (⌃⌥↑)", action: #selector(navigatePrevConflict))
        let nextBtn = makeBtn(symbol: "chevron.down", title: "下一冲突", tip: "跳转到下一处冲突 (⌃⌥↓)", action: #selector(navigateNextConflict))
        let navTrack = TechGroupTrack(views: [prevBtn, nextBtn], spacing: 2, height: 28)

        let useLeftBtn = makeBtn(symbol: "arrow.left.to.line", title: "采左", tip: "当前冲突采用左侧 (Ours)", action: #selector(resolveUseLeft))
        let useRightBtn = makeBtn(symbol: "arrow.right.to.line", title: "采右", tip: "当前冲突采用右侧 (Theirs)", action: #selector(resolveUseRight))
        let useBothBtn = makeBtn(symbol: "text.insert", title: "左+右", tip: "先保留左侧再追加右侧", action: #selector(resolveUseBothLeftFirst))
        let useBaseBtn = makeBtn(symbol: "clock.arrow.circlepath", title: "留基线", tip: "回退到公共祖先 BASE 内容", action: #selector(resolveUseBase))
        let resolveTrack = TechGroupTrack(views: [useLeftBtn, useRightBtn, useBothBtn, useBaseBtn], spacing: 2, height: 28)

        undoBtn.horizontalPadding = 8
        undoBtn.cornerRadiusValue = 6
        undoBtn.target = self
        undoBtn.action = #selector(performUndo)

        bulkBtn.horizontalPadding = 9
        bulkBtn.target = self
        bulkBtn.action = #selector(showBulkResolveMenu(_:))

        let leftStack = NSStackView(views: [
            navTrack,
            resolveTrack,
            makeDivider(),
            undoBtn,
            bulkBtn
        ])
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 6
        leftStack.translatesAutoresizingMaskIntoConstraints = false

        saveBtn.horizontalPadding = 11
        saveBtn.labelFont = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        saveBtn.target = self
        saveBtn.action = #selector(saveMergedOutput)

        let sep = ThemedBoxView(color: ThemeTokens.separator)
        sep.translatesAutoresizingMaskIntoConstraints = false
        sep.heightAnchor.constraint(equalToConstant: 1).isActive = true

        bar.addSubview(leftStack)
        bar.addSubview(conflictStatusPill)
        bar.addSubview(saveBtn)
        bar.addSubview(sep)
        NSLayoutConstraint.activate([
            leftStack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 12),
            leftStack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            saveBtn.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -12),
            saveBtn.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            conflictStatusPill.trailingAnchor.constraint(equalTo: saveBtn.leadingAnchor, constant: -8),
            conflictStatusPill.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            sep.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            sep.bottomAnchor.constraint(equalTo: bar.bottomAnchor)
        ])
        return bar
    }

    private func makeColumnPanel(
        roleBadge: String,
        badgeColor: NSColor,
        pathLabel: NSTextField,
        scroll: NSScrollView,
        docView: Merge3ColumnTextView
    ) -> NSView {
        let wrap = ThemedBoxView(color: ThemeTokens.windowBackground)
        wrap.translatesAutoresizingMaskIntoConstraints = false

        let header = ThemedBoxView(color: ThemeTokens.barBackground)
        header.translatesAutoresizingMaskIntoConstraints = false
        header.heightAnchor.constraint(equalToConstant: 30).isActive = true

        let pill = ThemedBoxView(color: badgeColor.withAlphaComponent(0.14), cornerRadius: 5)
        pill.translatesAutoresizingMaskIntoConstraints = false
        let pillLbl = NSTextField(labelWithString: roleBadge)
        pillLbl.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        pillLbl.textColor = badgeColor
        pillLbl.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(pillLbl)
        NSLayoutConstraint.activate([
            pillLbl.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 6),
            pillLbl.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -6),
            pillLbl.topAnchor.constraint(equalTo: pill.topAnchor, constant: 2),
            pillLbl.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -2)
        ])

        pathLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        pathLabel.textColor = ThemeTokens.textSecondary
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pathLabel.translatesAutoresizingMaskIntoConstraints = false

        let hSep = ThemedBoxView(color: ThemeTokens.separator)
        hSep.translatesAutoresizingMaskIntoConstraints = false
        hSep.heightAnchor.constraint(equalToConstant: 1).isActive = true

        header.addSubview(pill)
        header.addSubview(pathLabel)
        header.addSubview(hSep)
        NSLayoutConstraint.activate([
            pill.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 8),
            pill.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            pathLabel.leadingAnchor.constraint(equalTo: pill.trailingAnchor, constant: 7),
            pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -8),
            pathLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            hSep.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            hSep.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            hSep.bottomAnchor.constraint(equalTo: header.bottomAnchor)
        ])

        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.documentView = docView
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        wrap.addSubview(header)
        wrap.addSubview(scroll)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: wrap.topAnchor),
            header.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: wrap.trailingAnchor)
        ])
        return wrap
    }

    private func makeOutputPanel() -> NSView {
        let wrap = ThemedBoxView(color: ThemeTokens.windowBackground)
        wrap.translatesAutoresizingMaskIntoConstraints = false

        let header = ThemedBoxView(color: ThemeTokens.toolbarBackground)
        header.translatesAutoresizingMaskIntoConstraints = false
        header.heightAnchor.constraint(equalToConstant: 32).isActive = true

        let outPill = ThemedBoxView(color: ThemeTokens.conflictBar.withAlphaComponent(0.15), cornerRadius: 5)
        outPill.translatesAutoresizingMaskIntoConstraints = false
        let outPillLbl = NSTextField(labelWithString: "MERGED · 合并结果（可直编）")
        outPillLbl.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        outPillLbl.textColor = ThemeTokens.conflictBar
        outPillLbl.translatesAutoresizingMaskIntoConstraints = false
        outPill.addSubview(outPillLbl)
        NSLayoutConstraint.activate([
            outPillLbl.leadingAnchor.constraint(equalTo: outPill.leadingAnchor, constant: 7),
            outPillLbl.trailingAnchor.constraint(equalTo: outPill.trailingAnchor, constant: -7),
            outPillLbl.topAnchor.constraint(equalTo: outPill.topAnchor, constant: 2),
            outPillLbl.bottomAnchor.constraint(equalTo: outPill.bottomAnchor, constant: -2)
        ])

        outputDirtyDot.font = NSFont.systemFont(ofSize: 10)
        outputDirtyDot.textColor = ThemeTokens.modifiedBar
        outputDirtyDot.translatesAutoresizingMaskIntoConstraints = false

        outputHeaderLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        outputHeaderLabel.textColor = ThemeTokens.textPrimary
        outputHeaderLabel.lineBreakMode = .byTruncatingMiddle
        outputHeaderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        outputHeaderLabel.translatesAutoresizingMaskIntoConstraints = false

        focusedConflictBadge.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        focusedConflictBadge.textColor = ThemeTokens.textSecondary
        focusedConflictBadge.translatesAutoresizingMaskIntoConstraints = false

        let editCustomBtn = TechButton(
            title: "编辑当前冲突块…",
            symbol: "pencil",
            symbolSize: 10.5,
            variant: .surface,
            height: 22,
            target: self,
            action: #selector(editFocusedBlockCustom)
        )
        editCustomBtn.horizontalPadding = 8
        editCustomBtn.cornerRadiusValue = 6
        editCustomBtn.labelFont = NSFont.systemFont(ofSize: 11, weight: .medium)

        let hSep = ThemedBoxView(color: ThemeTokens.separator)
        hSep.translatesAutoresizingMaskIntoConstraints = false
        hSep.heightAnchor.constraint(equalToConstant: 1).isActive = true

        header.addSubview(outPill)
        header.addSubview(outputDirtyDot)
        header.addSubview(outputHeaderLabel)
        header.addSubview(focusedConflictBadge)
        header.addSubview(editCustomBtn)
        header.addSubview(hSep)
        NSLayoutConstraint.activate([
            outPill.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 10),
            outPill.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            outputDirtyDot.leadingAnchor.constraint(equalTo: outPill.trailingAnchor, constant: 8),
            outputDirtyDot.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            outputHeaderLabel.leadingAnchor.constraint(equalTo: outputDirtyDot.trailingAnchor, constant: 4),
            outputHeaderLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            outputHeaderLabel.trailingAnchor.constraint(lessThanOrEqualTo: focusedConflictBadge.leadingAnchor, constant: -10),
            editCustomBtn.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -10),
            editCustomBtn.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            focusedConflictBadge.trailingAnchor.constraint(equalTo: editCustomBtn.leadingAnchor, constant: -10),
            focusedConflictBadge.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            hSep.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            hSep.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            hSep.bottomAnchor.constraint(equalTo: header.bottomAnchor)
        ])

        outputScroll.hasVerticalScroller = true
        outputScroll.hasHorizontalScroller = true
        outputScroll.autohidesScrollers = true
        outputScroll.borderType = .noBorder
        outputScroll.drawsBackground = false
        outputScroll.documentView = outputView
        outputScroll.translatesAutoresizingMaskIntoConstraints = false

        wrap.addSubview(header)
        wrap.addSubview(outputScroll)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: wrap.topAnchor),
            header.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            outputScroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            outputScroll.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
            outputScroll.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            outputScroll.trailingAnchor.constraint(equalTo: wrap.trailingAnchor)
        ])
        return wrap
    }

    private func makeBtn(symbol: String, title: String, tip: String, action: Selector) -> TechButton {
        let b = TechButton(
            title: title,
            symbol: symbol,
            symbolSize: 11,
            symbolWeight: .medium,
            variant: .ghost,
            height: 24,
            target: self,
            action: action
        )
        b.horizontalPadding = 8
        b.cornerRadiusValue = 6
        b.toolTip = tip
        return b
    }

    private func makeDivider() -> NSView {
        let d = ThemedBoxView(color: ThemeTokens.separator)
        d.translatesAutoresizingMaskIntoConstraints = false
        d.widthAnchor.constraint(equalToConstant: 1).isActive = true
        d.heightAnchor.constraint(equalToConstant: 16).isActive = true
        return d
    }

    private func setupScrollSync() {
        for sv in [leftScroll, baseScroll, rightScroll] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleColumnScroll(_:)),
                name: NSView.boundsDidChangeNotification,
                object: sv.contentView
            )
        }
    }

    @objc private func handleColumnScroll(_ note: Notification) {
        guard !isSyncingScroll, let clip = note.object as? NSClipView else { return }
        isSyncingScroll = true
        defer { isSyncingScroll = false }
        let origin = clip.bounds.origin
        for sv in [leftScroll, baseScroll, rightScroll] where sv.contentView !== clip {
            sv.contentView.scroll(to: origin)
            sv.reflectScrolledClipView(sv.contentView)
        }
    }

    private func setupCallbacks() {
        let onSelect: (Int) -> Void = { [weak self] blockIndex in
            self?.focusBlock(blockIndex: blockIndex)
        }
        leftView.onSelectBlock = onSelect
        baseView.onSelectBlock = onSelect
        rightView.onSelectBlock = onSelect
        outputView.onSelectBlock = onSelect
        outputView.onOutputEdited = { [weak self] in
            self?.refreshUI()
            self?.onSessionMutated?()
        }
        outputView.onRequestEditBlockCustom = { [weak self] blockIdx in
            self?.focusBlock(blockIndex: blockIdx)
            self?.editFocusedBlockCustom()
        }
    }

    // MARK: - Binding & Refresh

    func bind(session: RustThreeWaySession) {
        self.session = session
        leftView.session = session
        baseView.session = session
        rightView.session = session
        outputView.session = session

        leftHeaderLabel.stringValue = session.leftLabel
        baseHeaderLabel.stringValue = session.baseLabel
        rightHeaderLabel.stringValue = session.rightLabel

        let conflicts = session.conflictBlocks
        focusedConflictIdx = 0
        if let firstConflict = conflicts.first {
            applyFocusedBlock(firstConflict.index)
        } else {
            applyFocusedBlock(-1)
        }
        didSetInitialSplit = false
        needsLayout = true
        refreshUI()
        if let firstConflict = conflicts.first {
            scrollToBlock(firstConflict)
        }
    }

    func refreshUI() {
        guard let session else { return }
        let s = session.summary

        if s.conflictCount == 0 {
            conflictStatusPill.label.stringValue = "自动合并无冲突（\(s.autoMergedCount) 处）"
            conflictStatusPill.tintColor = ThemeTokens.addedBar
        } else if s.unresolvedConflictCount == 0 {
            conflictStatusPill.label.stringValue = "全部 \(s.conflictCount) 处冲突已解决"
            conflictStatusPill.tintColor = ThemeTokens.addedBar
        } else {
            conflictStatusPill.label.stringValue = "未解决冲突 \(s.unresolvedConflictCount) / \(s.conflictCount)"
            conflictStatusPill.tintColor = ThemeTokens.conflictBar
        }

        outputDirtyDot.isHidden = !s.isDirty
        outputHeaderLabel.stringValue = session.outputPath.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "未指定保存路径（点击「保存结果」选择位置）"
        undoBtn.isEnabled = s.canUndo

        let conflicts = session.conflictBlocks
        if !conflicts.isEmpty {
            let clamped = min(max(0, focusedConflictIdx), conflicts.count - 1)
            let b = conflicts[clamped]
            focusedConflictBadge.stringValue = "当前冲突 \(clamped + 1)/\(conflicts.count) · 状态：\(b.resolution.shortLabel)"
        } else {
            focusedConflictBadge.stringValue = "共 \(s.totalOutputLines) 行"
        }

        leftView.updateDocumentSize()
        baseView.updateDocumentSize()
        rightView.updateDocumentSize()
        outputView.updateDocumentSize()
        leftView.needsDisplay = true
        baseView.needsDisplay = true
        rightView.needsDisplay = true
        outputView.needsDisplay = true
    }

    private func focusBlock(blockIndex: Int) {
        guard let session else { return }
        if let cPos = session.conflictBlocks.firstIndex(where: { $0.index == blockIndex }) {
            focusedConflictIdx = cPos
        }
        applyFocusedBlock(blockIndex)
        refreshUI()
    }

    private func applyFocusedBlock(_ blockIndex: Int) {
        leftView.focusedBlockIndex = blockIndex
        baseView.focusedBlockIndex = blockIndex
        rightView.focusedBlockIndex = blockIndex
        outputView.focusedBlockIndex = blockIndex
    }

    private func activeConflictBlock() -> Merge3BlockItem? {
        guard let session else { return nil }
        let conflicts = session.conflictBlocks
        guard !conflicts.isEmpty else { return nil }
        let idx = min(max(0, focusedConflictIdx), conflicts.count - 1)
        return conflicts[idx]
    }

    private func scrollToBlock(_ block: Merge3BlockItem) {
        let rowH = ThemeTokens.defaultRowHeight
        let topY = max(0, CGFloat(block.unifiedStart) * rowH - 48)
        isSyncingScroll = true
        for sv in [leftScroll, baseScroll, rightScroll] {
            sv.contentView.scroll(to: NSPoint(x: 0, y: topY))
            sv.reflectScrolledClipView(sv.contentView)
        }
        isSyncingScroll = false

        let outY = max(0, CGFloat(block.outStart) * rowH - 36)
        outputScroll.contentView.scroll(to: NSPoint(x: 0, y: outY))
        outputScroll.reflectScrolledClipView(outputScroll.contentView)
    }

    // MARK: - Navigation & Resolution Actions

    @objc func navigateNextConflict() {
        guard let session else { return }
        let conflicts = session.conflictBlocks
        guard !conflicts.isEmpty else { return }
        focusedConflictIdx = (focusedConflictIdx + 1) % conflicts.count
        let b = conflicts[focusedConflictIdx]
        applyFocusedBlock(b.index)
        scrollToBlock(b)
        refreshUI()
    }

    @objc func navigatePrevConflict() {
        guard let session else { return }
        let conflicts = session.conflictBlocks
        guard !conflicts.isEmpty else { return }
        focusedConflictIdx = (focusedConflictIdx - 1 + conflicts.count) % conflicts.count
        let b = conflicts[focusedConflictIdx]
        applyFocusedBlock(b.index)
        scrollToBlock(b)
        refreshUI()
    }

    @objc func resolveUseLeft() { applyResolutionToFocused(.useLeft, label: "已采用左侧 (Ours)") }
    @objc func resolveUseRight() { applyResolutionToFocused(.useRight, label: "已采用右侧 (Theirs)") }
    @objc func resolveUseBothLeftFirst() { applyResolutionToFocused(.useBothLeftFirst, label: "已采用先左后右") }
    @objc func resolveUseBase() { applyResolutionToFocused(.useBase, label: "已保留基线 (BASE)") }

    private func applyResolutionToFocused(_ res: Merge3Resolution, label: String) {
        guard let session, let b = activeConflictBlock() else {
            onToast?("当前没有可操作的冲突块")
            return
        }
        if session.resolveBlock(b.index, resolution: res) {
            refreshUI()
            onSessionMutated?()
            onToast?("冲突 #\(focusedConflictIdx + 1)：\(label)（可 ⌘Z 撤销）")
        }
    }

    @objc func performUndo() {
        guard let session, session.undo() else { return }
        refreshUI()
        onSessionMutated?()
        onToast?("已撤销上一步三路合并操作")
    }

    @objc func performRedo() {
        guard let session, session.redo() else { return }
        refreshUI()
        onSessionMutated?()
        onToast?("已重做三路合并操作")
    }

    @objc private func showBulkResolveMenu(_ sender: NSButton) {
        let menu = NSMenu(title: "批量解决未处理冲突")
        let l = NSMenuItem(title: "剩余未解决冲突全部采用左侧 (Ours)", action: #selector(bulkResolveLeft), keyEquivalent: "")
        l.target = self
        let r = NSMenuItem(title: "剩余未解决冲突全部采用右侧 (Theirs)", action: #selector(bulkResolveRight), keyEquivalent: "")
        r.target = self
        let both = NSMenuItem(title: "剩余未解决冲突全部先左后右", action: #selector(bulkResolveBoth), keyEquivalent: "")
        both.target = self
        menu.addItem(l)
        menu.addItem(r)
        menu.addItem(both)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func bulkResolveLeft() { runBulkResolve(.useLeft, name: "左侧 (Ours)") }
    @objc private func bulkResolveRight() { runBulkResolve(.useRight, name: "右侧 (Theirs)") }
    @objc private func bulkResolveBoth() { runBulkResolve(.useBothLeftFirst, name: "先左后右") }

    private func runBulkResolve(_ res: Merge3Resolution, name: String) {
        guard let session else { return }
        let rem = session.summary.unresolvedConflictCount
        guard rem > 0 else {
            onToast?("所有冲突均已解决，无需批量处理")
            return
        }
        let alert = NSAlert()
        alert.messageText = "批量解决剩余 \(rem) 处未处理冲突？"
        alert.informativeText = "将把全部未解决冲突替换为「\(name)」（仅修改内存合并结果，未落盘，可按 ⌘Z 一键撤销）。"
        alert.addButton(withTitle: "应用到结果")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            let count = session.resolveAllUnresolvedConflicts(resolution: res)
            refreshUI()
            onSessionMutated?()
            onToast?("已批量解决 \(count) 处冲突（可 ⌘Z 撤销）")
        }
    }

    @objc private func editFocusedBlockCustom() {
        guard let session, let b = activeConflictBlock() else {
            onToast?("请先选中一个冲突块")
            return
        }
        let lines = session.fetchOutputLines(startLine: b.outStart, endLine: b.outEnd)
        let currentText = lines.map { $0.text }.joined(separator: "\n")

        let alert = NSAlert()
        alert.messageText = "自定义编辑冲突块 #\(focusedConflictIdx + 1)"
        alert.informativeText = "编辑完成后点击「应用」，该冲突块将标记为「自定义」并即时写入合并结果区。"

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 460, height: 150))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let tv = NSTextView(frame: scroll.bounds)
        tv.font = ThemeTokens.codeFont
        tv.string = currentText
        tv.isRichText = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        scroll.documentView = tv

        alert.accessoryView = scroll
        alert.addButton(withTitle: "应用")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            _ = session.setBlockCustomText(b.index, text: tv.string)
            refreshUI()
            onSessionMutated?()
            onToast?("冲突 #\(focusedConflictIdx + 1) 已应用自定义内容")
        }
    }

    /// Saves the merged output atomically; triggers Level-3 confirmation if unresolved conflicts remain (SPEC 2.2 / AGENTS.md).
    @objc func saveMergedOutput() {
        guard let session else { return }
        var targetPath = session.outputPath
        if targetPath == nil {
            let panel = NSSavePanel()
            panel.title = "保存三路合并结果"
            panel.nameFieldStringValue = "merged-output.txt"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            targetPath = url.path
        }

        let unresolved = session.summary.unresolvedConflictCount
        var allowUnresolved = false
        if unresolved > 0 {
            // Level-3 Risk Confirmation: default button MUST NOT be overwrite (no ↩ shortcut on destructive save, no "don't ask again")
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "仍有 \(unresolved) 处未解决冲突（含冲突标记）"
            alert.informativeText = "当前合并结果中仍包含 <<<<<<< / ======= / >>>>>>> 未解决冲突标记。直接写入磁盘可能导致代码无法编译或 Git 合并失败。"
            let cancelBtn = alert.addButton(withTitle: "取消并定位下一冲突")
            cancelBtn.keyEquivalent = "\r"
            let forceBtn = alert.addButton(withTitle: "仍然带冲突标记写入磁盘")
            forceBtn.keyEquivalent = ""
            let resp = alert.runModal()
            if resp == .alertFirstButtonReturn {
                if let firstUnresolved = session.conflictBlocks.firstIndex(where: { $0.isUnresolvedConflict }) {
                    focusedConflictIdx = firstUnresolved
                    let blk = session.conflictBlocks[firstUnresolved]
                    applyFocusedBlock(blk.index)
                    scrollToBlock(blk)
                    refreshUI()
                }
                return
            }
            allowUnresolved = true
        }

        let policy = AppSettingsStore.shared.defaultBackupPolicy
        switch session.saveOutput(overridePath: targetPath, backup: policy, allowUnresolved: allowUnresolved) {
        case .success(let savedPath):
            refreshUI()
            onSessionMutated?()
            let shortName = URL(fileURLWithPath: savedPath).lastPathComponent
            onToast?("合并结果已原子保存至 \(shortName)")
        case .failure(let err):
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "保存合并结果失败"
            alert.informativeText = err.localizedDescription
            alert.runModal()
        }
    }
}
