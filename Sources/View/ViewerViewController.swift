import AppKit
import AVKit
import AVFoundation

@MainActor
final class ViewerViewController: NSViewController {
    let canvas = ZoomCanvasView()

    private let playerView = AVPlayerView()
    private let infoPill = PillView()
    private let hintPill = PillView()
    private let playerModel = PlayerModel.shared

    weak var store: MediaStore?
    var onSwipe: ((Int) -> Void)?

    private var loadTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var displayedItem: MediaItem?
    private var hasPlaceholder = false
    private var hasFullImage = false
    private var shownIndex = 0
    private var shownTotal = 0
    private var originalDims: CGSize?
    private var decodedDims: CGSize?
    /// 画布当前显示的是哪一项的位图。用来区分「换文件」和「同一张图升级位图」。
    private var canvasItemID: URL?

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 840))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.black.cgColor
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        canvas.frame = view.bounds
        canvas.autoresizingMask = [.width, .height]
        canvas.onSwipe = { [weak self] delta in self?.onSwipe?(delta) }
        canvas.isHidden = (displayedItem?.kind == .video)
        view.addSubview(canvas)

        playerView.frame = view.bounds
        playerView.autoresizingMask = [.width, .height]
        playerView.controlsStyle = .inline
        playerView.showsFullScreenToggleButton = true
        playerView.player = playerModel.player
        playerView.isHidden = (displayedItem?.kind != .video)
        view.addSubview(playerView)

        for pill in [infoPill, hintPill] {
            pill.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(pill)
        }
        NSLayoutConstraint.activate([
            infoPill.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            infoPill.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            hintPill.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            hintPill.topAnchor.constraint(equalTo: view.topAnchor, constant: 14)
        ])

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(itemDidEnd(_:)),
            name: .AVPlayerItemDidPlayToEndTime,
            object: nil
        )
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layoutChrome()
    }

    /// 窗口不够宽时收起右侧提示条，避免与左侧信息条重叠。
    private func layoutChrome() {
        let margin: CGFloat = 14 * 2 + 12
        let needed = infoPill.preferredWidth + hintPill.preferredWidth + margin
        hintPill.isHidden = needed > view.bounds.width
    }

    @objc private func itemDidEnd(_ note: Notification) {
        guard let item = note.object as? AVPlayerItem,
              item === playerModel.player.currentItem else { return }
        playerModel.handleFinished()
    }

    func focus() {
        guard let window = view.window else { return }
        if canvas.isHidden {
            window.makeFirstResponder(view)
        } else {
            window.makeFirstResponder(canvas)
        }
    }

    /// 显示第 index 项。
    func show(index: Int, total: Int, item: MediaItem) {
        if displayedItem?.id != item.id { Perf.mark("viewer show: \(item.name)") }
        shownIndex = index
        shownTotal = total

        if item.kind == .video {
            playerView.isHidden = false
            canvas.isHidden = true
            if displayedItem?.id != item.id {
                cancelImageWork()
                canvas.clear()
                canvasItemID = nil
                displayedItem = item
                hasPlaceholder = false
                hasFullImage = false
                originalDims = nil
                decodedDims = nil
            }
            playerModel.load(item.url)
            refreshChrome(item: item)
            return
        }

        playerView.isHidden = true
        canvas.isHidden = false
        playerModel.pause()

        if displayedItem?.id != item.id {
            displayedItem = item
            hasPlaceholder = false
            hasFullImage = false
            originalDims = nil
            decodedDims = nil
            loadImage(item)
        }
        refreshChrome(item: item)
    }

    private func refreshChrome(item: MediaItem) {
        var parts: [String] = ["\(shownIndex + 1) / \(shownTotal)", item.name]
        if item.kind == .image {
            if let originalDims {
                parts.append("\(Int(originalDims.width)) × \(Int(originalDims.height))")
            } else if let decodedDims {
                parts.append("\(Int(decodedDims.width)) × \(Int(decodedDims.height))")
            }
        }
        if let size = item.fileSize {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        if item.kind == .image, FavoriteStore.shared.isFavorite(item.url) {
            parts.append("★")
        }
        infoPill.setText(parts.joined(separator: "  ·  "))

        if item.kind == .video {
            hintPill.setText("空格 播放/暂停  ·  ← → 切换  ·  Esc 回网格")
        } else {
            hintPill.setText("空格 收藏 · 双指 平移 · 捏合 缩放 · 双击 100% · 0 适应 · 1 100% · R 旋转 · ← → 切换 · Esc 回网格")
        }
        layoutChrome()
    }

    /// 收藏状态变化后刷新当前信息条。
    func refreshFavoriteState() {
        guard let item = displayedItem else { return }
        refreshChrome(item: item)
    }

    // MARK: - 加载

    /// 三段式：内存缓存整屏图 → 网格缩略图/内嵌小图占位 → 整屏图替换。
    /// 占位阶段不读盘（或只读文件头），所以画布不会黑屏等待。
    private func loadImage(_ item: MediaItem) {
        loadTask?.cancel()
        prefetchTask?.cancel()
        let url = item.url

        // 1. 已经解好的整屏图。
        if let hit = FullImageStore.shared.cached(url: url) {
            applyFull(hit, item: item)
            prefetchNext(after: item)
            return
        }

        // 2. 网格里已有的缩略图（420px 或内嵌小图）：同步取，立刻显示，不读盘。
        if let quick = Thumbnailer.shared.cached(for: item, maxPixel: 420) ?? Thumbnailer.shared.cachedFast(for: item) {
            applyPlaceholder(quick, item: item)
        } else {
            canvas.clear()
            canvasItemID = nil
        }

        loadTask = Task { [weak self] in
            guard let self else { return }

            // 3. 还没有占位图：走快通道读内嵌小图（相机 JPG 约 25 ms，4 路限流 + 去重）。
            if !self.hasPlaceholder {
                let fast = await Thumbnailer.shared.fastThumbnail(for: item, maxPixel: 420)
                guard !Task.isCancelled else { return }
                if let fast { self.applyPlaceholder(fast.image, item: item) }
            }

            // 4. 原图像素尺寸：只读文件头，不解码。
            let size = await Task.detached(priority: .utility) {
                ImageDecoder.pixelSize(url: url)
            }.value
            guard !Task.isCancelled else { return }
            if let size, self.displayedItem?.id == item.id {
                self.originalDims = size
                self.refreshChrome(item: item)
            }

            // 5. 目标尺寸的整屏图。
            let full = await FullImageStore.shared.load(url: url)
            guard !Task.isCancelled else { return }
            if let full { self.applyFull(full, item: item) }
            self.prefetchNext(after: item)
        }
    }

    /// 换文件用 resetForNewFile；同一张图从占位图升级为整屏图用 replaceBitmap，保持缩放。
    private func setCanvasImage(_ image: CGImage, placeholder: Bool, item: MediaItem) {
        if canvasItemID == item.id {
            canvas.replaceBitmap(image, placeholder: placeholder)
        } else {
            canvasItemID = item.id
            canvas.resetForNewFile(image, placeholder: placeholder)
        }
    }

    private func applyPlaceholder(_ image: CGImage, item: MediaItem) {
        guard displayedItem?.id == item.id, !hasFullImage else { return }
        hasPlaceholder = true
        Perf.mark("viewer placeholder: \(image.width)x\(image.height)")
        setCanvasImage(image, placeholder: true, item: item)
        decodedDims = CGSize(width: image.width, height: image.height)
        refreshChrome(item: item)
    }

    private func applyFull(_ image: CGImage, item: MediaItem) {
        guard displayedItem?.id == item.id else { return }
        hasFullImage = true
        hasPlaceholder = false
        Perf.mark("viewer full: \(image.width)x\(image.height)")
        setCanvasImage(image, placeholder: false, item: item)
        decodedDims = CGSize(width: image.width, height: image.height)
        refreshChrome(item: item)
    }

    /// 只预热下一张，且在整屏图已经显示之后才开始。用户切走就取消。
    private func prefetchNext(after item: MediaItem) {
        guard let store else { return }
        let next = store.index + 1
        guard store.items.indices.contains(next) else { return }
        let nextItem = store.items[next]
        guard nextItem.kind == .image else { return }
        prefetchTask?.cancel()
        let url = nextItem.url
        prefetchTask = Task.detached(priority: .utility) {
            await FullImageStore.shared.prefetch(url: url)
        }
    }

    private func cancelImageWork() {
        loadTask?.cancel()
        loadTask = nil
        prefetchTask?.cancel()
        prefetchTask = nil
    }
}

/// 黑色半透明的圆角文字胶囊。
final class PillView: NSView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.58).cgColor
        layer?.cornerRadius = 13

        label.font = .systemFont(ofSize: 12)
        label.textColor = NSColor.white.withAlphaComponent(0.92)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setText(_ text: String) {
        label.stringValue = text
        invalidateIntrinsicContentSize()
    }

    /// 胶囊按当前文字需要的最小宽度（文字宽 + 左右内边距）。
    var preferredWidth: CGFloat {
        let attr = NSAttributedString(string: label.stringValue, attributes: [.font: label.font!])
        return ceil(attr.size().width) + 24
    }
}
