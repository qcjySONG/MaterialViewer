import Foundation
import ImageIO
import CoreGraphics
import AVFoundation
import CoreMedia

/// 网格缩略图。只服务可见格子。
///
/// 两级：
/// 1. `fastThumbnail` 读内嵌 EXIF 小图（相机 JPG 约 25 ms，只读文件头），先占位。
/// 2. `thumbnail` 解 420 px 正式缩略图，替换占位。
/// 两条通道各 4 路并发，等待中的任务可被取消。
final class Thumbnailer: @unchecked Sendable {
    static let shared = Thumbnailer()

    struct FastThumb: @unchecked Sendable {
        let image: CGImage
        /// true 表示这张已经是目标尺寸（文件没有内嵌小图，ImageIO 直接解了 420 px），不用再升级。
        let isFinal: Bool
    }

    private let cache = NSCache<NSString, CGImage>()
    private let fastCache = NSCache<NSString, CGImage>()
    private let gate = LoadGate(4)
    private let fastGate = LoadGate(4)
    private let queue = DispatchQueue(label: "materialviewer.thumbnail", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    private var inflight: [String: Task<CGImage?, Never>] = [:]
    private var fastInflight: [String: Task<FastThumb?, Never>] = [:]

    private init() {
        cache.countLimit = 600
        cache.totalCostLimit = 96 * 1024 * 1024
        fastCache.countLimit = 600
        fastCache.totalCostLimit = 32 * 1024 * 1024
    }

    private func key(for item: MediaItem, maxPixel: Int) -> String {
        "\(item.kind == .video ? "v" : "i")|\(item.url.path)|\(maxPixel)"
    }

    /// 同步读内存缓存。不触发任何磁盘 I/O。
    func cached(for item: MediaItem, maxPixel: Int = 420) -> CGImage? {
        cache.object(forKey: key(for: item, maxPixel: maxPixel) as NSString)
    }

    func cachedFast(for item: MediaItem) -> CGImage? {
        fastCache.object(forKey: item.url.path as NSString)
    }

    /// 一级：内嵌小图。视频没有内嵌图，返回 nil。
    func fastThumbnail(for item: MediaItem, maxPixel: Int = 420) async -> FastThumb? {
        guard item.kind == .image else { return nil }
        let key = item.url.path
        if let hit = fastCache.object(forKey: key as NSString) {
            return FastThumb(image: hit, isFinal: max(hit.width, hit.height) >= 400)
        }

        let task: Task<FastThumb?, Never> = lock.withLock {
            if let existing = fastInflight[key] { return existing }
            let t = Task.detached(priority: .userInitiated) { [weak self] () -> FastThumb? in
                guard let self else { return nil }
                guard await self.fastGate.acquire() else { return nil }
                defer { self.fastGate.release() }
                if Task.isCancelled { return nil }
                let img: CGImage? = await withCheckedContinuation { (cont: CheckedContinuation<CGImage?, Never>) in
                    self.queue.async {
                        cont.resume(returning: ImageDecoder.embeddedThumbnail(url: item.url, maxPixel: maxPixel))
                    }
                }
                guard let img else { return nil }
                let isFinal = max(img.width, img.height) >= 400
                self.fastCache.setObject(img, forKey: key as NSString, cost: img.width * img.height * 4)
                if isFinal {
                    self.cache.setObject(img, forKey: self.key(for: item, maxPixel: maxPixel) as NSString,
                                         cost: img.width * img.height * 4)
                }
                return FastThumb(image: img, isFinal: isFinal)
            }
            fastInflight[key] = t
            return t
        }

        let result = await task.value
        _ = lock.withLock { fastInflight.removeValue(forKey: key) }
        return result
    }

    /// 二级：目标尺寸缩略图。
    func thumbnail(for item: MediaItem, maxPixel: Int = 420) async -> CGImage? {
        let key = key(for: item, maxPixel: maxPixel)
        if let hit = cache.object(forKey: key as NSString) { return hit }

        let task: Task<CGImage?, Never> = lock.withLock {
            if let existing = inflight[key] { return existing }
            let t = Task.detached(priority: .userInitiated) { [weak self] () -> CGImage? in
                guard let self else { return nil }
                return await self.decode(item: item, key: key, maxPixel: maxPixel)
            }
            inflight[key] = t
            return t
        }

        let image = await task.value
        _ = lock.withLock { inflight.removeValue(forKey: key) }
        return image
    }

    private func decode(item: MediaItem, key: String, maxPixel: Int) async -> CGImage? {
        guard await gate.acquire() else { return nil }
        defer { gate.release() }
        if Task.isCancelled { return nil }

        let image: CGImage?
        switch item.kind {
        case .image:
            image = await withCheckedContinuation { (cont: CheckedContinuation<CGImage?, Never>) in
                queue.async {
                    cont.resume(returning: ImageDecoder.downsample(url: item.url, maxPixel: maxPixel))
                }
            }
        case .video:
            image = await VideoFrames.firstFrame(url: item.url, maxPixel: maxPixel)
        }

        if let image {
            cache.setObject(image, forKey: key as NSString, cost: image.width * image.height * 4)
        }
        return image
    }
}

enum VideoFrames {
    static func firstFrame(url: URL, maxPixel: Int) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        let tracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        guard !tracks.isEmpty else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        if let (image, _) = try? await generator.image(at: CMTime(seconds: 0.3, preferredTimescale: 600)) {
            return image
        }
        if let (image, _) = try? await generator.image(at: .zero) {
            return image
        }
        return nil
    }
}
