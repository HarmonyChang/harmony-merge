import Darwin
import Foundation

struct IPCOpenRequest: Codable {
    let left: String
    let right: String
    let base: String?
    let output: String?
    let mode: String
    let wait: Bool
}

struct IPCResponse: Codable {
    let status: String
    let exitCode: Int?
    let message: String?
}

func printUsage() {
    let text = """
    HarmonyMerge CLI (mrg) v0.5.1

    用法:
      mrg [选项] <左侧路径> <右侧路径>
      mrg [选项] --merge <BASE> <LOCAL> <REMOTE> [MERGED]

    选项:
      -w, --wait     阻塞等待直到 HarmonyMerge 中该标签页关闭后退出（供 git difftool / mergetool 使用）
      -m, --merge    三路合并模式（支持 git mergetool trustExitCode：全部解决并保存返回 0，否则返回 1）
      --dir          强制以目录比对模式打开
      --hex          强制以二进制十六进制比对模式打开
      --image        强制以图片比对模式打开
      --text         强制以文本比对模式打开
      -v, --version  显示版本号
      -h, --help     显示帮助

    示例:
      mrg a.java b.java
      mrg --wait "$LOCAL" "$REMOTE"
      mrg --wait --merge "$BASE" "$LOCAL" "$REMOTE" "$MERGED"
      mrg ./sync-v1 ./sync-v2
    """
    print(text)
}

func resolvePath(_ raw: String) -> String {
    let expanded = (raw as NSString).expandingTildeInPath
    return URL(fileURLWithPath: expanded).standardizedFileURL.path
}

func connectToSocket(_ path: String) -> Int32? {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
    guard bytes.count <= maxLen else {
        close(fd)
        return nil
    }
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        raw.initializeMemory(as: UInt8.self, repeating: 0)
        for (i, b) in bytes.enumerated() {
            raw[i] = b
        }
    }

    let res = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
            connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    if res == 0 {
        return fd
    }
    close(fd)
    return nil
}

func launchAppIfNeeded() {
    let fm = FileManager.default
    let selfURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let candidates = [
        selfURL.deletingLastPathComponent().appendingPathComponent("HarmonyMerge").path,
        "/Applications/HarmonyMerge.app/Contents/MacOS/HarmonyMerge"
    ]
    for bin in candidates where fm.isExecutableFile(atPath: bin) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        return
    }
}

let args = Array(CommandLine.arguments.dropFirst())
var waitFlag = false
var mode = "auto"
var positional: [String] = []

for arg in args {
    switch arg {
    case "-h", "--help":
        printUsage()
        exit(0)
    case "-v", "--version":
        print("mrg 0.5.1 (HarmonyMerge)")
        exit(0)
    case "-w", "--wait":
        waitFlag = true
    case "-m", "--merge", "--merge3":
        mode = "merge3"
    case "--dir":
        mode = "dir"
    case "--hex":
        mode = "hex"
    case "--image":
        mode = "image"
    case "--text":
        mode = "text"
    default:
        if arg.hasPrefix("-") {
            fputs("未知选项: \(arg)\n", stderr)
            printUsage()
            exit(2)
        }
        positional.append(arg)
    }
}

let req: IPCOpenRequest
if mode == "merge3" {
    guard positional.count >= 3 else {
        fputs("错误：--merge 模式需要至少 3 个路径参数：<BASE> <LOCAL> <REMOTE> [MERGED]\n", stderr)
        printUsage()
        exit(2)
    }
    let basePath = resolvePath(positional[0])
    let leftPath = resolvePath(positional[1])
    let rightPath = resolvePath(positional[2])
    let outputPath = (positional.count >= 4) ? resolvePath(positional[3]) : nil

    for (label, p) in [("BASE", basePath), ("LOCAL", leftPath), ("REMOTE", rightPath)] {
        guard FileManager.default.fileExists(atPath: p) else {
            fputs("错误：\(label) 路径不存在：\(p)\n", stderr)
            exit(1)
        }
    }
    req = IPCOpenRequest(left: leftPath, right: rightPath, base: basePath, output: outputPath, mode: "merge3", wait: waitFlag)
} else {
    guard positional.count >= 2 else {
        printUsage()
        exit(2)
    }
    let leftPath = resolvePath(positional[0])
    let rightPath = resolvePath(positional[1])
    guard FileManager.default.fileExists(atPath: leftPath) else {
        fputs("错误：左侧路径不存在：\(leftPath)\n", stderr)
        exit(1)
    }
    guard FileManager.default.fileExists(atPath: rightPath) else {
        fputs("错误：右侧路径不存在：\(rightPath)\n", stderr)
        exit(1)
    }
    req = IPCOpenRequest(left: leftPath, right: rightPath, base: nil, output: nil, mode: mode, wait: waitFlag)
}

let sockPath = "/tmp/harmony-merge-\(getuid()).sock"
var fd = connectToSocket(sockPath)
if fd == nil {
    launchAppIfNeeded()
    for _ in 0..<60 {
        usleep(100_000)
        if let connected = connectToSocket(sockPath) {
            fd = connected
            break
        }
    }
}

guard let activeFD = fd else {
    fputs("错误：无法连接到 HarmonyMerge（\(sockPath)）\n", stderr)
    exit(1)
}
defer { close(activeFD) }

guard var payload = try? JSONEncoder().encode(req) else {
    fputs("错误：无法序列化请求\n", stderr)
    exit(1)
}
payload.append(0x0A)
payload.withUnsafeBytes { raw in
    guard let base = raw.baseAddress else { return }
    _ = Darwin.write(activeFD, base, payload.count)
}

// Block reading reply (for --wait, server holds socket open until user closes the tab)
var respData = Data()
var buf = [UInt8](repeating: 0, count: 1024)
while true {
    let n = read(activeFD, &buf, buf.count)
    if n <= 0 { break }
    respData.append(contentsOf: buf[0..<n])
    if respData.contains(0x0A) { break }
}

if let line = respData.split(separator: 0x0A).first,
   let resp = try? JSONDecoder().decode(IPCResponse.self, from: Data(line)) {
    if resp.status == "error" {
        fputs("HarmonyMerge 返回错误：\(resp.message ?? "未知错误")\n", stderr)
        exit(1)
    }
    exit(Int32(resp.exitCode ?? 0))
}
exit(0)
