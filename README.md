<div align="center">

<img src="macos/Resources/AppIcon-1024.png" width="112" height="112" alt="HarmonyMerge Icon" />

# HarmonyMerge

**面向 macOS（Apple Silicon）的原生文本、目录与三路比对合并工具**

简体中文 | [English](README.en.md)

[![Platform](https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-007AFF?style=flat-square&logo=apple&logoColor=white)](https://github.com/HarmonyChang/harmony-merge)
[![Frontend](https://img.shields.io/badge/Swift%206-AppKit%20%2B%20Core%20Text-F05138?style=flat-square&logo=swift&logoColor=white)](macos/)
[![Core](https://img.shields.io/badge/Rust-Core%20Engine-DEA584?style=flat-square&logo=rust&logoColor=black)](rust/)
[![Version](https://img.shields.io/badge/Version-v0.5.0-2563EB?style=flat-square)](CHANGELOG.md)
[![License](https://img.shields.io/badge/License-MIT-10B981?style=flat-square)](LICENSE)

</div>

---

**HarmonyMerge** 是一款专为 **macOS 14 Sonoma+（Apple Silicon）** 打造的原生代码、文本与目录比对合并工具，对标 Windows 平台的 Araxis Merge。项目采用 **Rust 核心引擎 + 纯原生 AppKit / Core Text 虚拟化视图** 架构，零 Electron、零第三方编辑器控件，追求十万行大文件的丝滑响应、现代克制的视觉美学与零误覆盖的安全合并体验。

## 界面预览

| 极光冰蓝 · 浅色（二路文本比对） | 极光冰蓝 · 深色（二路文本比对） |
| :---: | :---: |
| ![二路文本比对浅色](docs/images/text-diff-light.png) | ![二路文本比对深色](docs/images/text-diff-dark.png) |

| 三路合并（LOCAL / BASE / REMOTE + 底部可编辑结果） | 目录比对与 Dry Run 安全同步 |
| :---: | :---: |
| ![三路合并工作区](docs/images/three-way-merge-dark.png) | ![目录比对视图](docs/images/dir-diff-dark.png) |

---

## 核心特性

### 1. 高性能二路文本比对与双向合并
- **多来源统一缓冲**：支持磁盘文件、Finder 拖放，以及随时可开的「文本粘贴比对（`⌘⇧V`）」（会话自动持久化，重启即恢复，标题可点击重命名）。
- **算法与编码精准探测**：基于 Rust `ropey::Rope` 单一内存真源、`imara-diff`（默认 `Histogram`，超 20 万行自动切 `Myers`）、可见区懒算 `similar` 行内差异（单行超 4,000 字符自动熔断）与后台异步 `tree-sitter` 增量语法高亮（Java / Python / JSON / YAML / SQL / Markdown）；自动识别 UTF-8 / GBK / UTF-16 BOM 及 `CRLF / LF` 行尾差异。
- **双布局与高效交互**：支持并排与上下堆叠双布局、填充行 1:1 锁定同步滚动、可点击弧形连接带（`ConnectorRibbon`）、20px 可拖拽缩略图（`Minimap`）、不可见空白符（`¶`）、自动软换行、忽略规则（空白 / 大小写 / 换行符 / 正则）与文件内正则查找替换（`⌘F` / `⌘⌥F`）。
- **安全解耦与三级风险确认**：所有单块 / 行级 / 选中行 / 全文合并仅修改内存缓冲区，保存动作统一执行原子写盘、权限保留、磁盘外部变更检测与互斥备份（系统废纸篓或 `.bak`）；涉及覆盖未保存编辑、磁盘外部修改或镜像删除时强制触发 Level-3 琥珀色警示确认（默认焦点落于「取消」，禁止回车 `↩` 误确认，不可关闭）。

### 2. 三路合并（Three-Way Merge）与手动对齐锚点
- **专业三路合并工作区（`⌘⇧M`）**：顶部三栏同步滚动（`LOCAL · Ours` / `BASE · 祖先` / `REMOTE · Theirs`）+ 底部可拖拽调高、原生 `NSTextInputClient` 可编辑 `MERGED` 结果面板（亦支持块级弹窗编辑）。
- **冲突自动与手动解决**：Rust 三路引擎自动无痛合并单侧及双侧一致变更，真实冲突块采用高辨识度冲突紫（星云紫主题自动切换暖橙，无障碍模式附块首 `!` 标记）；支持冲突上下跳转、采左 / 采右 / 左+右 / 留基线 / 批量解决、协同撤销重做（`⌘Z / ⌘⇧Z`），未解决冲突保存强制触发 Level-3 拦截。
- **手动对齐锚点（Synchronization Links）**：在二路比对中可通过右键菜单或 `⌃⌥L` 将左右任意两行强行对齐，Rust 核心按锚点分区重算差异并自动拦截交叉锚点，行号区与连接带同步渲染虚线标尺与可点击菱形徽章。

### 3. 目录树比对与 Dry Run 安全批量同步
- **macOS 原生文件系统语义**：基于 Rust `ignore` 并行遍历，默认遵循 `.gitignore` 并预置排除 `node_modules`、`target`、`.git`、`.idea`、`__pycache__`、`.DS_Store`（支持自定义 Glob）；默认**不跟随符号链接**（直接对比目标路径并标注 `↗`）、Unicode NFC 归一化处理 NFD/NFC 同名差异、APFS 大小写不一致显式标红 `Aa`。
- **三层比对与强制 Dry Run**：支持「大小 + 修改时间」「`blake3` 内容哈希」与「按文本忽略规则二次校验」三层策略；提供 4 种同步方向/镜像模式，执行前必须经由 Dry Run 预览清单确认，删除与覆盖备份均入系统废纸篓，写入采用单文件原子替换并生成可追溯执行报告；双击条目就地钻取文件比对标签页。

### 4. Git 仓库深度集成与 `mrg` CLI
- **内置 Git 比对面板（`⌘⇧G`）**：自动识别仓库与分支，支持**工作区 vs 历史提交**（单文件或整仓目录比对）、**任意两次 Commit 互比**，以及自动列出未解决冲突文件并一键提取 `:1:` / `:2:` / `:3:` 阶段直达三路合并。
- **一键注册 `difftool / mergetool`**：偏好设置（`⌘,` → CLI 与系统集成）支持一键写入 / 取消全局 Git 配置；内置命令行工具 `mrg` 通过本地 Unix Domain Socket IPC（`0600` 权限）唤起主应用，完整支持 `--wait` 与 `--merge` 并遵循 `git mergetool trustExitCode` 退出码契约。
- **Finder 服务与 Dock 拖放**：支持在 Finder 选中双文件/双目录后通过右键「服务 → 使用 HarmonyMerge 比对」打开，或直接拖放到 Dock 图标。

### 5. 多模态扩展视图、报告导出与现代科技风 UI
- **二进制与图片比对**：含 NUL 字节的二进制文件自动切换 16 字节虚拟化只读十六进制比对视图；PNG / JPEG / WebP / HEIC / GIF / TIFF / BMP 自动进入图片比对，支持**并排对比**、**可拖拽卷帘滑块**与**逐像素 RGBA 差值高亮**。
- **多格式报告导出**：支持导出独立自包含 **HTML 报告（`⌘⇧E`）**、**Markdown 报告** 与标准 **Unified Diff Patch（`.diff`）**。
- **4 套内置主题 × 浅/深色 + 色觉无障碍**：内置**极光冰蓝（默认）**、**经典柔和**、**星云紫韵**与**暖阳森木** 4 套主题，并独立提供色觉障碍无障碍模式（蓝 / 橙配色 + 块首 `+ / − / ~` 形态标记）；统一 38pt 扁平科技风顶栏（精准水平居中交通灯、支持双击标题栏最大化）、`⌘K` 命令面板、自定义快捷键录制以及零依赖 GitHub Releases 自动更新与版本日志窗口。

---

## 性能实测

第一阶段架构验证实测数据（Apple Silicon macOS，详细方法与原始结果见 [Spike A & B 实测报告](docs/architecture/2026-12-03-phase1-spike-report.md)）：

| 基准项 | 实测结果 | 目标基线 |
| --- | --- | --- |
| 10 万 -- 100 万行虚拟化滚动帧耗时（p99） | **5.31 -- 7.70 ms** | < 8.3 ms（ProMotion 120Hz） |
| 连续中文拼音 IME 键入帧耗时（p99） | **4.59 ms** | < 16.6 ms |
| 10 万 hunk 跨 Rust / Swift 传递耗时 | **0.28 ms**（扁平 C ABI，较 UniFFI 提速 606×） | < diff 耗时 5% |
| 50 MB + 50 MB 大文件稳态 / 峰值内存 | **2.22× / 2.31×** 文件总大小 | ≤ 3× / 4× |

---

## 环境要求与从源码构建

### 运行与构建环境
- **设备架构**：Apple Silicon Mac（`arm64`）
- **操作系统**：macOS 14 Sonoma 或更高版本
- **编译工具**：Xcode 16+ / Swift 6、Rust stable（`aarch64-apple-darwin`）

### 克隆、测试与一键安装

```bash
# 1. 克隆仓库
git clone https://github.com/HarmonyChang/harmony-merge.git
cd harmony-merge

# 2. 运行 Rust 核心单元测试（23 项）
export PATH="$HOME/.cargo/bin:$PATH"
cargo test --manifest-path rust/Cargo.toml

# 3. 编译打包并安装到 /Applications/HarmonyMerge.app（自动清理临时 dist/ 并启动）
./scripts/bundle-app.sh --install
```

> 若仅需在本地或 CI 中生成未安装的 `.app` 包（输出至 `dist/HarmonyMerge.app`），运行 `./scripts/bundle-app.sh` 即可。

### 配置 `mrg` 命令行与 Git 集成

安装到 `/Applications/HarmonyMerge.app` 后，可按需软链 `mrg` 至全局路径，或直接在应用内打开「偏好设置（`⌘,`）→ CLI 与系统集成」一键配置：

```bash
# 1. 软链 mrg CLI 到全局 PATH
sudo ln -sf "/Applications/HarmonyMerge.app/Contents/MacOS/mrg" /usr/local/bin/mrg

# 2. 命令行日常用法（自动识别文件 / 目录 / 图片 / 二进制）
mrg /path/to/left /path/to/right
mrg --wait "$LOCAL" "$REMOTE"
mrg --wait --merge "$BASE" "$LOCAL" "$REMOTE" "$MERGED"

# 3. 注册为全局 git difftool 与 mergetool
git config --global diff.tool harmony
git config --global difftool.harmony.cmd '"/Applications/HarmonyMerge.app/Contents/MacOS/mrg" --wait "$LOCAL" "$REMOTE"'
git config --global merge.tool harmony
git config --global mergetool.harmony.cmd '"/Applications/HarmonyMerge.app/Contents/MacOS/mrg" --wait --merge "$BASE" "$LOCAL" "$REMOTE" "$MERGED"'
git config --global mergetool.harmony.trustExitCode true
```

---

## 常用快捷键

核心快捷键均支持在「偏好设置（`⌘,`）→ 快捷键」中实时录制自定义，并刻意保留 macOS 文本编辑肌肉记忆（`⌥← / ⌥→` 按词移动、`⌘↑ / ⌘↓` 首尾跳转）：

| 快捷键 | 功能说明 |
| --- | --- |
| `⌘K` | 打开命令面板（中英文模糊检索全部操作） |
| `⌘N` | 打开新建比对页（目录 / 文件 / 文本粘贴 + 最近收藏 `⌘1~⌘4`） |
| `⌘⇧D` / `⌘⇧V` | 直接新建目录比对 / 文本粘贴比对 |
| `⌘⇧M` / `⌘⇧G` | 打开三路合并文件选择 / Git 仓库比对与冲突解决 |
| `⌃⌥↑` / `⌃⌥↓` | 跳转到上一处 / 下一处差异（兼容 `⇧F7` / `F7`） |
| `⌃⌥→` / `⌃⌥←` | 合并当前差异块到右侧 / 左侧（仅修改内存缓冲区） |
| `⌃⌥L` | 在左右当前光标行建立手动对齐锚点 |
| `⌘F` / `⌘⌥F` | 文件内查找 / 查找与替换（支持正则） |
| `⌘S` / `⌘⌥S` | 保存当前焦点侧 / 保存两侧（原子写盘 + 备份） |
| `⌘Z` / `⌘⇧Z` | 协同撤销 / 重做 |
| `⌘R` / `⌘⇧E` | 重新比对 / 导出 HTML 比对报告 |
| `⌘,` | 打开偏好设置（主题 / 快捷键 / CLI & Git / 关于与更新） |

---

## 项目目录结构

```text
harmony-merge/
├── rust/
│   ├── Cargo.toml                     # Rust Workspace 配置
│   └── harmony-merge-core/            # Diff / 三路合并 / 目录遍历 / 高亮 / 安全 I/O 核心库与 C ABI
├── macos/
│   ├── Package.swift                  # SwiftPM 工程（HarmonyMerge 主应用 + mrg CLI）
│   ├── Resources/                     # 应用图标源图与 Hardened Runtime 权限文件
│   └── Sources/
│       ├── HarmonyMerge/              # AppKit + Core Text 虚拟化视图、科技风控件、主题、Git 与更新器
│       └── mrg/                       # mrg 命令行客户端（Unix Domain Socket IPC）
├── scripts/
│   ├── build-rust.sh                  # 编译 Rust 静态库并生成 UniFFI / C ABI 桥接产物
│   └── bundle-app.sh                  # 生成 .icns、打包签名，支持 --install 安装并清理临时产物
├── docs/
│   ├── product/SPEC.md                # 产品与技术规格说明书
│   ├── architecture/                  # 第一阶段 Spike A & B 性能实测结论报告
│   ├── design/                        # 静态参考设计稿与品牌 Logo 方案
│   └── images/                        # 应用实机截图
├── .github/workflows/release.yml      # macOS ARM64 自动化测试、签名公证打包工作流
├── AGENTS.md                          # 工程规范与安全红线
├── CHANGELOG.md                       # 版本变更记录
├── ROADMAP.md                         # 阶段进度与验证记录
└── LICENSE                            # MIT 开源协议
```

---

## Harmony 开源产品矩阵

- **[HarmonyMerge](https://github.com/HarmonyChang/harmony-merge)** -- macOS 原生文本、目录与三路比对合并工具（Rust + AppKit Core Text）
- **[HarmonyTerm](https://github.com/HarmonyChang/harmony-term)** -- macOS 原生 SSH 终端、SFTP 文件管理与远程编辑器客户端
- **[HarmonyDroid](https://github.com/HarmonyChang/harmony-droid)** -- macOS 原生 Android USB MTP 与无线高速文件传输管理工具
- **[HarmonyParity](https://github.com/HarmonyChang/harmony-parity)** -- 面向 MySQL / PostgreSQL / Oracle / Redis 的同构数据库结构对比与数据同步工具

---

## 延伸文档与开源协议

- [版本更新记录（CHANGELOG）](CHANGELOG.md)
- [项目进度与验证快照（ROADMAP）](ROADMAP.md)
- [产品与技术规格（SPEC）](docs/product/SPEC.md)
- [第一阶段性能实测报告（Spike A & B）](docs/architecture/2026-12-03-phase1-spike-report.md)

本项目基于 **[MIT License](LICENSE)** 开源，欢迎提交 Issue 与 Pull Request。
