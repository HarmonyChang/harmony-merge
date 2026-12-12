import AppKit
import Foundation

/// Actions whose keyboard shortcuts can be customized in Settings (`⌘,`).
enum ShortcutActionID: String, CaseIterable, Codable {
    case commandPalette
    case newComparison
    case newDirectoryComparison
    case newPasteComparison
    case prevHunk
    case nextHunk
    case mergeRight
    case mergeLeft
    case find
    case findAndReplace
    case recompute
    case exportHTMLReport

    var displayName: String {
        switch self {
        case .commandPalette: return "打开命令面板"
        case .newComparison: return "新建比对"
        case .newDirectoryComparison: return "打开目录比对"
        case .newPasteComparison: return "新建文本粘贴比对"
        case .prevHunk: return "上一处差异"
        case .nextHunk: return "下一处差异"
        case .mergeRight: return "合并当前块到右侧"
        case .mergeLeft: return "合并当前块到左侧"
        case .find: return "查找"
        case .findAndReplace: return "查找与替换"
        case .recompute: return "重新比对"
        case .exportHTMLReport: return "导出 HTML 报告"
        }
    }

    var defaultBinding: ShortcutBinding {
        switch self {
        case .commandPalette: return ShortcutBinding(key: "k", modifiersRaw: NSEvent.ModifierFlags.command.rawValue)
        case .newComparison: return ShortcutBinding(key: "n", modifiersRaw: NSEvent.ModifierFlags.command.rawValue)
        case .newDirectoryComparison: return ShortcutBinding(key: "d", modifiersRaw: NSEvent.ModifierFlags([.command, .shift]).rawValue)
        case .newPasteComparison: return ShortcutBinding(key: "v", modifiersRaw: NSEvent.ModifierFlags([.command, .shift]).rawValue)
        case .prevHunk: return ShortcutBinding(key: String(UnicodeScalar(NSUpArrowFunctionKey)!), modifiersRaw: NSEvent.ModifierFlags([.control, .option]).rawValue)
        case .nextHunk: return ShortcutBinding(key: String(UnicodeScalar(NSDownArrowFunctionKey)!), modifiersRaw: NSEvent.ModifierFlags([.control, .option]).rawValue)
        case .mergeRight: return ShortcutBinding(key: String(UnicodeScalar(NSRightArrowFunctionKey)!), modifiersRaw: NSEvent.ModifierFlags([.control, .option]).rawValue)
        case .mergeLeft: return ShortcutBinding(key: String(UnicodeScalar(NSLeftArrowFunctionKey)!), modifiersRaw: NSEvent.ModifierFlags([.control, .option]).rawValue)
        case .find: return ShortcutBinding(key: "f", modifiersRaw: NSEvent.ModifierFlags.command.rawValue)
        case .findAndReplace: return ShortcutBinding(key: "f", modifiersRaw: NSEvent.ModifierFlags([.command, .option]).rawValue)
        case .recompute: return ShortcutBinding(key: "r", modifiersRaw: NSEvent.ModifierFlags.command.rawValue)
        case .exportHTMLReport: return ShortcutBinding(key: "e", modifiersRaw: NSEvent.ModifierFlags([.command, .shift]).rawValue)
        }
    }
}

struct ShortcutBinding: Codable, Equatable {
    var key: String
    var modifiersRaw: UInt

    var modifierFlags: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: modifiersRaw).intersection([.command, .option, .control, .shift])
    }

    var displayString: String {
        var out = ""
        let mods = modifierFlags
        if mods.contains(.control) { out += "⌃" }
        if mods.contains(.option) { out += "⌥" }
        if mods.contains(.shift) { out += "⇧" }
        if mods.contains(.command) { out += "⌘" }
        out += Self.prettyKey(key)
        return out
    }

    private static func prettyKey(_ key: String) -> String {
        guard let scalar = key.unicodeScalars.first else { return "" }
        switch Int(scalar.value) {
        case NSUpArrowFunctionKey: return "↑"
        case NSDownArrowFunctionKey: return "↓"
        case NSLeftArrowFunctionKey: return "←"
        case NSRightArrowFunctionKey: return "→"
        case NSF7FunctionKey: return "F7"
        default:
            if key == "\r" { return "↩" }
            if key == "\u{1b}" { return "⎋" }
            if key == " " { return "Space" }
            return key.uppercased()
        }
    }
}

struct AppSettings: Codable, Equatable {
    var colorTheme: ColorThemePreset = .auroraIce
    var colorblindMode: Bool = false
    var codeFontSize: Double = 12.5
    var defaultTabWidth: Int = 4
    var defaultBackupPolicyRaw: UInt32 = BackupPolicy.trash.rawValue
    var defaultIgnoreLineEndings: Bool = true
    var customShortcuts: [String: ShortcutBinding] = [:]

    enum CodingKeys: String, CodingKey {
        case colorTheme, colorblindMode, codeFontSize, defaultTabWidth, defaultBackupPolicyRaw, defaultIgnoreLineEndings, customShortcuts
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        colorTheme = (try? c.decode(ColorThemePreset.self, forKey: .colorTheme)) ?? .auroraIce
        colorblindMode = (try? c.decode(Bool.self, forKey: .colorblindMode)) ?? false
        codeFontSize = (try? c.decode(Double.self, forKey: .codeFontSize)) ?? 12.5
        defaultTabWidth = (try? c.decode(Int.self, forKey: .defaultTabWidth)) ?? 4
        defaultBackupPolicyRaw = (try? c.decode(UInt32.self, forKey: .defaultBackupPolicyRaw)) ?? BackupPolicy.trash.rawValue
        defaultIgnoreLineEndings = (try? c.decode(Bool.self, forKey: .defaultIgnoreLineEndings)) ?? true
        customShortcuts = (try? c.decode([String: ShortcutBinding].self, forKey: .customShortcuts)) ?? [:]
    }
}

extension Notification.Name {
    static let harmonySettingsChanged = Notification.Name("com.harmonychang.harmony-merge.settingsChanged")
}

/// Persistent application settings store (`~/Library/Application Support/HarmonyMerge/settings.json`).
final class AppSettingsStore {
    static let shared = AppSettingsStore()
    private(set) var settings: AppSettings = AppSettings()

    private var storeURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("HarmonyMerge", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("settings.json")
    }

    private init() {
        load()
        applyToThemeTokens()
    }

    func load() {
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            settings = AppSettings()
            return
        }
        settings = decoded
    }

    func update(_ mutate: (inout AppSettings) -> Void) {
        mutate(&settings)
        applyToThemeTokens()
        save()
        NotificationCenter.default.post(name: .harmonySettingsChanged, object: self)
    }

    func binding(for action: ShortcutActionID) -> ShortcutBinding {
        settings.customShortcuts[action.rawValue] ?? action.defaultBinding
    }

    func setBinding(_ binding: ShortcutBinding, for action: ShortcutActionID) {
        update { s in
            if binding == action.defaultBinding {
                s.customShortcuts.removeValue(forKey: action.rawValue)
            } else {
                s.customShortcuts[action.rawValue] = binding
            }
        }
    }

    func resetShortcutsToDefault() {
        update { s in
            s.customShortcuts.removeAll()
        }
    }

    var defaultBackupPolicy: BackupPolicy {
        BackupPolicy(rawValue: settings.defaultBackupPolicyRaw) ?? .trash
    }

    private func applyToThemeTokens() {
        ThemeTokens.activeTheme = settings.colorTheme
        ThemeTokens.isColorblindMode = settings.colorblindMode
        ThemeTokens.codeFontSize = CGFloat(min(18.0, max(10.5, settings.codeFontSize)))
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }
}
