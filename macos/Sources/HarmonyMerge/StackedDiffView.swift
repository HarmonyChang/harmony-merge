import AppKit
import CoreText

/// Top/Bottom stacked unified diff view (`上下` layout mode in SPEC.md Section 2.1).
/// Renders original left lines (`−`) stacked directly above modified/added right lines (`+`)
/// with dual line-number gutters and inline syntax highlighting.
final class StackedDiffView: NSView {
    struct DisplayEntry {
        let leftLine: Int?
        let rightLine: Int?
        let kind: UInt32 // 0 equal, 1 added, 2 deleted
        let hunkIndex: Int?
        let text: String
        let syntaxSpans: [SpanUTF8]
    }

    weak var session: RustDiffSession?
    var focusedHunkIndex: Int = 0 {
        didSet { needsDisplay = true }
    }
    var showInvisibles: Bool = false {
        didSet { needsDisplay = true }
    }

    private var entries: [DisplayEntry] = []
    private let rowHeight: CGFloat = 24.0
    private let gutterWidth: CGFloat = 96.0

    override var isFlipped: Bool { true }

    func reloadFromSession() {
        entries.removeAll(keepingCapacity: true)
        guard let session = session, session.totalUnifiedRows > 0 else {
            setFrameSize(NSSize(width: superview?.bounds.width ?? 1100, height: superview?.bounds.height ?? 400))
            needsDisplay = true
            return
        }

        // Cap direct stacked expansion to 20,000 rows for instant interactive layout; larger files use side-by-side virtualizer
        let limit = min(session.totalUnifiedRows, 20_000)
        let rows = session.fetchViewport(startRow: 0, count: limit)

        // Group hunks cleanly so deleted/old lines appear directly above added/new lines
        var i = 0
        while i < rows.count {
            let r = rows[i]
            if let hunkIdx = r.hunkIndex {
                var j = i
                var leftLines: [DisplayEntry] = []
                var rightLines: [DisplayEntry] = []
                while j < rows.count && rows[j].hunkIndex == hunkIdx {
                    let hr = rows[j]
                    if let ll = hr.leftLine {
                        leftLines.append(DisplayEntry(leftLine: ll, rightLine: nil, kind: 2, hunkIndex: hunkIdx, text: hr.leftText, syntaxSpans: hr.leftSyntaxSpans))
                    }
                    if let rl = hr.rightLine {
                        rightLines.append(DisplayEntry(leftLine: nil, rightLine: rl, kind: 1, hunkIndex: hunkIdx, text: hr.rightText, syntaxSpans: hr.rightSyntaxSpans))
                    }
                    j += 1
                }
                entries.append(contentsOf: leftLines)
                entries.append(contentsOf: rightLines)
                i = j
            } else {
                entries.append(DisplayEntry(leftLine: r.leftLine, rightLine: r.rightLine, kind: 0, hunkIndex: nil, text: r.leftText, syntaxSpans: r.leftSyntaxSpans))
                i += 1
            }
        }

        let totalH = max(CGFloat(entries.count) * rowHeight, superview?.bounds.height ?? 400)
        let totalW = max(superview?.bounds.width ?? 1100, 900)
        setFrameSize(NSSize(width: totalW, height: totalH))
        needsDisplay = true
    }

    func yOffset(forHunk hunkIndex: Int) -> CGFloat {
        if let idx = entries.firstIndex(where: { $0.hunkIndex == hunkIndex }) {
            return CGFloat(idx) * rowHeight
        }
        return 0
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ThemeTokens.windowBackground.setFill()
        ctx.fill(dirtyRect)

        guard !entries.isEmpty else { return }
        let first = max(0, Int(dirtyRect.minY / rowHeight))
        let last = min(entries.count - 1, Int(dirtyRect.maxY / rowHeight) + 1)
        guard last >= first else { return }

        let numParagraph = NSMutableParagraphStyle()
        numParagraph.alignment = .right
        let numAttrs: [NSAttributedString.Key: Any] = [
            .font: ThemeTokens.lineNumberFont,
            .foregroundColor: ThemeTokens.lineNumber,
            .paragraphStyle: numParagraph
        ]

        for idx in first...last {
            let e = entries[idx]
            let y = CGFloat(idx) * rowHeight
            let rect = NSRect(x: 0, y: y, width: bounds.width, height: rowHeight)

            if e.kind == 1 {
                ThemeTokens.addedRow.setFill()
                ctx.fill(rect)
                ThemeTokens.addedBar.setFill()
                ctx.fill(NSRect(x: 0, y: y, width: 3, height: rowHeight))
            } else if e.kind == 2 {
                ThemeTokens.deletedRow.setFill()
                ctx.fill(rect)
                ThemeTokens.deletedBar.setFill()
                ctx.fill(NSRect(x: 0, y: y, width: 3, height: rowHeight))
            }

            if e.hunkIndex == focusedHunkIndex && e.kind != 0 {
                ThemeTokens.accentFocus.setFill()
                ctx.fill(NSRect(x: 3, y: y, width: bounds.width - 3, height: 1.0))
            }

            // Dual line-number gutters (Left | Right | +/- marker)
            if let ll = e.leftLine {
                ("\(ll + 1)" as NSString).draw(in: NSRect(x: 4, y: y + 4, width: 36, height: 18), withAttributes: numAttrs)
            }
            if let rl = e.rightLine {
                ("\(rl + 1)" as NSString).draw(in: NSRect(x: 42, y: y + 4, width: 36, height: 18), withAttributes: numAttrs)
            }
            let prefix = (e.kind == 1) ? "+" : (e.kind == 2 ? "−" : " ")
            let prefixColor = (e.kind == 1) ? ThemeTokens.addedBar : (e.kind == 2 ? ThemeTokens.deletedBar : ThemeTokens.textSecondary)
            (prefix as NSString).draw(at: NSPoint(x: 84, y: y + 4), withAttributes: [
                .font: ThemeTokens.codeFont,
                .foregroundColor: prefixColor
            ])

            let truncated = e.text.utf8.count > 2_000
            let display = truncated ? String(e.text.prefix(2_000)) + " …" : e.text
            let attr = NSMutableAttributedString(string: display, attributes: [
                .font: ThemeTokens.codeFont,
                .foregroundColor: ThemeTokens.textPrimary
            ])
            if !truncated && !e.syntaxSpans.isEmpty {
                let totalU16 = attr.length
                for span in e.syntaxSpans {
                    let color: NSColor
                    switch span.kind {
                    case 1: color = ThemeTokens.syntaxKeyword
                    case 2: color = ThemeTokens.syntaxString
                    case 3: color = ThemeTokens.syntaxComment
                    default: continue
                    }
                    let sClamped = min(max(0, span.start), display.utf8.count)
                    let eClamped = min(max(sClamped, span.start + span.len), display.utf8.count)
                    let sIdx = display.utf8.index(display.utf8.startIndex, offsetBy: sClamped)
                    let eIdx = display.utf8.index(display.utf8.startIndex, offsetBy: eClamped)
                    let u16Start = display.utf16.distance(from: display.utf16.startIndex, to: display.index(sIdx, offsetBy: 0, limitedBy: display.endIndex) ?? display.endIndex)
                    let u16End = display.utf16.distance(from: display.utf16.startIndex, to: display.index(eIdx, offsetBy: 0, limitedBy: display.endIndex) ?? display.endIndex)
                    if u16Start < totalU16 && u16End > u16Start {
                        attr.addAttribute(.foregroundColor, value: color, range: NSRange(location: u16Start, length: min(u16End, totalU16) - u16Start))
                    }
                }
            }
            let ctLine = CTLineCreateWithAttributedString(attr)
            ctx.saveGState()
            ctx.textMatrix = CGAffineTransform(scaleX: 1.0, y: -1.0)
            ctx.textPosition = CGPoint(x: gutterWidth + 10, y: y + 16.5)
            CTLineDraw(ctLine, ctx)
            ctx.restoreGState()
        }
    }
}
