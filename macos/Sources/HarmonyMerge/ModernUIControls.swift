import AppKit
import QuartzCore

/// Protocol adopted by all custom tech-styled AppKit controls so Light/Dark & 4-theme
/// switches re-resolve every border, glass fill, and SF Symbol tint synchronously.
protocol TechStyledView: AnyObject {
    func refreshThemeAppearance()
}

// MARK: - Modern Tech Button (Ghost / Toggle / Surface / AccentSubtle / PrimaryGlow)

final class TechButton: NSButton, TechStyledView {
    enum Variant {
        case ghost          // Transparent at rest, frosted glass lift on hover
        case ghostToggle    // Ghost when OFF; luminous accent tint + rim when ON
        case surface        // Elevated sleek glass pill with hairline border
        case accentSubtle   // Soft translucent theme-accent fill + luminous rim
        case primaryGlow    // Vibrant solid theme-accent CTA with white typography
    }

    var variant: Variant {
        didSet { refreshThemeAppearance() }
    }
    var customAccentColor: NSColor? {
        didSet { refreshThemeAppearance() }
    }
    var horizontalPadding: CGFloat = 9
    var fixedHeight: CGFloat = 26
    var iconOnlyWidth: CGFloat? = nil
    var cornerRadiusValue: CGFloat = 7
    var labelFont: NSFont = NSFont.systemFont(ofSize: 11.5, weight: .medium) {
        didSet { applyStyledTitle() }
    }
    var plainTitle: String = "" {
        didSet { applyStyledTitle() }
    }

    private var isHovering = false
    private var isPressing = false
    private var hoverTrackingArea: NSTrackingArea?

    override var state: NSControl.StateValue {
        didSet { refreshThemeAppearance() }
    }

    override var isEnabled: Bool {
        didSet { refreshThemeAppearance() }
    }

    init(
        title: String = "",
        symbol: String? = nil,
        symbolSize: CGFloat = 12,
        symbolWeight: NSFont.Weight = .medium,
        variant: Variant = .ghost,
        height: CGFloat = 26,
        target: AnyObject? = nil,
        action: Selector? = nil
    ) {
        self.variant = variant
        self.fixedHeight = height
        self.plainTitle = title
        super.init(frame: .zero)
        self.target = target
        self.action = action
        self.isBordered = false
        self.bezelStyle = .regularSquare
        self.alignment = .center
        self.imageHugsTitle = true
        self.focusRingType = .none
        self.wantsLayer = true
        self.translatesAutoresizingMaskIntoConstraints = false

        if let sym = symbol {
            setSymbol(sym, pointSize: symbolSize, weight: symbolWeight)
        }
        if title.isEmpty {
            self.imagePosition = .imageOnly
            self.iconOnlyWidth = max(26, height + 2)
        } else {
            self.imagePosition = (symbol != nil) ? .imageLeading : .noImage
        }
        if variant == .ghostToggle {
            self.setButtonType(.pushOnPushOff)
        }

        applyStyledTitle()
        refreshThemeAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    func setSymbol(_ name: String, pointSize: CGFloat = 12, weight: NSFont.Weight = .medium) {
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        let img = NSImage(systemSymbolName: name, accessibilityDescription: plainTitle)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        self.image = img
        self.imagePosition = plainTitle.isEmpty ? .imageOnly : .imageLeading
    }

    func updateLabel(_ text: String, symbol: String? = nil, symbolSize: CGFloat = 12) {
        self.plainTitle = text
        if let sym = symbol {
            setSymbol(sym, pointSize: symbolSize)
        }
        invalidateIntrinsicContentSize()
        refreshThemeAppearance()
    }

    override var intrinsicContentSize: NSSize {
        if let w = iconOnlyWidth, plainTitle.isEmpty {
            return NSSize(width: w, height: fixedHeight)
        }
        let base = super.intrinsicContentSize
        return NSSize(width: ceil(base.width) + horizontalPadding * 2, height: fixedHeight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        refreshThemeAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        isPressing = false
        refreshThemeAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressing = true
        refreshThemeAppearance()
        super.mouseDown(with: event)
        isPressing = false
        refreshThemeAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshThemeAppearance()
    }

    func refreshThemeAppearance() {
        guard let layer else { return }
        let accent = customAccentColor ?? ThemeTokens.accentFocus

        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.cornerRadius = self.cornerRadiusValue
            layer.masksToBounds = true

            var bg: NSColor = .clear
            var border: NSColor = .clear
            var borderW: CGFloat = 0
            var fg: NSColor = ThemeTokens.textPrimary

            switch self.variant {
            case .ghost:
                fg = self.isHovering ? ThemeTokens.textPrimary : ThemeTokens.textSecondary
                if let custom = self.customAccentColor {
                    fg = custom
                }
                if self.isPressing {
                    bg = ThemeTokens.surfacePressed
                    border = ThemeTokens.controlBorder
                    borderW = 1
                } else if self.isHovering {
                    bg = ThemeTokens.surfaceHover
                    border = ThemeTokens.controlBorder
                    borderW = 1
                }

            case .ghostToggle:
                let active = (self.state == .on)
                if active {
                    bg = accent.withAlphaComponent(self.isHovering ? 0.20 : 0.14)
                    border = accent.withAlphaComponent(0.45)
                    borderW = 1
                    fg = accent
                } else {
                    fg = self.isHovering ? ThemeTokens.textPrimary : ThemeTokens.textSecondary
                    if self.isPressing {
                        bg = ThemeTokens.surfacePressed
                        border = ThemeTokens.controlBorder
                        borderW = 1
                    } else if self.isHovering {
                        bg = ThemeTokens.surfaceHover
                        border = ThemeTokens.controlBorder
                        borderW = 1
                    }
                }

            case .surface:
                bg = self.isPressing ? ThemeTokens.surfacePressed : (self.isHovering ? ThemeTokens.surfaceHover : ThemeTokens.surfaceElevated)
                border = self.isHovering ? ThemeTokens.controlBorderHover : ThemeTokens.controlBorder
                borderW = 1
                fg = self.customAccentColor ?? ThemeTokens.textPrimary

            case .accentSubtle:
                bg = accent.withAlphaComponent(self.isPressing ? 0.24 : (self.isHovering ? 0.20 : 0.14))
                border = accent.withAlphaComponent(self.isHovering ? 0.58 : 0.36)
                borderW = 1
                fg = accent

            case .primaryGlow:
                let baseAccent = self.customAccentColor ?? ThemeTokens.accentButton
                bg = self.isPressing
                    ? baseAccent.withAlphaComponent(0.84)
                    : (self.isHovering ? (baseAccent.blended(withFraction: 0.12, of: .white) ?? baseAccent) : baseAccent)
                border = NSColor(white: 1.0, alpha: 0.22)
                borderW = 1
                fg = .white
            }

            if !self.isEnabled {
                fg = fg.withAlphaComponent(0.38)
                bg = bg.withAlphaComponent(0.45)
            }

            layer.backgroundColor = bg.cgColor
            layer.borderColor = border.cgColor
            layer.borderWidth = borderW
            self.contentTintColor = fg
            self.applyStyledTitle(foregroundColor: fg)
        }
    }

    private func applyStyledTitle(foregroundColor: NSColor? = nil) {
        if plainTitle.isEmpty {
            super.title = ""
            super.attributedTitle = NSAttributedString(string: "")
            return
        }
        let color = foregroundColor ?? contentTintColor ?? ThemeTokens.textPrimary
        let leadSpace = (image != nil) ? " " : ""
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingTail
        super.attributedTitle = NSAttributedString(
            string: leadSpace + plainTitle,
            attributes: [
                .font: labelFont,
                .foregroundColor: color,
                .paragraphStyle: para
            ]
        )
    }
}

// MARK: - Modern Recessed Segmented Control (Linear / Raycast style)

final class TechSegmentedControl: NSView, TechStyledView {
    struct SegmentSpec {
        let title: String
        let symbol: String?
        let tooltip: String
    }

    private let stack = NSStackView()
    private var buttons: [TechButton] = []
    private let segmentHeight: CGFloat
    private let cornerRadiusValue: CGFloat

    var selectedSegment: Int = 0 {
        didSet {
            let clamped = max(0, min(max(0, buttons.count - 1), selectedSegment))
            if clamped != selectedSegment {
                selectedSegment = clamped
            }
            refreshThemeAppearance()
        }
    }

    var onSelectionChanged: ((Int) -> Void)?

    init(segments: [SegmentSpec], height: CGFloat = 26, cornerRadius: CGFloat = 8) {
        self.segmentHeight = height
        self.cornerRadiusValue = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        stack.orientation = .horizontal
        stack.spacing = 2
        stack.alignment = .centerY
        stack.setHuggingPriority(.required, for: .horizontal)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2)
        ])

        let innerH = max(18, height - 4)
        for (idx, seg) in segments.enumerated() {
            let btn = TechButton(
                title: seg.title,
                symbol: seg.symbol,
                symbolSize: seg.title.isEmpty ? 11.5 : 11,
                symbolWeight: .medium,
                variant: .ghost,
                height: innerH,
                target: self,
                action: #selector(handleSegmentClick(_:))
            )
            btn.tag = idx
            btn.toolTip = seg.tooltip
            btn.cornerRadiusValue = max(5, cornerRadius - 2)
            btn.horizontalPadding = seg.title.isEmpty ? 0 : 8
            if seg.title.isEmpty {
                btn.iconOnlyWidth = innerH + 4
            }
            btn.labelFont = NSFont.systemFont(ofSize: 11, weight: .medium)
            buttons.append(btn)
            stack.addArrangedSubview(btn)
        }
        refreshThemeAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    func updateSegmentTitle(_ title: String, at index: Int) {
        guard index >= 0 && index < buttons.count else { return }
        buttons[index].updateLabel(title)
    }

    @objc private func handleSegmentClick(_ sender: NSButton) {
        selectedSegment = sender.tag
        onSelectionChanged?(selectedSegment)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshThemeAppearance()
    }

    func refreshThemeAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = ThemeTokens.surfaceSunken.cgColor
            self.layer?.borderColor = ThemeTokens.controlBorder.cgColor
            self.layer?.borderWidth = 1
            self.layer?.cornerRadius = self.cornerRadiusValue
            self.layer?.masksToBounds = true

            for (idx, btn) in self.buttons.enumerated() {
                if idx == self.selectedSegment {
                    btn.variant = .surface
                    btn.customAccentColor = ThemeTokens.accentFocus
                } else {
                    btn.variant = .ghost
                    btn.customAccentColor = nil
                }
                btn.refreshThemeAppearance()
            }
        }
    }
}

// MARK: - Modern Flat Dropdown Chip (replaces dated 3D NSPopUpButton in bars)

final class TechDropdownChip: NSView, TechStyledView {
    private let button: TechButton
    private var items: [String] = []
    private(set) var selectedIndex: Int = 0
    private let prefix: String
    private let leadingSymbol: String?

    var onSelectIndex: ((Int) -> Void)?

    init(
        items: [String],
        selectedIndex: Int = 0,
        prefix: String = "",
        symbol: String? = nil,
        variant: TechButton.Variant = .ghost,
        height: CGFloat = 22
    ) {
        self.items = items
        self.selectedIndex = max(0, min(max(0, items.count - 1), selectedIndex))
        self.prefix = prefix
        self.leadingSymbol = symbol
        self.button = TechButton(
            title: "",
            symbol: symbol,
            symbolSize: 11,
            symbolWeight: .medium,
            variant: variant,
            height: height
        )
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        button.horizontalPadding = 7
        button.labelFont = NSFont.systemFont(ofSize: 11, weight: .medium)
        button.target = self
        button.action = #selector(openMenu(_:))
        addSubview(button)
        NSLayoutConstraint.activate([
            button.topAnchor.constraint(equalTo: topAnchor),
            button.bottomAnchor.constraint(equalTo: bottomAnchor),
            button.leadingAnchor.constraint(equalTo: leadingAnchor),
            button.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        syncTitle()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    func selectItem(at index: Int) {
        guard index >= 0 && index < items.count else { return }
        selectedIndex = index
        syncTitle()
    }

    func setItems(_ newItems: [String], selectedIndex: Int = 0) {
        self.items = newItems
        self.selectedIndex = max(0, min(max(0, newItems.count - 1), selectedIndex))
        syncTitle()
    }

    private func syncTitle() {
        let current = (selectedIndex >= 0 && selectedIndex < items.count) ? items[selectedIndex] : ""
        button.updateLabel("\(prefix)\(current) ▾", symbol: leadingSymbol, symbolSize: 11)
    }

    @objc private func openMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for (idx, title) in items.enumerated() {
            let item = NSMenuItem(title: title, action: #selector(handlePick(_:)), keyEquivalent: "")
            item.tag = idx
            item.state = (idx == selectedIndex) ? .on : .off
            item.target = self
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 4), in: self)
    }

    @objc private func handlePick(_ sender: NSMenuItem) {
        selectedIndex = sender.tag
        syncTitle()
        onSelectIndex?(selectedIndex)
    }

    func refreshThemeAppearance() {
        button.refreshThemeAppearance()
    }
}

// MARK: - Recessed Micro-Track Container for Coupled Toolbar Controls

final class TechGroupTrack: NSView, TechStyledView {
    private let stack = NSStackView()

    init(views: [NSView], spacing: CGFloat = 2, height: CGFloat = 28) {
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        for v in views {
            stack.addArrangedSubview(v)
        }
        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3)
        ])
        refreshThemeAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshThemeAppearance()
    }

    func refreshThemeAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = ThemeTokens.surfaceSunken.cgColor
            self.layer?.borderColor = ThemeTokens.controlBorder.cgColor
            self.layer?.borderWidth = 1
            self.layer?.cornerRadius = 8
            self.layer?.masksToBounds = true
        }
    }
}

// MARK: - Luminous Semantic Status Badge Pill

final class TechBadgePill: NSView, TechStyledView {
    private let dot = NSView()
    let label = NSTextField(labelWithString: "")
    var tintColor: NSColor {
        didSet { refreshThemeAppearance() }
    }
    var showDot: Bool {
        didSet { dot.isHidden = !showDot }
    }

    init(text: String = "", tintColor: NSColor = ThemeTokens.accentFocus, showDot: Bool = true, height: CGFloat = 24) {
        self.tintColor = tintColor
        self.showDot = showDot
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        dot.wantsLayer = true
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.isHidden = !showDot

        label.stringValue = text
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false

        let row = NSStackView(views: [dot, label])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            row.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        refreshThemeAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshThemeAppearance()
    }

    func refreshThemeAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = self.tintColor.withAlphaComponent(0.13).cgColor
            self.layer?.borderColor = self.tintColor.withAlphaComponent(0.32).cgColor
            self.layer?.borderWidth = 1
            self.layer?.cornerRadius = 7
            self.layer?.masksToBounds = true
            self.dot.layer?.backgroundColor = self.tintColor.cgColor
            self.dot.layer?.cornerRadius = 3
            self.label.textColor = self.tintColor
        }
    }
}

// MARK: - Unified Main Window (Pixel-Aligned Traffic Lights + Native Double-Click Zoom)

final class TechTitlebarView: ThemedBoxView {
    override var mouseDownCanMoveWindow: Bool { true }
}

final class HarmonyMainWindow: NSWindow {
    var customTitlebarHeight: CGFloat = 38
    var onEscapePressed: (() -> Bool)?
    var onContentMouseDown: ((NSPoint) -> Void)?

    override func layoutIfNeeded() {
        super.layoutIfNeeded()
        alignTrafficLights()
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(frameRect, display: flag)
        alignTrafficLights()
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        super.makeKeyAndOrderFront(sender)
        alignTrafficLights()
        DispatchQueue.main.async { [weak self] in
            self?.alignTrafficLights()
        }
    }

    func alignTrafficLights() {
        guard !styleMask.contains(.fullScreen),
              let closeBtn = standardWindowButton(.closeButton),
              let miniBtn = standardWindowButton(.miniaturizeButton),
              let zoomBtn = standardWindowButton(.zoomButton),
              let titlebarView = closeBtn.superview else {
            return
        }

        // Expand titlebar container cleanly to match our custom header height so traffic light hover tracking never clips
        if let container = titlebarView.superview, let themeFrame = container.superview {
            let targetH = customTitlebarHeight
            if abs(container.frame.height - targetH) > 0.5 || abs(container.frame.maxY - themeFrame.bounds.height) > 0.5 {
                container.frame = NSRect(
                    x: 0,
                    y: themeFrame.bounds.height - targetH,
                    width: themeFrame.bounds.width,
                    height: targetH
                )
            }
            if abs(titlebarView.frame.height - targetH) > 0.5 || abs(titlebarView.frame.width - container.bounds.width) > 0.5 {
                titlebarView.frame = container.bounds
            }
        }

        let targetMidYInWindow = frame.height - customTitlebarHeight * 0.5
        let localPt = titlebarView.convert(NSPoint(x: 0, y: targetMidYInWindow), from: nil)
        let buttons = [closeBtn, miniBtn, zoomBtn]
        let startX: CGFloat = 14
        let pitch: CGFloat = 20

        for (idx, btn) in buttons.enumerated() {
            var f = btn.frame
            f.origin.x = startX + CGFloat(idx) * pitch
            f.origin.y = (localPt.y - f.height * 0.5).rounded()
            if abs(btn.frame.origin.x - f.origin.x) > 0.5 || abs(btn.frame.origin.y - f.origin.y) > 0.5 {
                btn.setFrameOrigin(f.origin)
            }
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && event.keyCode == 53 {
            if onEscapePressed?() == true {
                return
            }
        }
        if event.type == .leftMouseDown {
            onContentMouseDown?(event.locationInWindow)
            if event.clickCount == 2,
               event.locationInWindow.y >= frame.height - customTitlebarHeight,
               let content = contentView {
                let hit = content.hitTest(event.locationInWindow)
                if isDraggableTitlebarBackground(hit) {
                    performNativeTitlebarDoubleClick()
                    return
                }
            }
        }
        super.sendEvent(event)
    }

    private func isDraggableTitlebarBackground(_ view: NSView?) -> Bool {
        var cursor = view
        while let v = cursor {
            if v is NSControl || v is TechSegmentedControl || v is TechDropdownChip || v is TechBadgePill {
                return false
            }
            if v is TechTitlebarView {
                return true
            }
            cursor = v.superview
        }
        return false
    }

    private func performNativeTitlebarDoubleClick() {
        let pref = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
        if pref == "Minimize" {
            performMiniaturize(nil)
        } else {
            performZoom(nil)
        }
    }
}
