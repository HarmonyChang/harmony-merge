import Foundation

/// Encapsulates a single open tab: Text Diff, Directory Diff, Binary Hex Diff, or Image Diff.
final class ComparisonTabModel {
    enum TabKind {
        case text(RustDiffSession)
        case directory(RustDirDiffSession)
        case hex(HexDiffSession)
        case image(ImageDiffSession)
        case merge3(RustThreeWaySession)
    }

    let id: String
    let kind: TabKind
    var isPasteMode: Bool
    var leftCustomTitle: String
    var rightCustomTitle: String

    // Text-tab settings
    var ignoreConfig: IgnoreConfig
    var useMyersAlgorithm: Bool = false
    var focusedHunkIndex: Int = 0
    var isStackedLayout: Bool = false
    var showInvisibles: Bool = false
    var softWrapEnabled: Bool = false
    var tabWidth: Int

    var leftExternalChanged: Bool = false
    var rightExternalChanged: Bool = false
    var leftExternalMtimeText: String?
    var rightExternalMtimeText: String?

    var leftWatcher: DiskFileWatcher?
    var rightWatcher: DiskFileWatcher?

    init(
        id: String = UUID().uuidString,
        isPasteMode: Bool,
        leftCustomTitle: String,
        rightCustomTitle: String,
        session: RustDiffSession
    ) {
        self.id = id
        self.kind = .text(session)
        self.isPasteMode = isPasteMode
        self.leftCustomTitle = leftCustomTitle
        self.rightCustomTitle = rightCustomTitle
        var cfg = IgnoreConfig()
        cfg.ignoreLineEndings = AppSettingsStore.shared.settings.defaultIgnoreLineEndings
        self.ignoreConfig = cfg
        self.tabWidth = AppSettingsStore.shared.settings.defaultTabWidth
    }

    init(id: String = UUID().uuidString, dirSession: RustDirDiffSession) {
        self.id = id
        self.kind = .directory(dirSession)
        self.isPasteMode = false
        self.leftCustomTitle = dirSession.leftRoot
        self.rightCustomTitle = dirSession.rightRoot
        self.ignoreConfig = IgnoreConfig()
        self.tabWidth = AppSettingsStore.shared.settings.defaultTabWidth
    }

    init(id: String = UUID().uuidString, hexSession: HexDiffSession) {
        self.id = id
        self.kind = .hex(hexSession)
        self.isPasteMode = false
        self.leftCustomTitle = hexSession.leftPath
        self.rightCustomTitle = hexSession.rightPath
        self.ignoreConfig = IgnoreConfig()
        self.tabWidth = AppSettingsStore.shared.settings.defaultTabWidth
    }

    init(id: String = UUID().uuidString, imageSession: ImageDiffSession) {
        self.id = id
        self.kind = .image(imageSession)
        self.isPasteMode = false
        self.leftCustomTitle = imageSession.leftPath
        self.rightCustomTitle = imageSession.rightPath
        self.ignoreConfig = IgnoreConfig()
        self.tabWidth = AppSettingsStore.shared.settings.defaultTabWidth
    }

    init(id: String = UUID().uuidString, merge3Session: RustThreeWaySession) {
        self.id = id
        self.kind = .merge3(merge3Session)
        self.isPasteMode = false
        self.leftCustomTitle = merge3Session.leftLabel
        self.rightCustomTitle = merge3Session.rightLabel
        self.ignoreConfig = IgnoreConfig()
        self.tabWidth = AppSettingsStore.shared.settings.defaultTabWidth
    }

    var textSession: RustDiffSession? {
        if case .text(let s) = kind { return s }
        return nil
    }

    var dirSession: RustDirDiffSession? {
        if case .directory(let d) = kind { return d }
        return nil
    }

    var hexSession: HexDiffSession? {
        if case .hex(let h) = kind { return h }
        return nil
    }

    var imageSession: ImageDiffSession? {
        if case .image(let img) = kind { return img }
        return nil
    }

    var merge3Session: RustThreeWaySession? {
        if case .merge3(let m) = kind { return m }
        return nil
    }

    var isDirectoryTab: Bool { dirSession != nil }
    var isTextTab: Bool { textSession != nil }

    var tabTitle: String {
        switch kind {
        case .directory(let d):
            let ln = URL(fileURLWithPath: d.leftRoot).lastPathComponent
            let rn = URL(fileURLWithPath: d.rightRoot).lastPathComponent
            return "\(ln) ↔ \(rn)"
        case .hex(let h):
            let ln = URL(fileURLWithPath: h.leftPath).lastPathComponent
            let rn = URL(fileURLWithPath: h.rightPath).lastPathComponent
            return (ln == rn) ? "[HEX] \(ln)" : "[HEX] \(ln) ↔ \(rn)"
        case .image(let img):
            let ln = URL(fileURLWithPath: img.leftPath).lastPathComponent
            let rn = URL(fileURLWithPath: img.rightPath).lastPathComponent
            return (ln == rn) ? "[图] \(ln)" : "[图] \(ln) ↔ \(rn)"
        case .merge3(let m):
            if let out = m.outputPath {
                return "[三路] \(URL(fileURLWithPath: out).lastPathComponent)"
            }
            return "[三路] 合并工作区"
        case .text(let s):
            let lm = s.sideMeta(isRight: false)
            let rm = s.sideMeta(isRight: true)
            if let lp = lm.path, let rp = rm.path {
                let ln = URL(fileURLWithPath: lp).lastPathComponent
                let rn = URL(fileURLWithPath: rp).lastPathComponent
                return (ln == rn) ? ln : "\(ln) ↔ \(rn)"
            }
            if leftCustomTitle == rightCustomTitle {
                return leftCustomTitle
            }
            return "\(leftCustomTitle) ↔ \(rightCustomTitle)"
        }
    }

    var hasAnyUnsavedChanges: Bool {
        switch kind {
        case .text(let s):
            return s.sideMeta(isRight: false).isDirty || s.sideMeta(isRight: true).isDirty
        case .merge3(let m):
            return m.summary.isDirty
        default:
            return false
        }
    }

    func displayPath(isRight: Bool) -> String {
        switch kind {
        case .directory(let d):
            return ((isRight ? d.rightRoot : d.leftRoot) as NSString).abbreviatingWithTildeInPath
        case .hex(let h):
            return ((isRight ? h.rightPath : h.leftPath) as NSString).abbreviatingWithTildeInPath
        case .image(let img):
            return ((isRight ? img.rightPath : img.leftPath) as NSString).abbreviatingWithTildeInPath
        case .merge3(let m):
            return isRight ? m.rightLabel : m.leftLabel
        case .text(let s):
            let meta = s.sideMeta(isRight: isRight)
            if let p = meta.path {
                return (p as NSString).abbreviatingWithTildeInPath
            }
            return isRight ? rightCustomTitle : leftCustomTitle
        }
    }

    func toPersistedPasteSession() -> PersistedPasteSession? {
        guard isPasteMode, let s = textSession else { return nil }
        let lm = s.sideMeta(isRight: false)
        return PersistedPasteSession(
            id: id,
            leftTitle: leftCustomTitle,
            rightTitle: rightCustomTitle,
            leftText: s.fullText(isRight: false),
            rightText: s.fullText(isRight: true),
            languageID: lm.languageID
        )
    }
}
