import AppKit
import CoreGraphics

/// Image comparison session supporting pixel-level RGBA diff computation & metadata inspection (SPEC 2.3).
final class ImageDiffSession {
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "tif", "bmp"]

    static func isImageFile(_ path: String) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        return imageExtensions.contains(ext)
    }

    let leftPath: String
    let rightPath: String
    let leftImage: NSImage
    let rightImage: NSImage
    let leftPixelSize: (width: Int, height: Int)
    let rightPixelSize: (width: Int, height: Int)
    let leftFileSize: UInt64
    let rightFileSize: UInt64

    let diffImage: NSImage?
    let diffPixelCount: Int
    let totalPixelCount: Int
    var diffPercent: Double {
        totalPixelCount > 0 ? (Double(diffPixelCount) / Double(totalPixelCount)) * 100.0 : 0.0
    }

    init?(leftPath: String, rightPath: String) {
        guard let lImg = NSImage(contentsOfFile: leftPath),
              let rImg = NSImage(contentsOfFile: rightPath) else {
            return nil
        }
        self.leftPath = leftPath
        self.rightPath = rightPath
        self.leftImage = lImg
        self.rightImage = rImg

        let lCG = lImg.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let rCG = rImg.cgImage(forProposedRect: nil, context: nil, hints: nil)
        self.leftPixelSize = (lCG?.width ?? Int(lImg.size.width), lCG?.height ?? Int(lImg.size.height))
        self.rightPixelSize = (rCG?.width ?? Int(rImg.size.width), rCG?.height ?? Int(rImg.size.height))

        let fm = FileManager.default
        self.leftFileSize = (try? fm.attributesOfItem(atPath: leftPath)[.size] as? UInt64) ?? 0
        self.rightFileSize = (try? fm.attributesOfItem(atPath: rightPath)[.size] as? UInt64) ?? 0

        let computed = Self.computePixelDiff(leftCG: lCG, rightCG: rCG)
        self.diffImage = computed.image
        self.diffPixelCount = computed.diffPixels
        self.totalPixelCount = computed.totalPixels
    }

    private static func computePixelDiff(leftCG: CGImage?, rightCG: CGImage?) -> (image: NSImage?, diffPixels: Int, totalPixels: Int) {
        guard let l = leftCG, let r = rightCG else { return (nil, 0, 0) }
        let rawW = max(l.width, r.width)
        let rawH = max(l.height, r.height)
        guard rawW > 0, rawH > 0 else { return (nil, 0, 0) }

        let maxDim = 1600
        let scale = min(1.0, Double(maxDim) / Double(max(rawW, rawH)))
        let w = max(1, Int((Double(rawW) * scale).rounded()))
        let h = max(1, Int((Double(rawH) * scale).rounded()))
        let bytesPerRow = w * 4
        let byteCount = bytesPerRow * h

        var lBuf = [UInt8](repeating: 0, count: byteCount)
        var rBuf = [UInt8](repeating: 0, count: byteCount)
        var outBuf = [UInt8](repeating: 0, count: byteCount)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

        lBuf.withUnsafeMutableBytes { ptr in
            if let ctx = CGContext(data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: bitmapInfo) {
                let lw = Int((Double(l.width) * scale).rounded())
                let lh = Int((Double(l.height) * scale).rounded())
                ctx.draw(l, in: CGRect(x: 0, y: h - lh, width: lw, height: lh))
            }
        }
        rBuf.withUnsafeMutableBytes { ptr in
            if let ctx = CGContext(data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: bitmapInfo) {
                let rw = Int((Double(r.width) * scale).rounded())
                let rh = Int((Double(r.height) * scale).rounded())
                ctx.draw(r, in: CGRect(x: 0, y: h - rh, width: rw, height: rh))
            }
        }

        var diffCount = 0
        let total = w * h
        for p in 0..<total {
            let off = p * 4
            let dr = abs(Int(lBuf[off]) - Int(rBuf[off]))
            let dg = abs(Int(lBuf[off + 1]) - Int(rBuf[off + 1]))
            let db = abs(Int(lBuf[off + 2]) - Int(rBuf[off + 2]))
            let da = abs(Int(lBuf[off + 3]) - Int(rBuf[off + 3]))
            if dr > 2 || dg > 2 || db > 2 || da > 2 {
                diffCount += 1
                // Vivid magenta highlight for differing pixels
                outBuf[off] = 240
                outBuf[off + 1] = 45
                outBuf[off + 2] = 120
                outBuf[off + 3] = 255
            } else {
                // Dimmed neutral preview for matching pixels
                let lum = UInt8((Int(lBuf[off]) * 30 + Int(lBuf[off + 1]) * 59 + Int(lBuf[off + 2]) * 11) / 100)
                let dimmed = UInt8(Int(lum) / 3 + 32)
                outBuf[off] = dimmed
                outBuf[off + 1] = dimmed
                outBuf[off + 2] = dimmed
                outBuf[off + 3] = 190
            }
        }

        let providerData = Data(outBuf)
        guard let provider = CGDataProvider(data: providerData as CFData),
              let cg = CGImage(
                width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: bytesPerRow, space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
              ) else {
            return (nil, diffCount, total)
        }
        return (NSImage(cgImage: cg, size: NSSize(width: w, height: h)), diffCount, total)
    }
}

enum ImageDiffDisplayMode: Int {
    case sideBySide = 0
    case swipe = 1
    case pixelDiff = 2
}

/// Interactive canvas drawing Side-by-Side, draggable Swipe Slider, or Pixel Diff Overlay over a transparency grid.
private final class ImageDiffCanvasView: NSView {
    var session: ImageDiffSession? { didSet { needsDisplay = true } }
    var mode: ImageDiffDisplayMode = .sideBySide { didSet { needsDisplay = true } }
    var splitFraction: CGFloat = 0.5 { didSet { needsDisplay = true } }
    var overlayAlpha: CGFloat = 0.85 { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ThemeTokens.windowBackground.setFill()
        ctx.fill(dirtyRect)

        guard let s = session else { return }
        let pad: CGFloat = 20

        switch mode {
        case .sideBySide:
            let halfW = max(60, (bounds.width - pad * 3) * 0.5)
            let availH = max(60, bounds.height - pad * 2)
            let leftBox = NSRect(x: pad, y: pad, width: halfW, height: availH)
            let rightBox = NSRect(x: pad * 2 + halfW, y: pad, width: halfW, height: availH)
            drawFramedImage(s.leftImage, in: leftBox, label: "左侧 (\(s.leftPixelSize.width)×\(s.leftPixelSize.height))", ctx: ctx)
            drawFramedImage(s.rightImage, in: rightBox, label: "右侧 (\(s.rightPixelSize.width)×\(s.rightPixelSize.height))", ctx: ctx)

        case .swipe:
            let stage = bounds.insetBy(dx: pad, dy: pad)
            let target = fittedRect(for: maxSize(s.leftImage.size, s.rightImage.size), inside: stage)
            drawCheckerboard(in: target, ctx: ctx)

            // Draw right image full
            s.rightImage.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)

            // Clip left side up to splitFraction
            let splitX = target.minX + target.width * splitFraction
            ctx.saveGState()
            ctx.clip(to: NSRect(x: target.minX, y: target.minY, width: max(0, splitX - target.minX), height: target.height))
            s.leftImage.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            ctx.restoreGState()

            // Divider line + circular drag handle
            ThemeTokens.accentFocus.setStroke()
            ctx.setLineWidth(2.0)
            ctx.move(to: CGPoint(x: splitX, y: target.minY - 6))
            ctx.addLine(to: CGPoint(x: splitX, y: target.maxY + 6))
            ctx.strokePath()

            let handleRect = NSRect(x: splitX - 14, y: target.midY - 14, width: 28, height: 28)
            ThemeTokens.accentButton.setFill()
            ctx.fillEllipse(in: handleRect)
            let glyph = "⇄" as NSString
            glyph.draw(
                at: NSPoint(x: handleRect.minX + 7, y: handleRect.minY + 5),
                withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .bold), .foregroundColor: NSColor.white]
            )

            drawCornerTag("左", at: NSPoint(x: target.minX + 8, y: target.minY + 8))
            drawCornerTag("右", at: NSPoint(x: target.maxX - 30, y: target.minY + 8))

        case .pixelDiff:
            let stage = bounds.insetBy(dx: pad, dy: pad)
            let target = fittedRect(for: maxSize(s.leftImage.size, s.rightImage.size), inside: stage)
            drawCheckerboard(in: target, ctx: ctx)
            s.leftImage.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1.0 - overlayAlpha * 0.6, respectFlipped: true, hints: nil)
            if let diffImg = s.diffImage {
                diffImg.draw(in: target, from: .zero, operation: .sourceOver, fraction: overlayAlpha, respectFlipped: true, hints: nil)
            }
            ThemeTokens.separator.setStroke()
            ctx.setLineWidth(1)
            ctx.stroke(target)
            drawCornerTag("洋红 = 像素差异区域", at: NSPoint(x: target.minX + 8, y: target.minY + 8))
        }
    }

    override func mouseDown(with event: NSEvent) {
        updateSwipe(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        updateSwipe(with: event)
    }

    private func updateSwipe(with event: NSEvent) {
        guard mode == .swipe, let s = session else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let stage = bounds.insetBy(dx: 20, dy: 20)
        let target = fittedRect(for: maxSize(s.leftImage.size, s.rightImage.size), inside: stage)
        guard target.width > 1 else { return }
        splitFraction = min(1.0, max(0.0, (pt.x - target.minX) / target.width))
    }

    private func drawFramedImage(_ img: NSImage, in box: NSRect, label: String, ctx: CGContext) {
        let target = fittedRect(for: img.size, inside: box)
        drawCheckerboard(in: target, ctx: ctx)
        img.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
        ThemeTokens.separator.setStroke()
        ctx.setLineWidth(1)
        ctx.stroke(target)
        drawCornerTag(label, at: NSPoint(x: target.minX + 8, y: target.minY + 8))
    }

    private func drawCheckerboard(in rect: NSRect, ctx: CGContext) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let c1 = ThemeTokens.hex(isDark ? 0x2B2C32 : 0xEFEFF2)
        let c2 = ThemeTokens.hex(isDark ? 0x232429 : 0xE2E2E7)
        let cell: CGFloat = 10
        ctx.saveGState()
        ctx.clip(to: rect)
        c1.setFill()
        ctx.fill(rect)
        c2.setFill()
        var y = rect.minY
        var row = 0
        while y < rect.maxY {
            var x = rect.minX + (row % 2 == 0 ? 0 : cell)
            while x < rect.maxX {
                ctx.fill(NSRect(x: x, y: y, width: cell, height: cell))
                x += cell * 2
            }
            y += cell
            row += 1
        }
        ctx.restoreGState()
    }

    private func drawCornerTag(_ text: String, at origin: NSPoint) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let bgRect = NSRect(x: origin.x, y: origin.y, width: size.width + 12, height: size.height + 6)
        let path = NSBezierPath(roundedRect: bgRect, xRadius: 5, yRadius: 5)
        NSColor(white: 0.1, alpha: 0.72).setFill()
        path.fill()
        (text as NSString).draw(at: NSPoint(x: origin.x + 6, y: origin.y + 3), withAttributes: attrs)
    }

    private func maxSize(_ a: NSSize, _ b: NSSize) -> NSSize {
        NSSize(width: max(1, max(a.width, b.width)), height: max(1, max(a.height, b.height)))
    }

    private func fittedRect(for contentSize: NSSize, inside bounds: NSRect) -> NSRect {
        let w = max(1, contentSize.width)
        let h = max(1, contentSize.height)
        let scale = min(bounds.width / w, bounds.height / h)
        let rw = w * scale
        let rh = h * scale
        return NSRect(x: bounds.midX - rw * 0.5, y: bounds.midY - rh * 0.5, width: rw, height: rh)
    }
}

/// Complete native Image Diff workspace view (Side-by-Side / Swipe Slider / Pixel Diff Overlay).
final class ImageDiffView: NSView {
    private var session: ImageDiffSession?
    private let modeSegment = TechSegmentedControl(segments: [
        .init(title: "并排对比", symbol: "rectangle.split.2x1", tooltip: "并排对比图片"),
        .init(title: "卷帘滑块", symbol: "slider.horizontal.below.rectangle", tooltip: "拖拽卷帘滑块对比"),
        .init(title: "像素差值高亮", symbol: "sparkles", tooltip: "逐像素 RGBA 差值高亮")
    ], height: 28, cornerRadius: 8)
    private let opacitySlider = NSSlider(value: 0.85, minValue: 0.2, maxValue: 1.0, target: nil, action: nil)
    private let opacityLabel = NSTextField(labelWithString: "差值强度")
    private let diffBadge = NSTextField(labelWithString: "")
    private let leftPathLabel = NSTextField(labelWithString: "")
    private let rightPathLabel = NSTextField(labelWithString: "")
    private let canvas = ImageDiffCanvasView()
    private let statusLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    func bind(session: ImageDiffSession) {
        self.session = session
        canvas.session = session
        refreshInfo()
    }

    func setDisplayMode(_ mode: ImageDiffDisplayMode) {
        modeSegment.selectedSegment = mode.rawValue
        canvas.mode = mode
        let isOverlay = (mode == .pixelDiff)
        opacitySlider.isHidden = !isOverlay
        opacityLabel.isHidden = !isOverlay
    }

    func refreshAppearanceColors() {
        refreshSubtree(self)
        canvas.needsDisplay = true
    }

    private func refreshSubtree(_ view: NSView) {
        view.needsDisplay = true
        if let tech = view as? TechStyledView { tech.refreshThemeAppearance() }
        else if let t = view as? ThemedBoxView { t.updateLayer() }
        for sub in view.subviews { refreshSubtree(sub) }
    }

    private func refreshInfo() {
        guard let s = session else { return }
        let lSize = ByteCountFormatter.string(fromByteCount: Int64(s.leftFileSize), countStyle: .file)
        let rSize = ByteCountFormatter.string(fromByteCount: Int64(s.rightFileSize), countStyle: .file)
        leftPathLabel.stringValue = "\((s.leftPath as NSString).abbreviatingWithTildeInPath)  [\(s.leftPixelSize.width)×\(s.leftPixelSize.height) · \(lSize)]"
        rightPathLabel.stringValue = "\((s.rightPath as NSString).abbreviatingWithTildeInPath)  [\(s.rightPixelSize.width)×\(s.rightPixelSize.height) · \(rSize)]"

        if s.diffPixelCount == 0 {
            diffBadge.stringValue = "像素完全一致"
            diffBadge.textColor = ThemeTokens.addedBar
        } else {
            diffBadge.stringValue = String(format: "像素差异 %.2f%%（%d px）", s.diffPercent, s.diffPixelCount)
            diffBadge.textColor = ThemeTokens.modifiedBar
        }
        statusLabel.stringValue = "图片比对模式：支持并排、拖拽卷帘滑块与逐像素 RGBA 差值高亮"
    }

    private func setupUI() {
        let toolbar = ThemedBoxView(color: ThemeTokens.toolbarBackground)
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        modeSegment.selectedSegment = 0
        modeSegment.onSelectionChanged = { [weak self] idx in
            guard let mode = ImageDiffDisplayMode(rawValue: idx) else { return }
            self?.setDisplayMode(mode)
        }

        opacityLabel.font = NSFont.systemFont(ofSize: 12)
        opacityLabel.textColor = ThemeTokens.textSecondary
        opacityLabel.isHidden = true

        opacitySlider.target = self
        opacitySlider.action = #selector(changeOpacity(_:))
        opacitySlider.isHidden = true
        opacitySlider.translatesAutoresizingMaskIntoConstraints = false
        opacitySlider.widthAnchor.constraint(equalToConstant: 110).isActive = true

        diffBadge.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let tbStack = NSStackView(views: [modeSegment, opacityLabel, opacitySlider, spacer, diffBadge])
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

        let pathbar = ThemedBoxView(color: ThemeTokens.windowBackground)
        pathbar.translatesAutoresizingMaskIntoConstraints = false
        leftPathLabel.font = ThemeTokens.lineNumberFont
        leftPathLabel.lineBreakMode = .byTruncatingMiddle
        leftPathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        rightPathLabel.font = ThemeTokens.lineNumberFont
        rightPathLabel.lineBreakMode = .byTruncatingMiddle
        rightPathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let pbStack = NSStackView(views: [leftPathLabel, rightPathLabel])
        pbStack.orientation = .horizontal
        pbStack.spacing = 16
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

        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvas.setContentHuggingPriority(.defaultLow, for: .vertical)
        canvas.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        let statusBar = ThemedBoxView(color: ThemeTokens.barBackground)
        statusBar.translatesAutoresizingMaskIntoConstraints = false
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

        addSubview(toolbar)
        addSubview(pathbar)
        addSubview(canvas)
        addSubview(statusBar)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 42),

            pathbar.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            pathbar.leadingAnchor.constraint(equalTo: leadingAnchor),
            pathbar.trailingAnchor.constraint(equalTo: trailingAnchor),
            pathbar.heightAnchor.constraint(equalToConstant: 32),

            canvas.topAnchor.constraint(equalTo: pathbar.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: statusBar.topAnchor),

            statusBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 26)
        ])
    }

    private func makeSep() -> NSView {
        let s = ThemedBoxView(color: ThemeTokens.separator)
        s.translatesAutoresizingMaskIntoConstraints = false
        s.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return s
    }

    @objc private func changeOpacity(_ sender: NSSlider) {
        canvas.overlayAlpha = CGFloat(sender.doubleValue)
    }
}
