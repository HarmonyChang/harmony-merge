# harmony-merge 项目规范

## 项目定位与核心功能

HarmonyMerge 是一款面向 macOS 14 Sonoma+（Apple Silicon）的原生文本与目录比对合并工具，对标 Araxis Merge，采用 Swift / AppKit（Core Text + `NSTextInputClient` + `CAShapeLayer`）壳层加 Rust 核心引擎（`ropey` + `imara-diff` + `similar` + `tree-sitter` + `ignore` + `blake3`）。

- 文本比对与双向合并：统一文本缓冲区输入、填充行对齐、连接带合并箭头、Minimap、双侧直接编辑与实时增量重算
- 目录比对与批量同步：分层比对、`.gitignore` / glob 过滤、Dry Run 明细预览与安全批量执行
- 原生 macOS 分发与集成：非沙盒 Developer ID 签名公证、GitHub Releases 自动更新、Finder 服务与 `mrg` CLI

## 核心目录结构

```text
harmony-merge/
├── rust/                  # Rust 核心 Workspace（harmony-merge-core、FFI 桥接、基准测试）
├── macos/                 # macOS 原生 SwiftPM / AppKit 工程（Core Text 虚拟化视图与 Spike 原型）
└── docs/                  # 现行正式文档
    ├── product/           # 产品与技术规格（SPEC.md）
    ├── design/            # 静态参考设计稿
    └── architecture/      # 架构决策与 Spike 实测报告
```

## 文档入口

- 项目说明与使用手册：`README.md`
- 当前进度与验证快照：`ROADMAP.md`
- 产品与技术规格真源：`docs/product/SPEC.md`
- 参考设计稿：`docs/design/`
- Spike 与架构结论：`docs/architecture/`

## 约定与注意事项

- 唯一内存真源：Rust `ropey::Rope` 持有文本缓冲，禁止对可编辑文件使用持久 `mmap`（规避外部截断引发 `SIGBUS`），Tree-sitter 增量解析统一留在 Rust 侧。
- 原生 UI 栈：文本主视图锁定 AppKit `NSView` + Core Text（`CTLine` / `CTTypesetter`）+ `NSTextInputClient` + `NSTextInsertionIndicator` + `CAShapeLayer`，不引入第三方编辑器控件，不使用自定义 TextKit 2 `NSTextContentManager`。
- 合并与保存解耦：单块与全文合并仅改目标侧内存缓冲区，原子写盘、互斥备份（废纸篓或 `.bak`）与外部修改检测仅在保存动作执行。
- 快捷键防冲突：`⌃⌥↑/↓` 导航差异，`⌃⌥→/←` 合并块，保留 `⌥←/⌥→` 按词移动与 `⌘↑/⌘↓` 文档首尾跳转。
- 分发模式：非沙盒 Developer ID 直发，不使用 App Sandbox 与 `security-scoped bookmark`。
- 本地安装与临时 `.app` 清理原则：**本机只保留 `/Applications/HarmonyMerge.app` 一份正式安装的 App**。每次开发、UI 精修或修复完成验证后，必须使用 `./scripts/bundle-app.sh --install` 原子替换 `/Applications/HarmonyMerge.app`、自动清理 `dist/` 及开发过程产生的临时/缓存 `.app`，并重启 `/Applications/HarmonyMerge.app` 供直接体验（`./scripts/bundle-app.sh` 无参模式仅留作 CI 构建使用，本地验证后须清理 `dist/` 临时 `.app`）。

## 项目红线

- 第 3 级高危确认（目标侧有未保存编辑、保存时磁盘已被外部修改、目录同步含删除）禁止提供「不再询问」关闭项，且禁止将回车 `↩` 绑定为默认覆盖确认。
- 目录批量同步执行前必须生成 Dry Run 明细清单，不得静默删除或覆盖磁盘文件。

## 常用命令与验证

确保 PATH 包含 `~/.cargo/bin`，编译 Rust 核心与运行单元测试：

```bash
export PATH="$HOME/.cargo/bin:$PATH"
cargo test --manifest-path rust/Cargo.toml
```

生成 / 更新静态库并构建 macOS Swift 工程：

```bash
export PATH="$HOME/.cargo/bin:$PATH"
./scripts/build-rust.sh
swift build --package-path macos
```

本地打包安装到 `/Applications/HarmonyMerge.app`、清理临时 `.app` 并重启（日常开发交付标准命令）：

```bash
./scripts/bundle-app.sh --install
```

阶段一基准校验（Spike B + Spike A）：

```bash
export PATH="$HOME/.cargo/bin:$PATH"
cargo run --release --manifest-path rust/Cargo.toml --bin spike-b-bench
./scripts/build-rust.sh --release && swift run --package-path macos HarmonyMerge --bench-spike-a
```
