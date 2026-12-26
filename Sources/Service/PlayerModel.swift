import Foundation
import AVFoundation

/// 全局单例播放器。同一时间只有一个视频。
final class PlayerModel {
    static let shared = PlayerModel()

    let player = AVPlayer()
    private(set) var isPlaying = false
    private(set) var currentURL: URL?
    private var statusObservation: NSKeyValueObservation?

    private init() {
        player.actionAtItemEnd = .pause
    }

    func load(_ url: URL) {
        if currentURL == url { return }
        currentURL = url
        statusObservation?.invalidate()

        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        player.pause()
        isPlaying = false

        // 等 item 就绪后跳到第 0 帧，AVPlayerView 才不会是一片黑。
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .readyToPlay else { return }
            DispatchQueue.main.async {
                self?.player.seek(to: CMTime(seconds: 0.05, preferredTimescale: 600))
            }
        }
    }

    func toggle() {
        guard currentURL != nil else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func unload() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        currentURL = nil
        isPlaying = false
    }

    func handleFinished() {
        isPlaying = false
        player.seek(to: .zero)
    }
}
