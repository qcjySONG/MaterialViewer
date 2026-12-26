import Foundation
import UniformTypeIdentifiers

enum MediaKind: Sendable {
    case image
    case video

    /// 只看扩展名，不读磁盘。用于打开单个文件时的乐观显示。
    static func infer(from url: URL) -> MediaKind {
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .movie) {
            return .video
        }
        return .image
    }
}

struct MediaItem: Identifiable, Hashable, Sendable {
    let url: URL
    let kind: MediaKind
    let fileSize: Int64?

    var id: URL { url }
    var name: String { url.lastPathComponent }
}

enum MediaScanner {
    /// 只扫描单层目录，不递归。结果按文件名自然排序。必须在后台线程调用。
    static func scan(_ directory: URL) -> [MediaItem] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentTypeKey, .fileSizeKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        ) else { return [] }

        var items: [MediaItem] = []
        items.reserveCapacity(urls.count)
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            guard values.isRegularFile == true, let type = values.contentType else { continue }
            let size = values.fileSize.map { Int64($0) }
            if type.conforms(to: .image) {
                items.append(MediaItem(url: url, kind: .image, fileSize: size))
            } else if type.conforms(to: .movie) {
                items.append(MediaItem(url: url, kind: .video, fileSize: size))
            }
        }
        items.sort {
            $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
        }
        return items
    }
}
