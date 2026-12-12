import Foundation

/// Monitors an opened disk file for external writes or atomic renames (e.g. from IDEs or `git checkout`).
final class DiskFileWatcher {
    private var fileDescriptor: Int32 = -1
    private var source: DispatchSourceFileSystemObject?
    private var watchedPath: String?
    private let onChange: () -> Void

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    func watch(path: String?) {
        stop()
        guard let path = path, FileManager.default.fileExists(atPath: path) else { return }
        watchedPath = path
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        fileDescriptor = fd

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .attrib, .extend],
            queue: .main
        )
        src.setEventHandler { [weak self] in
            guard let self else { return }
            let flags = src.data
            self.onChange()
            // Re-arm after atomic rename/delete replacement by external editors
            if flags.contains(.delete) || flags.contains(.rename), let p = self.watchedPath {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    self?.watch(path: p)
                }
            }
        }
        src.setCancelHandler {
            close(fd)
        }
        source = src
        src.resume()
    }

    func stop() {
        source?.cancel()
        source = nil
        fileDescriptor = -1
        watchedPath = nil
    }
}
