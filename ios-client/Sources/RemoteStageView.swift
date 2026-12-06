import SwiftUI
import UIKit
import CoreGraphics
import WebRTC

@MainActor
final class ViewportController: ObservableObject {
    @Published var zoomScale: CGFloat = 1.0
    fileprivate weak var stageView: RemoteStageUIView?

    func resetZoom() {
        stageView?.resetZoom()
    }

    func setZoom(_ scale: CGFloat) {
        stageView?.setZoom(scale)
    }

    func findCursorCenter() {
        stageView?.findCursorCenter()
    }
}

struct RemoteStageView: UIViewRepresentable {
    let track: RTCVideoTrack?
    let desktopSize: CGSize
    let fillMode: VideoFillMode
    let touchMode: TouchControlMode
    let sensitivity: CGFloat
    let reverseScroll: Bool
    @ObservedObject var viewport: ViewportController
    @Binding var isDraggingActive: Bool
    var onMove: (Int, Int) -> Void
    var onAbsoluteMouse: (Double, Double, String?, String?) -> Void
    var onButton: (String, String) -> Void
    var onScroll: (Int) -> Void
    var onToast: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> RemoteStageUIView {
        let view = RemoteStageUIView()
        viewport.stageView = view
        view.onZoomChanged = { scale in
            Task { @MainActor in
                viewport.zoomScale = scale
            }
        }
        view.onDragStateChanged = { dragging in
            Task { @MainActor in
                isDraggingActive = dragging
            }
        }
        applyProps(to: view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ uiView: RemoteStageUIView, context: Context) {
        viewport.stageView = uiView
        applyProps(to: uiView, coordinator: context.coordinator)
    }

    static func dismantleUIView(_ uiView: RemoteStageUIView, coordinator: Coordinator) {
        coordinator.boundTrack?.remove(uiView.videoView)
        coordinator.boundTrack = nil
        uiView.teardown()
    }

    private func applyProps(to view: RemoteStageUIView, coordinator: Coordinator) {
        if coordinator.boundTrack !== track {
            if let old = coordinator.boundTrack {
                old.remove(view.videoView)
            }
            if let newTrack = track {
                newTrack.add(view.videoView)
            }
            coordinator.boundTrack = track
        }
        view.updateConfig(
            desktopSize: desktopSize,
            fillMode: fillMode,
            touchMode: touchMode,
            sensitivity: sensitivity,
            reverseScroll: reverseScroll
        )
        view.onMove = onMove
        view.onAbsoluteMouse = onAbsoluteMouse
        view.onButton = onButton
        view.onScroll = onScroll
        view.onToast = onToast
    }

    final class Coordinator {
        var boundTrack: RTCVideoTrack?
    }
}

private final class DisplayLinkProxy: NSObject {
    weak var target: RemoteStageUIView?
    init(target: RemoteStageUIView) {
        self.target = target
    }
    @objc func onTick(_ link: CADisplayLink) {
        target?.handleDisplayLinkTick()
    }
}

final class RemoteStageUIView: UIView, RTCVideoViewDelegate {
    let videoView: RTCMTLVideoView = {
        let v = RTCMTLVideoView(frame: .zero)
        v.videoContentMode = .scaleAspectFit
        v.backgroundColor = .black
        v.isUserInteractionEnabled = false
        return v
    }()

    var onMove: ((Int, Int) -> Void)?
    var onAbsoluteMouse: ((Double, Double, String?, String?) -> Void)?
    var onButton: ((String, String) -> Void)?
    var onScroll: ((Int) -> Void)?
    var onToast: ((String) -> Void)?
    var onZoomChanged: ((CGFloat) -> Void)?
    var onDragStateChanged: ((Bool) -> Void)?

    private var desktopSize: CGSize = CGSize(width: 2560, height: 1440)
    private var fillMode: VideoFillMode = .contain
    private var touchMode: TouchControlMode = .touchpad
    private var sensitivity: CGFloat = 1.6
    private var reverseScroll: Bool = false

    private var vidBaseW: CGFloat = 160
    private var vidBaseH: CGFloat = 90
    private var vScale: CGFloat = 1.0
    private var vPanX: CGFloat = 0.0
    private var vPanY: CGFloat = 0.0

    private let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private let mediumImpact = UIImpactFeedbackGenerator(style: .medium)

    private var trackedTouches: [UITouch: CGPoint] = [:]
    private var gestureStartTime: CFTimeInterval = 0
    private var maxFingers: Int = 0
    private var totalMoved: CGFloat = 0
    private var lastTapTime: CFTimeInterval = 0
    private var lastTapPoint: CGPoint = .zero
    private var isLeftDragging: Bool = false
    private var longPressTimer: Timer?
    private var longPressFired: Bool = false
    private var longPressPoint: CGPoint = .zero

    private var twoActive: Bool = false
    private var twoFingerScrolling: Bool = false
    private var twoLastMidY: CGFloat = 0
    private var pInitDist: CGFloat = 0
    private var pInitScale: CGFloat = 1.0
    private var pInitPanX: CGFloat = 0
    private var pInitPanY: CGFloat = 0
    private var pInitMid: CGPoint = .zero
    private var pMaxScaleDelta: CGFloat = 0

    private var threeLastY: CGFloat = 0

    private var accDx: CGFloat = 0
    private var accDy: CGFloat = 0
    private var accScrollY: CGFloat = 0
    private var displayLink: CADisplayLink?
    private var linkProxy: DisplayLinkProxy?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        isMultipleTouchEnabled = true
        addSubview(videoView)
        videoView.delegate = self

        lightImpact.prepare()
        mediumImpact.prepare()

        let proxy = DisplayLinkProxy(target: self)
        linkProxy = proxy
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.onTick(_:)))
        link.isPaused = true
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        displayLink?.invalidate()
        longPressTimer?.invalidate()
    }

    func teardown() {
        longPressTimer?.invalidate()
        longPressTimer = nil
        displayLink?.invalidate()
        displayLink = nil
    }

    func updateConfig(
        desktopSize: CGSize,
        fillMode: VideoFillMode,
        touchMode: TouchControlMode,
        sensitivity: CGFloat,
        reverseScroll: Bool
    ) {
        let layoutChanged = self.desktopSize != desktopSize || self.fillMode != fillMode
        self.desktopSize = desktopSize
        self.fillMode = fillMode
        self.touchMode = touchMode
        self.sensitivity = sensitivity
        self.reverseScroll = reverseScroll
        if layoutChanged {
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = max(1, bounds.width)
        let h = max(1, bounds.height)
        let ar = (desktopSize.width > 0 && desktopSize.height > 0) ? (desktopSize.width / desktopSize.height) : (16.0 / 9.0)
        let boxAr = w / h

        if fillMode == .cover {
            if ar > boxAr {
                vidBaseH = h
                vidBaseW = h * ar
            } else {
                vidBaseW = w
                vidBaseH = w / ar
            }
        } else {
            if ar > boxAr {
                vidBaseW = w
                vidBaseH = w / ar
            } else {
                vidBaseH = h
                vidBaseW = h * ar
            }
        }

        videoView.bounds = CGRect(x: 0, y: 0, width: vidBaseW, height: vidBaseH)
        videoView.center = CGPoint(x: w * 0.5, y: h * 0.5)
        applyVideoTransform()
    }

    private func clampPan() {
        let w = max(1, bounds.width)
        let h = max(1, bounds.height)
        let effW = vidBaseW * vScale
        let effH = vidBaseH * vScale
        let maxX = max(0, (effW - w) * 0.5 + 32)
        let maxY = max(0, (effH - h) * 0.5 + 32)
        vPanX = min(maxX, max(-maxX, vPanX))
        vPanY = min(maxY, max(-maxY, vPanY))
        if vScale <= 1.02 && fillMode == .contain {
            vPanX = 0
            vPanY = 0
        }
    }

    private func applyVideoTransform() {
        if vScale < 1.02 {
            vScale = 1.0
        }
        clampPan()
        let tx = CGAffineTransform(translationX: vPanX, y: vPanY).scaledBy(x: vScale, y: vScale)
        videoView.transform = tx
        onZoomChanged?(vScale)
    }

    func resetZoom() {
        vScale = 1.0
        vPanX = 0
        vPanY = 0
        applyVideoTransform()
    }

    func setZoom(_ targetScale: CGFloat) {
        vScale = min(4.5, max(1.0, targetScale))
        applyVideoTransform()
    }

    func findCursorCenter() {
        let nx = min(0.98, max(0.02, Double((-vPanX / max(0.01, vScale)) / max(1, vidBaseW) + 0.5)))
        let ny = min(0.98, max(0.02, Double((-vPanY / max(0.01, vScale)) / max(1, vidBaseH) + 0.5)))
        onAbsoluteMouse?(nx, ny, nil, nil)
        onButton?("left", "up")
        lightImpact.impactOccurred()
        showRipple(at: CGPoint(x: bounds.midX, y: bounds.midY), isRight: false)
        onToast?("鼠标已召回当前画面中央")
    }

    private func pointToVideoNorm(_ pt: CGPoint) -> (nx: Double, ny: Double) {
        let dx = (pt.x - bounds.width * 0.5 - vPanX) / max(0.01, vScale)
        let dy = (pt.y - bounds.height * 0.5 - vPanY) / max(0.01, vScale)
        let nx = min(0.999, max(0.001, Double(dx / max(1, vidBaseW) + 0.5)))
        let ny = min(0.999, max(0.001, Double(dy / max(1, vidBaseH) + 0.5)))
        return (nx, ny)
    }

    private func showRipple(at point: CGPoint, isRight: Bool) {
        let layer = CAShapeLayer()
        let radius: CGFloat = 22
        layer.path = UIBezierPath(ovalIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)).cgPath
        layer.position = point
        layer.fillColor = UIColor.clear.cgColor
        layer.strokeColor = (isRight ? UIColor.systemPurple : UIColor.systemBlue).withAlphaComponent(0.9).cgColor
        layer.lineWidth = 2.0
        self.layer.addSublayer(layer)

        let scaleAnim = CABasicAnimation(keyPath: "transform.scale")
        scaleAnim.fromValue = 0.45
        scaleAnim.toValue = 1.45

        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = 1.0
        opacityAnim.toValue = 0.0

        let group = CAAnimationGroup()
        group.animations = [scaleAnim, opacityAnim]
        group.duration = 0.24
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.isRemovedOnCompletion = false
        group.fillMode = .forwards

        CATransaction.begin()
        CATransaction.setCompletionBlock {
            layer.removeFromSuperlayer()
        }
        layer.add(group, forKey: "ripple")
        CATransaction.commit()
    }

    private func scheduleFlush() {
        displayLink?.isPaused = false
    }

    func handleDisplayLinkTick() {
        let dx = Int(accDx)
        let dy = Int(accDy)
        if dx != 0 || dy != 0 {
            accDx -= CGFloat(dx)
            accDy -= CGFloat(dy)
            onMove?(dx, dy)
        }

        let wheel = Int(accScrollY)
        if abs(wheel) >= 10 {
            accScrollY -= CGFloat(wheel)
            onScroll?(wheel)
        }

        if abs(accDx) < 1 && abs(accDy) < 1 && abs(accScrollY) < 10 {
            displayLink?.isPaused = true
        }
    }

    private func cancelLongPress() {
        longPressTimer?.invalidate()
        longPressTimer = nil
    }

    private func beginTwoFinger(_ active: [UITouch]) {
        guard active.count >= 2 else { return }
        if isLeftDragging {
            isLeftDragging = false
            onDragStateChanged?(false)
            onButton?("left", "up")
        }
        let a = active[0].location(in: self)
        let b = active[1].location(in: self)
        twoActive = true
        twoFingerScrolling = false
        pInitDist = hypot(a.x - b.x, a.y - b.y)
        pInitScale = vScale
        pInitPanX = vPanX
        pInitPanY = vPanY
        pInitMid = CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
        twoLastMidY = pInitMid.y
        pMaxScaleDelta = 0
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let now = CACurrentMediaTime()
        let active = event?.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled } ?? Array(touches)
        let isFresh = trackedTouches.isEmpty || active.count == touches.count

        if isFresh {
            trackedTouches.removeAll()
            if isLeftDragging {
                isLeftDragging = false
                onDragStateChanged?(false)
                onButton?("left", "up")
            }
            gestureStartTime = now
            maxFingers = active.count
            totalMoved = 0
            twoActive = false
            twoFingerScrolling = false
            pMaxScaleDelta = 0
            longPressFired = false
        } else {
            maxFingers = max(maxFingers, active.count)
        }

        for t in touches {
            trackedTouches[t] = t.location(in: self)
        }

        if isFresh && active.count == 1, let first = active.first, (now - lastTapTime) < 0.26 {
            let pt = first.location(in: self)
            let tapDist = hypot(pt.x - lastTapPoint.x, pt.y - lastTapPoint.y)
            if touchMode != .direct || tapDist < 28 {
                isLeftDragging = true
                onDragStateChanged?(true)
                mediumImpact.impactOccurred()
                if touchMode == .direct {
                    let norm = pointToVideoNorm(pt)
                    onAbsoluteMouse?(norm.nx, norm.ny, "left", "down")
                } else {
                    onButton?("left", "down")
                }
            }
        }

        cancelLongPress()
        if isFresh && active.count == 1 && !isLeftDragging, let first = active.first {
            longPressPoint = first.location(in: self)
            longPressTimer = Timer.scheduledTimer(withTimeInterval: 0.46, repeats: false) { [weak self] _ in
                guard let self else { return }
                if self.maxFingers == 1 && self.totalMoved < 10 && !self.isLeftDragging && self.trackedTouches.count == 1 {
                    self.longPressFired = true
                    self.mediumImpact.impactOccurred()
                    if self.touchMode == .direct {
                        let norm = self.pointToVideoNorm(self.longPressPoint)
                        self.onAbsoluteMouse?(norm.nx, norm.ny, "right", "click")
                    } else {
                        self.onButton?("right", "click")
                    }
                    self.showRipple(at: self.longPressPoint, isRight: true)
                    self.onToast?("右键")
                }
            }
        }

        if active.count == 2 {
            cancelLongPress()
            beginTwoFinger(active)
        } else if active.count == 3 {
            cancelLongPress()
            twoActive = false
            var sumY: CGFloat = 0
            for t in active {
                sumY += t.location(in: self).y
            }
            threeLastY = sumY / 3.0
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let active = event?.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled } ?? []
        let n = active.count

        if n == 1 && maxFingers == 1, let t = active.first {
            let cur = t.location(in: self)
            guard let prev = trackedTouches[t] else {
                trackedTouches[t] = cur
                return
            }
            let rawDx = cur.x - prev.x
            let rawDy = cur.y - prev.y
            trackedTouches[t] = cur

            let step = hypot(rawDx, rawDy)
            totalMoved += step
            if totalMoved >= 10 {
                cancelLongPress()
            }
            if !longPressFired {
                if touchMode == .direct && isLeftDragging {
                    let scaleX = desktopSize.width / max(1, vidBaseW * vScale)
                    let scaleY = desktopSize.height / max(1, vidBaseH * vScale)
                    accDx += rawDx * scaleX
                    accDy += rawDy * scaleY
                } else {
                    let accel = 0.65 + min(1.65, pow(step, 0.72) * 0.16)
                    accDx += rawDx * sensitivity * accel
                    accDy += rawDy * sensitivity * accel
                }
                scheduleFlush()
            }
        } else if n == 2 {
            if !twoActive {
                beginTwoFinger(active)
            }
            let a = active[0].location(in: self)
            let b = active[1].location(in: self)
            trackedTouches[active[0]] = a
            trackedTouches[active[1]] = b

            let dist = hypot(a.x - b.x, a.y - b.y)
            let mid = CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
            totalMoved = max(totalMoved, hypot(mid.x - pInitMid.x, mid.y - pInitMid.y))

            let isPinching = (pInitDist > 12) && (abs(dist / pInitDist - 1.0) > 0.07 || pMaxScaleDelta > 0.05)
            if !isPinching && pInitScale <= 1.02 && fillMode == .contain {
                if !twoFingerScrolling && abs(mid.y - pInitMid.y) > 8 {
                    twoFingerScrolling = true
                }
                if twoFingerScrolling {
                    let dy = mid.y - twoLastMidY
                    twoLastMidY = mid.y
                    accScrollY += dy * 7.0 * (reverseScroll ? -1.0 : 1.0)
                    scheduleFlush()
                    return
                }
            } else {
                twoFingerScrolling = false
            }
            twoLastMidY = mid.y

            var newScale = pInitScale
            if pInitDist > 12 {
                let scaleRatio = dist / pInitDist
                if abs(scaleRatio - 1.0) > 0.05 || pMaxScaleDelta > 0.05 {
                    newScale = min(4.5, max(1.0, pInitScale * scaleRatio))
                    pMaxScaleDelta = max(pMaxScaleDelta, abs(newScale - pInitScale))
                }
            }
            let ratio = newScale / max(0.01, pInitScale)
            let anchorOffX = pInitMid.x - bounds.width * 0.5 - pInitPanX
            let anchorOffY = pInitMid.y - bounds.height * 0.5 - pInitPanY
            vScale = newScale
            vPanX = mid.x - bounds.width * 0.5 - anchorOffX * ratio
            vPanY = mid.y - bounds.height * 0.5 - anchorOffY * ratio
            applyVideoTransform()
        } else if n == 3 {
            var sumY: CGFloat = 0
            for t in active {
                let pt = t.location(in: self)
                sumY += pt.y
                trackedTouches[t] = pt
            }
            let avgY = sumY / 3.0
            let dy = avgY - threeLastY
            threeLastY = avgY
            totalMoved += abs(dy)
            accScrollY += dy * 7.0 * (reverseScroll ? -1.0 : 1.0)
            scheduleFlush()
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        var endPt = CGPoint.zero
        for t in touches {
            endPt = t.location(in: self)
            trackedTouches.removeValue(forKey: t)
        }
        let activeRemaining = event?.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled } ?? []
        if activeRemaining.count < 2 {
            twoActive = false
            twoFingerScrolling = false
        }
        if activeRemaining.isEmpty {
            trackedTouches.removeAll()
        }

        if trackedTouches.isEmpty {
            cancelLongPress()
            let dt = CACurrentMediaTime() - gestureStartTime
            if isLeftDragging {
                isLeftDragging = false
                onDragStateChanged?(false)
                onButton?("left", "up")
            } else if longPressFired {
                longPressFired = false
            } else if maxFingers == 1 && dt < 0.32 && totalMoved < 18 {
                lightImpact.impactOccurred()
                if touchMode == .direct {
                    let norm = pointToVideoNorm(endPt)
                    onAbsoluteMouse?(norm.nx, norm.ny, "left", "click")
                } else {
                    onButton?("left", "click")
                }
                showRipple(at: endPt, isRight: false)
                lastTapTime = CACurrentMediaTime()
                lastTapPoint = endPt
            } else if maxFingers == 2 && dt < 0.30 && totalMoved < 16 && pMaxScaleDelta < 0.08 {
                mediumImpact.impactOccurred()
                onButton?("right", "click")
                showRipple(at: endPt, isRight: true)
            } else if maxFingers == 3 && dt < 0.30 && totalMoved < 16 {
                if vScale > 1.25 {
                    resetZoom()
                    onToast?("↺ 已还原 1.0x")
                } else {
                    let targetScale: CGFloat = 2.0
                    let anchorOffX = endPt.x - bounds.width * 0.5 - vPanX
                    let anchorOffY = endPt.y - bounds.height * 0.5 - vPanY
                    let ratio = targetScale / max(0.01, vScale)
                    vScale = targetScale
                    vPanX = endPt.x - bounds.width * 0.5 - anchorOffX * ratio
                    vPanY = endPt.y - bounds.height * 0.5 - anchorOffY * ratio
                    applyVideoTransform()
                    onToast?("🔍 放大 2.0x")
                }
            }
            maxFingers = 0
            pMaxScaleDelta = 0
            accDx = 0
            accDy = 0
            accScrollY = 0
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        cancelLongPress()
        longPressFired = false
        for t in touches {
            trackedTouches.removeValue(forKey: t)
        }
        trackedTouches.removeAll()
        twoActive = false
        twoFingerScrolling = false
        maxFingers = 0
        accDx = 0
        accDy = 0
        accScrollY = 0
        if isLeftDragging {
            isLeftDragging = false
            onDragStateChanged?(false)
            onButton?("left", "up")
        }
    }

    func videoView(_ videoView: RTCVideoRenderer, didChangeVideoSize size: CGSize) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if size.width > 0 && size.height > 0 && self.desktopSize != size {
                self.desktopSize = size
                self.setNeedsLayout()
            }
        }
    }
}

struct ScrollRailView: UIViewRepresentable {
    let reverseScroll: Bool
    var onScroll: (Int) -> Void
    var onInteraction: (() -> Void)? = nil

    func makeUIView(context: Context) -> ScrollRailUIView {
        let v = ScrollRailUIView()
        v.reverseScroll = reverseScroll
        v.onScroll = onScroll
        v.onInteraction = onInteraction
        return v
    }

    func updateUIView(_ uiView: ScrollRailUIView, context: Context) {
        uiView.reverseScroll = reverseScroll
        uiView.onScroll = onScroll
        uiView.onInteraction = onInteraction
    }
}

final class ScrollRailUIView: UIView {
    var reverseScroll: Bool = false
    var onScroll: ((Int) -> Void)?
    var onInteraction: (() -> Void)?

    private let idleBg = UIColor(red: 0.06, green: 0.08, blue: 0.13, alpha: 0.68)
    private let activeBg = UIColor.systemBlue.withAlphaComponent(0.45)
    private let idleBorder = UIColor.white.withAlphaComponent(0.28).cgColor
    private let activeBorder = UIColor.systemBlue.cgColor
    private let lightImpact = UIImpactFeedbackGenerator(style: .light)

    private var startTime: CFTimeInterval = 0
    private var lastY: CGFloat = 0
    private var totalDragY: CGFloat = 0
    private var accumY: CGFloat = 0
    private var isActive: Bool = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = idleBg
        layer.cornerRadius = 15
        layer.borderWidth = 1.0
        layer.borderColor = idleBorder
        lightImpact.prepare()

        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.distribution = .equalSpacing
        stack.spacing = 8
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false

        for sym in ["▲", "⇅", "▼"] {
            let lbl = UILabel()
            lbl.text = sym
            lbl.font = UIFont.systemFont(ofSize: 12, weight: .bold)
            lbl.textColor = UIColor.white.withAlphaComponent(0.85)
            lbl.textAlignment = .center
            stack.addArrangedSubview(lbl)
        }

        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        startTime = CACurrentMediaTime()
        lastY = t.location(in: self).y
        totalDragY = 0
        accumY = 0
        isActive = true
        backgroundColor = activeBg
        layer.borderColor = activeBorder
        lightImpact.impactOccurred()
        onInteraction?()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isActive, let t = touches.first else { return }
        let y = t.location(in: self).y
        let dy = y - lastY
        lastY = y
        totalDragY += abs(dy)
        accumY += dy * 8.5 * (reverseScroll ? -1.0 : 1.0)
        let wheel = Int(accumY)
        if abs(wheel) >= 10 {
            accumY -= CGFloat(wheel)
            onScroll?(wheel)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let dt = CACurrentMediaTime() - startTime
        if isActive && dt < 0.22 && totalDragY < 6, let t = touches.first {
            let y = t.location(in: self).y
            let dir: Int = (y < bounds.height * 0.5) ? 120 : -120
            onScroll?(dir * (reverseScroll ? -1 : 1))
        }
        resetVisual()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        resetVisual()
    }

    private func resetVisual() {
        isActive = false
        accumY = 0
        backgroundColor = idleBg
        layer.borderColor = idleBorder
    }
}
