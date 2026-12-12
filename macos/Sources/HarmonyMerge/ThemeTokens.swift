import AppKit

/// Four built-in HarmonyMerge color themes (2 everyday developer themes + 2 distinctive palettes),
/// each carefully tuned for both Light and Dark macOS appearances.
enum ColorThemePreset: String, CaseIterable, Codable {
    case auroraIce
    case classicSoft
    case nebulaViolet
    case emberMoss

    var displayName: String {
        switch self {
        case .auroraIce: return "极光冰蓝"
        case .classicSoft: return "经典柔和"
        case .nebulaViolet: return "星云紫韵"
        case .emberMoss: return "暖阳森木"
        }
    }

    var shortTag: String {
        switch self {
        case .auroraIce: return "常用 · 默认"
        case .classicSoft: return "常用 · 传统语义"
        case .nebulaViolet: return "个性 · 科技紫蓝"
        case .emberMoss: return "个性 · 低蓝光护眼"
        }
    }

    var descriptionText: String {
        switch self {
        case .auroraIce: return "清透冰蓝修改 + 翡翠青新增 + 黑曜深底（推荐）"
        case .classicSoft: return "柔润低饱和绿 / 红 / 柔金，贴近经典比对习惯"
        case .nebulaViolet: return "星云淡紫修改 + 冰海青新增，Harmony Term 同源紫蓝"
        case .emberMoss: return "低蓝光暖纸 / 暖炭黑底 + 鼠尾草绿与柔陶琥珀"
        }
    }

    /// Preview swatch hexes `[accent, modifiedBar, addedBar, deletedBar]` for Settings cards.
    var swatchHexes: [UInt32] {
        switch self {
        case .auroraIce: return [0x2563EB, 0x38BDF8, 0x16A34A, 0xE11D48]
        case .classicSoft: return [0x4F5BD5, 0xD97706, 0x16A34A, 0xDC2626]
        case .nebulaViolet: return [0x7C3AED, 0xA78BFA, 0x0891B2, 0xDB2777]
        case .emberMoss: return [0xD97706, 0xEA580C, 0x2F855A, 0xC53030]
        }
    }
}

private struct ThemePaletteValues {
    let windowBg: UInt32
    let barBg: UInt32
    let toolbarBg: UInt32
    let separator: UInt32
    let gutterSep: UInt32
    let ribbonBg: UInt32

    let textPrimary: UInt32
    let textSecondary: UInt32
    let lineNumber: UInt32

    let accentButton: UInt32
    let accentFocus: UInt32

    let addedRow: UInt32
    let addedFocusedRow: UInt32
    let addedInline: UInt32
    let addedBar: UInt32

    let deletedRow: UInt32
    let deletedFocusedRow: UInt32
    let deletedInline: UInt32
    let deletedBar: UInt32

    let modifiedRow: UInt32
    let modifiedFocusedRow: UInt32
    let modifiedInline: UInt32
    let modifiedBar: UInt32

    let conflictRow: UInt32
    let conflictFocusedRow: UInt32
    let conflictInline: UInt32
    let conflictBar: UInt32

    let syntaxKeyword: UInt32
    let syntaxString: UInt32
    let syntaxComment: UInt32

    let fillerBase: UInt32
    let fillerStripe: UInt32
}

/// Dynamic semantic color tokens powering all HarmonyMerge views across Light/Dark,
/// 4 built-in color themes, and independent Colorblind Accessibility Mode.
enum ThemeTokens {
    static var activeTheme: ColorThemePreset = .auroraIce
    static var isColorblindMode: Bool = false
    static var codeFontSize: CGFloat = 12.5

    static func hex(_ value: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    private static func palette(for preset: ColorThemePreset, dark: Bool) -> ThemePaletteValues {
        switch (preset, dark) {
        // 1. 极光冰蓝 (Aurora Ice — Modern cool tech, Kaleidoscope / Harmony Term sibling)
        case (.auroraIce, false):
            return ThemePaletteValues(
                windowBg: 0xFFFFFF, barBg: 0xEFF2F7, toolbarBg: 0xF7F9FC,
                separator: 0xE2E7F0, gutterSep: 0xEEF1F6, ribbonBg: 0xFAFBFD,
                textPrimary: 0x1A202C, textSecondary: 0x5B6475, lineNumber: 0x8A94A6,
                accentButton: 0x2563EB, accentFocus: 0x2563EB,
                addedRow: 0xECF9F2, addedFocusedRow: 0xDDF4E8, addedInline: 0xBCECD2, addedBar: 0x16A34A,
                deletedRow: 0xFEF1F2, deletedFocusedRow: 0xFDE2E4, deletedInline: 0xFCD0D4, deletedBar: 0xE11D48,
                modifiedRow: 0xEEF5FF, modifiedFocusedRow: 0xDFECFF, modifiedInline: 0xC7DFFE, modifiedBar: 0x3B82F6,
                conflictRow: 0xF3E5FA, conflictFocusedRow: 0xE8D0F7, conflictInline: 0xDDBDF0, conflictBar: 0x9B59D0,
                syntaxKeyword: 0x7C3AED, syntaxString: 0x0F766E, syntaxComment: 0x64748B,
                fillerBase: 0xF8F9FB, fillerStripe: 0xECEFF5
            )
        case (.auroraIce, true):
            return ThemePaletteValues(
                windowBg: 0x14171D, barBg: 0x1B1F28, toolbarBg: 0x181C24,
                separator: 0x262D3B, gutterSep: 0x1F2530, ribbonBg: 0x11141A,
                textPrimary: 0xE5E9F0, textSecondary: 0x94A0B5, lineNumber: 0x647086,
                accentButton: 0x2563EB, accentFocus: 0x38BDF8,
                addedRow: 0x132B24, addedFocusedRow: 0x18382F, addedInline: 0x1E5444, addedBar: 0x2DD4BF,
                deletedRow: 0x2C1820, deletedFocusedRow: 0x3A1F29, deletedInline: 0x5C2635, deletedBar: 0xFB7185,
                modifiedRow: 0x17263D, modifiedFocusedRow: 0x1E3352, modifiedInline: 0x264A7C, modifiedBar: 0x38BDF8,
                conflictRow: 0x33243F, conflictFocusedRow: 0x432F54, conflictInline: 0x5E3A7A, conflictBar: 0xC084FC,
                syntaxKeyword: 0xC084FC, syntaxString: 0x5EEAD4, syntaxComment: 0x64748B,
                fillerBase: 0x171B22, fillerStripe: 0x202632
            )

        // 2. 经典柔和 (Classic Soft — Refined low-saturation emerald / coral / soft gold)
        case (.classicSoft, false):
            return ThemePaletteValues(
                windowBg: 0xFFFFFF, barBg: 0xF1F2F5, toolbarBg: 0xF8F8FA,
                separator: 0xE3E5EA, gutterSep: 0xEEEFF3, ribbonBg: 0xFAFAFC,
                textPrimary: 0x1D1D1F, textSecondary: 0x5B5E68, lineNumber: 0x868994,
                accentButton: 0x4F5BD5, accentFocus: 0x4F5BD5,
                addedRow: 0xEBF8EE, addedFocusedRow: 0xDCF2E2, addedInline: 0xBBE6C6, addedBar: 0x16A34A,
                deletedRow: 0xFDF0F0, deletedFocusedRow: 0xFBE1E1, deletedInline: 0xF9C8C8, deletedBar: 0xDC2626,
                modifiedRow: 0xFDF8EB, modifiedFocusedRow: 0xFAF0D5, modifiedInline: 0xF7DFA5, modifiedBar: 0xD97706,
                conflictRow: 0xF3E5FA, conflictFocusedRow: 0xE8D0F7, conflictInline: 0xDDBDF0, conflictBar: 0x9B59D0,
                syntaxKeyword: 0x8B3FA0, syntaxString: 0xB5472A, syntaxComment: 0x6B7280,
                fillerBase: 0xF7F8FA, fillerStripe: 0xECEEF2
            )
        case (.classicSoft, true):
            return ThemePaletteValues(
                windowBg: 0x181A20, barBg: 0x21242C, toolbarBg: 0x1D2027,
                separator: 0x2F333E, gutterSep: 0x252831, ribbonBg: 0x15171C,
                textPrimary: 0xE6E7EC, textSecondary: 0x9A9DA8, lineNumber: 0x6D717E,
                accentButton: 0x4F5BD5, accentFocus: 0x818CF8,
                addedRow: 0x152B1E, addedFocusedRow: 0x1C3827, addedInline: 0x245337, addedBar: 0x34D399,
                deletedRow: 0x2F1A1D, deletedFocusedRow: 0x3E2226, deletedInline: 0x602A31, deletedBar: 0xF87171,
                modifiedRow: 0x2B2518, modifiedFocusedRow: 0x39311F, modifiedInline: 0x5C4B24, modifiedBar: 0xF59E0B,
                conflictRow: 0x33243F, conflictFocusedRow: 0x432F54, conflictInline: 0x5E3A7A, conflictBar: 0xC084FC,
                syntaxKeyword: 0xC792EA, syntaxString: 0xF0A07C, syntaxComment: 0x7A808E,
                fillerBase: 0x1B1D24, fillerStripe: 0x242730
            )

        // 3. 星云紫韵 (Nebula Violet — Harmony Term Nebula sibling; high-contrast crimson conflict)
        case (.nebulaViolet, false):
            return ThemePaletteValues(
                windowBg: 0xFDFCFF, barBg: 0xF2EFF9, toolbarBg: 0xF8F6FC,
                separator: 0xE5DFF2, gutterSep: 0xEFEBF8, ribbonBg: 0xFAF8FE,
                textPrimary: 0x1E1B2E, textSecondary: 0x625B78, lineNumber: 0x8E86A6,
                accentButton: 0x7C3AED, accentFocus: 0x7C3AED,
                addedRow: 0xEAF8FA, addedFocusedRow: 0xD8F2F6, addedInline: 0xB2E6EE, addedBar: 0x0891B2,
                deletedRow: 0xFDF0F6, deletedFocusedRow: 0xFBE0ED, deletedInline: 0xF9C4DE, deletedBar: 0xDB2777,
                modifiedRow: 0xF3EEFF, modifiedFocusedRow: 0xE7DDFF, modifiedInline: 0xD7C4FE, modifiedBar: 0x7C3AED,
                conflictRow: 0xFFF0E6, conflictFocusedRow: 0xFFE0CC, conflictInline: 0xFDCB9E, conflictBar: 0xEA580C,
                syntaxKeyword: 0x7C3AED, syntaxString: 0x0E7490, syntaxComment: 0x736C8A,
                fillerBase: 0xF7F5FB, fillerStripe: 0xECE8F5
            )
        case (.nebulaViolet, true):
            return ThemePaletteValues(
                windowBg: 0x141220, barBg: 0x1C192C, toolbarBg: 0x181526,
                separator: 0x2B2642, gutterSep: 0x221E35, ribbonBg: 0x110F1B,
                textPrimary: 0xEAE7F5, textSecondary: 0x9C96B3, lineNumber: 0x6C6684,
                accentButton: 0x7C3AED, accentFocus: 0xA78BFA,
                addedRow: 0x122B33, addedFocusedRow: 0x173944, addedInline: 0x1F5666, addedBar: 0x22D3EE,
                deletedRow: 0x311826, deletedFocusedRow: 0x411F33, deletedInline: 0x66294B, deletedBar: 0xF472B6,
                modifiedRow: 0x231C3A, modifiedFocusedRow: 0x2F254E, modifiedInline: 0x453576, modifiedBar: 0xA78BFA,
                conflictRow: 0x3D2318, conflictFocusedRow: 0x522E1E, conflictInline: 0x7A4226, conflictBar: 0xFB923C,
                syntaxKeyword: 0xC4B5FD, syntaxString: 0x67E8F9, syntaxComment: 0x7B7496,
                fillerBase: 0x171524, fillerStripe: 0x211E33
            )

        // 4. 暖阳森木 (Ember & Moss — Eye-friendly low-blue-light warm paper / warm obsidian)
        case (.emberMoss, false):
            return ThemePaletteValues(
                windowBg: 0xFAF8F4, barBg: 0xF0ECE4, toolbarBg: 0xF6F3EC,
                separator: 0xE3DDD1, gutterSep: 0xECE7DC, ribbonBg: 0xF7F4EE,
                textPrimary: 0x26221E, textSecondary: 0x6B6359, lineNumber: 0x968D80,
                accentButton: 0xC26D1F, accentFocus: 0xC26D1F,
                addedRow: 0xEDF5EC, addedFocusedRow: 0xDFECDD, addedInline: 0xC2DEC0, addedBar: 0x2F855A,
                deletedRow: 0xFBECEB, deletedFocusedRow: 0xF6DBD9, deletedInline: 0xF1C0BC, deletedBar: 0xC53030,
                modifiedRow: 0xF9EFE3, modifiedFocusedRow: 0xF4E2CE, modifiedInline: 0xEDCCA8, modifiedBar: 0xD97706,
                conflictRow: 0xF3E6F8, conflictFocusedRow: 0xE8D2F2, conflictInline: 0xDBBBE9, conflictBar: 0x8E44AD,
                syntaxKeyword: 0x9C4221, syntaxString: 0x2F6F4E, syntaxComment: 0x857B6E,
                fillerBase: 0xF4F0E8, fillerStripe: 0xEAE4D9
            )
        case (.emberMoss, true):
            return ThemePaletteValues(
                windowBg: 0x181614, barBg: 0x221F1C, toolbarBg: 0x1E1B18,
                separator: 0x332E29, gutterSep: 0x282420, ribbonBg: 0x141210,
                textPrimary: 0xECE6DC, textSecondary: 0xA69C8E, lineNumber: 0x786F63,
                accentButton: 0xD97706, accentFocus: 0xF59E0B,
                addedRow: 0x1A291C, addedFocusedRow: 0x223624, addedInline: 0x2E5032, addedBar: 0x68D391,
                deletedRow: 0x301B19, deletedFocusedRow: 0x3F2320, deletedInline: 0x612F2A, deletedBar: 0xFC8181,
                modifiedRow: 0x2D2217, modifiedFocusedRow: 0x3C2D1E, modifiedInline: 0x5E4326, modifiedBar: 0xF59E0B,
                conflictRow: 0x34213A, conflictFocusedRow: 0x462B4E, conflictInline: 0x643B70, conflictBar: 0xD6A2E8,
                syntaxKeyword: 0xF6AD55, syntaxString: 0x81E6D9, syntaxComment: 0x857C70,
                fillerBase: 0x1C1916, fillerStripe: 0x26221E
            )
        }
    }

    private static func resolved(_ keyPath: KeyPath<ThemePaletteValues, UInt32>, alpha: CGFloat = 1.0) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let p = palette(for: ThemeTokens.activeTheme, dark: isDark)
            return hex(p[keyPath: keyPath], alpha: alpha)
        }
    }

    private static func resolvedDiff(
        _ keyPath: KeyPath<ThemePaletteValues, UInt32>,
        cbLight: UInt32,
        cbDark: UInt32,
        alpha: CGFloat = 1.0
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if ThemeTokens.isColorblindMode {
                return hex(isDark ? cbDark : cbLight, alpha: alpha)
            }
            let p = palette(for: ThemeTokens.activeTheme, dark: isDark)
            return hex(p[keyPath: keyPath], alpha: alpha)
        }
    }

    static let windowBackground = resolved(\.windowBg)
    static let barBackground = resolved(\.barBg)
    static let toolbarBackground = resolved(\.toolbarBg)
    static let separator = resolved(\.separator)
    static let gutterSeparator = resolved(\.gutterSep)
    static let ribbonBackground = resolved(\.ribbonBg)

    // Modern 3-tier tech surfaces & hairline borders (Linear / Zed / Raycast aesthetic)
    static let surfaceElevated = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let p = palette(for: ThemeTokens.activeTheme, dark: isDark)
        return isDark ? hex(p.barBg).blended(withFraction: 0.14, of: .white) ?? hex(p.barBg) : hex(0xFFFFFF)
    }
    static let surfaceSunken = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let p = palette(for: ThemeTokens.activeTheme, dark: isDark)
        return isDark ? hex(0x000000, alpha: 0.28) : hex(p.separator, alpha: 0.52)
    }
    static let surfaceHover = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark ? NSColor(white: 1.0, alpha: 0.085) : NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.055)
    }
    static let surfacePressed = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark ? NSColor(white: 1.0, alpha: 0.14) : NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.10)
    }
    static let controlBorder = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark ? NSColor(white: 1.0, alpha: 0.10) : NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.10)
    }
    static let controlBorderHover = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark ? NSColor(white: 1.0, alpha: 0.20) : NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.18)
    }

    static let textPrimary = resolved(\.textPrimary)
    static let textSecondary = resolved(\.textSecondary)
    static let lineNumber = resolved(\.lineNumber)

    static let accentButton = resolved(\.accentButton)
    static let accentFocus = resolved(\.accentFocus)
    static let accentTintFill = resolved(\.accentFocus, alpha: 0.13)
    static let accentGlowBorder = resolved(\.accentFocus, alpha: 0.42)
    static let warningAmber = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return hex(isDark ? 0xF59E0B : 0xD97706)
    }

    // Added (Colorblind override: Okabe-Ito Blue)
    static let addedRow = resolvedDiff(\.addedRow, cbLight: 0xE6F1FD, cbDark: 0x1B314A)
    static let addedFocusedRow = resolvedDiff(\.addedFocusedRow, cbLight: 0xD6E7FC, cbDark: 0x223E5E)
    static let addedInline = resolvedDiff(\.addedInline, cbLight: 0xB3D4FC, cbDark: 0x2A5587)
    static let addedBar = resolvedDiff(\.addedBar, cbLight: 0x2563EB, cbDark: 0x60A5FA)

    // Deleted (Colorblind override: Okabe-Ito Orange)
    static let deletedRow = resolvedDiff(\.deletedRow, cbLight: 0xFFF0E3, cbDark: 0x442B18)
    static let deletedFocusedRow = resolvedDiff(\.deletedFocusedRow, cbLight: 0xFDE2CC, cbDark: 0x54351E)
    static let deletedInline = resolvedDiff(\.deletedInline, cbLight: 0xFCD2AE, cbDark: 0x7F481E)
    static let deletedBar = resolvedDiff(\.deletedBar, cbLight: 0xEA580C, cbDark: 0xFB923C)

    // Modified (Colorblind override: High-contrast Violet)
    static let modifiedRow = resolvedDiff(\.modifiedRow, cbLight: 0xF2EAFF, cbDark: 0x33244B)
    static let modifiedFocusedRow = resolvedDiff(\.modifiedFocusedRow, cbLight: 0xE6D8FF, cbDark: 0x412D60)
    static let modifiedInline = resolvedDiff(\.modifiedInline, cbLight: 0xDCC6FE, cbDark: 0x5B3B8C)
    static let modifiedBar = resolvedDiff(\.modifiedBar, cbLight: 0x7C3AED, cbDark: 0xA78BFA)

    // Three-Way Conflict (SPEC 3.2 Purple; Colorblind override: High-contrast Magenta)
    static let conflictRow = resolvedDiff(\.conflictRow, cbLight: 0xFCE7F3, cbDark: 0x4A1D36)
    static let conflictFocusedRow = resolvedDiff(\.conflictFocusedRow, cbLight: 0xFBCFE8, cbDark: 0x5E2445)
    static let conflictInline = resolvedDiff(\.conflictInline, cbLight: 0xF9A8D4, cbDark: 0x831843)
    static let conflictBar = resolvedDiff(\.conflictBar, cbLight: 0xDB2777, cbDark: 0xF472B6)

    // Syntax highlighting
    static let syntaxKeyword = resolved(\.syntaxKeyword)
    static let syntaxString = resolved(\.syntaxString)
    static let syntaxComment = resolved(\.syntaxComment)

    // Whisper-thin filler stripes
    static let fillerBase = resolved(\.fillerBase)
    static let fillerStripe = resolved(\.fillerStripe)

    // Selection & IME marked text
    static let selectionFill = resolved(\.accentFocus, alpha: 0.22)
    static let markedUnderline = resolved(\.accentFocus)

    static var codeFont: NSFont {
        NSFont.monospacedSystemFont(ofSize: codeFontSize, weight: .regular)
    }
    static let lineNumberFont: NSFont = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .regular)
    static var defaultRowHeight: CGFloat {
        max(22.0, round(codeFontSize * 1.92))
    }
}
