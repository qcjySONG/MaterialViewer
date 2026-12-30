import AppKit

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var mainVC: MainViewController?
    private var pendingOpen: URL?
    private var didLaunch = false
    private var panFingerItem: NSMenuItem?
    private var panImageItem: NSMenuItem?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        buildMenu()
        FullImageStore.shared.configure()

        let root = MainViewController()
        mainVC = root

        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 840),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 760, height: 520)
        w.title = "MaterialViewer"
        w.contentViewController = root
        w.center()
        w.makeKeyAndOrderFront(nil)
        window = w
        NSApp.activate(ignoringOtherApps: true)

        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window, window.isKeyWindow else {
                return event
            }
            return self.mainVC?.handleKey(event) == true ? nil : event
        }

        didLaunch = true
        if let pending = pendingOpen {
            pendingOpen = nil
            root.open(pending)
        } else if let arg = CommandLine.arguments.dropFirst().first(where: { !$0.hasPrefix("-") }) {
            root.open(URL(fileURLWithPath: arg))
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let first = urls.first else { return }
        if didLaunch, let mainVC {
            mainVC.open(first)
        } else {
            pendingOpen = first
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    @objc func openDocument(_ sender: Any?) {
        guard let mainVC else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "打开图片、视频或文件夹"
        if panel.runModal() == .OK, let url = panel.url {
            mainVC.open(url)
        }
    }

    @objc private func toggleFullScreen(_ sender: Any?) {
        window?.toggleFullScreen(nil)
    }

    @objc func exportFavorites(_ sender: Any?) {
        mainVC?.exportFavorites()
    }

    @objc private func setPanFollowsFinger(_ sender: Any?) {
        setPanMode(followsFinger: true)
    }

    @objc private func setPanFollowsImage(_ sender: Any?) {
        setPanMode(followsFinger: false)
    }

    private func setPanMode(followsFinger: Bool) {
        UserDefaults.standard.set(followsFinger, forKey: "MVPanFollowsFinger")
        panFingerItem?.state = followsFinger ? .on : .off
        panImageItem?.state = followsFinger ? .off : .on
    }

    private func buildMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        appMenu.addItem(withTitle: "关于 MaterialViewer",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                        keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 MaterialViewer", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 MaterialViewer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let fileItem = NSMenuItem()
        mainMenu.addItem(fileItem)
        let fileMenu = NSMenu(title: "文件")
        fileItem.submenu = fileMenu
        let openItem = NSMenuItem(title: "打开…", action: #selector(openDocument(_:)), keyEquivalent: "o")
        openItem.target = self
        fileMenu.addItem(openItem)
        fileMenu.addItem(.separator())
        let exportItem = NSMenuItem(title: "导出收藏…", action: #selector(exportFavorites(_:)), keyEquivalent: "e")
        exportItem.target = self
        fileMenu.addItem(exportItem)

        let viewItem = NSMenuItem()
        mainMenu.addItem(viewItem)
        let viewMenu = NSMenu(title: "显示")
        viewItem.submenu = viewMenu
        let fsItem = NSMenuItem(title: "切换全屏", action: #selector(toggleFullScreen(_:)), keyEquivalent: "f")
        fsItem.keyEquivalentModifierMask = [.command, .control]
        fsItem.target = self
        viewMenu.addItem(fsItem)
        viewMenu.addItem(.separator())

        let panFinger = NSMenuItem(title: "平移跟随手指（滑向哪看哪）", action: #selector(setPanFollowsFinger(_:)), keyEquivalent: "")
        panFinger.target = self
        panFinger.state = ZoomCanvasView.panFollowsFinger ? .on : .off
        viewMenu.addItem(panFinger)
        panFingerItem = panFinger

        let panImage = NSMenuItem(title: "平移跟随图像（拖动感）", action: #selector(setPanFollowsImage(_:)), keyEquivalent: "")
        panImage.target = self
        panImage.state = ZoomCanvasView.panFollowsFinger ? .off : .on
        viewMenu.addItem(panImage)
        panImageItem = panImage

        NSApp.mainMenu = mainMenu
    }
}
