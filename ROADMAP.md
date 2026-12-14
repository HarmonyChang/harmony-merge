# harmony-merge ROADMAP

> 本项目进度快照源；同一事项只留一个当前状态，历史「下一步」不构成授权。

## 当前阶段

全部 5 个阶段已研发并验收完成（含第五阶段三路合并、手动对齐锚点与 Git 深度集成，以及品牌图标、4 套主题色系与 UI 精修），当前可直接作为日常 macOS 原生比对与合并主力工具使用。

## 进行中

- 无

## 待办

- 按需配置 Apple Developer Program 证书与公证凭据，触发 `.github/workflows/release.yml` 正式对外签名公证发布与 Sparkle Appcast 上线

## 阻塞与待确认

- 对外公证分发（`Developer ID Application` 正式签名 + `xcrun notarytool` 公证 + Sparkle Appcast 上线）需配置 Apple Developer Program 证书与 Secrets（`scripts/bundle-app.sh` 与 `.github/workflows/release.yml` 已完整就绪，当前本地默认采用 ad-hoc 签名）

## 最近完成

- 2026-12-14 12:36：全面重构文本比对与三路合并的跨屏选区与复制体验：在 `DiffTextView.swift` 新增 Shift+Click 跨屏扩展选区、全套键盘 Shift 扩展（`⇧↑/↓/←/→`、`⌥⇧←/→`、`⌘⇧←/→`、`⌘⇧↑/↓`、`⇧PageUp/PageDown`）与视口自动跟随、60Hz 拖拽边缘平滑自动滚屏（含鼠标按下态保护）、双击选词 / 三击选行 / 行号槽点选与 Shift+Click / 拖拽整行选区、只读态低饱和光标锚点可见、右键菜单保留选区并新增快捷复制项（复制选中内容/当前行/当前差异块/整侧全文/全选），重写 `selectedTextString()` 精确裁切首尾列、跳过空占位行并以 4,096 行分块拉取消除 5,000 行上限；在 `SideBySideDiffWindow.swift` 路径栏新增左右一键复制全文按钮、状态栏实时显示 `已选 N 行` 及 2 秒复制 Toast 反馈；在 `ThreeWayMergeView.swift` 为三栏视图与合并输出视图同步升级跨屏选区、边缘滚屏与右键复制。
- 2026-12-03 19:28：新增「应用介绍」与「版本更新（GitHub Releases）」全套功能：实现零依赖 `AppUpdateService.swift`（语义化版本解析、`HarmonyChang/harmony-merge` GitHub Releases 静默/手动检查、流式下载 + `CryptoKit` SHA-256 与 `codesign` 严格校验、未保存变更拦截保护、原子替换升级重启及内置 `v0.1.0`--`v0.5.0` 完整变更日志合并）；新建科技风双分页窗口 `AboutAndUpdateWindowController.swift`（「应用介绍」含品牌图标、环境信息一键复制与 2×3 核心特性卡，「版本更新」含实时进度条、跳过版本、自动检查开关与可滚动历史日志）；全面接入系统菜单栏（「关于 HarmonyMerge」/「检查更新…」/「版本更新记录…」）、偏好设置（`⌘,` 新增第 4 页「关于与更新」）、命令面板（`⌘K` 新增 3 项入口）及发现新版本时的顶栏提示胶囊，并更新 `scripts/bundle-app.sh` 的 `Info.plist` 版权与仓库元数据。
- 2026-12-03 16:17：完成窗口原生交互与全弹窗视觉统一精修：新增 `HarmonyMainWindow` 与 `TechTitlebarView`，将主窗口顶栏收紧为 38pt 并将 macOS 左上角三颗交通灯精确垂直居中对齐右侧标签与控件、实现标题栏空白处双击最大化/还原（遵循系统 `AppleActionOnDoubleClick` 设置）；去除顶栏快捷图标外框、精简工具栏（38pt）与路径栏（30pt）层级；修复 `CommandPaletteController`（`⌘K`）与 `FindReplaceBarView`（`⌘F`）的退出体验（支持任意焦点按 `ESC` 立即退出、点击窗口外空白处自动关闭与可点击 `⎋ 关闭` 按钮，同时将 `FindReplaceBarView` 全量升级为科技风）；全面重做 `OverlaysAndSheets.swift`（新建比对弹窗 `⌘N`、Toast 与 Level 2/3 确认弹窗）、`DryRunSheetController.swift`、`GitCompareSheetController.swift` 与 `SettingsWindowController.swift` 快捷键录制键帽，实现全仓库零遗留 `.rounded` / `NSSegmentedControl` / `NSPopUpButton` 控件，并新增独立琥珀色 `ThemeTokens.warningAmber` 用于 Level-3 风险警示。
- 2026-12-03 15:52：完成全应用现代科技风 UI 重构与 `HarmonyMerge` 统一更名：在 `ThemeTokens.swift` 引入三层表面深度与边框语义（`surfaceElevated` / `surfaceSunken` / `surfaceHover` / `controlBorder` / `accentGlowBorder`），新建 `ModernUIControls.swift`（`TechButton` 五种视觉变体、`TechSegmentedControl` 凹槽滑块、`TechDropdownChip` 扁平下拉胶囊、`TechGroupTrack` 微凹槽按钮组与 `TechBadgePill` 语义状态徽章）；全面淘汰旧式 3D 灰底 `.rounded` `NSButton`、`NSSegmentedControl` 与厚重 `NSPopUpButton`，统一改造主窗口（44px 发光顶部线标签栏 + 微凹槽快捷启动组 + 42px 扁平工具栏 + 34px 路径条 + 28px 扁平状态栏）、`MinimapView`（磨砂视口滑块与圆角微条）、`ConnectorRibbonView`（玻璃感悬停圆钮）、`ThreeWayMergeView`、`DirDiffView`、`HexDiffView`、`ImageDiffView` 与 `SettingsWindowController`；同步修复无界面验证模式关闭命令面板触发提前退出的问题，并将全部应用与脚本名称统一为无空格的 `HarmonyMerge`。
- 2026-12-03 15:17：完成第五阶段（三路合并、手动对齐锚点与 Git 集成）全部研发与验收：Rust 核心新增 `compute_line_diff_with_sync_links` 分区对齐算法（含交叉拦截与交换同步）与 `merge3.rs` / `merge3_cabi.rs` 完整三路合并引擎（自动合并 `LeftOnly/RightOnly/BothSame`、冲突块解决与自定义编辑、撤销重做、未解冲突安全保存拦截）；macOS 侧实现 4 套主题 + 无障碍冲突专用色、`DiffTextView` / `ConnectorRibbonView` 手动锚点虚线与菱形连线、`ThreeWayMergeBridge.swift` 与 `ThreeWayMergeView.swift`（三栏同步 Core Text 视图 + 底部 `NSTextInputClient` 可编辑结果面板 + Level-3 未解冲突保存拦截）、`GitService.swift`、`GitCompareSheetController.swift`（工作区 vs 提交、双提交互比、冲突 `:1:/:2:/:3:` 直达三路合并）、设置页一键注册/取消 `git difftool / mergetool`，以及 `mrg` v0.5.0 `--wait --merge` 退出码契约。

- 2026-12-03 14:32：完成品牌图标重塑、4 套内置主题色系与 6 项 UI 精细化升级并打包验收：换装「极光双流汇合（Aurora Confluence）」原生 `.icns` 图标（4 套 SVG 方案归档于 `docs/design/logos/`）；在 `ThemeTokens.swift`、`AppSettingsStore.swift`、`SettingsWindowController.swift`、`SideBySideDiffWindow.swift`、`main.swift` 实现 4 套全适配浅/深色的内置主题色（**极光冰蓝** / **经典柔和** / **星云紫韵** / **暖阳森木**，支持顶栏调色盘、`⌘,` 2×2 卡片、`⌘K` 与视图菜单实时切换，并独立保留色觉障碍模式）；同步落地统一透明标题栏、SF Symbols 分组工具栏与右侧差异计数胶囊、无边框无缝弧形连接带 + 4px 聚焦块左侧色条、1.25px 细腻斜纹与 3.5px 圆角行内高亮胶囊、空白粘贴比对引导卡片与轻量化路径栏按钮。
- 2026-12-03 13:51：完成第四阶段全部工程研发与本地打包验收：新增 `AppSettingsStore.swift`、`SettingsWindowController.swift`（`⌘,` 偏好设置、快捷键录制与 `mrg`/Git 指引）、`CommandPaletteController.swift`（`⌘K` 29 项操作模糊搜索）、`ReportExporter.swift`（HTML / Markdown / Unified Diff Patch 导出）、`HexDiffView.swift`（16 字节虚拟化只读二进制比对）、`ImageDiffView.swift`（并排 / 卷帘滑块 / RGBA 像素差值高亮）、`IPCServer.swift` 与独立 `mrg` CLI 目标（Unix Domain Socket IPC 支持 `--wait` 阻塞）、色觉障碍蓝/橙主题与 `+ / − / ~` 形态标记、Dock 拖放与 Finder `NSServices` 服务、`scripts/bundle-app.sh`（自动生成 `.icns` 图标与 `dist/HarmonyMerge.app`）、Hardened Runtime 权限文件及 `.github/workflows/release.yml`。
- 2026-12-03 11:52：修复粘贴比对中 `CRLF` vs `LF` 换行符差异导致全篇标黄问题：将 `ignore_line_endings` 默认调整为 `true` 并新增零正则快速路径，编辑/粘贴实时重算 `line_ending` 并在路径条高亮行尾不一致；同时补齐跨行选区与 `⌘A` 全选后的原子替换接口 `hm_session_apply_range_utf16_edit`。
- 2026-12-03 11:36：完成第三阶段目录比对、Dry Run 批量同步与新版新建比对页开发与验收：Rust 核心新增 `dir_diff.rs` 与 `dir_cabi.rs`（`ignore` 并行遍历、`.gitignore` + 预置排除 + 自定义 Glob、默认不跟随符号链接、Unicode NFC 归一化与 APFS 大小写不一致标注、大小+时间 / `blake3` 哈希 / 文本忽略规则三层比对、4 种同步模式 Dry Run 计划与单文件原子拷贝）；macOS 侧实现 `DirDiffBridge.swift`、`DirDiffView.swift`、`DryRunSheetController.swift`、`RecentComparisonsStore.swift`，并将 `ComparisonTabModel`、`OverlaysAndSheets`、`SideBySideDiffWindow` 与 `main.swift` 升级为文本/目录混合多标签页（支持双击钻取文件比对、系统废纸篓安全删除与覆盖备份、Level-3 删除确认、最近比对与星标固定 `⌘1~⌘4`、CLI 双目录/双文件自动识别）。
- 2026-12-03 11:15：完成第二阶段文本比对完整体验开发与验收：Rust 核心新增块/行/选中行/全文合并（含目标视角统计与无尾换行保护）、协同撤销重做栈、正则查找替换、外部变更检测与保留权限的原子写盘（`blake3` + `.bak`）；macOS 侧实现多标签页与完整菜单栏快捷键、可点击 `ConnectorRibbonView`、可拖拽 20px `MinimapView`、并排 / 上下双布局、`¶ 空白符`与 Tab 宽度、忽略规则菜单与正则配置、`⌘F / ⌘⌥F` 查找替换栏、左右独立只读锁与保存、磁盘外部变更监听条、粘贴模式会话持久化、浅/深/自动外观切换，以及 Level 1--3 确认体系（含「查看磁盘变更」新开比对页）。
- 2026-12-03 10:55：完成第一阶段全部研发与前置 Spike 验证，落盘 [Spike 报告](docs/architecture/2026-12-03-phase1-spike-report.md) 并回写 `docs/product/SPEC.md` 已决策项。
- 2026-12-03 10:32：完成 `harmony-merge` 仓库初始化并同步正式产品名为 HarmonyMerge，完成本机 Rust 1.100.1 安装。

## 最近验证

- 2026-12-14 12:36：`./scripts/bundle-app.sh --install` 零警告打包并替换 `/Applications/HarmonyMerge.app`（`dist/` 临时产物已自动清理，仓库零 `.app` 残留）；`--verify-phase2`（新增跨行精确首尾列裁切、`Shift+Down` / `Cmd+Shift+Right` / `Cmd+Shift+Down` / `ESC` 键盘选区、剪贴板精确写入与 5,200 行分块跨屏复制跳过空占位行断言）与 `--verify-phase5` 全部通过；亲自视觉复核 `p2-selection-highlight.png`、`p2-dark-find-invisibles.png` 与 `p5-merge3-conflict-dark.png` 实机截图，确认跨行选区高亮、状态栏选中计数、复制 Toast 与路径栏一键复制图标对齐清晰；已重启 `/Applications/HarmonyMerge.app` 并核实 IPC Socket 就绪。
- 2026-12-03 19:28：`./scripts/bundle-app.sh` 零警告打包新版 `dist/HarmonyMerge.app`；新增 `--verify-about` 自动化验收通过（离线验证 `HarmonySemanticVersion`、GitHub Releases JSON 解析与 arm64 DMG/SHA-256 资产筛选、变更日志清洗与合并）且 `--verify-phase4` 回归通过；逐张视觉复核应用介绍（浅/深色）、版本更新（浅/深色）与设置页「关于与更新」5 张实机截图，修复深色窗口底色、按钮右对齐与版本号胶囊宽度 3 处细节后二次复测全过；已自动重启新版 `HarmonyMerge.app`（PID `18505`）并确认 IPC Socket 就绪。
- 2026-12-03 16:17：全仓库静态排查确认零遗留旧式 `.rounded` / `NSSegmentedControl` / `NSPopUpButton` 控件；`./scripts/bundle-app.sh` 零警告生成最新 `dist/HarmonyMerge.app`；`--verify-phase2`、`--verify-phase3`、`--verify-phase4`、`--verify-phase5` 与 `--verify-themes` 全量通过；逐张视觉复核主窗口、查找替换栏、命令面板、新建比对弹窗、风险确认弹窗、Dry Run 弹窗、Git 弹窗及设置 CLI 页，修复了分段槽拉伸、徽章紧贴、快捷键胶囊宽度与 Level-3 警示色 4 处微细节后二次复测全过；对实机运行中的 `HarmonyMerge.app`（PID `15533`）执行原生窗口截屏，亲眼确认左上角红黄绿三颗交通灯与右侧标签栏 0px 精准水平居中。
- 2026-12-03 15:52：`./scripts/bundle-app.sh` 零警告打包新版 `dist/HarmonyMerge.app`；`--verify-themes`、`--verify-phase3`、`--verify-phase4`（修复无界面提前退出后全量 6 项通过）与 `--verify-phase5` 全部通过；逐张视觉复核 13 张实机截图（4 套主题浅/深色、色觉障碍、命令面板、新版设置窗口、三路合并深/浅色、目录比对、十六进制比对、图片卷帘与像素差值高亮），全部控件与主题切换渲染清晰无错位，并已自动重启新版 `HarmonyMerge.app` 验证运行态与 IPC Socket 就绪。
- 2026-12-03 15:17：Rust 单元测试 23/23 零警告通过（新增手动对齐锚点与三路合并核心测试）；`./scripts/bundle-app.sh` 成功打包 `HarmonyMerge.app` 与 `mrg` v0.5.0；`--verify-phase5`、`--verify-phase2`、`--verify-phase3`、`--verify-phase4` 全量回归通过（含独立临时 Git 仓库提交比对、真实合并冲突 `:1:/:2:/:3:` 提取与局部 `difftool/mergetool` 注册验证，未触碰用户全局 `~/.gitconfig`）；逐张视觉复核 5 张第五阶段实机截图，发现并修复了 `NSSplitView` 嵌套在 `NSStackView` 内导致窗体下方空白与深色三栏分隔线泛白 2 处布局问题，二次复测零告警且满屏清晰通过。

- 2026-12-03 14:32：`./scripts/bundle-app.sh` 成功生成含新图标的 `dist/HarmonyMerge.app`；`--verify-phase2`、`--verify-phase3`、`--verify-phase4` 与新增 `--verify-themes` 全部通过；逐张视觉复核 4 套主题（浅/深色）、空白粘贴引导页、4 主题设置卡片与色觉障碍模式实机渲染截图，并在复核中发现并修复了顶栏主题胶囊名称未随临时切换同步、右侧接缝竖条切断连接带及设置页留白偏大 3 处细节后复测通过。
- 2026-12-03 13:51：Rust 单测 19/19 通过；`./scripts/bundle-app.sh` 成功编译 `HarmonyMerge` 与 `mrg` CLI、生成 `AppIcon.icns` 并完成本地签名输出 `dist/HarmonyMerge.app`；`--verify-phase2`、`--verify-phase3` 与 `--verify-phase4` 三套自动化验收全部通过；6 张 Phase 4 实机渲染截图亲自视觉复核通过，并修复了长路径撑宽窗口、图片画布缺少 `wantsLayer` 导致顶栏白屏、命令面板材质对比度、设置页分段栏与多标签页顶栏截断 5 处视觉细节；完成 `mrg` 与运行中 `HarmonyMerge.app` 的真实 Unix Socket IPC 联调。
- 2026-12-03 10:55：第一阶段 Spike A & B 实测全过线（100k--1M 行滚动 p99 5.31--7.70 ms、中文 IME p99 4.59 ms、扁平 C ABI 10 万 hunk 传递 0.28 ms 对比 UniFFI 169.13 ms 提速 606x、50MB+50MB 稳态 RSS 2.22x / 峰值 2.31x）。
