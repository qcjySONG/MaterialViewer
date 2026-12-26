import Foundation

enum Route {
    case grid
    case viewer
}

/// 只保存状态。打开一个文件就索引它的整个父目录，这是整个软件的核心规则。
final class MediaStore {
    private(set) var items: [MediaItem] = []
    private(set) var folderURL: URL?
    private(set) var index: Int = 0

    var current: MediaItem? {
        items.indices.contains(index) ? items[index] : nil
    }

    func replace(folder: URL, items: [MediaItem], index: Int) {
        folderURL = folder
        self.items = items
        self.index = items.indices.contains(index) ? index : 0
    }

    func setIndex(_ newIndex: Int) {
        guard items.indices.contains(newIndex) else { return }
        index = newIndex
    }

    /// 越界返回 false。导航不环绕。
    @discardableResult
    func step(_ delta: Int) -> Bool {
        let next = index + delta
        guard items.indices.contains(next) else { return false }
        index = next
        return true
    }
}
