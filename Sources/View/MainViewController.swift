import AppKit
import UniformTypeIdentifiers

/// 根视图控制器：持有 store，在网格与大图之间切换，负责全局按键。
@MainActor
final class MainViewController: NSViewController {
    let store = MediaStore()

    private let gridVC = GridViewController()
    private let viewerVC = ViewerViewController()
    private var current: NSViewController?

    private var scanTask: Task<Void, Never>?
    private var openToken = 0

    override func loadView() {
        let root = DropView(frame: NSRect(x: 0, y: 0, width: 1280, height: 840))
        root.onDrop = { [weak self] url in self?.open(url) }
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        viewerVC.store = store
        viewerVC.onSwipe = { [weak self] delta in _ = self?.move(delta) }

        gridVC.onSelect = { [weak self] idx in
            self?.store.setIndex(idx)
        }
        gridVC.onActivate = { [weak self] idx in
            guard let self else { return }
            self.store.setIndex(idx)
            self.showViewer()
        }

        // 启动时先显示空状态。先让视图加载，再喂数据，否则 viewDidLoad 会覆盖显隐状态。
        _ = gridVC.view
        gridVC.show(items: [], selected: nil)
        show(gridVC)
    }

    // MARK: - 打开

    /// 打开不阻塞主线程：目录在后台扫描；单个文件先把这一张显示出来，扫描完再补齐序列。
    func open(_ url: URL) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return }

        openToken &+= 1
        let token = openToken
        scanTask?.cancel()

        if isDirectory.boolValue {
            Perf.mark("open folder begin: \(url.lastPathComponent)")
            view.window?.title = url.lastPathComponent
            gridVC.setLoading()
            show(gridVC)
            scanTask = Task { [weak self] in
                let items = await Task.detached(priority: .userInitiated) { MediaScanner.scan(url) }.value
                guard let self, !Task.isCancelled, token == self.openToken else { return }
                Perf.mark("scan done: \(items.count) items")
                self.store.replace(folder: url, items: items, index: 0)
                self.gridVC.show(items: items, selected: items.isEmpty ? nil : 0)
                if !items.isEmpty, self.current === self.gridVC {
                    self.view.window?.makeFirstResponder(self.gridVC.grid)
                }
            }
            return
        }

        let folder = url.deletingLastPathComponent()
        let single = MediaItem(url: url, kind: MediaKind.infer(from: url), fileSize: Self.fileSize(of: url))
        store.replace(folder: folder, items: [single], index: 0)
        view.window?.title = folder.lastPathComponent
        gridVC.show(items: [single], selected: 0)
        showViewer()

        scanTask = Task { [weak self] in
            let scanned = await Task.detached(priority: .userInitiated) { MediaScanner.scan(folder) }.value
            guard let self, !Task.isCancelled, token == self.openToken, !scanned.isEmpty else { return }
            let at = scanned.firstIndex(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) ?? 0
            self.store.replace(folder: folder, items: scanned, index: at)
            self.gridVC.show(items: scanned, selected: at)
            if self.current === self.viewerVC, let item = self.store.current {
                self.viewerVC.show(index: at, total: scanned.count, item: item)
            }
        }
    }

    private static func fileSize(of url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return values?.fileSize.map { Int64($0) }
    }

    // MARK: - 切换

    private func show(_ vc: NSViewController) {
        guard current !== vc else { return }
        current?.view.removeFromSuperview()
        if vc.parent == nil { addChild(vc) }
        vc.view.frame = view.bounds
        vc.view.autoresizingMask = [.width, .height]
        view.addSubview(vc.view)
        current = vc
    }

    private func showViewer() {
        guard let item = store.current else { return }
        gridVC.cancelLoads()
        viewerVC.show(index: store.index, total: store.items.count, item: item)
        show(viewerVC)
        viewerVC.focus()
    }

    private func leaveViewer() {
        PlayerModel.shared.pause()
        gridVC.select(index: store.index, scroll: true)
        show(gridVC)
        gridVC.refreshVisible()
        view.window?.makeFirstResponder(gridVC.grid)
    }

    private func syncUI() {
        guard let item = store.current else { return }
        if current === gridVC {
            gridVC.select(index: store.index, scroll: true)
        } else {
            viewerVC.show(index: store.index, total: store.items.count, item: item)
            viewerVC.focus()
        }
    }

    // MARK: - 按键

    /// 返回 true 表示按键已消费。
    func handleKey(_ event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) { return false }
        switch event.keyCode {
        case 123: return move(-1)              // ←
        case 124: return move(1)               // →
        case 125: return current === gridVC ? moveRow(1) : false   // ↓
        case 126: return current === gridVC ? moveRow(-1) : false  // ↑
        case 53:                               // esc
            guard current === viewerVC else { return false }
            leaveViewer()
            return true
        case 49:                               // space
            if current === gridVC {
                guard !store.items.isEmpty else { return false }
                showViewer()
                return true
            }
            if let item = store.current {
                if item.kind == .video {
                    PlayerModel.shared.toggle()
                    return true
                }
                if item.kind == .image {
                    toggleFavorite()
                    return true
                }
            }
            return false
        case 36:                               // return
            guard current === gridVC, !store.items.isEmpty else { return false }
            showViewer()
            return true
        case 3:                                // f
            view.window?.toggleFullScreen(nil)
            return true
        default:
            return false
        }
    }

    @discardableResult
    private func move(_ delta: Int) -> Bool {
        guard !store.items.isEmpty else { return false }
        guard store.step(delta) else { return true }   // 到头：吃掉按键，不动作
        syncUI()
        return true
    }

    // MARK: - 收藏

    /// 大图图片模式下空格：切换当前图的收藏状态。只改名单，不动文件。
    private func toggleFavorite() {
        guard let item = store.current, item.kind == .image else { return }
        let added = FavoriteStore.shared.toggle(item.url)
        gridVC.setFavorite(index: store.index, isFavorite: added)
        viewerVC.refreshFavoriteState()
        Perf.mark(added ? "favorite add: \(item.name)" : "favorite remove: \(item.name)")
    }

    /// 导出收藏：复制到用户选定的文件夹。不移动源文件。
    func exportFavorites() {
        let paths = FavoriteStore.shared.paths
        guard !paths.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "还没有收藏"
            alert.informativeText = "在大图里看图片时按空格，即可收藏。"
            alert.runModal()
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "导出"
        panel.message = "选择存放收藏图片的文件夹"
        guard panel.runModal() == .OK, let dest = panel.url else { return }

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                FavoriteExporter.export(paths: paths, to: dest)
            }.value
            guard let self, self.view.window != nil else { return }

            var lines: [String] = []
            if result.skippedExisting > 0 { lines.append("跳过 \(result.skippedExisting) 张：目标里已有同名文件或源目相同") }
            if result.missing > 0 { lines.append("跳过 \(result.missing) 张：原文件已不存在") }
            if result.failed > 0 { lines.append("失败 \(result.failed) 张") }

            let alert = NSAlert()
            alert.messageText = "已复制 \(result.copied) 张收藏图片"
            alert.informativeText = lines.isEmpty ? "全部复制成功。" : lines.joined(separator: "\n")
            alert.runModal()
        }
    }

    private func moveRow(_ delta: Int) -> Bool {
        guard !store.items.isEmpty else { return false }
        let next = store.index + delta * max(1, gridVC.columns)
        guard store.items.indices.contains(next) else { return true }
        store.setIndex(next)
        gridVC.select(index: store.index, scroll: true)
        return true
    }
}

/// 根视图：接收 Finder 拖进来的文件 URL。
final class DropView: NSView {
    var onDrop: ((URL) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
              let first = urls.first else { return false }
        onDrop?(first)
        return true
    }
}
