import AppKit

/// 20px full-document Minimap displaying proportional diff markers, active hunk outline,
/// viewport frame, and click/drag scrubbing (SPEC.md Section 2.1 & 3.1).
final class MinimapView: NSView {
    weak var session: RustDiffSession?
    var focusedHunkIndex: Int = 0
    var viewportFractionStart: CGFloat = 0
    var viewportFractionHeight: CGFloat = 1

    var onScrubToFraction: ((CGFloat) -> Void)?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    func updateViewport(scrollY: CGFloat, viewportHeight: CGFloat, contentHeight: CGFloat, focusedHunk: Int) {
        focusedHunkIndex = focusedHunk
        if contentHeight <= 1 {
            viewportFractionStart = 0
            viewportFractionHeight = 1
        } else {
            viewportFractionStart = min(1, max(0, scrollY / contentHeight))
            viewportFractionHeight = min(1, max(0.03, viewportHeight / contentHeight))
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        ThemeTokens.toolbarBackground.setFill()
        ctx.fill(bounds)

        // Left border separator
        ThemeTokens.separator.setFill()
        ctx.fill(NSRect(x: 0, y: 0, width: 1, height: bounds.height))

        guard let session = session, session.totalUnifiedRows > 0, bounds.height > 4 else { return }
        let totalRows = CGFloat(session.totalUnifiedRows)
        let h = bounds.height

        // Subtle frosted rounded viewport thumb (only drawn when document scrolls beyond 1 screen)
        if viewportFractionHeight < 0.985 {
            let vpY = viewportFractionStart * h
            let vpH = max(22.0, viewportFractionHeight * h)
            let vpRect = NSRect(x: 2.5, y: min(vpY, max(0, h - vpH)) + 1.5, width: bounds.width - 4.0, height: min(vpH, h) - 3.0)
            let vpPath = CGPath(roundedRect: vpRect, cornerWidth: 4.5, cornerHeight: 4.5, transform: nil)
            ThemeTokens.surfaceHover.setFill()
            ctx.addPath(vpPath)
            ctx.fillPath()
            ThemeTokens.controlBorderHover.setStroke()
            ctx.setLineWidth(1.0)
            ctx.addPath(vpPath)
            ctx.strokePath()
        }

        // Render hunk markers as refined rounded micro-bars
        let pixelBuckets = max(1, Int(h))
        var bucketKind = Array(repeating: UInt32(0), count: pixelBuckets)
        var focusedRect: NSRect?

        for (idx, hunk) in session.hunks.enumerated() {
            let y1 = CGFloat(hunk.unifiedStart) / totalRows * h
            let y2 = CGFloat(hunk.unifiedEnd) / totalRows * h
            let barH = max(3.0, y2 - y1)
            if idx == focusedHunkIndex {
                focusedRect = NSRect(x: 3.5, y: y1, width: bounds.width - 6.0, height: max(6.0, barH))
            }
            let bStart = max(0, min(pixelBuckets - 1, Int(y1)))
            let bEnd = max(bStart, min(pixelBuckets - 1, Int(y1 + barH)))
            for b in bStart...bEnd {
                if bucketKind[b] == 0 || hunk.kind == 3 {
                    bucketKind[b] = hunk.kind
                }
            }
        }

        var row = 0
        while row < pixelBuckets {
            let kind = bucketKind[row]
            if kind == 0 {
                row += 1
                continue
            }
            var end = row + 1
            while end < pixelBuckets && bucketKind[end] == kind {
                end += 1
            }
            let color: NSColor
            switch kind {
            case 1: color = ThemeTokens.addedBar
            case 2: color = ThemeTokens.deletedBar
            default: color = ThemeTokens.modifiedBar
            }
            let pillRect = NSRect(x: 5, y: CGFloat(row), width: bounds.width - 9, height: max(2.5, CGFloat(end - row)))
            let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 2.0, cornerHeight: 2.0, transform: nil)
            color.withAlphaComponent(0.88).setFill()
            ctx.addPath(pillPath)
            ctx.fillPath()
            row = end
        }

        if let fRect = focusedRect {
            let focusPath = CGPath(roundedRect: fRect.insetBy(dx: -0.5, dy: -0.5), cornerWidth: 3.0, cornerHeight: 3.0, transform: nil)
            ThemeTokens.accentFocus.setStroke()
            ctx.setLineWidth(1.5)
            ctx.addPath(focusPath)
            ctx.strokePath()
        }
    }

    override func mouseDown(with event: NSEvent) {
        scrub(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        scrub(with: event)
    }

    private func scrub(with event: NSEvent) {
        guard bounds.height > 0 else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let frac = min(1, max(0, pt.y / bounds.height))
        onScrubToFraction?(frac)
    }
}
