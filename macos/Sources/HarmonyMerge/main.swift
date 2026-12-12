import AppKit

private let sampleLeftJava = """
package com.harmony.sync;

import java.util.List;
import java.util.Map;

public class SyncService {
    private final int retry = 3;

    public Result run(Task task) {
        log.info("start " + task.id());
        return engine.execute(task);
        // TODO: cleanup
    }
}
"""

private let sampleRightJava = """
package com.harmony.sync;

import java.util.List;

public class SyncService {
    private final int retry = 5;

    public Result run(Task task) {
        log.info("start {}", task.id());
        Duration timeout = Duration.ofSeconds(30);
        task.setTimeout(timeout);
        return engine.execute(task);
    }
}
"""

final class AppDelegate: NSObject, NSApplicationDelegate {
    var controller: SideBySideDiffWindowController?
    private let ipcServer = IPCServer()
    private var isInteractiveLaunch = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        _ = AppSettingsStore.shared // Load settings & apply tokens before creating UI
        setupMainMenu()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSettingsChanged),
            name: .harmonySettingsChanged,
            object: nil
        )

        let demoSession = RustDiffSession(left: sampleLeftJava, right: sampleRightJava, languageID: 1)
        let demoTab = ComparisonTabModel(
            isPasteMode: true,
            leftCustomTitle: "SyncService-v1.java（示例）",
            rightCustomTitle: "SyncService-v2.java（示例）",
            session: demoSession
        )
        let wc = SideBySideDiffWindowController(initialTab: demoTab)
        self.controller = wc

        if args.contains("--bench-spike-a") {
            RustDiffSession.benchmarkFFITransfer(hunkTarget: 100_000)
            if let idx = args.firstIndex(of: "--screenshot-dir"), idx + 1 < args.count {
                let dir = args[idx + 1]
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                wc.captureWindowPNG(to: "\(dir)/live-light.png", darkMode: false)
                wc.captureWindowPNG(to: "\(dir)/live-dark.png", darkMode: true)
            }
            wc.runSpikeABenchmarks()
            NSApp.terminate(nil)
            return
        }

        if let idx = args.firstIndex(of: "--verify-phase2"), idx + 1 < args.count {
            wc.runPhase2Verification(screenshotDir: args[idx + 1])
            NSApp.terminate(nil)
            return
        }

        if let idx = args.firstIndex(of: "--verify-phase3"), idx + 1 < args.count {
            wc.runPhase3Verification(screenshotDir: args[idx + 1])
            NSApp.terminate(nil)
            return
        }

        if let idx = args.firstIndex(of: "--verify-phase4"), idx + 1 < args.count {
            wc.runPhase4Verification(screenshotDir: args[idx + 1])
            NSApp.terminate(nil)
            return
        }

        if let idx = args.firstIndex(of: "--verify-themes"), idx + 1 < args.count {
            wc.runThemeShowcaseVerification(screenshotDir: args[idx + 1])
            NSApp.terminate(nil)
            return
        }

        if let idx = args.firstIndex(of: "--verify-phase5"), idx + 1 < args.count {
            wc.runPhase5Verification(screenshotDir: args[idx + 1])
            NSApp.terminate(nil)
            return
        }

        if let idx = args.firstIndex(of: "--verify-about"), idx + 1 < args.count {
            wc.runAboutUpdateVerification(screenshotDir: args[idx + 1])
            NSApp.terminate(nil)
            return
        }

        // Interactive mode: enable local Unix Domain Socket IPC (`mrg --wait` & `mrg --merge`) & Finder Services
        isInteractiveLaunch = true
        ipcServer.onOpenRequest = { [weak self] req in
            guard let self, let wc = self.controller else { return nil }
            let tabID = wc.openSmartComparison(
                left: req.left,
                right: req.right,
                base: req.base,
                output: req.output,
                mode: req.mode
            )
            wc.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
            return tabID
        }
        wc.onTabClosed = { [weak self] tabID, exitCode in
            self?.ipcServer.notifyTabClosed(tabID: tabID, exitCode: exitCode)
        }
        ipcServer.start()
        NSApp.servicesProvider = self

        // Restore any persisted paste sessions (SPEC 2.1) or accept 2 CLI file/directory/image/hex paths
        let pathArgs = args.dropFirst().filter { !$0.hasPrefix("-") }
        if pathArgs.count >= 2 {
            _ = wc.openSmartComparison(left: pathArgs[0], right: pathArgs[1], mode: "auto")
        } else {
            let restored = SessionPersistence.load()
            for item in restored {
                let isDemo = item.leftTitle.contains("（示例）")
                if isDemo || (item.leftText.isEmpty && item.rightText.isEmpty) { continue }
                let sess = RustDiffSession(left: item.leftText, right: item.rightText, languageID: item.languageID)
                let tab = ComparisonTabModel(
                    id: item.id,
                    isPasteMode: true,
                    leftCustomTitle: item.leftTitle,
                    rightCustomTitle: item.rightTitle,
                    session: sess
                )
                wc.addTab(tab, select: false)
            }
        }

        wc.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        AppUpdateService.shared.checkForUpdatesOnLaunchIfNeeded()
    }

    /// Handles Dock icon drag-and-drop and Finder "Open With".
    func application(_ sender: NSApplication, open urls: [URL]) {
        guard let wc = controller, !urls.isEmpty else { return }
        if urls.count >= 2 {
            _ = wc.openSmartComparison(left: urls[0].path, right: urls[1].path, mode: "auto")
        } else if urls.count == 1 {
            wc.loadFileIntoSide(isRight: false, path: urls[0].path)
        }
        wc.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// macOS Finder Service entry (`NSServices` in `Info.plist`): Compare selected files/folders.
    @objc func handleCompareService(_ pboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              urls.count >= 2,
              let wc = controller else {
            error.pointee = "请在 Finder 中同时选中 2 个文件或 2 个目录后再使用 HarmonyMerge 比对。" as NSString
            return
        }
        _ = wc.openSmartComparison(left: urls[0].path, right: urls[1].path, mode: "auto")
        wc.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func handleSettingsChanged() {
        setupMainMenu()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.persistPasteSessions()
        if isInteractiveLaunch {
            ipcServer.stop()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        isInteractiveLaunch
    }

    // MARK: - Complete macOS Native Main Menu (Dynamic Customizable Shortcuts, SPEC 3.3)

    private func setupMainMenu() {
        let store = AppSettingsStore.shared
        let mainMenu = NSMenu()

        // 1. App Menu
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "HarmonyMerge")
        appMenu.addItem(makeItem("关于 HarmonyMerge", action: #selector(SideBySideDiffWindowController.openAboutWindow), key: "", mods: []))
        appMenu.addItem(makeItem("检查更新…", action: #selector(SideBySideDiffWindowController.checkForUpdatesAction), key: "", mods: []))
        appMenu.addItem(makeItem("版本更新记录…", action: #selector(SideBySideDiffWindowController.openVersionHistoryWindow), key: "", mods: []))
        appMenu.addItem(.separator())
        appMenu.addItem(makeItem("偏好设置…", action: #selector(SideBySideDiffWindowController.openSettingsWindow), key: ",", mods: [.command]))
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 HarmonyMerge", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "退出 HarmonyMerge", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // 2. File Menu
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "文件")
        fileMenu.addItem(makeBoundItem("新建比对…", action: #selector(SideBySideDiffWindowController.openNewComparisonSheet), binding: store.binding(for: .newComparison)))
        fileMenu.addItem(makeBoundItem("打开目录比对…", action: #selector(SideBySideDiffWindowController.openNewDirectoryComparisonSheet), binding: store.binding(for: .newDirectoryComparison)))
        fileMenu.addItem(makeBoundItem("新建文本粘贴比对", action: #selector(SideBySideDiffWindowController.openNewPasteComparison), binding: store.binding(for: .newPasteComparison)))
        fileMenu.addItem(makeItem("打开三路合并（文件选择）…", action: #selector(SideBySideDiffWindowController.openThreeWayMergePicker), key: "m", mods: [.command, .shift]))
        fileMenu.addItem(makeItem("打开三路合并（交互示例）", action: #selector(SideBySideDiffWindowController.openSampleThreeWayMerge), key: "", mods: []))
        fileMenu.addItem(makeItem("Git 仓库比对与冲突解决…", action: #selector(SideBySideDiffWindowController.openGitCompareSheet), key: "g", mods: [.command, .shift]))
        fileMenu.addItem(.separator())
        fileMenu.addItem(makeItem("打开左侧文件…", action: #selector(SideBySideDiffWindowController.openLeftFilePanel), key: "o", mods: [.command]))
        fileMenu.addItem(makeItem("打开右侧文件…", action: #selector(SideBySideDiffWindowController.openRightFilePanel), key: "o", mods: [.command, .shift]))
        fileMenu.addItem(makeItem("打开二进制十六进制比对…", action: #selector(SideBySideDiffWindowController.openHexDiffPanel), key: "", mods: []))
        fileMenu.addItem(makeItem("打开图片比对…", action: #selector(SideBySideDiffWindowController.openImageDiffPanel), key: "", mods: []))
        fileMenu.addItem(.separator())
        fileMenu.addItem(makeItem("保存当前侧", action: #selector(SideBySideDiffWindowController.saveActiveSide), key: "s", mods: [.command]))
        fileMenu.addItem(makeItem("保存两侧", action: #selector(SideBySideDiffWindowController.saveBothSides), key: "s", mods: [.command, .option]))
        fileMenu.addItem(makeBoundItem("重新比对", action: #selector(SideBySideDiffWindowController.recomputeNow), binding: store.binding(for: .recompute)))
        fileMenu.addItem(.separator())

        let exportSub = NSMenu(title: "导出比对报告")
        exportSub.addItem(makeBoundItem("导出 HTML 报告…", action: #selector(SideBySideDiffWindowController.exportHTMLReport), binding: store.binding(for: .exportHTMLReport)))
        exportSub.addItem(makeItem("导出 Markdown 报告…", action: #selector(SideBySideDiffWindowController.exportMarkdownReport), key: "", mods: []))
        exportSub.addItem(makeItem("导出 Unified Diff Patch (.diff)…", action: #selector(SideBySideDiffWindowController.exportUnifiedPatch), key: "", mods: []))
        let exportMenuItem = NSMenuItem(title: "导出比对报告", action: nil, keyEquivalent: "")
        exportMenuItem.submenu = exportSub
        fileMenu.addItem(exportMenuItem)

        fileMenu.addItem(.separator())
        fileMenu.addItem(makeItem("关闭标签页", action: #selector(SideBySideDiffWindowController.closeCurrentTab), key: "w", mods: [.command]))
        fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)

        // 3. Edit Menu
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(makeItem("撤销", action: #selector(SideBySideDiffWindowController.performUndo), key: "z", mods: [.command]))
        editMenu.addItem(makeItem("重做", action: #selector(SideBySideDiffWindowController.performRedo), key: "z", mods: [.command, .shift]))
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        editMenu.addItem(makeBoundItem("查找…", action: #selector(SideBySideDiffWindowController.openFindBar), binding: store.binding(for: .find)))
        editMenu.addItem(makeBoundItem("查找与替换…", action: #selector(SideBySideDiffWindowController.openFindAndReplaceBar), binding: store.binding(for: .findAndReplace)))
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        // 4. Diff & Merge Menu (Non-conflicting SPEC 3.3 shortcuts + customizable)
        let diffItem = NSMenuItem()
        let diffMenu = NSMenu(title: "比对与合并")
        diffMenu.addItem(makeBoundItem("上一处差异", action: #selector(SideBySideDiffWindowController.navigatePrevHunk), binding: store.binding(for: .prevHunk)))
        diffMenu.addItem(makeBoundItem("下一处差异", action: #selector(SideBySideDiffWindowController.navigateNextHunk), binding: store.binding(for: .nextHunk)))
        diffMenu.addItem(.separator())
        diffMenu.addItem(makeBoundItem("合并当前块到右侧", action: #selector(SideBySideDiffWindowController.mergeCurrentHunkLeftToRight), binding: store.binding(for: .mergeRight)))
        diffMenu.addItem(makeBoundItem("合并当前块到左侧", action: #selector(SideBySideDiffWindowController.mergeCurrentHunkRightToLeft), binding: store.binding(for: .mergeLeft)))
        diffMenu.addItem(.separator())
        diffMenu.addItem(makeItem("全部应用到右侧…", action: #selector(SideBySideDiffWindowController.requestMergeAllLeftToRight), key: "", mods: []))
        diffMenu.addItem(makeItem("全部应用到左侧…", action: #selector(SideBySideDiffWindowController.requestMergeAllRightToLeft), key: "", mods: []))
        diffMenu.addItem(.separator())
        diffMenu.addItem(makeItem("交换左右内容", action: #selector(SideBySideDiffWindowController.swapLeftAndRight), key: "", mods: []))
        diffMenu.addItem(.separator())
        diffMenu.addItem(makeItem("建立手动对齐锚点（当前光标行）", action: #selector(SideBySideDiffWindowController.linkCurrentCaretLines), key: "l", mods: [.control, .option]))
        diffMenu.addItem(makeItem("清除全部手动对齐锚点", action: #selector(SideBySideDiffWindowController.clearAllSyncLinksAction), key: "", mods: []))
        diffItem.submenu = diffMenu
        mainMenu.addItem(diffItem)

        // 5. View Menu
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "视图")
        viewMenu.addItem(makeBoundItem("命令面板…", action: #selector(SideBySideDiffWindowController.openCommandPalette), binding: store.binding(for: .commandPalette)))
        viewMenu.addItem(.separator())
        viewMenu.addItem(makeItem("并排布局", action: #selector(SideBySideDiffWindowController.setSideBySideLayout), key: "", mods: []))
        viewMenu.addItem(makeItem("上下堆叠布局", action: #selector(SideBySideDiffWindowController.setStackedLayoutAction), key: "", mods: []))
        viewMenu.addItem(.separator())
        let themeSub = NSMenu(title: "主题色系")
        let activeTheme = AppSettingsStore.shared.settings.colorTheme
        for (idx, preset) in ColorThemePreset.allCases.enumerated() {
            let item = makeItem("\(preset.displayName)（\(preset.shortTag)）", action: #selector(SideBySideDiffWindowController.selectColorThemePreset(_:)), key: "", mods: [])
            item.tag = idx
            item.state = (preset == activeTheme) ? .on : .off
            themeSub.addItem(item)
        }
        let themeMenuItem = NSMenuItem(title: "主题色系", action: nil, keyEquivalent: "")
        themeMenuItem.submenu = themeSub
        viewMenu.addItem(themeMenuItem)

        let cbItem = makeItem("色觉障碍无障碍模式", action: #selector(SideBySideDiffWindowController.toggleColorblindMode), key: "", mods: [])
        cbItem.state = ThemeTokens.isColorblindMode ? .on : .off
        viewMenu.addItem(cbItem)
        viewMenu.addItem(.separator())
        for i in 1...9 {
            let tabItem = makeItem("切换到标签页 \(i)", action: #selector(SideBySideDiffWindowController.selectTabByMenuTag(_:)), key: "\(i)", mods: [.command])
            tabItem.tag = i - 1
            viewMenu.addItem(tabItem)
        }
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        NSApp.mainMenu = mainMenu
    }

    private func makeItem(_ title: String, action: Selector, key: String, mods: NSEvent.ModifierFlags) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        return item
    }

    private func makeBoundItem(_ title: String, action: Selector, binding: ShortcutBinding) -> NSMenuItem {
        makeItem(title, action: action, key: binding.key, mods: binding.modifierFlags)
    }
}

let isAutomatedRun = CommandLine.arguments.contains { $0.hasPrefix("--verify-") || $0.hasPrefix("--bench-") }
if isAutomatedRun {
    UserDefaults.standard.set(true, forKey: "ApplePersistenceIgnoreState")
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
