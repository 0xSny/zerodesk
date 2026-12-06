import SwiftUI
import UIKit
import WebRTC

private enum ActiveKeyboardOverlay {
    case none
    case nativeIME
    case pcKeyboard
}

struct BedsideControlView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var settings = ZeroDeskSettings()
    @StateObject private var rtc = WebRTCManager()
    @StateObject private var discovery = DiscoveryAndWoL()
    @StateObject private var viewport = ViewportController()

    @State private var inputText: String = ""
    @State private var isIMEFocused: Bool = false
    @State private var switchingToPCKeyboard: Bool = false
    @State private var isDragging: Bool = false
    @State private var isLandscape: Bool = true
    @State private var activeOverlay: ActiveKeyboardOverlay = .none
    @State private var showDrawer: Bool = false
    @State private var showPairingSheet: Bool = false
    @State private var showSleepConfirm: Bool = false

    @State private var hudVisible: Bool = true
    @State private var hudCollapsed: Bool = false
    @State private var hudIdleTask: Task<Void, Never>?

    @State private var lastSeenPasteboardCount: Int = UIPasteboard.general.changeCount
    @State private var showPastePromptBanner: Bool = false
    @State private var pasteBannerTask: Task<Void, Never>?

    private let portraitShortcuts: [(label: String, key: String)] = [
        ("Esc", "esc"), ("Enter", "enter"), ("退格", "backspace"),
        ("Tab", "tab"), ("桌面", "win+d"), ("切窗", "alt+tab"),
        ("复制", "ctrl+c"), ("粘贴", "ctrl+v"), ("撤销", "ctrl+z"),
        ("全选", "ctrl+a"), ("关标签", "ctrl+w"),
        ("↑", "up"), ("↓", "down"), ("←", "left"), ("→", "right")
    ]

    var body: some View {
        ZStack {
            Color(red: 0.03, green: 0.04, blue: 0.06).ignoresSafeArea()

            if isLandscape {
                landscapeLayout
            } else {
                portraitLayout
            }

            if showDrawer {
                drawerOverlay
            }

            toastOverlay
        }
        .statusBarHidden(isLandscape)
        .persistentSystemOverlays(isLandscape ? .hidden : .automatic)
        .defersSystemGestures(on: isLandscape ? .all : [])
        .onAppear {
            isLandscape = settings.defaultLandscape
            applyOrientationLock(landscape: isLandscape)
            rtc.updateKeepScreenAwake(settings.keepScreenAwake)
            wakeHud()

            if settings.lanHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                discovery.discoverHosts(cachedIP: "", httpPort: settings.lanPort)
            }

            if settings.hasAnyConfiguredEndpoint {
                rtc.smartConnect(settings: settings, discovery: discovery)
            } else {
                showPairingSheet = true
            }
        }
        .onChange(of: discovery.hosts) { hosts in
            if let first = hosts.first {
                if settings.lanHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    settings.lanHost = first.primaryIP
                    settings.lanPort = first.httpPort
                }
                if !first.macAddress.isEmpty {
                    settings.hostMAC = first.macAddress
                }
            }
        }
        .onChange(of: settings.keepScreenAwake) { enabled in
            rtc.updateKeepScreenAwake(enabled)
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                rtc.reconnectIfNeeded(settings: settings, discovery: discovery)
                if rtc.isConnected {
                    rtc.requestIDR()
                }
                checkClipboardPromptOnForeground()
            } else if phase == .background {
                UIApplication.shared.isIdleTimerDisabled = false
                if isDragging {
                    isDragging = false
                    rtc.sendMouseButton("left", action: "up")
                }
            }
        }
        .sheet(isPresented: $showPairingSheet) {
            PairingSettingsView(settings: settings, discovery: discovery, rtc: rtc)
        }
        .alert("确认让电脑立即进入睡眠状态？", isPresented: $showSleepConfirm) {
            Button("立即睡眠", role: .destructive) {
                rtc.sendSystemCommand("sleep")
            }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: - Landscape Fullscreen Layout

    private var landscapeLayout: some View {
        ZStack {
            // Layer 1: Fullscreen video & offline overlay (ignores screen edges AND keyboard)
            ZStack {
                RemoteStageView(
                    track: rtc.remoteVideoTrack,
                    desktopSize: rtc.desktopSize,
                    fillMode: settings.fillMode,
                    touchMode: settings.touchMode,
                    sensitivity: CGFloat(settings.sensitivity),
                    reverseScroll: settings.reverseScroll,
                    viewport: viewport,
                    isDraggingActive: $isDragging,
                    onMove: { dx, dy in rtc.sendMouseMove(dx: dx, dy: dy) },
                    onAbsoluteMouse: { nx, ny, btn, act in
                        rtc.sendMouseAbsolute(nx: nx, ny: ny, button: btn, action: act)
                    },
                    onButton: { btn, act in rtc.sendMouseButton(btn, action: act) },
                    onScroll: { dy in rtc.sendScroll(dy: dy) },
                    onToast: { msg in rtc.showToast(msg) }
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 0)
                        .stroke(isDragging ? Color.blue.opacity(0.65) : Color.clear, lineWidth: 2)
                        .allowsHitTesting(false)
                )

                if !rtc.isConnected {
                    offlineStatusOverlay
                }
            }
            .ignoresSafeArea(.all)

            // Layer 2: HUD & scroll rail (ignores keyboard so it never shifts or collides with NativeInputBar)
            ZStack {
                VStack(spacing: 0) {
                    if activeOverlay == .none {
                        if !hudCollapsed {
                            topFloatingHud
                                .padding(.top, 8)
                                .opacity(hudVisible ? 1.0 : 0.25)
                        } else {
                            HStack {
                                Spacer()
                                Button {
                                    hudCollapsed = false
                                    wakeHud()
                                } label: {
                                    Image(systemName: "slider.horizontal.3")
                                        .font(.caption.weight(.bold))
                                        .foregroundColor(.white)
                                        .padding(10)
                                        .background(.ultraThinMaterial)
                                        .clipShape(Circle())
                                }
                                .padding(.top, 10)
                                .padding(.trailing, 12)
                            }
                        }
                    }

                    if showPastePromptBanner && rtc.isConnected {
                        pasteBannerView
                            .padding(.top, 8)
                    }

                    Spacer()
                }

                if rtc.isConnected && !hudCollapsed && activeOverlay == .none && !showDrawer {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            ScrollRailView(
                                reverseScroll: settings.reverseScroll,
                                onScroll: { dy in rtc.sendScroll(dy: dy) },
                                onInteraction: { wakeHud() }
                            )
                            .frame(width: 32, height: 136)
                            .padding(.trailing, 10)
                            .opacity(hudVisible ? 0.95 : 0.52)
                        }
                        Spacer()
                    }
                }
            }
            .ignoresSafeArea(.keyboard)

            // Layer 3: Keyboard & IME bar (respects SwiftUI native keyboard avoidance cleanly)
            if activeOverlay != .none {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)

                    if activeOverlay == .nativeIME {
                        NativeInputBar(
                            text: $inputText,
                            isFocused: $isIMEFocused,
                            realtimeTyping: $settings.realtimeTyping,
                            isLandscape: true,
                            onSendSmartText: { txt, forcePaste in
                                rtc.sendSmartText(txt, forcePaste: forcePaste)
                            },
                            onSendUnicodeText: { txt in
                                rtc.sendUnicodeText(txt)
                            },
                            onSendShortcut: { key in
                                rtc.sendShortcut(key)
                            },
                            onPasteClipboard: {
                                rtc.pushClipboardToPC(paste: true)
                            },
                            onSwitchToPCKeyboard: {
                                switchingToPCKeyboard = true
                                isIMEFocused = false
                                activeOverlay = .pcKeyboard
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                    switchingToPCKeyboard = false
                                }
                            },
                            onClose: {
                                isIMEFocused = false
                                activeOverlay = .none
                            },
                            onDismissed: {
                                if !switchingToPCKeyboard && activeOverlay == .nativeIME {
                                    activeOverlay = .none
                                }
                            }
                        )
                    } else if activeOverlay == .pcKeyboard {
                        VirtualKeyboardView(
                            onSendUnicode: { txt in rtc.sendUnicodeText(txt) },
                            onSendShortcut: { key in rtc.sendShortcut(key) },
                            onSwitchToIME: {
                                activeOverlay = .nativeIME
                                isIMEFocused = true
                            },
                            onClose: {
                                activeOverlay = .none
                            }
                        )
                    }
                }
            }
        }
    }

    private var topFloatingHud: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button {
                    wakeHud()
                    if rtc.isConnected {
                        closeOverlays()
                        showDrawer = true
                    } else {
                        rtc.smartConnect(settings: settings, discovery: discovery)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(rtc.isConnected ? Color.green : (rtc.isConnecting || rtc.isWakingPC ? Color.orange : Color.red))
                            .frame(width: 7, height: 7)
                        if rtc.isConnected {
                            Text("\(rtc.activeRoute.rawValue) · \(rtc.rttMs)ms")
                        } else {
                            Text(rtc.statusText)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())
                }
                .fixedSize()

                if viewport.zoomScale > 1.03 {
                    Button("\(String(format: "%.1fx", viewport.zoomScale)) ↺") {
                        wakeHud()
                        viewport.resetZoom()
                    }
                    .hudChipStyle()
                    .fixedSize()
                }

                Button(settings.touchMode.hudTitle) {
                    wakeHud()
                    settings.touchMode = (settings.touchMode == .direct) ? .touchpad : .direct
                    rtc.showToast(settings.touchMode == .direct ? "已切直点模式：指哪点哪" : "已切触控板模式：单指滑光标")
                }
                .hudChipStyle(highlighted: settings.touchMode == .direct)
                .fixedSize()

                Button {
                    wakeHud()
                    rtc.pushClipboardToPC(paste: true)
                } label: {
                    Text("📋 粘贴")
                }
                .hudChipStyle()
                .fixedSize()

                Button(rtc.blackoutEnabled ? "🌙 黑幕" : "🌙") {
                    wakeHud()
                    rtc.toggleBlackout()
                }
                .hudChipStyle(highlighted: rtc.blackoutEnabled, highlightColor: .indigo)
                .fixedSize()

                Button("🎯 找鼠标") {
                    wakeHud()
                    viewport.findCursorCenter()
                }
                .hudChipStyle()
                .fixedSize()

                Button("⌨️ 键盘") {
                    wakeHud()
                    toggleSmartKeyboard()
                }
                .hudChipStyle(highlighted: activeOverlay != .none)
                .fixedSize()

                Button {
                    wakeHud()
                    let next = !showDrawer
                    closeOverlays()
                    showDrawer = next
                } label: {
                    Image(systemName: "gearshape.fill")
                }
                .hudChipStyle()
                .fixedSize()

                Button {
                    closeOverlays()
                    hudCollapsed = true
                } label: {
                    Image(systemName: "xmark")
                }
                .hudChipStyle()
                .fixedSize()
            }
            .font(.caption2.weight(.semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 10)
        }
    }

    // MARK: - Portrait Bedside Layout

    private var portraitLayout: some View {
        VStack(spacing: 0) {
            ZStack {
                RemoteStageView(
                    track: rtc.remoteVideoTrack,
                    desktopSize: rtc.desktopSize,
                    fillMode: settings.fillMode,
                    touchMode: settings.touchMode,
                    sensitivity: CGFloat(settings.sensitivity),
                    reverseScroll: settings.reverseScroll,
                    viewport: viewport,
                    isDraggingActive: $isDragging,
                    onMove: { dx, dy in rtc.sendMouseMove(dx: dx, dy: dy) },
                    onAbsoluteMouse: { nx, ny, btn, act in
                        rtc.sendMouseAbsolute(nx: nx, ny: ny, button: btn, action: act)
                    },
                    onButton: { btn, act in rtc.sendMouseButton(btn, action: act) },
                    onScroll: { dy in rtc.sendScroll(dy: dy) },
                    onToast: { msg in rtc.showToast(msg) }
                )

                if !rtc.isConnected {
                    offlineStatusOverlay
                }

                VStack {
                    HStack(spacing: 6) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(rtc.isConnected ? Color.green : Color.red)
                                .frame(width: 7, height: 7)
                            Text(rtc.isConnected ? "\(rtc.activeRoute.rawValue) · \(rtc.rttMs)ms · \(rtc.fps)fps" : rtc.statusText)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.ultraThinMaterial)
                        .clipShape(Capsule())

                        Spacer()

                        Button {
                            toggleOrientation()
                        } label: {
                            Image(systemName: "rectangle.landscape")
                        }
                        .hudChipStyle()

                        Button {
                            closeOverlays()
                            showDrawer = true
                        } label: {
                            Image(systemName: "gearshape.fill")
                        }
                        .hudChipStyle()
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundColor(.white)
                    .padding(8)
                    Spacer()
                }
            }
            .frame(maxHeight: UIScreen.main.bounds.height * 0.38)

            portraitToolbar

            VStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18)
                        .fill(
                            RadialGradient(
                                colors: [Color(white: 0.11), Color(white: 0.06)],
                                center: .center,
                                startRadius: 10,
                                endRadius: 240
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 18)
                                .stroke(isDragging ? Color.blue : Color.white.opacity(0.12), lineWidth: 1.2)
                        )

                    VStack(spacing: 4) {
                        Text("单指滑光标 · 轻点左键 · 双击按住拖拽")
                        Text("双指轻点右键 · 双指上下滑滚轮")
                    }
                    .font(.caption2)
                    .foregroundColor(.gray)
                    .allowsHitTesting(false)

                    TouchpadGestureView(
                        sensitivity: CGFloat(settings.sensitivity),
                        reverseScroll: settings.reverseScroll,
                        onMove: { dx, dy in rtc.sendMouseMove(dx: dx, dy: dy) },
                        onButton: { btn, act in rtc.sendMouseButton(btn, action: act) },
                        onScroll: { dy in rtc.sendScroll(dy: dy) },
                        isDraggingActive: $isDragging
                    )
                }

                HStack(spacing: 8) {
                    mouseButton("左键") { rtc.sendMouseButton("left", action: "click") }
                    mouseButton("中键") { rtc.sendMouseButton("middle", action: "click") }
                        .frame(maxWidth: 80)
                    mouseButton("右键") { rtc.sendMouseButton("right", action: "click") }
                }
                .frame(height: 42)
            }
            .padding(10)
        }
    }

    private var portraitToolbar: some View {
        VStack(spacing: 7) {
            HStack(spacing: 6) {
                TextField("输入中文或英文直接上屏...", text: $inputText)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color(white: 0.13))
                    .cornerRadius(9)
                    .submitLabel(.send)
                    .onSubmit {
                        let clean = inputText
                        guard !clean.isEmpty else { return }
                        rtc.sendSmartText(clean, forcePaste: false)
                        inputText = ""
                    }

                Button("上屏") {
                    let clean = inputText
                    guard !clean.isEmpty else { return }
                    rtc.sendSmartText(clean, forcePaste: false)
                    inputText = ""
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(Color.blue)
                .foregroundColor(.white)
                .cornerRadius(9)

                Button("📋") {
                    rtc.pushClipboardToPC(paste: true)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(Color(white: 0.15))
                .foregroundColor(.white)
                .cornerRadius(9)

                Button(rtc.blackoutEnabled ? "🌙 开" : "🌙") {
                    rtc.toggleBlackout()
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(rtc.blackoutEnabled ? Color.indigo : Color(white: 0.15))
                .foregroundColor(.white)
                .cornerRadius(9)
            }
            .font(.caption)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    quickChip("⚡ 唤醒", tint: .orange) {
                        rtc.wakeAndConnect(settings: settings, discovery: discovery)
                    }
                    quickChip("📥 取剪贴板") { rtc.pullClipboardFromPC() }
                    quickChip("静音") { rtc.sendSystemCommand("vol_mute") }
                    quickChip("音量-") { rtc.sendSystemCommand("vol_down") }
                    quickChip("音量+") { rtc.sendSystemCommand("vol_up") }
                    quickChip("睡眠", tint: .red) { showSleepConfirm = true }

                    ForEach(portraitShortcuts, id: \.key) { item in
                        quickChip(item.label) {
                            rtc.sendShortcut(item.key)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(white: 0.08))
    }

    // MARK: - Overlays

    private var offlineStatusOverlay: some View {
        VStack(spacing: 10) {
            if rtc.isConnecting || rtc.isWakingPC {
                ProgressView()
                    .tint(.white)
            }

            Text(rtc.isWakingPC ? "正在远程开机..." : rtc.statusText)
                .font(.subheadline.bold())
                .foregroundColor(.white)

            if rtc.isWakingPC && !rtc.wakeProgressText.isEmpty {
                Text(rtc.wakeProgressText)
                    .font(.caption2)
                    .foregroundColor(Color(red: 0.65, green: 0.85, blue: 1.0))
                    .multilineTextAlignment(.center)
            } else if !rtc.errorMessage.isEmpty {
                Text(rtc.errorMessage)
                    .font(.caption2)
                    .foregroundColor(Color(red: 1.0, green: 0.65, blue: 0.65))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            } else if rtc.pcOfflineViaGateway {
                Text("N1 网关在线，家里的 Windows 电脑当前处于关机或睡眠状态")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            } else if !rtc.activeEndpointURL.isEmpty {
                Text("目标入口: \(rtc.activeEndpointURL)")
                    .font(.caption2)
                    .foregroundColor(.gray)
            }

            HStack(spacing: 10) {
                if rtc.pcOfflineViaGateway || !settings.hostMAC.isEmpty || settings.wanBaseURL != nil {
                    Button(rtc.isWakingPC ? "等待开机中..." : "⚡ 一键远程开机") {
                        rtc.wakeAndConnect(settings: settings, discovery: discovery)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .disabled(rtc.isWakingPC)
                }

                Button("🔄 立即重连") {
                    rtc.smartConnect(settings: settings, discovery: discovery)
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .disabled(!settings.hasAnyConfiguredEndpoint || rtc.isWakingPC)

                Button("⚙️ 连接设置") {
                    showPairingSheet = true
                }
                .buttonStyle(.bordered)
                .tint(.white)
            }
            .font(.caption)
        }
        .padding(18)
        .frame(maxWidth: 420)
        .background(Color.black.opacity(0.75))
        .cornerRadius(16)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .padding(.horizontal, 20)
    }

    private var drawerOverlay: some View {
        ZStack(alignment: .trailing) {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture {
                    showDrawer = false
                }

            ControlDrawerView(
                rtc: rtc,
                settings: settings,
                viewport: viewport,
                isLandscape: isLandscape,
                onToggleOrientation: { toggleOrientation() },
                onOpenPairing: { showPairingSheet = true },
                onReconnect: { rtc.smartConnect(settings: settings, discovery: discovery) },
                onWake: { rtc.wakeAndConnect(settings: settings, discovery: discovery) },
                onRequestSleep: { showSleepConfirm = true },
                onClose: { showDrawer = false }
            )
            .ignoresSafeArea(edges: .vertical)
        }
    }

    private var pasteBannerView: some View {
        HStack(spacing: 8) {
            Button {
                showPastePromptBanner = false
                pasteBannerTask?.cancel()
                rtc.pushClipboardToPC(paste: true)
            } label: {
                Text("📋 检测到新剪贴板，点此粘贴到电脑")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.blue.opacity(0.92))
                    .clipShape(Capsule())
            }

            Button {
                showPastePromptBanner = false
                pasteBannerTask?.cancel()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(.white.opacity(0.75))
            }
        }
        .shadow(radius: 6)
    }

    @ViewBuilder
    private var toastOverlay: some View {
        if let msg = rtc.toastMessage, !msg.isEmpty {
            VStack {
                if activeOverlay != .none {
                    toastPill(msg)
                        .padding(.top, 52)
                    Spacer()
                } else {
                    Spacer()
                    toastPill(msg)
                        .padding(.bottom, 26)
                }
            }
            .allowsHitTesting(false)
            .ignoresSafeArea(.keyboard)
        }
    }

    private func toastPill(_ msg: String) -> some View {
        Text(msg)
            .font(.caption.weight(.semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.82))
            .clipShape(Capsule())
            .overlay(
                Capsule().stroke(Color.white.opacity(0.15), lineWidth: 1)
            )
    }

    // MARK: - Helpers

    private func quickChip(_ title: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(white: 0.14))
            .foregroundColor(tint ?? .white)
            .cornerRadius(8)
    }

    private func mouseButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption)
                .foregroundColor(.gray)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(white: 0.09))
                .cornerRadius(12)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.white.opacity(0.1), lineWidth: 1)
                )
        }
    }

    private func toggleSmartKeyboard() {
        if activeOverlay != .none {
            isIMEFocused = false
            activeOverlay = .none
        } else {
            showDrawer = false
            activeOverlay = .nativeIME
            isIMEFocused = true
        }
    }

    private func closeOverlays() {
        showDrawer = false
        isIMEFocused = false
        activeOverlay = .none
    }

    private func wakeHud() {
        hudVisible = true
        hudIdleTask?.cancel()
        hudIdleTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_200_000_000)
            guard !Task.isCancelled else { return }
            if !showDrawer && activeOverlay == .none && !showPairingSheet {
                withAnimation(.easeOut(duration: 0.25)) {
                    hudVisible = false
                }
            }
        }
    }

    private func checkClipboardPromptOnForeground() {
        let currentCount = UIPasteboard.general.changeCount
        guard currentCount != lastSeenPasteboardCount else { return }
        lastSeenPasteboardCount = currentCount
        guard settings.smartClipboardPrompt, rtc.isConnected, UIPasteboard.general.hasStrings else { return }

        pasteBannerTask?.cancel()
        showPastePromptBanner = true
        pasteBannerTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            showPastePromptBanner = false
        }
    }

    private func toggleOrientation() {
        isLandscape.toggle()
        applyOrientationLock(landscape: isLandscape)
    }

    private func applyOrientationLock(landscape: Bool) {
        let mask: UIInterfaceOrientationMask = landscape ? .landscape : .portrait
        AppOrientationDelegate.orientationLock = mask
        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        windowScene.windows.first?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }
}

private extension View {
    func hudChipStyle(highlighted: Bool = false, highlightColor: Color = .blue) -> some View {
        self
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(highlighted ? highlightColor.opacity(0.85) : Color.black.opacity(0.55))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(Color.white.opacity(highlighted ? 0.35 : 0.14), lineWidth: 1)
            )
    }
}
