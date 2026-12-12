import Foundation

enum ComparisonKind: String, Codable {
    case directory
    case file
}

struct RecentComparisonItem: Codable, Equatable {
    let id: String
    let kind: ComparisonKind
    let leftPath: String
    let rightPath: String
    var lastOpenedEpoch: TimeInterval
    var isPinned: Bool

    var displayTitle: String {
        let ln = URL(fileURLWithPath: leftPath).lastPathComponent
        let rn = URL(fileURLWithPath: rightPath).lastPathComponent
        if kind == .file && ln == rn { return ln }
        return "\(ln) ↔ \(rn)"
    }

    var subtitle: String {
        let kindLabel = (kind == .directory) ? "目录" : "文件"
        let df = DateFormatter()
        let date = Date(timeIntervalSince1970: lastOpenedEpoch)
        if Calendar.current.isDateInToday(date) {
            df.dateFormat = "今天 HH:mm"
        } else if Calendar.current.isDateInYesterday(date) {
            df.dateFormat = "昨天 HH:mm"
        } else {
            df.dateFormat = "MM-dd"
        }
        return "\(kindLabel) · \(df.string(from: date))"
    }
}

/// Persists recent file & directory comparison pairs plus pinned favorites (SPEC 2.4).
final class RecentComparisonsStore {
    static let shared = RecentComparisonsStore()
    private(set) var items: [RecentComparisonItem] = []

    private var storeURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("HarmonyMerge", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("recent-comparisons.json")
    }

    private init() {
        load()
    }

    func load() {
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = try? JSONDecoder().decode([RecentComparisonItem].self, from: data) else {
            items = []
            return
        }
        items = sortItems(decoded)
    }

    func record(kind: ComparisonKind, leftPath: String, rightPath: String) {
        let now = Date().timeIntervalSince1970
        if let idx = items.firstIndex(where: { $0.kind == kind && $0.leftPath == leftPath && $0.rightPath == rightPath }) {
            items[idx].lastOpenedEpoch = now
        } else {
            items.insert(
                RecentComparisonItem(
                    id: UUID().uuidString,
                    kind: kind,
                    leftPath: leftPath,
                    rightPath: rightPath,
                    lastOpenedEpoch: now,
                    isPinned: false
                ),
                at: 0
            )
        }
        items = sortItems(items)
        // Keep pinned items + up to 20 recent unpinned items
        let pinned = items.filter { $0.isPinned }
        let unpinned = Array(items.filter { !$0.isPinned }.prefix(20))
        items = pinned + unpinned
        save()
    }

    func togglePin(id: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].isPinned.toggle()
        items = sortItems(items)
        save()
    }

    func replaceItemsInMemory(_ replacement: [RecentComparisonItem]) {
        items = sortItems(replacement)
    }

    func removeItem(kind: ComparisonKind, leftPath: String, rightPath: String) {
        items.removeAll { $0.kind == kind && $0.leftPath == leftPath && $0.rightPath == rightPath }
        save()
    }

    private func sortItems(_ list: [RecentComparisonItem]) -> [RecentComparisonItem] {
        list.sorted { a, b in
            if a.isPinned != b.isPinned { return a.isPinned }
            return a.lastOpenedEpoch > b.lastOpenedEpoch
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }
}
