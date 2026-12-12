import Foundation

struct GitCommitItem: Equatable {
    let fullHash: String
    let shortHash: String
    let subject: String
    let author: String
    let relativeDate: String

    var displayLabel: String {
        "\(shortHash) · \(subject)（\(author), \(relativeDate)）"
    }
}

struct GitChangedFile: Equatable {
    let status: String // "M", "A", "D", "R", "U" (unmerged conflict)
    let path: String
    let oldPath: String?
}

struct GitToolConfigStatus {
    let diffTool: String
    let mergeTool: String
    let diffCmd: String
    let mergeCmd: String
    let trustExitCode: String

    var isDiffRegistered: Bool { diffTool == "harmony" && !diffCmd.isEmpty }
    var isMergeRegistered: Bool { mergeTool == "harmony" && !mergeCmd.isEmpty }
}

/// Safe wrapper over `/usr/bin/git` (always executes via argv arrays, never shell strings).
enum GitService {
    @discardableResult
    static func runGit(_ args: [String], cwd: String? = nil) -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = args
        if let cwd, !cwd.isEmpty {
            proc.currentDirectoryURL = URL(fileURLWithPath: cwd)
        }
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (
                proc.terminationStatus,
                String(data: outData, encoding: .utf8) ?? "",
                String(data: errData, encoding: .utf8) ?? ""
            )
        } catch {
            return (-1, "", error.localizedDescription)
        }
    }

    static func findRepoRoot(near path: String) -> String? {
        var dir = path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return nil }
        if !isDir.boolValue {
            dir = URL(fileURLWithPath: path).deletingLastPathComponent().path
        }
        let res = runGit(["rev-parse", "--show-toplevel"], cwd: dir)
        guard res.exitCode == 0 else { return nil }
        let trimmed = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func currentBranch(repoRoot: String) -> String {
        let res = runGit(["rev-parse", "--abbrev-ref", "HEAD"], cwd: repoRoot)
        let trimmed = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "HEAD" : trimmed
    }

    static func recentCommits(repoRoot: String, limit: Int = 40) -> [GitCommitItem] {
        let res = runGit(
            ["log", "-n", "\(max(1, limit))", "--pretty=format:%H\u{1f}%h\u{1f}%s\u{1f}%an\u{1f}%ar"],
            cwd: repoRoot
        )
        guard res.exitCode == 0 else { return [] }
        return res.stdout
            .split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { line in
                let parts = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 5 else { return nil }
                return GitCommitItem(
                    fullHash: parts[0],
                    shortHash: parts[1],
                    subject: parts[2],
                    author: parts[3],
                    relativeDate: parts[4]
                )
            }
    }

    static func changedFilesAgainstWorkingTree(repoRoot: String, commitRef: String) -> [GitChangedFile] {
        let res = runGit(["diff", "--name-status", commitRef], cwd: repoRoot)
        var list = parseNameStatus(res.stdout)
        // Also surface untracked files if comparing against HEAD
        if commitRef == "HEAD" {
            let untracked = runGit(["ls-files", "--others", "--exclude-standard"], cwd: repoRoot)
            if untracked.exitCode == 0 {
                let existing = Set(list.map(\.path))
                for raw in untracked.stdout.split(separator: "\n", omittingEmptySubsequences: true) {
                    let p = String(raw)
                    if !existing.contains(p) {
                        list.append(GitChangedFile(status: "?", path: p, oldPath: nil))
                    }
                }
            }
        }
        return list
    }

    static func changedFilesBetweenCommits(repoRoot: String, leftRef: String, rightRef: String) -> [GitChangedFile] {
        let res = runGit(["diff", "--name-status", leftRef, rightRef], cwd: repoRoot)
        return parseNameStatus(res.stdout)
    }

    static func unmergedConflictFiles(repoRoot: String) -> [GitChangedFile] {
        let res = runGit(["diff", "--name-only", "--diff-filter=U"], cwd: repoRoot)
        guard res.exitCode == 0 else { return [] }
        return res.stdout
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { GitChangedFile(status: "U", path: String($0), oldPath: nil) }
    }

    static func extractBlobText(repoRoot: String, spec: String) -> String? {
        let res = runGit(["show", spec], cwd: repoRoot)
        guard res.exitCode == 0 else { return nil }
        return res.stdout
    }

    /// Extracts Git merge conflict stages (`:1:` base, `:2:` ours/local, `:3:` theirs/remote) for a conflicted path.
    static func extractConflictStages(repoRoot: String, relPath: String) -> (base: String, ours: String, theirs: String)? {
        let base = extractBlobText(repoRoot: repoRoot, spec: ":1:\(relPath)") ?? ""
        let ours = extractBlobText(repoRoot: repoRoot, spec: ":2:\(relPath)")
        let theirs = extractBlobText(repoRoot: repoRoot, spec: ":3:\(relPath)")
        guard let o = ours, let t = theirs else { return nil }
        return (base, o, t)
    }

    /// Materializes changed files from a commit into a read-only temporary directory for Directory Diff.
    static func materializeSnapshotDir(repoRoot: String, commitRef: String, relPaths: [String]) -> String? {
        let short = String(commitRef.prefix(10)).replacingOccurrences(of: "/", with: "_")
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("harmony-git-\(short)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for rel in relPaths {
                guard let content = extractBlobText(repoRoot: repoRoot, spec: "\(commitRef):\(rel)") else { continue }
                let dest = dir.appendingPathComponent(rel)
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try content.write(to: dest, atomically: true, encoding: .utf8)
            }
            return dir.path
        } catch {
            return nil
        }
    }

    // MARK: - git difftool / git mergetool Config Management

    static func readGitToolStatus(scopeLocalRepo: String? = nil) -> GitToolConfigStatus {
        let scopeFlag = (scopeLocalRepo != nil) ? "--local" : "--global"
        func get(_ key: String) -> String {
            let res = runGit(["config", scopeFlag, "--get", key], cwd: scopeLocalRepo)
            return res.exitCode == 0 ? res.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        }
        return GitToolConfigStatus(
            diffTool: get("diff.tool"),
            mergeTool: get("merge.tool"),
            diffCmd: get("difftool.harmony.cmd"),
            mergeCmd: get("mergetool.harmony.cmd"),
            trustExitCode: get("mergetool.harmony.trustExitCode")
        )
    }

    static func registerHarmonyTools(mrgPath: String, scopeLocalRepo: String? = nil) -> Result<Void, NSError> {
        let scopeFlag = (scopeLocalRepo != nil) ? "--local" : "--global"
        let escapedMrg = mrgPath.replacingOccurrences(of: "\"", with: "\\\"")
        let pairs: [(String, String)] = [
            ("diff.tool", "harmony"),
            ("difftool.harmony.cmd", "\"\(escapedMrg)\" --wait \"$LOCAL\" \"$REMOTE\""),
            ("difftool.prompt", "false"),
            ("merge.tool", "harmony"),
            ("mergetool.harmony.cmd", "\"\(escapedMrg)\" --wait --merge \"$BASE\" \"$LOCAL\" \"$REMOTE\" \"$MERGED\""),
            ("mergetool.harmony.trustExitCode", "true"),
            ("mergetool.prompt", "false")
        ]
        for (k, v) in pairs {
            let res = runGit(["config", scopeFlag, k, v], cwd: scopeLocalRepo)
            if res.exitCode != 0 {
                return .failure(NSError(
                    domain: "HarmonyMerge.Git",
                    code: Int(res.exitCode),
                    userInfo: [NSLocalizedDescriptionKey: "写入 git config \(k) 失败：\(res.stderr)"]
                ))
            }
        }
        return .success(())
    }

    static func unregisterHarmonyTools(scopeLocalRepo: String? = nil) {
        let scopeFlag = (scopeLocalRepo != nil) ? "--local" : "--global"
        let keys = [
            "diff.tool",
            "difftool.harmony.cmd",
            "merge.tool",
            "mergetool.harmony.cmd",
            "mergetool.harmony.trustExitCode"
        ]
        for k in keys {
            _ = runGit(["config", scopeFlag, "--unset", k], cwd: scopeLocalRepo)
        }
    }

    private static func parseNameStatus(_ raw: String) -> [GitChangedFile] {
        raw.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            let cols = line.split(separator: "\t").map(String.init)
            guard cols.count >= 2 else { return nil }
            let st = cols[0]
            if st.hasPrefix("R"), cols.count >= 3 {
                return GitChangedFile(status: "R", path: cols[2], oldPath: cols[1])
            }
            return GitChangedFile(status: String(st.prefix(1)), path: cols[1], oldPath: nil)
        }
    }
}
