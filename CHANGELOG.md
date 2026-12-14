# Changelog

本文档记录 **HarmonyMerge** 的主要版本演进，版本号遵循语义化版本规范（Semantic Versioning）。

## [0.5.1] - 2026-12-14

### 新增与优化
- **跨屏 Shift 选区与全套键盘选区**：双向文本比对与三路合并全面支持 `Shift + Click` 跨屏扩展选区，完整支持 `⇧↑/↓/←/→`、`⌥⇧←/→`（按词）、`⌘⇧←/→`（行首/行尾）、`⌘⇧↑/↓`（文档首/尾）、`⇧PageUp/PageDown`（按屏）并自动滚动跟随视口；按 `ESC` 一键取消选区。
- **拖拽边缘自动滚屏与行号槽选行**：鼠标拖出视口边缘时以 60Hz 平滑加速滚屏并同步扩展选区（含鼠标左键按下态保护）；支持双击选词、三击选整行以及行号槽单击 / `Shift + Click` / 拖拽整行连选；只读模式同样保留低饱和度光标指示选区起点。
- **快捷复制与状态反馈**：右键菜单不再破坏已有选区，新增「复制选中内容（N 行）」「复制当前行」「复制当前差异块」「复制左/右侧全文」「全选」；左右路径栏新增一键复制整侧全文图标按钮，状态栏实时显示 `已选 N 行` 并在复制后弹出 2 秒轻量 Toast。

### 修复
- 重写多行选区复制逻辑：按首行起始列与末行结束列精确裁切、自动跳过对侧空占位行，改为 4,096 行分块拉取彻底消除原有 5,000 行截断上限，同时修复离屏单行选区无法复制的问题。

## [0.5.0] - 2026-12-03

### 新增
- **三路合并（Three-Way Merge）**：Rust 新增 `merge3.rs` / `merge3_cabi.rs` 引擎，自动合并单侧及双侧一致变更；macOS 侧新增顶部三栏同步 Core Text 视图（`LOCAL / BASE / REMOTE`）+ 底部可拖拽调高、支持 `NSTextInputClient` 直编的 `MERGED` 结果面板，提供冲突紫专用色、单块/批量解决、协同撤销重做与未解冲突 Level-3 保存拦截。
- **手动对齐锚点（Synchronization Links）**：Rust 新增 `compute_line_diff_with_sync_links` 分区对齐算法（自动拦截交叉锚点），支持通过右键菜单或 `⌃⌥L` 建立任意行对齐锚点，行号区与连接带同步绘制虚线标尺与可点击菱形徽章。
- **Git 仓库深度集成**：新增 `GitService.swift` 与 `GitCompareSheetController.swift`（`⌘⇧G`），支持工作区 vs 历史提交、任意双提交互比、冲突文件 `:1:/:2:/:3:` 一键直达三路合并；偏好设置支持一键注册/取消全局 `git difftool` 与 `git mergetool`；`mrg` CLI 支持 `--wait --merge` 与 `trustExitCode` 退出码契约。
- **品牌图标、4 套主题色系与现代科技风 UI**：换装「极光双流汇合」原生 `.icns` 应用图标；新增 4 套全适配浅/深色内置主题（极光冰蓝 / 经典柔和 / 星云紫韵 / 暖阳森木）；新建 `ModernUIControls.swift` 全面淘汰旧式 3D 原生按钮与分段控件，主窗口实现 38pt 顶栏交通灯 0px 精准水平居中与标题栏空白处双击最大化。
- **应用介绍与 GitHub Releases 自动更新**：新增零依赖 `AppUpdateService.swift`（语义化版本比较、GitHub Releases 检测、流式下载、`CryptoKit` SHA-256 与 `codesign` 校验、原子替换升级重启）及双分页 `AboutAndUpdateWindowController.swift`，全面接入菜单栏、偏好设置（`⌘,`）与命令面板（`⌘K`）。
- **本地安装脚本升级**：`scripts/bundle-app.sh` 新增 `--install` 模式，支持原子替换 `/Applications/HarmonyMerge.app`、自动清理临时 `dist/` 目录并重启应用。

### 优化与修复
- 统一全仓库产品与包名为无空格的 `HarmonyMerge`（Bundle ID：`com.harmonychang.harmony-merge`）。
- 优化 `⌘K` 命令面板与 `⌘F` 查找栏退出交互，支持任意焦点首按 `ESC` 关闭以及点击窗口外空白处自动收起。
- 修复三路合并 `NSSplitView` 嵌套布局告警、深色三栏分隔线泛白及无界面自动化验收关闭命令面板触发提前退出的问题。

## [0.4.0] - 2026-12-03

### 新增
- Spotlight 风格命令面板（`⌘K`）与原生偏好设置窗口（`⌘,`），支持实时快捷键录制与全局菜单同步。
- 二进制 16 字节虚拟化只读十六进制比对视图（`HexDiffView.swift`）与图片比对视图（`ImageDiffView.swift`，支持并排 / 卷帘滑块 / 逐像素 RGBA 差值高亮）。
- HTML / Markdown / Unified Diff Patch（`.diff`）多格式比对报告导出（`ReportExporter.swift`）。
- 独立 `mrg` 命令行工具与本地 `0600` Unix Domain Socket IPC（支持 `--wait` 阻塞）、Finder 右键服务与 Dock 拖放入口。
- 独立色觉障碍无障碍模式（蓝 / 橙语义配色 + 块首 `+ / − / ~` 形态标记）。

## [0.3.0] - 2026-12-03

### 新增
- Rust 并行目录遍历与比对引擎（`dir_diff.rs` / `dir_cabi.rs`），支持 `.gitignore` + 预置排除规则、自定义 Glob、不跟随符号链接、Unicode NFC 归一化与 APFS 大小写不一致标注。
- 大小+时间 / `blake3` 内容哈希 / 文本忽略规则三层比对策略，以及 4 种同步模式的强制 Dry Run 预览清单与单文件原子安全执行（删除与覆盖备份均入系统废纸篓）。
- `⌘N` 新建比对页、最近比对列表与星标固定（`⌘1~⌘4`）、文本/目录混合多标签页与双击钻取。

## [0.2.0] - 2026-12-03

### 新增
- 块级 / 行级 / 选中行 / 全文双向合并（严格解耦内存合并与落盘保存）、协同撤销重做栈、可点击连接带（`ConnectorRibbonView`）、20px 可拖拽 Minimap 与并排 / 上下双布局。
- 正则查找替换栏（`⌘F / ⌘⌥F`）、空白符与 Tab 宽度、忽略规则菜单、单侧只读锁、文本粘贴比对持久化、原子写盘备份、磁盘外部变更监听与三级风险确认体系。

### 修复
- 默认开启忽略 `CRLF / LF` 换行符差异并提供零正则快速路径，解决不同行尾文本粘贴比对全篇标黄问题，同时补齐跨行选区与全选原子替换接口。

## [0.1.0] - 2026-12-03

### 新增
- 确立 Rust `ropey::Rope` 单一内存真源 + `imara-diff` + 视口懒算 `similar` + 后台增量 `tree-sitter` 语法高亮与扁平 C ABI 热路径架构。
- 自研 AppKit + Core Text 逐行虚拟化比对视图与 `NSTextInputClient` 中文 IME 编辑支持，完成第一阶段 Spike A & B 性能基准验收。
