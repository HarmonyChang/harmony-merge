<div align="center">

<img src="macos/Resources/AppIcon-1024.png" width="112" height="112" alt="HarmonyMerge Icon" />

# HarmonyMerge

**Native Text, Directory & Three-Way Merge Tool for macOS (Apple Silicon)**

[简体中文](README.md) | English

[![Platform](https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-007AFF?style=flat-square&logo=apple&logoColor=white)](https://github.com/HarmonyChang/harmony-merge)
[![Frontend](https://img.shields.io/badge/Swift%206-AppKit%20%2B%20Core%20Text-F05138?style=flat-square&logo=swift&logoColor=white)](macos/)
[![Core](https://img.shields.io/badge/Rust-Core%20Engine-DEA584?style=flat-square&logo=rust&logoColor=black)](rust/)
[![Version](https://img.shields.io/badge/Version-v0.5.0-2563EB?style=flat-square)](CHANGELOG.md)
[![License](https://img.shields.io/badge/License-MIT-10B981?style=flat-square)](LICENSE)

</div>

---

**HarmonyMerge** is a native macOS file comparison, directory synchronization, and three-way merge application engineered for **macOS 14 Sonoma+ on Apple Silicon**, inspired by Araxis Merge on Windows. Powered by a **Rust core engine** and a **pure AppKit + Core Text virtualized UI** (zero Electron, zero third-party editor views), it is built for 100k+ line responsiveness, crisp modern aesthetics, and overwrite-safe merging.

## Screenshots

| Aurora Ice · Light (Side-by-Side Diff) | Aurora Ice · Dark (Side-by-Side Diff) |
| :---: | :---: |
| ![Side-by-Side Diff Light](docs/images/text-diff-light.png) | ![Side-by-Side Diff Dark](docs/images/text-diff-dark.png) |

| Three-Way Merge (LOCAL / BASE / REMOTE + Editable Output) | Directory Comparison & Safe Dry-Run Sync |
| :---: | :---: |
| ![Three-Way Merge](docs/images/three-way-merge-dark.png) | ![Directory Diff](docs/images/dir-diff-dark.png) |

---

## Key Features

### 1. High-Performance Two-Way Text Diff & Merge
- **Unified Text Buffers**: Compare disk files, drag-and-drop items, or start an instant **Paste Comparison (`⌘⇧V`)** with automatic session persistence across restarts and inline-renamable titles.
- **Rust Core Engine**: Backed by `ropey::Rope` as the single source of truth, `imara-diff` (`Histogram` by default, automatic `Myers` fallback beyond 200k lines), viewport-lazy `similar` inline word/char diffs (with a 4,000-byte single-line circuit breaker), background incremental `tree-sitter` syntax highlighting (Java, Python, JSON, YAML, SQL, Markdown), and automatic UTF-8 / GBK / UTF-16 BOM & `CRLF/LF` detection.
- **Rich Diff Navigation & Editing**: Side-by-side and stacked layouts, 1:1 synchronized filler-row scrolling, interactive Bezier connector ribbon, 20px draggable Minimap, invisible whitespace markers (`¶`), soft wrap, configurable ignore rules (whitespace, case, EOL, regex), and literal/regex Find & Replace (`⌘F` / `⌘⌥F`).
- **Decoupled Memory Merge & 3-Tier Safety Confirmations**: Every hunk, line, selection, or full-file merge modifies only the in-memory buffer. Saving performs atomic writes preserving file permissions, external disk-change detection, and mutually exclusive Trash or `.bak` backups. High-risk operations (overwriting unsaved edits, external disk changes, mirror deletions) enforce a non-dismissible Level-3 amber confirmation dialog where Cancel is focused by default and Return cannot accidentally overwrite.

### 2. Three-Way Merge & Manual Synchronization Links
- **Three-Way Merge Workspace (`⌘⇧M`)**: Synchronized three-column top view (`LOCAL` / `BASE` / `REMOTE`) paired with a resizable, directly editable `NSTextInputClient` `MERGED` output pane.
- **Smart Auto-Merge & Conflict Resolution**: Automatically resolves one-sided and identical changes; highlights true conflicts in dedicated purple (high-contrast warm orange in Nebula Violet, plus `!` shape markers in Colorblind mode); supports hunk/batch resolution (`Ours` / `Theirs` / `Both` / `Base`), collaborative undo/redo, and Level-3 unresolved-conflict save guards.
- **Manual Synchronization Links (`⌃⌥L`)**: Pin any left line to any right line via context menu or shortcut; the Rust engine partitions and recomputes diffs around anchors while rejecting crossing links, rendering dashed guide lines and clickable diamond badges in the gutter and connector ribbon.

### 3. Directory Tree Diff & Safe Dry-Run Synchronization
- **macOS-Aware Filesystem Semantics**: Parallel traversal via Rust `ignore` respecting `.gitignore` plus preset excludes (`node_modules`, `target`, `.git`, `.idea`, `__pycache__`, `.DS_Store`) and custom globs. Symlinks are **not followed by default** (comparing link targets directly with `↗`), filenames are normalized via **Unicode NFC**, and APFS case mismatches are flagged with `Aa`.
- **Layered Comparison & Mandatory Dry Run**: Compare by size + mtime, `blake3` content hash, or secondary text-ignore verification. All batch sync modes require a full Dry-Run preview sheet before execution; deletions and overwrite backups move to macOS Trash, writes use per-file atomic replacement, and double-clicking any entry drills down into its file diff tab.

### 4. Git Integration & `mrg` CLI
- **Built-in Git Comparison Sheet (`⌘⇧G`)**: Auto-detects repository and branch; supports **Working Tree vs Commit** (file or directory diff), **Commit vs Commit**, and automatic unmerged conflict discovery extracting `:1:` / `:2:` / `:3:` stages straight into Three-Way Merge.
- **One-Click `difftool / mergetool` Registration**: Register or unregister global Git tools directly from Settings (`⌘,`). The bundled `mrg` CLI communicates over a local `0600` Unix Domain Socket and supports `--wait` and `--merge` with standard `git mergetool trustExitCode` exit codes (`0` on clean resolved save, `1` otherwise).
- **Finder Services & Dock Drop**: Right-click two files/folders in Finder (`Services → Compare with HarmonyMerge`) or drop them directly onto the Dock icon.

### 5. Binary/Image Diff, Exports & Modern Native UI
- **Binary Hex & Image Diff**: Binary files containing NUL bytes open in a 16-byte virtualized read-only Hex + ASCII diff view; PNG / JPEG / WebP / HEIC / GIF / TIFF / BMP open in Image Diff with **Side-by-Side**, **Draggable Swipe**, and **Per-Pixel RGBA Diff Overlay** modes.
- **Multi-Format Report Export**: Export text or directory comparisons as standalone **HTML reports (`⌘⇧E`)**, **Markdown**, or standard **Unified Diff Patch (`.diff`)**.
- **4 Curated Themes + Accessibility**: Includes **Aurora Ice (Default)**, **Classic Soft**, **Nebula Violet**, and **Ember & Moss** (each tuned for Light & Dark modes), plus an independent Colorblind accessibility mode (Blue/Orange + `+ / − / ~` markers). Features a unified 38pt tech-styled titlebar (pixel-aligned traffic lights + double-click zoom), Spotlight-style Command Palette (`⌘K`), customizable shortcut recorder, and a zero-dependency GitHub Releases updater & changelog viewer.

---

## Verified Performance

Measured during Phase 1 architecture benchmarks on Apple Silicon macOS (see [Phase 1 Spike Report](docs/architecture/2026-12-03-phase1-spike-report.md)):

| Metric | Measured Result | Target Budget |
| --- | --- | --- |
| 100k -- 1M line virtualized scroll frame time (p99) | **5.31 -- 7.70 ms** | < 8.3 ms (ProMotion 120Hz) |
| Continuous CJK IME typing frame time (p99) | **4.59 ms** | < 16.6 ms |
| 100k hunk Rust-to-Swift transfer | **0.28 ms** (flat C ABI, 606× faster than UniFFI) | < 5% of diff time |
| 50 MB + 50 MB steady / peak RSS | **2.22× / 2.31×** input size | ≤ 3× / 4× |

---

## Requirements & Build From Source

### Prerequisites
- **Hardware**: Apple Silicon Mac (`arm64`)
- **OS**: macOS 14 Sonoma or newer
- **Toolchain**: Xcode 16+ / Swift 6, Rust stable (`aarch64-apple-darwin`)

### Clone, Test & Install

```bash
# 1. Clone repository
git clone https://github.com/HarmonyChang/harmony-merge.git
cd harmony-merge

# 2. Run Rust core unit tests (23 tests)
export PATH="$HOME/.cargo/bin:$PATH"
cargo test --manifest-path rust/Cargo.toml

# 3. Build, bundle, sign, install to /Applications/HarmonyMerge.app & launch
./scripts/bundle-app.sh --install
```

> To build a standalone bundle at `dist/HarmonyMerge.app` without installing (e.g., for CI), run `./scripts/bundle-app.sh`.

### CLI (`mrg`) & Git Tool Setup

```bash
# 1. Symlink mrg CLI into PATH
sudo ln -sf "/Applications/HarmonyMerge.app/Contents/MacOS/mrg" /usr/local/bin/mrg

# 2. Everyday CLI usage
mrg /path/to/left /path/to/right
mrg --wait "$LOCAL" "$REMOTE"
mrg --wait --merge "$BASE" "$LOCAL" "$REMOTE" "$MERGED"

# 3. Configure as global git difftool and mergetool
git config --global diff.tool harmony
git config --global difftool.harmony.cmd '"/Applications/HarmonyMerge.app/Contents/MacOS/mrg" --wait "$LOCAL" "$REMOTE"'
git config --global merge.tool harmony
git config --global mergetool.harmony.cmd '"/Applications/HarmonyMerge.app/Contents/MacOS/mrg" --wait --merge "$BASE" "$LOCAL" "$REMOTE" "$MERGED"'
git config --global mergetool.harmony.trustExitCode true
```

---

## Keyboard Shortcuts

Core shortcuts are customizable in **Settings (`⌘,`) → Shortcuts**, preserving native macOS text navigation (`⌥← / ⌥→`, `⌘↑ / ⌘↓`):

| Shortcut | Action |
| --- | --- |
| `⌘K` | Command Palette (fuzzy search all commands) |
| `⌘N` | New Comparison sheet (Directory / File / Paste + pinned recents `⌘1~⌘4`) |
| `⌘⇧D` / `⌘⇧V` | New Directory Comparison / New Paste Comparison |
| `⌘⇧M` / `⌘⇧G` | Open Three-Way Merge Picker / Git Repository Compare & Conflicts |
| `⌃⌥↑` / `⌃⌥↓` | Previous / Next Difference (also `⇧F7` / `F7`) |
| `⌃⌥→` / `⌃⌥←` | Merge Current Hunk Right / Left (in-memory only) |
| `⌃⌥L` | Create Manual Synchronization Link at Caret Lines |
| `⌘F` / `⌘⌥F` | Find / Find & Replace (literal & regex) |
| `⌘S` / `⌘⌥S` | Save Active Side / Save Both Sides |
| `⌘Z` / `⌘⇧Z` | Collaborative Undo / Redo |
| `⌘R` / `⌘⇧E` | Recompute Diff / Export HTML Report |
| `⌘,` | Open Preferences |

---

## Harmony Open-Source Suite

- **[HarmonyMerge](https://github.com/HarmonyChang/harmony-merge)** -- Native macOS text, directory, and three-way merge tool (Rust + AppKit Core Text)
- **[HarmonyTerm](https://github.com/HarmonyChang/harmony-term)** -- Native macOS SSH terminal, SFTP file manager, and built-in remote editor
- **[HarmonyDroid](https://github.com/HarmonyChang/harmony-droid)** -- Native macOS Android USB MTP and wireless high-speed file transfer manager
- **[HarmonyParity](https://github.com/HarmonyChang/harmony-parity)** -- Cross-engine database schema comparison & data sync tool for MySQL, PostgreSQL, Oracle, and Redis

---

## Documentation & License

- [Changelog](CHANGELOG.md)
- [Roadmap & Verification Log](ROADMAP.md)
- [Product & Technical Specification](docs/product/SPEC.md)
- [Phase 1 Benchmark Report (Spike A & B)](docs/architecture/2026-12-03-phase1-spike-report.md)

Licensed under the **[MIT License](LICENSE)**. Issues and Pull Requests are welcome.
