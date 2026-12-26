import Foundation
import CoreGraphics
import AppKit

/// 大图缓存与解码。独立通道，最多 2 路并发，不与网格缩略图抢许可。
final class FullImageStore: @unchecked Sendable {
    static let shared = FullImageStore()

    private let cache = NSCache<NSString, CGImage>()
    private let gate = LoadGate(2)
    private let queue = DispatchQueue(label: "materialviewer.fullimage", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    private var inflight: [String: Task<CGImage?, Never>] = [:]
    private var targetPixel: Int = 3200

    private init() {
        cache.countLimit = 4
        cache.totalCostLimit = 220 * 1024 * 1024
    }

    func configure() {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let frame = NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let longest = Int(max(frame.width, frame.height) * scale)
        targetPixel = min(max(longest, 2048), 4096)
    }

    var maxPixel: Int { targetPixel }

    func cached(url: URL) -> CGImage? {
        cache.object(forKey: url.path as NSString)
    }

    /// 当前图用。同一 URL 的并发请求共用一次解码。
    func load(url: URL) async -> CGImage? {
        if let hit = cached(url: url) { return hit }
        let key = url.path
        let pixel = targetPixel

        let task: Task<CGImage?, Never> = lock.withLock {
            if let existing = inflight[key] { return existing }
            let t = Task.detached(priority: .userInitiated) { [weak self] () -> CGImage? in
                guard let self else { return nil }
                guard await self.gate.acquire() else { return nil }
                defer { self.gate.release() }
                return await self.decodeAndStore(url: url, maxPixel: pixel)
            }
            inflight[key] = t
            return t
        }

        let image = await task.value
        _ = lock.withLock { inflight.removeValue(forKey: key) }
        return image
    }

    /// 预取下一张。跑在调用者任务里，取消后立即放弃，不占用 inflight 表。
    func prefetch(url: URL) async {
        if cached(url: url) != nil || Task.isCancelled { return }
        guard await gate.acquire() else { return }
        defer { gate.release() }
        if Task.isCancelled || cached(url: url) != nil { return }
        _ = await decodeAndStore(url: url, maxPixel: targetPixel)
    }

    private func decodeAndStore(url: URL, maxPixel: Int) async -> CGImage? {
        if Task.isCancelled { return nil }
        if let hit = cached(url: url) { return hit }
        let image = await withCheckedContinuation { (cont: CheckedContinuation<CGImage?, Never>) in
            queue.async {
                cont.resume(returning: ImageDecoder.downsample(url: url, maxPixel: maxPixel))
            }
        }
        if let image {
            cache.setObject(image, forKey: url.path as NSString, cost: image.width * image.height * 4)
        }
        return image
    }
}
