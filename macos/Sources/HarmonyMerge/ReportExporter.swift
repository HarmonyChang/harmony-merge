import Foundation

/// Exports standalone HTML, Markdown, and Unified Diff Patch reports for both Text and Directory comparisons (SPEC Section 1 & 5).
enum ReportExporter {
    private static func timestampString() -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return df.string(from: Date())
    }

    private static func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: - Text Diff Exports

    static func generateTextHTML(session: RustDiffSession, leftLabel: String, rightLabel: String) -> String {
        let s = session.summary
        let total = min(session.totalUnifiedRows, 20_000)
        let rows = session.fetchViewport(startRow: 0, count: total)
        let truncatedNote = (session.totalUnifiedRows > total)
            ? "<p class=\"note\">文件共 \(session.totalUnifiedRows) 行，HTML 报告已截取前 \(total) 行以保证浏览器打开性能。</p>"
            : ""

        var bodyRows = ""
        bodyRows.reserveCapacity(rows.count * 120)
        for r in rows {
            let lCls = rowClass(r.leftKind)
            let rCls = rowClass(r.rightKind)
            let lNum = r.leftLine.map { String($0 + 1) } ?? ""
            let rNum = r.rightLine.map { String($0 + 1) } ?? ""
            bodyRows += """
            <tr>
              <td class="ln \(lCls)">\(lNum)</td>
              <td class="code \(lCls)">\(escapeHTML(r.leftText))</td>
              <td class="ln \(rCls)">\(rNum)</td>
              <td class="code \(rCls)">\(escapeHTML(r.rightText))</td>
            </tr>\n
            """
        }

        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <title>HarmonyMerge 文本比对报告</title>
        <style>
          :root { color-scheme: light dark; }
          body { font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif; margin: 0; padding: 24px; background: #F8F8FA; color: #1D1D1F; }
          @media (prefers-color-scheme: dark) {
            body { background: #1E1F24; color: #E6E6EA; }
            .card { background: #25262B; border-color: #3A3B42; }
            th { background: #2A2B31; color: #A0A1AA; border-color: #3A3B42; }
            td { border-color: #2E2F36; }
            .add { background: #1F3A2A; } .del { background: #3F2327; } .mod { background: #3D3420; } .fill { background: #25262B; }
          }
          h1 { font-size: 18px; margin: 0 0 8px; }
          .meta { font-size: 12.5px; color: #5B5B63; margin-bottom: 14px; }
          .stats { display: flex; gap: 10px; margin-bottom: 16px; flex-wrap: wrap; }
          .pill { padding: 3px 10px; border-radius: 6px; font-size: 12px; font-weight: 600; }
          .pill-hunk { background: #EEF0FD; color: #4F5BD5; }
          .pill-add { background: #E6F6EA; color: #1E6B35; }
          .pill-del { background: #FDECEC; color: #9B1C22; }
          .pill-mod { background: #FFF6DC; color: #7A5200; }
          .card { background: #FFFFFF; border: 1px solid #E3E4E9; border-radius: 10px; overflow: hidden; }
          table { width: 100%; border-collapse: collapse; table-layout: fixed; font-family: "SF Mono", Menlo, monospace; font-size: 12px; line-height: 20px; }
          th { background: #F1F1F4; text-align: left; padding: 8px 10px; border-bottom: 1px solid #E3E4E9; font-weight: 600; }
          td { padding: 1px 8px; vertical-align: top; white-space: pre-wrap; word-break: break-all; border-bottom: 1px solid #F1F1F4; }
          td.ln { width: 48px; text-align: right; color: #767680; user-select: none; border-right: 1px solid #E3E4E9; }
          .add { background: #E6F6EA; }
          .del { background: #FDECEC; }
          .mod { background: #FFF6DC; }
          .fill { background: #F4F4F6; }
          .note { font-size: 12px; color: #7A5200; }
        </style>
        </head>
        <body>
          <h1>HarmonyMerge 文本比对报告</h1>
          <div class="meta">生成时间：\(timestampString()) ｜ 左侧：<code>\(escapeHTML(leftLabel))</code> ｜ 右侧：<code>\(escapeHTML(rightLabel))</code></div>
          <div class="stats">
            <span class="pill pill-hunk">差异块 \(s.hunk_count)</span>
            <span class="pill pill-add">+ 新增 \(s.added_lines) 行</span>
            <span class="pill pill-del">− 删除 \(s.deleted_lines) 行</span>
            <span class="pill pill-mod">~ 修改 \(s.modified_lines) 行</span>
          </div>
          \(truncatedNote)
          <div class="card">
            <table>
              <thead>
                <tr>
                  <th style="width:48px">#</th>
                  <th>左侧：\(escapeHTML(leftLabel))</th>
                  <th style="width:48px">#</th>
                  <th>右侧：\(escapeHTML(rightLabel))</th>
                </tr>
              </thead>
              <tbody>
                \(bodyRows)
              </tbody>
            </table>
          </div>
        </body>
        </html>
        """
    }

    static func generateTextMarkdown(session: RustDiffSession, leftLabel: String, rightLabel: String) -> String {
        let s = session.summary
        var out = """
        # HarmonyMerge 文本比对报告

        - **生成时间**：\(timestampString())
        - **左侧**：`\(leftLabel)`
        - **右侧**：`\(rightLabel)`
        - **统计**：共 \(s.hunk_count) 处差异块（新增 `+\(s.added_lines)` 行，删除 `−\(s.deleted_lines)` 行，修改 `~\(s.modified_lines)` 行）

        ## 差异补丁（Unified Diff）

        ```diff
        \(generateUnifiedPatch(session: session, leftLabel: leftLabel, rightLabel: rightLabel))
        ```
        """
        if s.hunk_count == 0 {
            out += "\n\n两侧文本内容完全一致。\n"
        }
        return out
    }

    /// Generates standard POSIX/Git-compatible Unified Diff (`@@ -a,b +c,d @@`) with 3 context lines.
    static func generateUnifiedPatch(session: RustDiffSession, leftLabel: String, rightLabel: String, contextLines: Int = 3) -> String {
        let leftLines = splitLinesPreservingBody(session.fullText(isRight: false))
        let rightLines = splitLinesPreservingBody(session.fullText(isRight: true))
        let hunks = session.hunks

        var out = "--- a/\(leftLabel)\n+++ b/\(rightLabel)\n"
        guard !hunks.isEmpty else { return out }

        // Group adjacent hunks whose context windows overlap
        var groups: [[HunkItem]] = []
        for h in hunks {
            if var last = groups.last, let prev = last.last,
               h.leftStart <= prev.leftStart + prev.leftCount + contextLines * 2 {
                last.append(h)
                groups[groups.count - 1] = last
            } else {
                groups.append([h])
            }
        }

        for group in groups {
            guard let first = group.first, let last = group.last else { continue }
            let lStart = max(0, first.leftStart - contextLines)
            let rStart = max(0, first.rightStart - contextLines)
            let lEnd = min(leftLines.count, last.leftStart + last.leftCount + contextLines)
            let rEnd = min(rightLines.count, last.rightStart + last.rightCount + contextLines)

            let lLen = max(0, lEnd - lStart)
            let rLen = max(0, rEnd - rStart)
            out += "@@ -\(lStart + 1),\(lLen) +\(rStart + 1),\(rLen) @@\n"

            var lCur = lStart
            var rCur = rStart
            for h in group {
                while lCur < h.leftStart && rCur < h.rightStart {
                    out += " \(leftLines[lCur])\n"
                    lCur += 1
                    rCur += 1
                }
                for i in h.leftStart..<(h.leftStart + h.leftCount) where i < leftLines.count {
                    out += "-\(leftLines[i])\n"
                }
                for j in h.rightStart..<(h.rightStart + h.rightCount) where j < rightLines.count {
                    out += "+\(rightLines[j])\n"
                }
                lCur = h.leftStart + h.leftCount
                rCur = h.rightStart + h.rightCount
            }
            while lCur < lEnd && lCur < leftLines.count {
                out += " \(leftLines[lCur])\n"
                lCur += 1
            }
        }
        return out
    }

    // MARK: - Directory Diff Exports

    static func generateDirectoryHTML(session: RustDirDiffSession) -> String {
        let s = session.summary
        var rowsHTML = ""
        for e in session.entries {
            let (badge, cls) = dirStatusTag(e.status)
            let lSize = e.hasLeft ? "\(e.leftSize) B" : "—"
            let rSize = e.hasRight ? "\(e.rightSize) B" : "—"
            rowsHTML += """
            <tr>
              <td><span class="pill \(cls)">\(badge)</span></td>
              <td class="mono">\(escapeHTML(e.relPath))\(e.isSymlink ? " ↗" : "")</td>
              <td class="num">\(lSize)</td>
              <td class="num">\(rSize)</td>
            </tr>\n
            """
        }

        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
        <meta charset="UTF-8">
        <title>HarmonyMerge 目录比对报告</title>
        <style>
          body { font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif; margin: 0; padding: 24px; background: #F8F8FA; color: #1D1D1F; }
          h1 { font-size: 18px; margin: 0 0 8px; }
          .meta { font-size: 12.5px; color: #5B5B63; margin-bottom: 14px; }
          .stats { display: flex; gap: 10px; margin-bottom: 16px; flex-wrap: wrap; }
          .pill { padding: 2px 8px; border-radius: 5px; font-size: 12px; font-weight: 600; display: inline-block; }
          .diff { background: #FFF6DC; color: #7A5200; }
          .left { background: #FDECEC; color: #9B1C22; }
          .right { background: #E6F6EA; color: #1E6B35; }
          .eq { background: #F1F1F4; color: #5B5B63; }
          .card { background: #FFFFFF; border: 1px solid #E3E4E9; border-radius: 10px; overflow: hidden; }
          table { width: 100%; border-collapse: collapse; font-size: 12.5px; }
          th { background: #F1F1F4; text-align: left; padding: 8px 12px; border-bottom: 1px solid #E3E4E9; }
          td { padding: 6px 12px; border-bottom: 1px solid #F1F1F4; }
          .mono { font-family: "SF Mono", Menlo, monospace; }
          .num { text-align: right; font-variant-numeric: tabular-nums; color: #5B5B63; }
        </style>
        </head>
        <body>
          <h1>HarmonyMerge 目录比对报告</h1>
          <div class="meta">生成时间：\(timestampString()) ｜ 左侧：<code>\(escapeHTML(session.leftRoot))</code> ｜ 右侧：<code>\(escapeHTML(session.rightRoot))</code></div>
          <div class="stats">
            <span class="pill eq">总计 \(s.total_files)</span>
            <span class="pill diff">≠ 不同 \(s.different_count)</span>
            <span class="pill left">◀ 仅左 \(s.left_only_count)</span>
            <span class="pill right">仅右 ▶ \(s.right_only_count)</span>
            <span class="pill eq">= 相同 \(s.equal_count)</span>
          </div>
          <div class="card">
            <table>
              <thead><tr><th style="width:120px">状态</th><th>相对路径</th><th style="width:100px;text-align:right">左大小</th><th style="width:100px;text-align:right">右大小</th></tr></thead>
              <tbody>\(rowsHTML)</tbody>
            </table>
          </div>
        </body>
        </html>
        """
    }

    static func generateDirectoryMarkdown(session: RustDirDiffSession) -> String {
        let s = session.summary
        var out = """
        # HarmonyMerge 目录比对报告

        - **生成时间**：\(timestampString())
        - **左侧目录**：`\(session.leftRoot)`
        - **右侧目录**：`\(session.rightRoot)`
        - **统计**：总计 \(s.total_files) 项（不同 \(s.different_count)、仅左 \(s.left_only_count)、仅右 \(s.right_only_count)、相同 \(s.equal_count)）

        | 状态 | 相对路径 | 左大小 | 右大小 |
        |---|---|---:|---:|
        """
        for e in session.entries {
            let (badge, _) = dirStatusTag(e.status)
            let ls = e.hasLeft ? "\(e.leftSize) B" : "—"
            let rs = e.hasRight ? "\(e.rightSize) B" : "—"
            out += "\n| \(badge) | `\(e.relPath)` | \(ls) | \(rs) |"
        }
        out += "\n"
        return out
    }

    private static func rowClass(_ kind: UInt32) -> String {
        switch kind {
        case 1: return "add"
        case 2: return "del"
        case 3: return "mod"
        case 4: return "fill"
        default: return ""
        }
    }

    private static func dirStatusTag(_ status: DirEntryStatusKind) -> (String, String) {
        switch status {
        case .different: return ("≠ 不同", "diff")
        case .leftOnly: return ("◀ 仅左", "left")
        case .rightOnly: return ("仅右 ▶", "right")
        case .textIgnoredEqual: return ("≈ 仅忽略差异", "eq")
        case .equal: return ("= 相同", "eq")
        }
    }

    private static func splitLinesPreservingBody(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines: [String] = []
        text.enumerateLines { line, _ in
            lines.append(line)
        }
        return lines
    }
}
