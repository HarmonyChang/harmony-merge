import Darwin
import Foundation

struct IPCOpenRequest: Codable {
    let left: String
    let right: String
    let base: String?
    let output: String?
    let mode: String // "auto" | "dir" | "hex" | "image" | "text" | "merge3"
    let wait: Bool
}

/// Local Unix Domain Socket server (`0600` per-user) enabling `mrg` CLI (including `--wait` blocking for `git difftool`).
final class IPCServer {
    static var socketPath: String {
        "/tmp/harmony-merge-\(getuid()).sock"
    }

    private var listenFD: Int32 = -1
    private var running = false
    private let acceptQueue = DispatchQueue(label: "com.harmonychang.harmony-merge.ipc", qos: .userInitiated)
    private let waiterLock = NSLock()
    private var waitersByTabID: [String: [Int32]] = [:]

    /// Invoked on Main Thread. Must return the opened tab's ID (or nil if open failed).
    var onOpenRequest: ((IPCOpenRequest) -> String?)?

    func start() {
        guard !running else { return }
        let path = Self.socketPath
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard pathBytes.count <= maxLen else {
            close(fd)
            return
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, b) in pathBytes.enumerated() {
                raw[i] = b
            }
        }

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0 else {
            close(fd)
            return
        }
        chmod(path, 0o600)
        guard listen(fd, 16) == 0 else {
            close(fd)
            unlink(path)
            return
        }

        listenFD = fd
        running = true

        acceptQueue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    func notifyTabClosed(tabID: String, exitCode: Int = 0) {
        waiterLock.lock()
        let fds = waitersByTabID.removeValue(forKey: tabID) ?? []
        waiterLock.unlock()

        for fd in fds {
            writeLine("{\"status\":\"closed\",\"exitCode\":\(exitCode)}\n", to: fd)
            close(fd)
        }
    }

    func stop() {
        running = false
        if listenFD >= 0 {
            close(listenFD)
            listenFD = -1
        }
        unlink(Self.socketPath)

        waiterLock.lock()
        let allFDs = waitersByTabID.values.flatMap { $0 }
        waitersByTabID.removeAll()
        waiterLock.unlock()

        for fd in allFDs {
            writeLine("{\"status\":\"closed\",\"exitCode\":0}\n", to: fd)
            close(fd)
        }
    }

    private func acceptLoop() {
        while running && listenFD >= 0 {
            var clientAddr = sockaddr()
            var len = socklen_t(MemoryLayout<sockaddr>.size)
            let clientFD = accept(listenFD, &clientAddr, &len)
            if clientFD < 0 {
                if !running { break }
                usleep(20_000)
                continue
            }
            handleClient(clientFD)
        }
    }

    private func handleClient(_ fd: Int32) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            if buffer.contains(0x0A) || buffer.count > 65_536 { break }
        }

        guard let lineData = buffer.split(separator: 0x0A).first,
              let req = try? JSONDecoder().decode(IPCOpenRequest.self, from: Data(lineData)) else {
            writeLine("{\"status\":\"error\",\"message\":\"invalid request\"}\n", to: fd)
            close(fd)
            return
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else {
                close(fd)
                return
            }
            guard let tabID = self.onOpenRequest?(req) else {
                self.writeLine("{\"status\":\"error\",\"message\":\"failed to open comparison\"}\n", to: fd)
                close(fd)
                return
            }
            if req.wait {
                self.waiterLock.lock()
                self.waitersByTabID[tabID, default: []].append(fd)
                self.waiterLock.unlock()
            } else {
                self.writeLine("{\"status\":\"opened\",\"tabId\":\"\(tabID)\"}\n", to: fd)
                close(fd)
            }
        }
    }

    private func writeLine(_ s: String, to fd: Int32) {
        let bytes = Array(s.utf8)
        bytes.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            _ = Darwin.write(fd, base, bytes.count)
        }
    }
}
