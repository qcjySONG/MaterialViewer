import Foundation

/// 收藏名单：只保存标准化路径字符串。
/// 不读图、不解码、不复制、不写图片目录。所有方法线程安全。
final class FavoriteStore: @unchecked Sendable {
    static let shared = FavoriteStore()

    private let lock = NSLock()
    private var pathList: [String] = []
    private var index: Set<String> = []
    private let fileURL: URL

    /// fileURL 为 nil 时使用 ~/Library/Application Support/MaterialViewer/favorites.json。
    /// 传入自定义路径用于测试。
    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.fileURL = base
                .appendingPathComponent("MaterialViewer", isDirectory: true)
                .appendingPathComponent("favorites.json")
        }
        load()
    }

    private static func key(for url: URL) -> String {
        url.standardizedFileURL.path
    }

    var paths: [String] {
        lock.withLock { pathList }
    }

    var count: Int {
        lock.withLock { pathList.count }
    }

    func isFavorite(_ url: URL) -> Bool {
        lock.withLock { index.contains(Self.key(for: url)) }
    }

    /// 切换收藏。返回切换后的状态：true = 已收藏。
    @discardableResult
    func toggle(_ url: URL) -> Bool {
        lock.withLock {
            let k = Self.key(for: url)
            let added: Bool
            if index.contains(k) {
                index.remove(k)
                pathList.removeAll { $0 == k }
                added = false
            } else {
                index.insert(k)
                pathList.append(k)
                added = true
            }
            saveLocked()
            return added
        }
    }

    // MARK: - 读写

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = object["items"] as? [String] else { return }
        var seen = Set<String>()
        var list: [String] = []
        for p in items where !seen.contains(p) {
            seen.insert(p)
            list.append(p)
        }
        pathList = list
        index = seen
    }

    /// 调用方必须持锁。全量原子写，1500 条约 100 KB。
    private func saveLocked() {
        let payload: [String: Any] = ["version": 1, "items": pathList]
        guard let data = try? JSONSerialization.data(
            withJSONObject: payload,
            options: [.prettyPrinted, .sortedKeys]
        ) else { return }
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

struct FavoriteExportResult: Sendable {
    var copied = 0
    var skippedExisting = 0
    var missing = 0
    var failed = 0
}

/// 收藏导出：按字节复制到目标文件夹。不移动、不重编码、不覆盖同名文件。
enum FavoriteExporter {
    static func export(paths: [String], to folder: URL) -> FavoriteExportResult {
        let fm = FileManager.default
        let destDir = folder.standardizedFileURL
        var result = FavoriteExportResult()

        for p in paths {
            let src = URL(fileURLWithPath: p)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: p, isDirectory: &isDir), !isDir.boolValue else {
                result.missing += 1
                continue
            }
            let dest = destDir.appendingPathComponent(src.lastPathComponent)
            if dest.standardizedFileURL.path == src.standardizedFileURL.path {
                result.skippedExisting += 1
                continue
            }
            if fm.fileExists(atPath: dest.path) {
                result.skippedExisting += 1
                continue
            }
            do {
                try fm.copyItem(at: src, to: dest)
                result.copied += 1
            } catch {
                result.failed += 1
            }
        }
        return result
    }
}
