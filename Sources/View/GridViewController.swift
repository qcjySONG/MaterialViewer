import AppKit

@MainActor
final class GridViewController: NSViewController {
    private let scrollView = NSScrollView()
    let grid = ThumbGridView()

    private let emptyTitle = NSTextField(labelWithString: "把图片、视频或整个文件夹拖到这里")
    private let emptyHint = NSTextField(labelWithString: "或按 ⌘O 打开")
    private let loadingLabel = NSTextField(labelWithString: "正在读取文件夹…")
    private let openButton = NSButton(title: "打开文件夹或图片…", target: nil, action: #selector(AppDelegate.openDocument(_:)))

    var onSelect: ((Int) -> Void)?
    var onActivate: ((Int) -> Void)?
    var columns: Int { grid.columns }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.documentView = grid
        scrollView.contentView.postsBoundsChangedNotifications = true
        view.addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(clipBoundsChanged),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        grid.onSelect = { [weak self] idx in self?.onSelect?(idx) }
        grid.onActivate = { [weak self] idx in self?.onActivate?(idx) }

        emptyTitle.font = .systemFont(ofSize: 17, weight: .medium)
        emptyTitle.textColor = .secondaryLabelColor
        emptyHint.font = .systemFont(ofSize: 12)
        emptyHint.textColor = .tertiaryLabelColor
        loadingLabel.font = .systemFont(ofSize: 14)
        loadingLabel.textColor = .secondaryLabelColor

        for label in [emptyTitle, emptyHint, loadingLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.isHidden = true
            view.addSubview(label)
        }
        openButton.translatesAutoresizingMaskIntoConstraints = false
        openButton.bezelStyle = .rounded
        openButton.isHidden = true
        view.addSubview(openButton)

        NSLayoutConstraint.activate([
            emptyTitle.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyTitle.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -34),
            openButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            openButton.topAnchor.constraint(equalTo: emptyTitle.bottomAnchor, constant: 14),
            emptyHint.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyHint.topAnchor.constraint(equalTo: openButton.bottomAnchor, constant: 8),
            loadingLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loadingLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    @objc private func clipBoundsChanged() {
        grid.updateVisibleCells()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layoutGrid()
    }

    private func layoutGrid() {
        let clipWidth = scrollView.contentView.bounds.width
        guard clipWidth > 1 else { return }
        let height = grid.layoutTiles(width: clipWidth)
        let desired = NSRect(x: 0, y: 0, width: clipWidth, height: max(height, 1))
        if grid.frame != desired {
            grid.frame = desired
        }
        grid.updateVisibleCells()
    }

    /// 目录还在扫描：只显示一行提示，不建格子。
    func setLoading() {
        loadingLabel.isHidden = false
        scrollView.isHidden = true
        emptyTitle.isHidden = true
        emptyHint.isHidden = true
        openButton.isHidden = true
        grid.setItems([], selected: nil)
    }

    func show(items: [MediaItem], selected: Int?) {
        loadingLabel.isHidden = true
        let isEmpty = items.isEmpty
        scrollView.isHidden = isEmpty
        emptyTitle.isHidden = !isEmpty
        emptyHint.isHidden = !isEmpty
        openButton.isHidden = !isEmpty
        grid.setItems(items, selected: selected)
        layoutGrid()
        grid.updateVisibleCells()
        Perf.mark("grid shown: \(items.count) cells")
    }

    func select(index: Int, scroll: Bool) {
        grid.setSelected(index, scroll: scroll)
    }

    /// 进入大图时调用：把网格里所有缩略图任务停掉，释放内存。
    func cancelLoads() {
        grid.cancelAllLoads()
    }

    /// 回到网格时调用：重新按可见区域加载。
    func refreshVisible() {
        grid.updateVisibleCells()
    }

    /// 收藏状态变化后只重绘对应格子。
    func setFavorite(index: Int, isFavorite: Bool) {
        grid.setFavorite(index: index, isFavorite: isFavorite)
    }
}

/// 自绘网格。只为可见格子（含一屏预取）解码缩略图。
final class ThumbGridView: NSView {
    var onSelect: ((Int) -> Void)?
    var onActivate: ((Int) -> Void)?

    private(set) var columns = 1
    private var items: [MediaItem] = []
    private var cells: [ThumbCellView] = []
    private var selectedIndex: Int?

    private let inset: CGFloat = 16
    private let spacing: CGFloat = 12

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func setItems(_ newItems: [MediaItem], selected: Int?) {
        if items != newItems {
            cells.forEach { $0.unload(); $0.removeFromSuperview() }
            items = newItems
            cells = newItems.map { item in
                let cell = ThumbCellView(item: item)
                cell.isFavorite = FavoriteStore.shared.isFavorite(item.url)
                addSubview(cell)
                return cell
            }
        }
        selectedIndex = selected
        applySelection()
    }

    func setFavorite(index: Int, isFavorite: Bool) {
        guard cells.indices.contains(index) else { return }
        cells[index].isFavorite = isFavorite
    }

    func setSelected(_ index: Int?, scroll: Bool) {
        selectedIndex = index
        applySelection()
        if scroll, let index, cells.indices.contains(index) {
            _ = scrollToVisible(cells[index].frame)
        }
    }

    private func applySelection() {
        for (i, cell) in cells.enumerated() {
            let selected = (i == selectedIndex)
            if cell.isSelected != selected { cell.isSelected = selected }
        }
    }

    /// 只让可见区域（上下各留一屏）内的格子开始解码；其余取消并释放。
    func updateVisibleCells() {
        guard window != nil, !isHiddenOrHasHiddenAncestor, !cells.isEmpty else { return }
        let rect = visibleRect
        guard rect.width > 1, rect.height > 1 else { return }
        let margin = max(rect.height, 240)
        let active = rect.insetBy(dx: 0, dy: -margin)
        for cell in cells {
            if cell.frame.intersects(active) {
                cell.loadIfNeeded()
            } else {
                cell.unload()
            }
        }
    }

    func cancelAllLoads() {
        for cell in cells { cell.unload() }
    }

    /// 按给定宽度摆放所有格子，返回内容总高度。
    @discardableResult
    func layoutTiles(width: CGFloat) -> CGFloat {
        let usable = max(width - inset * 2, 1)
        let cols = max(1, Int((usable + spacing) / (190 + spacing)))
        columns = cols
        var side = (usable - CGFloat(cols - 1) * spacing) / CGFloat(cols)
        side = max(80, min(side, 280))

        for (i, cell) in cells.enumerated() {
            let col = i % cols
            let row = i / cols
            let x = inset + CGFloat(col) * (side + spacing)
            let y = inset + CGFloat(row) * (side + spacing)
            cell.frame = NSRect(x: x, y: y, width: side, height: side)
        }

        guard !cells.isEmpty else { return 0 }
        let rows = (cells.count + cols - 1) / cols
        return inset * 2 + CGFloat(rows) * side + CGFloat(rows - 1) * spacing
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let idx = cells.firstIndex(where: { $0.frame.contains(point) }) else { return }

        selectedIndex = idx
        applySelection()
        window?.makeFirstResponder(self)

        if event.clickCount == 2 {
            onActivate?(idx)
        } else {
            onSelect?(idx)
        }
    }
}

@MainActor
final class ThumbCellView: NSView {
    let item: MediaItem
    var isSelected = false {
        didSet { if oldValue != isSelected { needsDisplay = true } }
    }
    var isFavorite = false {
        didSet { if oldValue != isFavorite { needsDisplay = true } }
    }

    private var image: NSImage?
    private var task: Task<Void, Never>?
    private var isFinalImage = false

    init(item: MediaItem) {
        self.item = item
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// 两级加载：先显示内嵌小图（约 25 ms），再换成 420 px 正式缩略图。
    func loadIfNeeded() {
        guard image == nil, task == nil else { return }

        if let full = Thumbnailer.shared.cached(for: item, maxPixel: 420) {
            show(full, final: true)
            return
        }
        if let fast = Thumbnailer.shared.cachedFast(for: item) {
            show(fast, final: max(fast.width, fast.height) >= 400)
            if isFinalImage { return }
        }

        task = Task { [weak self] in
            guard let self else { return }

            if !self.isFinalImage {
                let fast = await Thumbnailer.shared.fastThumbnail(for: self.item)
                guard !Task.isCancelled else { return }
                if let fast {
                    self.show(fast.image, final: fast.isFinal)
                    if fast.isFinal {
                        self.task = nil
                        return
                    }
                }
            }

            let cg = await Thumbnailer.shared.thumbnail(for: self.item, maxPixel: 420)
            guard !Task.isCancelled else { return }
            self.task = nil
            if let cg { self.show(cg, final: true) }
        }
    }

    private func show(_ cg: CGImage, final: Bool) {
        image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        isFinalImage = final
        needsDisplay = true
        Perf.mark(final ? "thumb ready: \(item.name)" : "thumb fast: \(item.name)")
    }

    /// 取消加载并释放已解码的图（缓存里还有，回来时是瞬时的）。
    func unload() {
        task?.cancel()
        task = nil
        isFinalImage = false
        if image != nil {
            image = nil
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let bounds = self.bounds

        NSColor.black.withAlphaComponent(0.05).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()

        if let image, image.size.width > 0, image.size.height > 0 {
            let box = bounds.insetBy(dx: 6, dy: 6)
            let scale = min(box.width / image.size.width, box.height / image.size.height)
            let w = image.size.width * scale
            let h = image.size.height * scale
            let rect = NSRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1,
                       respectFlipped: true,
                       hints: [.interpolation: NSImageInterpolation.high.rawValue])
        }

        if item.kind == .video {
            let d: CGFloat = 26
            let circle = NSRect(x: bounds.maxX - d - 8, y: bounds.maxY - d - 8, width: d, height: d)
            NSColor.black.withAlphaComponent(0.55).setFill()
            NSBezierPath(ovalIn: circle).fill()

            let cx = circle.midX
            let cy = circle.midY
            let triangle = NSBezierPath()
            triangle.move(to: NSPoint(x: cx - 4, y: cy - 6))
            triangle.line(to: NSPoint(x: cx - 4, y: cy + 6))
            triangle.line(to: NSPoint(x: cx + 6, y: cy))
            triangle.close()
            NSColor.white.setFill()
            triangle.fill()
        }

        if isFavorite {
            let d: CGFloat = 24
            let circle = NSRect(x: 8, y: bounds.maxY - d - 8, width: d, height: d)
            NSColor.black.withAlphaComponent(0.55).setFill()
            NSBezierPath(ovalIn: circle).fill()

            let star = "★" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor.systemYellow
            ]
            let size = star.size(withAttributes: attrs)
            star.draw(at: NSPoint(x: circle.midX - size.width / 2,
                                  y: circle.midY - size.height / 2),
                      withAttributes: attrs)
        }

        if isSelected {
            NSColor.controlAccentColor.setStroke()
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 7, yRadius: 7)
            ring.lineWidth = 3
            ring.stroke()
        }
    }
}
