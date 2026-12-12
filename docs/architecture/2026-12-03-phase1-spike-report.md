# 第一阶段前置验证（Spike A & B）实测结论报告

- **日期**：2026-12-03（北京时间）
- **测试环境**：Apple M1 Pro（`arm64`）、macOS 27.2.1、Xcode 27.2 / Swift 6.4.2、Rust 1.100.1（`aarch64-apple-darwin`，Release 构建）
- **总体结论**：**验证项 A 与验证项 B 全部通过预设退出线，第一阶段架构闭环成立，可正式进入第二阶段。**

---

## 1. 验证项 A：Core Text 虚拟化文本视图、编辑态与连接带同步重绘

### 1.1 实现方案

- 文本渲染：`AppKit NSView` + Core Text（`CTLine` / `CTTypesetter`）逐行虚拟化，视口有界 LRU 缓存（上限 256 行），单行超过 2,000 字符水平截断绘制；填充行 1:1 统一虚拟行对齐；软换行使用 Fenwick 树（`RowHeightIndex`）维护累计行高。
- 连接带：独立 `ConnectorRibbonView`（纯 `CAShapeLayer` 贝塞尔路径 + 矢量合并箭头），通过块表二分定位（O(log H)）仅绘制可见区间 hunk。
- 编辑态：`NSTextInputClient` + `interpretKeyEvents(_:)` + macOS 14+ `NSTextInsertionIndicator`，键入直接写入 Rust `Rope`（微秒级），大文件后台异步重算并带取消令牌。
- 埋点：`os_signpost` 覆盖 `DiffTextView.draw`、`RustBridge.fetchViewport`、`ConnectorRibbon.update`、`ScrollSync` 与 `DiffTextView.keyDown`。

### 1.2 实测数据（`./macos/.build/release/HarmonyMerge --bench-spike-a`）

测试集包含单行 ~50,000 字符压缩 JSON、混合 CRLF/LF、大量中文与 Emoji；每档执行 80 帧全文档滚动（含跳至压缩 JSON 行与跳至末尾）+ 3 档窗口宽度缩放：

| 测试场景 | 打开至首屏可交互 | 帧耗时 p50 | 帧耗时 p95 | 帧耗时 p99 | 连接带单帧处理块数 | 进程 RSS |
|---|---:|---:|---:|---:|---:|---:|
| 100k 行 @ 1% 变更（固定行高） | 114.3 ms | 4.60 ms | 5.20 ms | 5.31 ms | ≤ 2 / 1,009 | 261.6 MB |
| 100k 行 @ 10% 变更（含 JSON / 中文 / Emoji / CRLF） | 106.8 ms | 4.59 ms | 5.41 ms | 5.75 ms | ≤ 6 / 7,585 | 290.4 MB |
| 100k 行 @ 30% 变更（固定行高） | 102.1 ms | 4.47 ms | 5.56 ms | 6.14 ms | ≤ 7 / 13,600 | 319.5 MB |
| 100k 行 @ 10% 变更（开启软换行 + Fenwick 树） | 104.1 ms | 4.20 ms | 5.26 ms | 5.93 ms | ≤ 7 / 7,585 | 338.8 MB |
| 500k 行 @ 10% 变更（固定行高） | 653.7 ms | 4.58 ms | 5.34 ms | 6.13 ms | ≤ 5 / 38,301 | 518.5 MB |
| 1M 行 @ 10% 变更（固定行高） | 1,300.8 ms | 4.71 ms | 5.59 ms | 7.70 ms | ≤ 5 / 76,178 | 778.1 MB |

- **中文 IME 实测**（100k 行文档连续 20 次 `setMarkedText("ni'hao")` -> `firstRect(forCharacterRange:)` -> `insertText("你好")` + 重绘）：
  - p50 = **3.76 ms**，p99 = **4.59 ms**，`candidateRect = VALID`。
- **视觉实机验收**：浅色与深色实机渲染截图已人工核验，三层差异高亮、斜纹填充行、Tree-sitter 语法配色、聚焦块高亮与连接带矢量箭头均符合 `SPEC.md` 3.2 规范。

### 1.3 验证项 A 判定

- 滚动与缩放 p99 帧耗时在 100k--1M 行区间全部保持在 **5.31--7.70 ms**，不仅远低于 60fps（16.6 ms）通过线，亦全部低于 ProMotion 120Hz（8.3 ms）目标线。
- 10 万行打开耗时 **102--114 ms**，远低于 1 秒退出线。
- 连接带单帧仅处理 2--7 个可见块，O(log H) 二分生效；Swift 侧视图缓存固定上限 256 行，不随总行数增长。
- **结论：通过，无需启用任何性能退路。**

---

## 2. 验证项 B：Rust 与 Swift 跨边界传递开销、内存与并发正确性

### 2.1 Swift <-> Rust 跨边界对比（100,000 Hunks）

| 通道方式 | diff + init 耗时 | 10 万 Hunk 传递耗时 | 占 diff 耗时比例 | 60 行视口单帧耗时 | Checksum 校验 |
|---|---:|---:|---:|---:|---|
| UniFFI `Vec<Record>` | 356.63 ms | **169.13 ms** | **47.42%**（超 5% 红线） | 0.379 ms/frame | 一致 |
| 扁平 C ABI（指针直读 `HmFlatHunk` + 打包视口批次） | 340.88 ms | **0.28 ms** | **0.08%**（提速 **606.3x**） | **0.092 ms/frame** | 一致 |

**明确架构决策**：按 `SPEC.md` 第 6 节既定判据，**热路径（diff 块数组、可见视口批量行文本与高亮区间、增量编辑）正式定型为手写扁平 C ABI**；低频配置、目录管理与元数据接口保留 UniFFI。

### 2.2 50 MB + 50 MB（96.21 MB 合计）四段计时与内存隔离实测

使用独立进程配合 `/usr/bin/time -l` 实测（流式 `Rope::from_reader` 读取 UTF-8，避免双份整文件临时拷贝）：

| 阶段 | 耗时 | 进程 RSS | 说明 |
|---|---:|---:|---|
| 初始基线 | -- | 2.11 MB | 干净进程 |
| Stage 1：读取与解码入 `Rope` | 64.4 ms | 112.12 MB | 流式 UTF-8 入 Rope |
| Stage 2：行级 Diff + 会话初始化 | 558.2 ms | 213.30 MB | 670,311 逻辑对齐行，51,577 hunks，Tree-sitter 自动降级 |
| Stage 3：首屏 60 行视口（含懒算行内 diff） | 0.25 ms | **213.38 MB（2.22x）** | 稳态 RSS 低于 2.5--3x 红线 |
| Stage 4：可见行 UTF-8 -> UTF-16 转换 | **0.51 μs/frame** | -- | 200 次迭代均摊，开销可忽略 |
| `/usr/bin/time -l` 峰值内存（peak memory footprint） | -- | **222.27 MB（2.31x）** | 远低于 4x 峰值红线 |

- **释放说明**：关闭 Session 后进程即时 RSS 为 `191.78 MB`（macOS `libmalloc` 延迟归还空闲页给内核所致，未出现泄漏；第二阶段可在标签页关闭释放超大缓冲区时结合 `malloc_zone_pressure_relief` 进一步回收物理页）。

### 2.3 算法与并发编辑实测新发现（已落地修复）

1. **`imara-diff` Histogram 在高密度唯一小块下的 O(H×N) 退化**：实测 400k 行 / 100k 均布唯一小块场景下，`imara-diff 0.2` 的 `Histogram` 耗时 **55.95 s**，而同输入下 `Myers` 仅需 **265.9 ms**（快 210x）。常规 100k 行（1% / 10% / 30%）两者均为 **65--73 ms**。
   - **决策落地**：常规源码默认 `Histogram` 保持最佳重构对齐可读性；当双侧总行数超过 **200,000 行**（`HISTOGRAM_AUTO_FALLBACK_TOTAL_LINES`）时自动切换 `Myers` 规避最坏退化，并保留用户手动切换选项。
2. **Tree-sitter 同步重算阻塞快编**：初版在 `apply_incremental_edit` 中同步跑 Tree-sitter 解析导致 50 次并发快编耗时 31.3 s；改为「键入线程仅改 `Rope` + `tree.edit`（均耗时 **1.0 μs**），后台线程携带 `AtomicBool` 取消令牌与 80 ms 单次超时保护异步重算」后，50 次并发快编总收敛耗时降至 **104.2 ms**，`committed = 1`、`cancelled = 49`，零旧结果覆盖新结果。

---

## 3. 遗留限制与下一阶段交接

- 当前 Spike A 帧耗时为实机离屏 / 窗口同步绘制实测（含完整 Core Text 排版、Rust FFI 拉取与 `CAShapeLayer` 路径更新），尚未做真机 120Hz 触控板长时间人工拖滚的 Instruments Core Animation Hitches 录屏，可在第二阶段补跑一次交互式录屏复核。
- 第一阶段所有退出标准已达标，下一阶段直接进入 **第二阶段：文本比对完整体验**（Minimap、双向块级/行级合并、协同撤销栈、查找替换、原子保存与外部修改检测、粘贴模式、三级提示）。
