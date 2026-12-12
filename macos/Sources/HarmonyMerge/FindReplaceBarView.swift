import AppKit

/// Modern tech-styled Find & Replace bar (`⌘F` / `⌘⌥F`) supporting literal & regex search
/// across left, right, or both panes, with guaranteed first-press `ESC` dismissal.
final class FindReplaceBarView: NSView, NSTextFieldDelegate, TechStyledView {
    let searchField = NSTextField()
    let replaceField = NSTextField()
    private let searchBox = ThemedBoxView(
        color: ThemeTokens.surfaceSunken,
        cornerRadius: 7,
        borderColor: ThemeTokens.controlBorder,
        borderWidth: 1
    )
    private let replaceBox = ThemedBoxView(
        color: ThemeTokens.surfaceSunken,
        cornerRadius: 7,
        borderColor: ThemeTokens.controlBorder,
        borderWidth: 1
    )
    private let matchCountLabel = NSTextField(labelWithString: "")
    private let caseBtn = TechButton(title: "Aa", variant: .ghostToggle, height: 24)
    private let regexBtn = TechButton(title: ".*", variant: .ghostToggle, height: 24)
    private let scopePopup = TechDropdownChip(items: ["双侧", "仅左侧", "仅右侧"], selectedIndex: 0, variant: .surface, height: 24)
    private let toggleRepBtn = TechButton(title: "替换", symbol: "arrow.2.squarepath", symbolSize: 10.5, variant: .ghostToggle, height: 24)
    private let replaceRow = NSStackView()
    private let bottomSep = ThemedBoxView(color: ThemeTokens.separator)

    var showReplaceRow: Bool = false {
        didSet {
            replaceRow.isHidden = !showReplaceRow
            toggleRepBtn.state = showReplaceRow ? .on : .off
            invalidateIntrinsicContentSize()
        }
    }

    var onQueryChanged: ((String, Bool, Bool, Bool, Bool) -> Void)?
    var onNavigateMatch: ((Int) -> Void)? // -1 prev, +1 next
    var onReplaceCurrent: ((String) -> Void)?
    var onReplaceAll: ((String, String, Bool, Bool, Bool, Bool) -> Void)?
    var onClose: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        refreshThemeAppearance()
    }

    func refreshThemeAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = ThemeTokens.toolbarBackground.cgColor
            self.searchBox.updateLayer()
            self.replaceBox.updateLayer()
            self.bottomSep.updateLayer()
            self.searchField.textColor = ThemeTokens.textPrimary
            self.replaceField.textColor = ThemeTokens.textPrimary
        }
    }

    private func setupUI() {
        let outer = NSStackView()
        outer.orientation = .vertical
        outer.alignment = .leading
        outer.spacing = 6
        outer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(outer)

        bottomSep.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bottomSep)

        NSLayoutConstraint.activate([
            outer.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            outer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            outer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            outer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            bottomSep.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomSep.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomSep.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomSep.heightAnchor.constraint(equalToConstant: 1)
        ])

        // Sleek sunken search input capsule
        let searchIconCfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        let searchIconImg = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?.withSymbolConfiguration(searchIconCfg)
        searchIconImg?.isTemplate = true
        let searchIcon = NSImageView(image: searchIconImg ?? NSImage())
        searchIcon.contentTintColor = ThemeTokens.textSecondary
        searchIcon.translatesAutoresizingMaskIntoConstraints = false

        searchField.placeholderString = "查找文本（支持正则，⎋ 关闭）"
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = NSFont.systemFont(ofSize: 12)
        searchField.textColor = ThemeTokens.textPrimary
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        searchBox.translatesAutoresizingMaskIntoConstraints = false
        searchBox.addSubview(searchIcon)
        searchBox.addSubview(searchField)
        NSLayoutConstraint.activate([
            searchBox.widthAnchor.constraint(equalToConstant: 248),
            searchBox.heightAnchor.constraint(equalToConstant: 26),
            searchIcon.leadingAnchor.constraint(equalTo: searchBox.leadingAnchor, constant: 8),
            searchIcon.centerYAnchor.constraint(equalTo: searchBox.centerYAnchor),
            searchField.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 6),
            searchField.trailingAnchor.constraint(equalTo: searchBox.trailingAnchor, constant: -8),
            searchField.centerYAnchor.constraint(equalTo: searchBox.centerYAnchor)
        ])

        caseBtn.labelFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold)
        caseBtn.horizontalPadding = 7
        caseBtn.cornerRadiusValue = 6
        caseBtn.toolTip = "区分大小写"
        caseBtn.target = self
        caseBtn.action = #selector(triggerSearch)

        regexBtn.labelFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold)
        regexBtn.horizontalPadding = 7
        regexBtn.cornerRadiusValue = 6
        regexBtn.toolTip = "使用正则表达式"
        regexBtn.target = self
        regexBtn.action = #selector(triggerSearch)

        let toggleTrack = TechGroupTrack(views: [caseBtn, regexBtn], spacing: 2, height: 26)

        scopePopup.onSelectIndex = { [weak self] _ in
            self?.triggerSearch()
        }

        let prevBtn = TechButton(symbol: "chevron.up", symbolSize: 11, variant: .ghost, height: 22, target: self, action: #selector(prevMatch))
        prevBtn.iconOnlyWidth = 24
        prevBtn.toolTip = "上一处匹配 (⇧↩)"
        let nextBtn = TechButton(symbol: "chevron.down", symbolSize: 11, variant: .ghost, height: 22, target: self, action: #selector(nextMatch))
        nextBtn.iconOnlyWidth = 24
        nextBtn.toolTip = "下一处匹配 (↩)"
        let navTrack = TechGroupTrack(views: [prevBtn, nextBtn], spacing: 1, height: 26)

        toggleRepBtn.horizontalPadding = 8
        toggleRepBtn.cornerRadiusValue = 6
        toggleRepBtn.target = self
        toggleRepBtn.action = #selector(toggleReplace)

        let closeBtn = TechButton(symbol: "xmark", symbolSize: 10.5, symbolWeight: .semibold, variant: .ghost, height: 24, target: self, action: #selector(closeBar))
        closeBtn.iconOnlyWidth = 24
        closeBtn.cornerRadiusValue = 6
        closeBtn.toolTip = "关闭查找栏 (⎋)"

        matchCountLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        matchCountLabel.textColor = ThemeTokens.textSecondary

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let findRow = NSStackView(views: [searchBox, toggleTrack, scopePopup, navTrack, matchCountLabel, spacer, toggleRepBtn, closeBtn])
        findRow.orientation = .horizontal
        findRow.alignment = .centerY
        findRow.spacing = 6
        outer.addArrangedSubview(findRow)
        findRow.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true

        // Replace row
        replaceField.placeholderString = "替换为…"
        replaceField.isBordered = false
        replaceField.drawsBackground = false
        replaceField.focusRingType = .none
        replaceField.font = NSFont.systemFont(ofSize: 12)
        replaceField.textColor = ThemeTokens.textPrimary
        replaceField.delegate = self
        replaceField.translatesAutoresizingMaskIntoConstraints = false

        replaceBox.translatesAutoresizingMaskIntoConstraints = false
        replaceBox.addSubview(replaceField)
        NSLayoutConstraint.activate([
            replaceBox.widthAnchor.constraint(equalToConstant: 248),
            replaceBox.heightAnchor.constraint(equalToConstant: 26),
            replaceField.leadingAnchor.constraint(equalTo: replaceBox.leadingAnchor, constant: 9),
            replaceField.trailingAnchor.constraint(equalTo: replaceBox.trailingAnchor, constant: -8),
            replaceField.centerYAnchor.constraint(equalTo: replaceBox.centerYAnchor)
        ])

        let repOne = TechButton(title: "替换当前", variant: .surface, height: 24, target: self, action: #selector(replaceOne))
        let repAll = TechButton(title: "全部替换", variant: .accentSubtle, height: 24, target: self, action: #selector(replaceAllMatches))

        replaceRow.orientation = .horizontal
        replaceRow.alignment = .centerY
        replaceRow.spacing = 6
        replaceRow.addArrangedSubview(replaceBox)
        replaceRow.addArrangedSubview(repOne)
        replaceRow.addArrangedSubview(repAll)
        replaceRow.isHidden = true
        outer.addArrangedSubview(replaceRow)
    }

    func focusSearch(withReplace: Bool) {
        showReplaceRow = withReplace
        window?.makeFirstResponder(searchField)
        searchField.selectText(nil)
    }

    func updateMatchStatus(current: Int, total: Int, error: String? = nil) {
        if let err = error {
            matchCountLabel.stringValue = "正则错误：\(err)"
            matchCountLabel.textColor = ThemeTokens.deletedBar
        } else if searchField.stringValue.isEmpty {
            matchCountLabel.stringValue = ""
        } else if total == 0 {
            matchCountLabel.stringValue = "无匹配"
            matchCountLabel.textColor = ThemeTokens.textSecondary
        } else {
            matchCountLabel.stringValue = "\(current + 1) / \(total)"
            matchCountLabel.textColor = ThemeTokens.textPrimary
        }
    }

    override func cancelOperation(_ sender: Any?) {
        closeBar()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // ESC
            closeBar()
            return
        }
        super.keyDown(with: event)
    }

    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as? NSTextField) === searchField {
            triggerSearch()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            closeBar()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if control === replaceField {
                replaceOne()
            } else {
                nextMatch()
            }
            return true
        }
        return false
    }

    private func currentScope() -> (left: Bool, right: Bool) {
        switch scopePopup.selectedIndex {
        case 1: return (true, false)
        case 2: return (false, true)
        default: return (true, true)
        }
    }

    @objc func triggerSearch() {
        let scope = currentScope()
        onQueryChanged?(
            searchField.stringValue,
            caseBtn.state == .on,
            regexBtn.state == .on,
            scope.left,
            scope.right
        )
    }

    @objc private func prevMatch() { onNavigateMatch?(-1) }
    @objc private func nextMatch() { onNavigateMatch?(+1) }
    @objc private func toggleReplace() { showReplaceRow.toggle() }
    @objc private func replaceOne() { onReplaceCurrent?(replaceField.stringValue) }
    @objc private func replaceAllMatches() {
        let scope = currentScope()
        onReplaceAll?(
            searchField.stringValue,
            replaceField.stringValue,
            caseBtn.state == .on,
            regexBtn.state == .on,
            scope.left,
            scope.right
        )
    }
    @objc private func closeBar() { onClose?() }
}
