import AppKit
import OSLog
import QuartzCore

/// Independent `CAShapeLayer`-backed connector ribbon rendering only visible hunks via O(log H)
/// binary search, with interactive clickable `→` / `←` merge arrow buttons and hover highlights.
final class ConnectorRibbonView: NSView {
    static let signposter = OSSignposter(subsystem: "com.harmonychang.harmony-merge", category: "ConnectorRibbon")

    weak var session: RustDiffSession?
    let heightIndex: RowHeightIndex

    var scrollOffsetY: CGFloat = 0
    var focusedHunkIndex: Int = 0
    var leftReadOnly: Bool = false
    var rightReadOnly: Bool = false

    var onMergeHunk: ((Int, MergeDir) -> Void)?
    var onSelectHunk: ((Int) -> Void)?
    var onRemoveSyncLink: ((SyncLinkItem) -> Void)?

    private struct HitButton {
        let hunkIndex: Int
        let direction: MergeDir
        let rect: CGRect
    }
    private struct SyncLinkHit {
        let link: SyncLinkItem
        let rect: CGRect
    }
    private var visibleButtons: [HitButton] = []
    private var visibleSyncHits: [SyncLinkHit] = []
    private var hoveredButton: (Int, MergeDir)?

    private let addedLayer = CAShapeLayer()
    private let deletedLayer = CAShapeLayer()
    private let modifiedLayer = CAShapeLayer()
    private let focusedLayer = CAShapeLayer()
    private let syncLineLayer = CAShapeLayer()
    private let syncPinLayer = CAShapeLayer()
    private let arrowCircleLayer = CAShapeLayer()
    private let arrowFocusedCircleLayer = CAShapeLayer()
    private let arrowHoverCircleLayer = CAShapeLayer()
    private let arrowDisabledCircleLayer = CAShapeLayer()
    private let arrowGlyphLayer = CAShapeLayer()
    private let arrowFocusedGlyphLayer = CAShapeLayer()
    private let arrowDisabledGlyphLayer = CAShapeLayer()

    private(set) var lastProcessedHunkCount: Int = 0
    private(set) var lastUpdateDurationMs: Double = 0

    override var isFlipped: Bool { true }

    init(heightIndex: RowHeightIndex) {
        self.heightIndex = heightIndex
        super.init(frame: NSRect(x: 0, y: 0, width: 64, height: 400))
        wantsLayer = true
        setupLayers()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateRibbon(scrollOffsetY: scrollOffsetY, focusedHunkIndex: focusedHunkIndex)
    }

    private func setupLayers() {
        guard let root = layer else { return }
        root.masksToBounds = true
        for sub in [
            addedLayer, deletedLayer, modifiedLayer, focusedLayer,
            syncLineLayer, syncPinLayer,
            arrowCircleLayer, arrowFocusedCircleLayer, arrowHoverCircleLayer, arrowDisabledCircleLayer,
            arrowGlyphLayer, arrowFocusedGlyphLayer, arrowDisabledGlyphLayer
        ] {
            sub.lineWidth = 1.0
            root.addSublayer(sub)
        }
        syncLineLayer.fillColor = nil
        syncLineLayer.lineWidth = 1.6
        syncLineLayer.lineDashPattern = [4, 3]
        syncPinLayer.lineWidth = 1.25
        focusedLayer.lineWidth = 1.6
        for glyph in [arrowGlyphLayer, arrowFocusedGlyphLayer, arrowDisabledGlyphLayer] {
            glyph.fillColor = nil
            glyph.lineWidth = 1.35
            glyph.lineCap = .round
            glyph.lineJoin = .round
        }
    }

    func updateRibbon(scrollOffsetY: CGFloat, focusedHunkIndex: Int) {
        let state = Self.signposter.beginInterval("ConnectorRibbon.update")
        let t0 = CFAbsoluteTimeGetCurrent()
        defer {
            lastUpdateDurationMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            Self.signposter.endInterval("ConnectorRibbon.update", state)
        }

        self.scrollOffsetY = scrollOffsetY
        self.focusedHunkIndex = focusedHunkIndex
        visibleButtons.removeAll(keepingCapacity: true)
        visibleSyncHits.removeAll(keepingCapacity: true)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = ThemeTokens.ribbonBackground.cgColor
            // Borderless seamless ribbons flowing cleanly from left/right row tints
            self.addedLayer.fillColor = ThemeTokens.addedRow.cgColor
            self.addedLayer.strokeColor = nil
            self.deletedLayer.fillColor = ThemeTokens.deletedRow.cgColor
            self.deletedLayer.strokeColor = nil
            self.modifiedLayer.fillColor = ThemeTokens.modifiedRow.cgColor
            self.modifiedLayer.strokeColor = nil
            self.focusedLayer.fillColor = ThemeTokens.modifiedFocusedRow.cgColor
            self.focusedLayer.strokeColor = ThemeTokens.accentFocus.withAlphaComponent(0.32).cgColor
            self.focusedLayer.lineWidth = 1.0
            self.syncLineLayer.strokeColor = ThemeTokens.accentFocus.cgColor
            self.syncPinLayer.fillColor = ThemeTokens.accentFocus.cgColor
            self.syncPinLayer.strokeColor = ThemeTokens.windowBackground.cgColor
            self.arrowCircleLayer.fillColor = ThemeTokens.surfaceElevated.cgColor
            self.arrowCircleLayer.strokeColor = ThemeTokens.controlBorder.cgColor
            self.arrowFocusedCircleLayer.fillColor = ThemeTokens.accentButton.cgColor
            self.arrowFocusedCircleLayer.strokeColor = NSColor(white: 1.0, alpha: 0.25).cgColor
            self.arrowHoverCircleLayer.fillColor = ThemeTokens.accentFocus.cgColor
            self.arrowHoverCircleLayer.strokeColor = NSColor(white: 1.0, alpha: 0.35).cgColor
            self.arrowDisabledCircleLayer.fillColor = ThemeTokens.surfaceSunken.cgColor
            self.arrowDisabledCircleLayer.strokeColor = ThemeTokens.controlBorder.cgColor
            self.arrowGlyphLayer.strokeColor = ThemeTokens.textSecondary.cgColor
            self.arrowFocusedGlyphLayer.strokeColor = NSColor.white.cgColor
            self.arrowDisabledGlyphLayer.strokeColor = ThemeTokens.textSecondary.withAlphaComponent(0.35).cgColor
        }

        guard let session = session, session.totalUnifiedRows > 0, bounds.height > 0 else {
            lastProcessedHunkCount = 0
            clearPaths()
            return
        }

        let firstRow = max(0, heightIndex.row(atY: Double(scrollOffsetY)))
        let lastRow = min(session.totalUnifiedRows - 1, heightIndex.row(atY: Double(scrollOffsetY + bounds.height)) + 1)
        let visibleRange = session.visibleHunkIndexRange(startRow: firstRow, endRow: lastRow + 1)
        lastProcessedHunkCount = visibleRange.count

        let addedPath = CGMutablePath()
        let deletedPath = CGMutablePath()
        let modifiedPath = CGMutablePath()
        let focusedPath = CGMutablePath()
        let circlePath = CGMutablePath()
        let focusedCirclePath = CGMutablePath()
        let hoverCirclePath = CGMutablePath()
        let disabledCirclePath = CGMutablePath()
        let glyphPath = CGMutablePath()
        let focusedGlyphPath = CGMutablePath()
        let disabledGlyphPath = CGMutablePath()

        let w = bounds.width

        for idx in visibleRange {
            let h = session.hunks[idx]
            let yTop = CGFloat(heightIndex.yOffset(forRow: h.unifiedStart)) - scrollOffsetY
            let yBottom = CGFloat(heightIndex.yOffset(forRow: h.unifiedEnd)) - scrollOffsetY
            let midY = (yTop + yBottom) * 0.5
            let curve = min(3.0, (yBottom - yTop) * 0.12)

            let ribbon = CGMutablePath()
            ribbon.move(to: CGPoint(x: 0, y: yTop))
            ribbon.addCurve(
                to: CGPoint(x: w, y: yTop),
                control1: CGPoint(x: w * 0.375, y: yTop + curve),
                control2: CGPoint(x: w * 0.625, y: yTop + curve)
            )
            ribbon.addLine(to: CGPoint(x: w, y: yBottom))
            ribbon.addCurve(
                to: CGPoint(x: 0, y: yBottom),
                control1: CGPoint(x: w * 0.625, y: yBottom - curve),
                control2: CGPoint(x: w * 0.375, y: yBottom - curve)
            )
            ribbon.closeSubpath()

            let isFocused = (idx == focusedHunkIndex)
            if isFocused {
                switch h.kind {
                case 1:
                    effectiveAppearance.performAsCurrentDrawingAppearance {
                        self.focusedLayer.fillColor = ThemeTokens.addedFocusedRow.cgColor
                    }
                case 2:
                    effectiveAppearance.performAsCurrentDrawingAppearance {
                        self.focusedLayer.fillColor = ThemeTokens.deletedFocusedRow.cgColor
                    }
                default:
                    effectiveAppearance.performAsCurrentDrawingAppearance {
                        self.focusedLayer.fillColor = ThemeTokens.modifiedFocusedRow.cgColor
                    }
                }
                focusedPath.addPath(ribbon)
            } else {
                switch h.kind {
                case 1: addedPath.addPath(ribbon)
                case 2: deletedPath.addPath(ribbon)
                default: modifiedPath.addPath(ribbon)
                }
            }

            if yBottom - yTop >= 18 {
                let leftToRightRect = CGRect(x: 12, y: midY - 8, width: 16, height: 16)
                let rightToLeftRect = CGRect(x: w - 28, y: midY - 8, width: 16, height: 16)

                if !rightReadOnly {
                    visibleButtons.append(HitButton(hunkIndex: idx, direction: .leftToRight, rect: leftToRightRect.insetBy(dx: -3, dy: -3)))
                }
                if !leftReadOnly {
                    visibleButtons.append(HitButton(hunkIndex: idx, direction: .rightToLeft, rect: rightToLeftRect.insetBy(dx: -3, dy: -3)))
                }

                // Draw Left -> Right arrow circle (`→`)
                let hoverL2R = hoveredButton?.0 == idx && hoveredButton?.1 == .leftToRight
                if rightReadOnly {
                    disabledCirclePath.addEllipse(in: leftToRightRect)
                    addRightArrow(to: disabledGlyphPath, centerX: 20, centerY: midY)
                } else if hoverL2R {
                    hoverCirclePath.addEllipse(in: leftToRightRect.insetBy(dx: -1, dy: -1))
                    addRightArrow(to: focusedGlyphPath, centerX: 20, centerY: midY)
                } else if isFocused {
                    focusedCirclePath.addEllipse(in: leftToRightRect)
                    addRightArrow(to: focusedGlyphPath, centerX: 20, centerY: midY)
                } else {
                    circlePath.addEllipse(in: leftToRightRect)
                    addRightArrow(to: glyphPath, centerX: 20, centerY: midY)
                }

                // Draw Right -> Left arrow circle (`←`)
                let hoverR2L = hoveredButton?.0 == idx && hoveredButton?.1 == .rightToLeft
                if leftReadOnly {
                    disabledCirclePath.addEllipse(in: rightToLeftRect)
                    addLeftArrow(to: disabledGlyphPath, centerX: w - 20, centerY: midY)
                } else if hoverR2L {
                    hoverCirclePath.addEllipse(in: rightToLeftRect.insetBy(dx: -1, dy: -1))
                    addLeftArrow(to: focusedGlyphPath, centerX: w - 20, centerY: midY)
                } else if isFocused {
                    focusedCirclePath.addEllipse(in: rightToLeftRect)
                    addLeftArrow(to: focusedGlyphPath, centerX: w - 20, centerY: midY)
                } else {
                    circlePath.addEllipse(in: rightToLeftRect)
                    addLeftArrow(to: glyphPath, centerX: w - 20, centerY: midY)
                }
            }
        }

        addedLayer.path = addedPath
        deletedLayer.path = deletedPath
        modifiedLayer.path = modifiedPath
        focusedLayer.path = focusedPath

        // Draw visible Manual Synchronization Link connectors & center diamond pins
        let syncLinePath = CGMutablePath()
        let syncPinPath = CGMutablePath()
        for link in session.syncLinks {
            if link.unifiedRow < firstRow - 1 || link.unifiedRow > lastRow + 1 { continue }
            let y = CGFloat(heightIndex.yOffset(forRow: link.unifiedRow)) - scrollOffsetY + 0.75
            syncLinePath.move(to: CGPoint(x: 0, y: y))
            syncLinePath.addLine(to: CGPoint(x: w, y: y))
            let cx = w * 0.5
            let r: CGFloat = 5.0
            syncPinPath.move(to: CGPoint(x: cx, y: y - r))
            syncPinPath.addLine(to: CGPoint(x: cx + r, y: y))
            syncPinPath.addLine(to: CGPoint(x: cx, y: y + r))
            syncPinPath.addLine(to: CGPoint(x: cx - r, y: y))
            syncPinPath.closeSubpath()
            visibleSyncHits.append(SyncLinkHit(link: link, rect: CGRect(x: cx - 9, y: y - 9, width: 18, height: 18)))
        }
        syncLineLayer.path = syncLinePath
        syncPinLayer.path = syncPinPath

        arrowCircleLayer.path = circlePath
        arrowFocusedCircleLayer.path = focusedCirclePath
        arrowHoverCircleLayer.path = hoverCirclePath
        arrowDisabledCircleLayer.path = disabledCirclePath
        arrowGlyphLayer.path = glyphPath
        arrowFocusedGlyphLayer.path = focusedGlyphPath
        arrowDisabledGlyphLayer.path = disabledGlyphPath
    }

    // MARK: - Pointer Interaction

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let match = visibleButtons.first { $0.rect.contains(pt) }
        let nextHover = match.map { ($0.hunkIndex, $0.direction) }
        let changed = (hoveredButton?.0 != nextHover?.0) || (hoveredButton?.1 != nextHover?.1)
        if changed {
            hoveredButton = nextHover
            if let btn = match {
                toolTip = (btn.direction == .leftToRight) ? "将此差异块合并到右侧" : "将此差异块合并到左侧"
                NSCursor.pointingHand.set()
            } else if let syncHit = visibleSyncHits.first(where: { $0.rect.contains(pt) }) {
                toolTip = "手动对齐锚点 L:\(syncHit.link.leftLine + 1) ↔ R:\(syncHit.link.rightLine + 1)（点击取消）"
                NSCursor.pointingHand.set()
            } else {
                toolTip = nil
                NSCursor.arrow.set()
            }
            updateRibbon(scrollOffsetY: scrollOffsetY, focusedHunkIndex: focusedHunkIndex)
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredButton != nil {
            hoveredButton = nil
            toolTip = nil
            NSCursor.arrow.set()
            updateRibbon(scrollOffsetY: scrollOffsetY, focusedHunkIndex: focusedHunkIndex)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let btn = visibleButtons.first(where: { $0.rect.contains(pt) }) {
            onMergeHunk?(btn.hunkIndex, btn.direction)
            return
        }
        if let hit = visibleSyncHits.first(where: { $0.rect.contains(pt) }) {
            onRemoveSyncLink?(hit.link)
            return
        }
        // Clicking the ribbon body selects that hunk
        guard let session = session else { return }
        let row = heightIndex.row(atY: Double(pt.y + scrollOffsetY))
        let range = session.visibleHunkIndexRange(startRow: row, endRow: row + 1)
        if let first = range.first {
            onSelectHunk?(first)
        }
    }

    private func addRightArrow(to path: CGMutablePath, centerX cx: CGFloat, centerY cy: CGFloat) {
        path.move(to: CGPoint(x: cx - 3.5, y: cy))
        path.addLine(to: CGPoint(x: cx + 3.5, y: cy))
        path.move(to: CGPoint(x: cx + 1.0, y: cy - 2.6))
        path.addLine(to: CGPoint(x: cx + 3.5, y: cy))
        path.addLine(to: CGPoint(x: cx + 1.0, y: cy + 2.6))
    }

    private func addLeftArrow(to path: CGMutablePath, centerX cx: CGFloat, centerY cy: CGFloat) {
        path.move(to: CGPoint(x: cx + 3.5, y: cy))
        path.addLine(to: CGPoint(x: cx - 3.5, y: cy))
        path.move(to: CGPoint(x: cx - 1.0, y: cy - 2.6))
        path.addLine(to: CGPoint(x: cx - 3.5, y: cy))
        path.addLine(to: CGPoint(x: cx - 1.0, y: cy + 2.6))
    }

    private func clearPaths() {
        for layer in [
            addedLayer, deletedLayer, modifiedLayer, focusedLayer,
            syncLineLayer, syncPinLayer,
            arrowCircleLayer, arrowFocusedCircleLayer, arrowHoverCircleLayer, arrowDisabledCircleLayer,
            arrowGlyphLayer, arrowFocusedGlyphLayer, arrowDisabledGlyphLayer
        ] {
            layer.path = nil
        }
    }
}
