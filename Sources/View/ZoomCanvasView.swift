import AppKit
import QuartzCore

/// 缩放画布。坐标不翻转（原点在左下，y 向上）。
///
/// `zoom` 的含义固定：一个图像像素占多少屏幕 point。
/// 所以 100%（一个图像像素对一个物理像素）等于 1 / backingScaleFactor。
///
/// 缩放模型：锚点优先。
/// - 手势进行中：偏移只做宽松夹紧，光标下的图像点保持不动。
/// - 手势结束或静止 180 ms 后：动画夹回「不露出多余空白」的范围。
final class ZoomCanvasView: NSView {
    var onSwipe: ((Int) -> Void)?

    private var image: CGImage?
    private var isPlaceholder = false
    private var zoom: CGFloat = 1
    private var isFit = true
    private var offset: CGPoint = .zero
    /// 顺时针 90° 为一格。只属于本次预览，换图或清空即复位。
    private var quarterTurns = 0
    private var lastDrag: CGPoint?
    private var swipeAccum: CGFloat = 0

    // 手势与回弹
    private var settleWork: DispatchWorkItem?
    private var animTimer: Timer?
    private var animStart: CFTimeInterval = 0
    private var animFrom: CGPoint = .zero
    private var animTo: CGPoint = .zero
    private let settleDelay: TimeInterval = 0.18
    private let settleDuration: Double = 0.15

    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 图像与缩放状态

    /// 换文件：重置为适应窗口。
    func resetForNewFile(_ image: CGImage, placeholder: Bool = false) {
        cancelGesture()
        self.image = image
        self.isPlaceholder = placeholder
        quarterTurns = 0
        fit()
    }

    /// 同一张图内部换位图（占位图 → 整屏图）：保持当前缩放和取景，不跳。
    func replaceBitmap(_ image: CGImage, placeholder: Bool = false) {
        if self.image === image && self.isPlaceholder == placeholder { return }
        guard let old = self.image, old.width > 0, old.height > 0,
              bounds.width > 1, bounds.height > 1 else {
            resetForNewFile(image, placeholder: placeholder)
            return
        }
        // 同一张图的两份位图宽高比一致。位图像素变多，每像素对应的 point 按比例变小，
        // 视觉大小不变。视口中心对应的图像归一化点不变，所以 offset 不用改。
        let scale = min(CGFloat(image.width) / CGFloat(old.width),
                        CGFloat(image.height) / CGFloat(old.height))
        self.image = image
        self.isPlaceholder = placeholder
        if isFit {
            fit()
        } else {
            zoom /= max(scale, 0.0001)
            clampStrict()
            needsDisplay = true
        }
    }

    /// 切走或进入新图前清空，避免旧图残留。
    func clear() {
        guard image != nil else { return }
        cancelGesture()
        image = nil
        isPlaceholder = false
        quarterTurns = 0
        offset = .zero
        needsDisplay = true
    }

    private var deviceScale: CGFloat {
        window?.backingScaleFactor ?? 2
    }

    /// 100% 时一个图像像素对应的 point 数。
    private var actualZoom: CGFloat {
        1 / max(deviceScale, 1)
    }

    /// 旋转后在屏幕上占的尺寸。奇数格交换宽高。
    private var displaySize: CGSize {
        guard let image else { return .zero }
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        return quarterTurns % 2 == 0 ? CGSize(width: w, height: h) : CGSize(width: h, height: w)
    }

    private var fitZoom: CGFloat {
        let d = displaySize
        guard d.width > 0, d.height > 0, bounds.width > 1, bounds.height > 1 else { return 1 }
        return min(bounds.width / d.width, bounds.height / d.height)
    }

    private func fit() {
        isFit = true
        offset = .zero
        zoom = fitZoom
        needsDisplay = true
    }

    // MARK: - 缩放与夹紧

    /// 缩放下限是适应窗口，上限 32 倍。
    private func setZoom(_ value: CGFloat, anchor: CGPoint?, relaxed: Bool) {
        guard image != nil, zoom > 0, bounds.width > 1, bounds.height > 1 else { return }
        let old = zoom
        let fz = fitZoom
        let new = min(max(value, fz), 32)
        guard abs(new - old) > 0.000001 else { return }

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        if let anchor {
            let rx = anchor.x - center.x
            let ry = anchor.y - center.y
            let ratio = new / old
            offset.x = rx - (rx - offset.x) * ratio
            offset.y = ry - (ry - offset.y) * ratio
        }

        zoom = new
        if relaxed { clampRelaxed() } else { clampStrict() }
        isFit = abs(zoom - fz) < 0.0005 && abs(offset.x) < 0.5 && abs(offset.y) < 0.5
        needsDisplay = true
    }

    /// 严格夹紧：放大后不留多余空白；缩到适应窗口时强制居中。
    /// 图像小于视口的那一轴允许在视口内滑动，不强制居中。
    private func clampStrict() {
        guard image != nil, bounds.width > 1, bounds.height > 1 else {
            offset = .zero
            return
        }
        if zoom <= fitZoom * 1.0005 {
            zoom = fitZoom
            offset = .zero
            return
        }
        offset = strictTarget(for: offset)
    }

    private func strictTarget(for value: CGPoint) -> CGPoint {
        guard image != nil, bounds.width > 1, bounds.height > 1 else { return .zero }
        if zoom <= fitZoom * 1.0005 { return .zero }
        let d = displaySize
        let w = d.width * zoom
        let h = d.height * zoom
        let maxX = abs(w - bounds.width) / 2
        let maxY = abs(h - bounds.height) / 2
        return CGPoint(x: min(max(value.x, -maxX), maxX),
                       y: min(max(value.y, -maxY), maxY))
    }

    /// 宽松夹紧：手势进行中允许临时留白，保证至少 16 pt 图像在视口内。
    private func clampRelaxed() {
        guard image != nil, bounds.width > 1, bounds.height > 1 else {
            offset = .zero
            return
        }
        let d = displaySize
        let w = d.width * zoom
        let h = d.height * zoom
        let maxX = max(0, (w + bounds.width) / 2 - 16)
        let maxY = max(0, (h + bounds.height) / 2 - 16)
        offset.x = min(max(offset.x, -maxX), maxX)
        offset.y = min(max(offset.y, -maxY), maxY)
    }

    // MARK: - 手势与回弹

    private func beginZoomGesture() {
        settleWork?.cancel()
        settleWork = nil
        stopOffsetAnimation()
    }

    private func scheduleSettle() {
        settleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.settleWork = nil
            self?.settle()
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + settleDelay, execute: work)
    }

    private func endZoomGesture() {
        settleWork?.cancel()
        settleWork = nil
        settle()
    }

    /// 手势结束：把偏移动画夹回严格范围。
    private func settle() {
        guard image != nil, bounds.width > 1, bounds.height > 1 else { return }
        if zoom <= fitZoom * 1.0005 {
            fit()
            return
        }
        let target = strictTarget(for: offset)
        if hypot(target.x - offset.x, target.y - offset.y) > 0.5 {
            animateOffset(to: target)
        } else {
            offset = target
            isFit = abs(zoom - fitZoom) < 0.0005 && abs(offset.x) < 0.5 && abs(offset.y) < 0.5
            needsDisplay = true
        }
    }

    private func animateOffset(to target: CGPoint) {
        stopOffsetAnimation()
        animFrom = offset
        animTo = target
        animStart = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] t in
            guard let self else {
                t.invalidate()
                return
            }
            let p = min(1, (CACurrentMediaTime() - self.animStart) / self.settleDuration)
            let e = 1 - pow(1 - p, 3)
            self.offset = CGPoint(
                x: self.animFrom.x + (self.animTo.x - self.animFrom.x) * CGFloat(e),
                y: self.animFrom.y + (self.animTo.y - self.animFrom.y) * CGFloat(e)
            )
            self.needsDisplay = true
            if p >= 1 {
                self.offset = self.animTo
                self.stopOffsetAnimation()
                self.isFit = abs(self.zoom - self.fitZoom) < 0.0005
                    && abs(self.offset.x) < 0.5 && abs(self.offset.y) < 0.5
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        animTimer = timer
    }

    private func stopOffsetAnimation() {
        animTimer?.invalidate()
        animTimer = nil
    }

    private func cancelGesture() {
        settleWork?.cancel()
        settleWork = nil
        stopOffsetAnimation()
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fill(bounds)

        guard let image else { return }
        // 放大到 1:1 以上时关掉插值，像素边缘保持硬。占位图始终平滑插值。
        ctx.interpolationQuality = (!isPlaceholder && zoom >= actualZoom * 0.98) ? .none : .high

        // 绕图像中心（屏幕坐标）旋转后绘制原图。顺时针为正格，视图 y 向上，所以角度取负。
        let center = CGPoint(x: bounds.midX + offset.x, y: bounds.midY + offset.y)
        let w = CGFloat(image.width) * zoom
        let h = CGFloat(image.height) * zoom
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: -CGFloat(quarterTurns) * .pi / 2)
        ctx.draw(image, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
        ctx.restoreGState()
    }

    // MARK: - 旋转

    /// 顺时针旋转若干格。只改视图状态，不动位图与文件。
    /// 适应窗口态：重新适应。已放大态：绕视口中心旋转，缩放不变，视口中心的图像点不动。
    func rotate(clockwise quarters: Int) {
        guard image != nil else { return }
        cancelGesture()
        quarterTurns = ((quarterTurns + quarters) % 4 + 4) % 4
        if isFit {
            fit()
            return
        }
        offset = rotatePoint(offset, clockwise: quarters)
        zoom = max(zoom, fitZoom)
        settle()
    }

    /// 顺时针旋转向量的四分之一圈，视图坐标（y 向上）。
    private func rotatePoint(_ p: CGPoint, clockwise quarters: Int) -> CGPoint {
        switch ((quarters % 4) + 4) % 4 {
        case 1: return CGPoint(x: p.y, y: -p.x)
        case 2: return CGPoint(x: -p.x, y: -p.y)
        case 3: return CGPoint(x: -p.y, y: p.x)
        default: return p
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if isFit {
            fit()
        } else {
            clampStrict()
            needsDisplay = true
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if isFit { fit() }
    }

    func makeFirstResponderIfPossible() {
        window?.makeFirstResponder(self)
    }

    // MARK: - 滚轮、捏合、拖拽

    override func scrollWheel(with event: NSEvent) {
        guard image != nil else { return }

        // 触控板：双指滚动 = 平移（按住 ⌘ 改为缩放）。
        // 鼠标滚轮：滚轮 = 缩放（按住 ⌥ 改为平移）。
        if event.hasPreciseScrollingDeltas {
            if event.modifierFlags.contains(.command) {
                zoomScroll(event)
            } else {
                panScroll(event)
            }
        } else if event.modifierFlags.contains(.option) {
            panScroll(event)
        } else {
            zoomScroll(event)
        }
    }

    /// 滚轮/⌘+双指：以光标为锚缩放。惯性阶段忽略。
    private func zoomScroll(_ event: NSEvent) {
        if event.momentumPhase != [] { return }
        let factor: CGFloat
        if event.hasPreciseScrollingDeltas {
            factor = exp(event.scrollingDeltaY * 0.004)
        } else {
            factor = exp(event.scrollingDeltaY * 0.15)
        }

        beginZoomGesture()
        setZoom(zoom * factor, anchor: convert(event.locationInWindow, from: nil), relaxed: true)

        let phase = event.phase
        if phase.contains(.ended) || phase.contains(.cancelled) {
            endZoomGesture()
        } else {
            // 触控板带 phase；鼠标滚轮没有 phase，靠静止计时回弹。
            scheduleSettle()
        }
    }

    /// 双指/⌥+滚轮：平移。适应窗口时不平移，横向轻扫改为切图。
    private func panScroll(_ event: NSEvent) {
        cancelGesture()
        swipeAccum = 0

        // 适应窗口：横向轻扫切图。惯性阶段不触发，避免连切。
        if zoom <= fitZoom * 1.0005 {
            guard event.momentumPhase == [] else { return }
            guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 1.2 else { return }
            swipeAccum += event.scrollingDeltaX
            if abs(swipeAccum) > 60 {
                let delta = swipeAccum < 0 ? 1 : -1
                swipeAccum = 0
                onSwipe?(delta)
            }
            return
        }

        let d = Self.panDelta(dx: event.scrollingDeltaX,
                              dy: event.scrollingDeltaY,
                              inverted: event.isDirectionInvertedFromDevice,
                              followsFinger: Self.panFollowsFinger)
        offset.x += d.x
        offset.y += d.y
        clampStrict()
        needsDisplay = true
    }

    /// 平移方向偏好。true = 视野跟手（滑向哪看哪）；false = 图像跟手（拖动图片，等同于系统自然滚动语义）。
    static var panFollowsFinger: Bool { UserDefaults.standard.bool(forKey: "MVPanFollowsFinger") }

    /// 返回要加到 offset 上的图像位移（屏幕坐标，y 向上）。
    /// 先把 delta 还原成手指方向（向右为 +x，向上为 +y），再按偏好决定图像与手指同向或反向。
    static func panDelta(dx: CGFloat, dy: CGFloat, inverted: Bool, followsFinger: Bool) -> CGPoint {
        let fx = inverted ? dx : -dx     // 手指水平方向
        let fy = inverted ? -dy : dy     // 手指垂直方向
        return followsFinger ? CGPoint(x: -fx, y: -fy) : CGPoint(x: fx, y: fy)
    }

    override func magnify(with event: NSEvent) {
        guard image != nil else { return }
        beginZoomGesture()
        let factor = min(max(1 + event.magnification, 0.2), 5)
        setZoom(zoom * factor, anchor: convert(event.locationInWindow, from: nil), relaxed: true)

        let phase = event.phase
        if phase.contains(.ended) || phase.contains(.cancelled) {
            endZoomGesture()
        } else {
            scheduleSettle()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard image != nil else { return }
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)

        if event.clickCount == 2 {
            cancelGesture()
            if isFit {
                isFit = false
                setZoom(actualZoom, anchor: point, relaxed: true)
                settle()
            } else {
                fit()
            }
            return
        }
        lastDrag = point
    }

    override func mouseDragged(with event: NSEvent) {
        guard image != nil, let last = lastDrag else { return }
        let point = convert(event.locationInWindow, from: nil)
        offset.x += point.x - last.x
        offset.y += point.y - last.y
        clampStrict()
        needsDisplay = true
        lastDrag = point
    }

    override func mouseUp(with event: NSEvent) {
        lastDrag = nil
    }

    // MARK: - 0 / 1 / + / -

    override func keyDown(with event: NSEvent) {
        guard image != nil, let chars = event.charactersIgnoringModifiers else {
            super.keyDown(with: event)
            return
        }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        switch chars {
        case "0":
            cancelGesture()
            fit()
        case "1":
            cancelGesture()
            isFit = false
            setZoom(actualZoom, anchor: center, relaxed: false)
        case "+", "=":
            cancelGesture()
            isFit = false
            setZoom(zoom * 1.25, anchor: center, relaxed: false)
        case "-", "_":
            cancelGesture()
            isFit = false
            setZoom(zoom / 1.25, anchor: center, relaxed: false)
        case "r":
            rotate(clockwise: 1)
        case "R":
            rotate(clockwise: -1)
        default:
            super.keyDown(with: event)
        }
    }
}
