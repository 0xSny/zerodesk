import Foundation
import Combine
import CoreGraphics
import Network
import UIKit
import WebRTC

private struct ConnectPayload: Encodable {
    let pin: String
    let password: String?
    let sdp: String
    let type: String
}

private struct ConnectReply: Decodable {
    let sdp: String
    let type: String?
    let width: Int?
    let height: Int?
    let targetFPS: Int?
    let bitrateKbps: Int?

    enum CodingKeys: String, CodingKey {
        case sdp, type, width, height
        case targetFPS = "target_fps"
        case bitrateKbps = "bitrate_kbps"
    }
}

private struct ICERequestPayload: Encodable {
    let pin: String
    let password: String?
}

private struct ICEReply: Decodable {
    let wanEnabled: Bool?
    let requirePin: Bool?
    let requirePassword: Bool?
    let iceServers: [ICEServerEntry]?

    enum CodingKeys: String, CodingKey {
        case wanEnabled = "wan_enabled"
        case requirePin = "require_pin"
        case requirePassword = "require_password"
        case iceServers = "ice_servers"
    }
}

private struct ICEServerEntry: Decodable {
    let urls: [String]
    let username: String?
    let credential: String?
}

@MainActor
final class WebRTCManager: NSObject, ObservableObject {
    @Published var isConnected: Bool = false
    @Published var isConnecting: Bool = false
    @Published var isReconnecting: Bool = false
    @Published var statusText: String = "未连接"
    @Published var errorMessage: String = ""

    @Published var pcOfflineViaGateway: Bool = false
    @Published var isWakingPC: Bool = false
    @Published var wakeProgressText: String = ""

    @Published var activeEndpointURL: String = ""
    @Published var activeIsWAN: Bool = false
    @Published var activeRoute: RemoteRouteKind = .lan
    @Published var requirePassword: Bool = false
    @Published var authFailed: Bool = false

    @Published var remoteVideoTrack: RTCVideoTrack?
    @Published var blackoutEnabled: Bool = false
    @Published var desktopSize: CGSize = CGSize(width: 2560, height: 1440)
    @Published var activeQualitySpec: String = QualityPreset.ultra.spec

    @Published var rttMs: Int = 0
    @Published var fps: Int = 0
    @Published var bitrateMbps: Double = 0.0
    @Published var jitterBufferMs: Int = 0
    @Published var packetLossDelta: Int = 0

    @Published var toastMessage: String?

    private let factory: RTCPeerConnectionFactory
    private var peerConnection: RTCPeerConnection?
    private var controlChannel: RTCDataChannel?
    private var pointerChannel: RTCDataChannel?
    private var pingTimer: Timer?
    private var statsTimer: Timer?
    private var autoReconnectTask: Task<Void, Never>?
    private var smartConnectTask: Task<Void, Never>?
    private var wakePollTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?

    private var lastBytesReceived: Int64 = 0
    private var lastStatsTime: TimeInterval = 0
    private var lastFramesDecoded: Int64 = 0
    private var lastJbDelay: Double = 0
    private var lastJbEmitted: Int64 = 0
    private var lastPacketsLost: Int64 = 0
    private var stallSeconds: Int = 0
    private var reconnectAttempt: Int = 0

    private var activePin: String = ""
    private var activePassword: String = ""
    private var preferredQualitySpec: String = ""
    private var keepAwakeEnabled: Bool = true
    private var gatheringWaiter: CheckedContinuation<Void, Never>?
    private var connectAttemptToken: UUID = UUID()

    private let pathMonitor = NWPathMonitor()
    private var lastPathStatus: NWPath.Status?
    private var lastPathIsExpensive: Bool?

    override init() {
        RTCInitializeSSL()
        let encoderFactory = RTCDefaultVideoEncoderFactory()
        let decoderFactory = RTCDefaultVideoDecoderFactory()
        self.factory = RTCPeerConnectionFactory(encoderFactory: encoderFactory, decoderFactory: decoderFactory)
        super.init()
        startNetworkMonitor()
    }

    deinit {
        pathMonitor.cancel()
    }

    func showToast(_ msg: String) {
        toastDismissTask?.cancel()
        toastMessage = msg
        toastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    func updateKeepScreenAwake(_ enabled: Bool) {
        keepAwakeEnabled = enabled
        UIApplication.shared.isIdleTimerDisabled = isConnected && keepAwakeEnabled
    }

    func smartConnect(settings: ZeroDeskSettings, discovery: DiscoveryAndWoL) {
        smartConnectTask?.cancel()
        wakePollTask?.cancel()
        isWakingPC = false
        wakeProgressText = ""
        pcOfflineViaGateway = false
        authFailed = false
        keepAwakeEnabled = settings.keepScreenAwake
        preferredQualitySpec = settings.preferredQuality

        let pin = settings.pinCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = settings.wanPassword
        let lanBase = settings.lanBaseURL
        let wanBase = settings.wanBaseURL

        smartConnectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            switch settings.routeMode {
            case .lanOnly:
                guard let lanBase else {
                    self.statusText = "参数未完整"
                    self.errorMessage = "请填写电脑局域网 IP"
                    return
                }
                self.connectToEndpoint(
                    baseURL: lanBase,
                    isWAN: false,
                    pin: pin,
                    password: password,
                    qualitySpec: settings.preferredQuality
                )

            case .wanOnly:
                guard let wanBase else {
                    self.statusText = "参数未完整"
                    self.errorMessage = "请填写公网 / N1 网关地址"
                    return
                }
                self.isConnecting = true
                self.statusText = "探测公网网关..."
                self.errorMessage = ""
                let probe = await discovery.probeGatewayStatus(baseURL: wanBase, timeout: 3.5)
                guard !Task.isCancelled else { return }
                let effectiveWAN = probe.resolvedBaseURL ?? wanBase
                if let mac = probe.macAddress, !mac.isEmpty {
                    settings.hostMAC = mac
                }
                if probe.requirePassword {
                    self.requirePassword = true
                }
                if !probe.reachable {
                    self.isConnecting = false
                    self.statusText = "公网无法连接"
                    self.errorMessage = probe.message
                    return
                }
                if probe.isN1Gateway && !probe.pcOnline {
                    self.isConnecting = false
                    self.pcOfflineViaGateway = true
                    self.activeEndpointURL = effectiveWAN
                    self.activeIsWAN = true
                    self.statusText = "电脑未开机"
                    self.errorMessage = ""
                    return
                }
                self.connectToEndpoint(
                    baseURL: effectiveWAN,
                    isWAN: true,
                    pin: pin,
                    password: password,
                    qualitySpec: settings.preferredQuality
                )

            case .auto:
                if let lanBase {
                    self.isConnecting = true
                    self.statusText = "探测内网..."
                    self.errorMessage = ""
                    let lanProbe = await discovery.probeHost(ip: settings.lanHost, port: settings.lanPort, timeout: 0.65)
                    guard !Task.isCancelled else { return }
                    if lanProbe.ok {
                        if let mac = lanProbe.host?.macAddress, !mac.isEmpty {
                            settings.hostMAC = mac
                        }
                        self.connectToEndpoint(
                            baseURL: lanBase,
                            isWAN: false,
                            pin: pin,
                            password: password,
                            qualitySpec: settings.preferredQuality
                        )
                        return
                    }
                }

                if let wanBase {
                    self.isConnecting = true
                    self.statusText = "探测公网网关..."
                    self.errorMessage = ""
                    let probe = await discovery.probeGatewayStatus(baseURL: wanBase, timeout: 3.5)
                    guard !Task.isCancelled else { return }
                    let effectiveWAN = probe.resolvedBaseURL ?? wanBase
                    if let mac = probe.macAddress, !mac.isEmpty {
                        settings.hostMAC = mac
                    }
                    if probe.requirePassword {
                        self.requirePassword = true
                    }
                    if probe.reachable && probe.isN1Gateway && !probe.pcOnline {
                        self.isConnecting = false
                        self.pcOfflineViaGateway = true
                        self.activeEndpointURL = effectiveWAN
                        self.activeIsWAN = true
                        self.statusText = "电脑未开机"
                        self.errorMessage = ""
                        return
                    }
                    if probe.reachable {
                        self.connectToEndpoint(
                            baseURL: effectiveWAN,
                            isWAN: true,
                            pin: pin,
                            password: password,
                            qualitySpec: settings.preferredQuality
                        )
                        return
                    }
                    self.isConnecting = false
                    self.statusText = "无法连接"
                    self.errorMessage = probe.message + (lanBase != nil ? "（内网 \(lanBase!) 同样不可达）" : "")
                    return
                }

                if let lanBase {
                    self.connectToEndpoint(
                        baseURL: lanBase,
                        isWAN: false,
                        pin: pin,
                        password: password,
                        qualitySpec: settings.preferredQuality
                    )
                } else {
                    self.isConnecting = false
                    self.statusText = "参数未完整"
                    self.errorMessage = "请先在连接设置中填写电脑局域网 IP 或公网网关地址"
                }
            }
        }
    }

    func wakeAndConnect(settings: ZeroDeskSettings, discovery: DiscoveryAndWoL) {
        wakePollTask?.cancel()
        let pin = settings.pinCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = settings.wanPassword
        let mac = settings.hostMAC.trimmingCharacters(in: .whitespacesAndNewlines)
        let wanBase: String? = {
            if self.activeIsWAN, !self.activeEndpointURL.isEmpty {
                return self.activeEndpointURL
            }
            return settings.wanBaseURL
        }()
        let n1Base = URLNormalizer.normalizeBaseURL(settings.n1LANIP, defaultPort: 9529)
        let lanBase = settings.lanBaseURL

        isWakingPC = true
        errorMessage = ""
        wakeProgressText = "正在发送唤醒魔术包..."

        wakePollTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var sentOK = false
            var failMessage = ""
            var resolvedWAN = wanBase

            if let wanBase {
                let probe = await discovery.probeGatewayStatus(baseURL: wanBase, timeout: 2.5)
                if let working = probe.resolvedBaseURL {
                    resolvedWAN = working
                }
                let targetWAN = resolvedWAN ?? wanBase
                let res = await discovery.triggerGatewayWoL(baseURL: targetWAN, pin: pin, password: password)
                if res.ok {
                    sentOK = true
                } else {
                    failMessage = res.message
                    if res.statusCode == 401 {
                        self.isWakingPC = false
                        self.wakeProgressText = ""
                        self.authFailed = true
                        self.errorMessage = res.message
                        return
                    }
                }
            }
            if !sentOK, let n1Base {
                let res = await discovery.triggerGatewayWoL(baseURL: n1Base, pin: pin, password: password)
                if res.ok {
                    sentOK = true
                } else if failMessage.isEmpty {
                    failMessage = res.message
                }
            }
            if !mac.isEmpty {
                let udpSent = await withCheckedContinuation { cont in
                    DispatchQueue.global(qos: .userInitiated).async {
                        cont.resume(returning: discovery.sendMagicPacket(macString: mac, pcIP: settings.lanHost))
                    }
                }
                if udpSent { sentOK = true }
            }

            guard sentOK else {
                self.isWakingPC = false
                self.wakeProgressText = ""
                self.errorMessage = failMessage.isEmpty ? "唤醒发送失败，请检查 MAC 地址或 N1 网关" : failMessage
                return
            }

            self.wakeProgressText = "魔术包已发出，等待 Windows 启动..."
            for step in 1...60 {
                guard !Task.isCancelled else { return }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { return }

                if settings.routeMode != .wanOnly, let lanBase {
                    let h = await discovery.probeHost(ip: settings.lanHost, port: settings.lanPort, timeout: 0.8)
                    if h.ok {
                        self.isWakingPC = false
                        self.pcOfflineViaGateway = false
                        self.wakeProgressText = "电脑已上线，正在进入桌面..."
                        self.connectToEndpoint(
                            baseURL: lanBase,
                            isWAN: false,
                            pin: pin,
                            password: password,
                            qualitySpec: settings.preferredQuality
                        )
                        return
                    }
                }

                if settings.routeMode != .lanOnly, let targetWAN = resolvedWAN {
                    let g = await discovery.probeGatewayStatus(baseURL: targetWAN, timeout: 1.5)
                    if g.reachable && g.pcOnline {
                        self.isWakingPC = false
                        self.pcOfflineViaGateway = false
                        self.wakeProgressText = "电脑已上线，正在进入桌面..."
                        self.connectToEndpoint(
                            baseURL: g.resolvedBaseURL ?? targetWAN,
                            isWAN: true,
                            pin: pin,
                            password: password,
                            qualitySpec: settings.preferredQuality
                        )
                        return
                    }
                }

                self.wakeProgressText = "正在等待电脑开机上线... (\(step * 3 / 2)s)"
            }

            self.isWakingPC = false
            self.wakeProgressText = ""
            self.errorMessage = "等待开机超时（90秒），请确认电脑 BIOS/网卡 Wake-on-LAN 已开启"
        }
    }

    func connectToEndpoint(
        baseURL: String,
        isWAN: Bool,
        pin: String,
        password: String,
        qualitySpec: String = ""
    ) {
        guard let normalized = URLNormalizer.normalizeBaseURL(baseURL, defaultPort: nil) else {
            statusText = "地址无效"
            errorMessage = "连接地址格式错误：\(baseURL)"
            return
        }

        disconnect(resetTarget: false)
        let token = UUID()
        connectAttemptToken = token
        activeEndpointURL = normalized
        activeIsWAN = isWAN
        activePin = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        activePassword = password
        preferredQualitySpec = qualitySpec
        activeRoute = isWAN ? .wan : .lan
        pcOfflineViaGateway = false
        authFailed = false
        isConnecting = true
        errorMessage = ""
        statusText = isWAN ? "探测路由..." : "握手中..."

        Task { @MainActor [weak self] in
            guard let self else { return }
            var iceServers: [RTCIceServer] = []

            if isWAN || self.requirePassword {
                let iceRes = await self.fetchICEServers(baseURL: normalized, pin: self.activePin, password: self.activePassword)
                guard self.connectAttemptToken == token else { return }
                if let errStatus = iceRes.errorStatus {
                    self.isConnecting = false
                    self.isReconnecting = false
                    if errStatus == 401 {
                        self.authFailed = true
                        if iceRes.needsPassword {
                            self.requirePassword = true
                            self.statusText = "口令错误"
                            self.errorMessage = "公网访问口令错误或未填写，请在连接设置中核对"
                        } else {
                            self.statusText = "PIN 错误"
                            self.errorMessage = "PIN 码错误，请核对电脑端托盘或控制台中的 6 位数字"
                        }
                    } else if errStatus == 429 {
                        self.authFailed = true
                        self.statusText = "已锁定"
                        self.errorMessage = "连续输错次数过多，已被主机锁定 5 分钟"
                    } else {
                        self.statusText = "路由探测失败"
                        self.errorMessage = iceRes.errorMessage ?? "无法获取 ICE 路由配置"
                    }
                    return
                }
                if iceRes.needsPassword {
                    self.requirePassword = true
                }
                iceServers = iceRes.servers
            }

            guard self.connectAttemptToken == token else { return }
            self.startPeerConnection(
                baseURL: normalized,
                isWAN: isWAN,
                pin: self.activePin,
                password: self.activePassword,
                iceServers: iceServers,
                token: token
            )
        }
    }

    private func fetchICEServers(
        baseURL: String,
        pin: String,
        password: String
    ) async -> (servers: [RTCIceServer], needsPassword: Bool, errorStatus: Int?, errorMessage: String?) {
        guard let url = URL(string: "\(baseURL)/api/ice") else {
            return ([], false, 0, "ICE 地址无效")
        }
        var req = URLRequest(url: url, timeoutInterval: 4.5)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let pwdArg: String? = password.isEmpty ? nil : password
        req.httpBody = try? JSONEncoder().encode(ICERequestPayload(pin: pin, password: pwdArg))

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return ([], false, nil, nil)
            }
            if http.statusCode == 401 {
                let text = String(data: data, encoding: .utf8) ?? ""
                return ([], text.contains("password"), 401, text)
            }
            if http.statusCode == 429 {
                return ([], false, 429, "Too many attempts")
            }
            guard http.statusCode == 200,
                  let decoded = try? JSONDecoder().decode(ICEReply.self, from: data) else {
                return ([], false, nil, nil)
            }
            var out: [RTCIceServer] = []
            for entry in decoded.iceServers ?? [] where !entry.urls.isEmpty {
                if let u = entry.username, !u.isEmpty, let c = entry.credential, !c.isEmpty {
                    out.append(RTCIceServer(urlStrings: entry.urls, username: u, credential: c))
                } else {
                    out.append(RTCIceServer(urlStrings: entry.urls))
                }
            }
            return (out, decoded.requirePassword ?? false, nil, nil)
        } catch {
            // If /api/ice fails on LAN or transient error, allow /api/connect to report exact connectivity error
            return ([], false, nil, nil)
        }
    }

    private func startPeerConnection(
        baseURL: String,
        isWAN: Bool,
        pin: String,
        password: String,
        iceServers: [RTCIceServer],
        token: UUID
    ) {
        statusText = "握手中..."
        let config = RTCConfiguration()
        config.iceServers = iceServers
        config.sdpSemantics = .unifiedPlan
        config.continualGatheringPolicy = .gatherOnce

        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = factory.peerConnection(with: config, constraints: constraints, delegate: self) else {
            isConnecting = false
            isReconnecting = false
            statusText = "初始化失败"
            errorMessage = "无法创建 RTCPeerConnection"
            return
        }
        peerConnection = pc

        let transInit = RTCRtpTransceiverInit()
        transInit.direction = .recvOnly
        pc.addTransceiver(of: .video, init: transInit)

        let dcConfig = RTCDataChannelConfiguration()
        dcConfig.isOrdered = true
        if let dc = pc.dataChannel(forLabel: "control", configuration: dcConfig) {
            dc.delegate = self
            controlChannel = dc
        }

        let ptrConfig = RTCDataChannelConfiguration()
        ptrConfig.isOrdered = false
        ptrConfig.maxRetransmits = 0
        pointerChannel = pc.dataChannel(forLabel: "pointer", configuration: ptrConfig)

        let offerConstraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        pc.offer(for: offerConstraints) { [weak self] sdp, err in
            guard let self else { return }
            if let err {
                Task { @MainActor in
                    guard self.connectAttemptToken == token else { return }
                    self.isConnecting = false
                    self.isReconnecting = false
                    self.statusText = "Offer 失败"
                    self.errorMessage = err.localizedDescription
                }
                return
            }
            guard let sdp else { return }
            pc.setLocalDescription(sdp) { setErr in
                if let setErr {
                    Task { @MainActor in
                        guard self.connectAttemptToken == token else { return }
                        self.isConnecting = false
                        self.isReconnecting = false
                        self.statusText = "信令错误"
                        self.errorMessage = setErr.localizedDescription
                    }
                    return
                }
                Task { @MainActor in
                    guard self.connectAttemptToken == token, self.peerConnection === pc else { return }
                    let gatherMs: UInt64 = (isWAN && !iceServers.isEmpty) ? 1600 : 250
                    await self.waitForLocalCandidates(pc: pc, timeoutMs: gatherMs)
                    guard self.connectAttemptToken == token, self.peerConnection === pc else { return }
                    let finalOffer = pc.localDescription ?? sdp
                    await self.sendOfferToHost(
                        sdp: finalOffer,
                        baseURL: baseURL,
                        isWAN: isWAN,
                        pin: pin,
                        password: password,
                        pc: pc,
                        token: token
                    )
                }
            }
        }
    }

    func reconnectNow() {
        guard !activeEndpointURL.isEmpty else { return }
        connectToEndpoint(
            baseURL: activeEndpointURL,
            isWAN: activeIsWAN,
            pin: activePin,
            password: activePassword,
            qualitySpec: preferredQualitySpec
        )
    }

    func reconnectIfNeeded(settings: ZeroDeskSettings, discovery: DiscoveryAndWoL) {
        guard !isConnected, !isConnecting, !isWakingPC, !authFailed else { return }
        if !activeEndpointURL.isEmpty {
            reconnectNow()
        } else if settings.hasAnyConfiguredEndpoint {
            smartConnect(settings: settings, discovery: discovery)
        }
    }

    private func waitForLocalCandidates(pc: RTCPeerConnection, timeoutMs: UInt64) async {
        if pc.iceGatheringState == .complete {
            return
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            self.gatheringWaiter = cont
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: timeoutMs * 1_000_000)
                if let pending = self.gatheringWaiter {
                    self.gatheringWaiter = nil
                    pending.resume()
                }
            }
        }
    }

    private func sendOfferToHost(
        sdp: RTCSessionDescription,
        baseURL: String,
        isWAN: Bool,
        pin: String,
        password: String,
        pc: RTCPeerConnection,
        token: UUID
    ) async {
        guard let url = URL(string: "\(baseURL)/api/connect") else {
            isConnecting = false
            isReconnecting = false
            statusText = "地址无效"
            errorMessage = "地址格式错误: \(baseURL)"
            return
        }

        let pwdArg: String? = password.isEmpty ? nil : password
        let payloadData = try? JSONEncoder().encode(ConnectPayload(pin: pin, password: pwdArg, sdp: sdp.sdp, type: "offer"))
        var lastErr: Error?
        let maxAttempts = isWAN ? 1 : 3

        for attempt in 0..<maxAttempts {
            guard connectAttemptToken == token, peerConnection === pc else { return }
            if attempt > 0 {
                statusText = "等待本地网络授权/重试(\(attempt))..."
                try? await Task.sleep(nanoseconds: 850_000_000)
                guard connectAttemptToken == token, peerConnection === pc else { return }
            }

            var req = URLRequest(url: url, timeoutInterval: isWAN ? 6.5 : 4.0)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = payloadData

            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                guard connectAttemptToken == token, peerConnection === pc else { return }
                guard let http = response as? HTTPURLResponse else {
                    isConnecting = false
                    isReconnecting = false
                    statusText = "网络异常"
                    return
                }
                if http.statusCode == 401 {
                    let body = String(data: data, encoding: .utf8) ?? ""
                    isConnecting = false
                    isReconnecting = false
                    authFailed = true
                    if body.contains("password") {
                        requirePassword = true
                        statusText = "口令错误"
                        errorMessage = "公网访问口令校验失败，请在连接设置中核对"
                    } else {
                        statusText = "PIN 错误"
                        errorMessage = "PIN 码校验失败，请核对电脑端托盘或控制台中的 6 位数字"
                    }
                    disconnect(resetTarget: false, preserveError: true)
                    return
                }
                if http.statusCode == 429 {
                    isConnecting = false
                    isReconnecting = false
                    authFailed = true
                    statusText = "已锁定"
                    errorMessage = "连续输错次数过多，请 5 分钟后再试"
                    disconnect(resetTarget: false, preserveError: true)
                    return
                }
                if http.statusCode == 502 {
                    isConnecting = false
                    isReconnecting = false
                    pcOfflineViaGateway = isWAN
                    statusText = "电脑未开机"
                    errorMessage = "网关可达，但电脑当前处于关机或睡眠状态"
                    disconnect(resetTarget: false, preserveError: true)
                    return
                }
                guard http.statusCode == 200 else {
                    isConnecting = false
                    isReconnecting = false
                    statusText = "握手失败(\(http.statusCode))"
                    errorMessage = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
                    return
                }

                let reply = try JSONDecoder().decode(ConnectReply.self, from: data)
                if let w = reply.width, let h = reply.height, w > 0, h > 0 {
                    desktopSize = CGSize(width: w, height: h)
                }
                if let br = reply.bitrateKbps, let f = reply.targetFPS, br > 0, f > 0 {
                    activeQualitySpec = "\(br):\(f)"
                }
                statusText = "ICE 连通中..."
                let answer = RTCSessionDescription(type: .answer, sdp: reply.sdp)
                pc.setRemoteDescription(answer) { [weak self] err in
                    if let err {
                        Task { @MainActor in
                            guard let self, self.connectAttemptToken == token else { return }
                            self.isConnecting = false
                            self.isReconnecting = false
                            self.statusText = "SDP 异常"
                            self.errorMessage = err.localizedDescription
                        }
                    }
                }
                return
            } catch {
                lastErr = error
            }
        }

        guard connectAttemptToken == token, peerConnection === pc else { return }
        isConnecting = false
        isReconnecting = false
        statusText = "连接超时"
        let desc = lastErr?.localizedDescription ?? "超时"
        errorMessage = isWAN
            ? "无法连接到公网入口 \(baseURL)（\(desc)）。"
            : "无法连接到 \(baseURL)（\(desc)）。请确认电脑已启动 ZeroDesk 且手机「设置 -> 隐私 -> 本地网络」已允许 ZeroDesk。"
    }

    func disconnect(resetTarget: Bool = true, preserveError: Bool = false) {
        connectAttemptToken = UUID()
        autoReconnectTask?.cancel()
        autoReconnectTask = nil
        if let pending = gatheringWaiter {
            gatheringWaiter = nil
            pending.resume()
        }
        pingTimer?.invalidate()
        pingTimer = nil
        statsTimer?.invalidate()
        statsTimer = nil

        controlChannel?.delegate = nil
        controlChannel?.close()
        controlChannel = nil

        pointerChannel?.close()
        pointerChannel = nil

        peerConnection?.delegate = nil
        peerConnection?.close()
        peerConnection = nil

        remoteVideoTrack = nil
        isConnected = false
        isConnecting = false
        isReconnecting = false
        blackoutEnabled = false
        lastFramesDecoded = 0
        lastJbDelay = 0
        lastJbEmitted = 0
        lastPacketsLost = 0
        stallSeconds = 0
        UIApplication.shared.isIdleTimerDisabled = false

        if !preserveError {
            statusText = "未连接"
            errorMessage = ""
        }
        if resetTarget {
            activeEndpointURL = ""
            activePin = ""
            activePassword = ""
            pcOfflineViaGateway = false
        }
    }

    // MARK: - DataChannel Commands

    func sendControl(_ payload: [String: Any]) {
        guard let dc = controlChannel, dc.readyState == .open else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        dc.sendData(RTCDataBuffer(data: data, isBinary: false))
    }

    private func sendFastPointerText(_ json: String) {
        guard let data = json.data(using: .utf8) else { return }
        if let pdc = pointerChannel, pdc.readyState == .open {
            pdc.sendData(RTCDataBuffer(data: data, isBinary: false))
            return
        }
        if let dc = controlChannel, dc.readyState == .open {
            dc.sendData(RTCDataBuffer(data: data, isBinary: false))
        }
    }

    func sendMouseMove(dx: Int, dy: Int) {
        guard dx != 0 || dy != 0 else { return }
        sendFastPointerText("{\"type\":\"mouse_move\",\"dx\":\(dx),\"dy\":\(dy)}")
    }

    func sendScroll(dx: Int = 0, dy: Int) {
        guard dx != 0 || dy != 0 else { return }
        if dx == 0 {
            sendFastPointerText("{\"type\":\"scroll\",\"dy\":\(dy)}")
        } else {
            sendFastPointerText("{\"type\":\"scroll\",\"dx\":\(dx),\"dy\":\(dy)}")
        }
    }

    func sendMouseAbsolute(nx: Double, ny: Double, button: String? = nil, action: String? = nil) {
        var payload: [String: Any] = ["type": "mouse_abs", "nx": nx, "ny": ny]
        if let button { payload["button"] = button }
        if let action { payload["action"] = action }
        sendControl(payload)
    }

    func sendMouseButton(_ button: String, action: String) {
        sendControl(["type": "mouse_btn", "button": button, "action": action])
    }

    func sendUnicodeText(_ text: String) {
        guard !text.isEmpty else { return }
        sendControl(["type": "text", "text": text])
    }

    func sendSmartText(_ text: String, forcePaste: Bool = false) {
        guard !text.isEmpty else { return }
        if forcePaste || text.contains("\n") || text.count > 16 {
            sendControl(["type": "clip_set", "text": text, "paste": true])
        } else {
            sendControl(["type": "text", "text": text])
            showToast("已上屏")
        }
    }

    func sendShortcut(_ key: String) {
        sendControl(["type": "shortcut", "key": key])
    }

    func setQuality(bitrateKbps: Int, fps: Int, announce: Bool = true) {
        preferredQualitySpec = "\(bitrateKbps):\(fps)"
        activeQualitySpec = preferredQualitySpec
        sendControl(["type": "quality", "bitrate_kbps": bitrateKbps, "fps": fps])
        if announce {
            let mbps = bitrateKbps / 1000
            showToast("已切画质: \(mbps)M · \(fps)fps")
        }
    }

    func toggleBlackout() {
        sendControl(["type": "blackout", "action": "toggle"])
    }

    func sendSystemCommand(_ cmd: String) {
        sendControl(["type": cmd])
    }

    func requestIDR() {
        sendControl(["type": "request_idr"])
    }

    func pushClipboardToPC(paste: Bool) {
        guard let txt = UIPasteboard.general.string, !txt.isEmpty else {
            showToast("手机剪贴板为空")
            return
        }
        sendControl(["type": "clip_set", "text": txt, "paste": paste])
    }

    func pullClipboardFromPC() {
        sendControl(["type": "clip_get"])
    }

    // MARK: - Telemetry & Reconnect

    private func startTelemetryTimers() {
        pingTimer?.invalidate()
        statsTimer?.invalidate()
        lastBytesReceived = 0
        lastStatsTime = ProcessInfo.processInfo.systemUptime
        lastFramesDecoded = 0
        lastJbDelay = 0
        lastJbEmitted = 0
        lastPacketsLost = 0
        stallSeconds = 0

        pingTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.sendControl(["type": "ping", "ts": Int64(ProcessInfo.processInfo.systemUptime * 1000)])
            }
        }

        statsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let pc = self.peerConnection else { return }
                pc.statistics { report in
                    var totalBytes: Int64 = 0
                    var currentFPS: Int = 0
                    var decodedFrames: Int64 = -1
                    var jbDelayTotal: Double = -1
                    var jbEmittedTotal: Int64 = -1
                    var packetsLostTotal: Int64 = -1

                    var nominatedPair: RTCStatistics?
                    var succeededPair: RTCStatistics?

                    for (_, stat) in report.statistics {
                        if stat.type == "inbound-rtp",
                           let kind = stat.values["kind"] as? String, kind == "video" {
                            if let b = stat.values["bytesReceived"] as? NSNumber {
                                totalBytes = b.int64Value
                            }
                            if let f = stat.values["framesPerSecond"] as? NSNumber {
                                currentFPS = f.intValue
                            }
                            if let d = stat.values["framesDecoded"] as? NSNumber {
                                decodedFrames = d.int64Value
                            }
                            if let jd = stat.values["jitterBufferDelay"] as? NSNumber {
                                jbDelayTotal = jd.doubleValue
                            }
                            if let je = stat.values["jitterBufferEmittedCount"] as? NSNumber {
                                jbEmittedTotal = je.int64Value
                            }
                            if let pl = stat.values["packetsLost"] as? NSNumber {
                                packetsLostTotal = pl.int64Value
                            }
                        } else if stat.type == "candidate-pair" {
                            let isNom = (stat.values["nominated"] as? NSNumber)?.boolValue ?? false
                            let stStr = stat.values["state"] as? String ?? ""
                            if isNom {
                                nominatedPair = stat
                            } else if stStr == "succeeded" {
                                succeededPair = stat
                            }
                        }
                    }

                    var detectedRoute: RemoteRouteKind?
                    if let pair = nominatedPair ?? succeededPair {
                        let localId = pair.values["localCandidateId"] as? String ?? ""
                        let remoteId = pair.values["remoteCandidateId"] as? String ?? ""
                        let lcType = report.statistics[localId]?.values["candidateType"] as? String ?? ""
                        let rcType = report.statistics[remoteId]?.values["candidateType"] as? String ?? ""
                        if lcType == "relay" || rcType == "relay" {
                            detectedRoute = .relay
                        } else if lcType == "srflx" || rcType == "srflx" || lcType == "prflx" || rcType == "prflx" {
                            detectedRoute = .p2p
                        }
                    }

                    let now = ProcessInfo.processInfo.systemUptime
                    Task { @MainActor in
                        let dt = now - self.lastStatsTime
                        if self.lastBytesReceived > 0 && dt > 0.2 {
                            let deltaBits = Double(max(0, totalBytes - self.lastBytesReceived)) * 8.0
                            self.bitrateMbps = max(0, deltaBits / dt / 1_000_000.0)
                        }
                        self.lastBytesReceived = totalBytes
                        self.lastStatsTime = now
                        if currentFPS > 0 {
                            self.fps = currentFPS
                        }

                        if jbDelayTotal >= 0 && jbEmittedTotal >= 0 {
                            let dDelay = jbDelayTotal - self.lastJbDelay
                            let dEmit = jbEmittedTotal - self.lastJbEmitted
                            if self.lastJbEmitted > 0 && dEmit > 0 && dDelay >= 0 {
                                self.jitterBufferMs = Int((dDelay / Double(dEmit)) * 1000.0)
                            }
                            self.lastJbDelay = jbDelayTotal
                            self.lastJbEmitted = jbEmittedTotal
                        }

                        if packetsLostTotal >= 0 {
                            if self.lastPacketsLost > 0 {
                                self.packetLossDelta = max(0, Int(packetsLostTotal - self.lastPacketsLost))
                            }
                            self.lastPacketsLost = packetsLostTotal
                        }

                        if let detectedRoute {
                            self.activeRoute = detectedRoute
                        } else if self.activeIsWAN {
                            self.activeRoute = .p2p
                        } else {
                            self.activeRoute = .lan
                        }

                        if decodedFrames >= 0 {
                            if decodedFrames > self.lastFramesDecoded {
                                self.lastFramesDecoded = decodedFrames
                                self.stallSeconds = 0
                            } else if self.isConnected {
                                self.stallSeconds += 1
                                if self.stallSeconds >= 3 {
                                    self.stallSeconds = 0
                                    self.sendControl(["type": "request_idr"])
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func scheduleAutoReconnect(immediate: Bool = false) {
        guard !authFailed, !pcOfflineViaGateway, !activeEndpointURL.isEmpty else { return }
        guard UIApplication.shared.applicationState == .active else { return }
        guard autoReconnectTask == nil else { return }

        let delays: [UInt64] = [1_500_000_000, 3_000_000_000, 5_000_000_000]
        let delayNs = immediate ? 400_000_000 : delays[min(reconnectAttempt, delays.count - 1)]
        reconnectAttempt += 1
        isReconnecting = true

        autoReconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard let self, !Task.isCancelled else { return }
            self.autoReconnectTask = nil
            guard !self.isConnected, !self.isConnecting, !self.authFailed else { return }
            self.reconnectNow()
        }
    }

    private func startNetworkMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                let changed = (self.lastPathStatus != nil && self.lastPathStatus != path.status) ||
                              (self.lastPathIsExpensive != nil && self.lastPathIsExpensive != path.isExpensive)
                self.lastPathStatus = path.status
                self.lastPathIsExpensive = path.isExpensive
                if changed && path.status == .satisfied && !self.isConnected && !self.isConnecting && !self.authFailed && !self.activeEndpointURL.isEmpty {
                    self.reconnectAttempt = 0
                    self.scheduleAutoReconnect(immediate: true)
                }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "com.zerodesk.netmonitor"))
    }
}

extension WebRTCManager: RTCPeerConnectionDelegate {
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {
        if let track = stream.videoTracks.first {
            Task { @MainActor in
                guard self.peerConnection === peerConnection else { return }
                self.remoteVideoTrack = track
            }
        }
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        Task { @MainActor in
            guard self.peerConnection === peerConnection else { return }
            switch newState {
            case .checking:
                self.statusText = "ICE 连通中..."
            case .connected, .completed:
                self.isConnected = true
                self.isConnecting = false
                self.isReconnecting = false
                self.reconnectAttempt = 0
                self.autoReconnectTask?.cancel()
                self.autoReconnectTask = nil
                self.activeRoute = self.activeIsWAN ? .p2p : .lan
                self.statusText = self.activeRoute.rawValue
                self.errorMessage = ""
                UIApplication.shared.isIdleTimerDisabled = self.keepAwakeEnabled
                self.sendControl(["type": "request_idr"])
                self.startTelemetryTimers()
            case .disconnected:
                self.isConnected = false
                self.statusText = "重连中..."
                self.scheduleAutoReconnect()
            case .failed:
                self.isConnected = false
                self.isConnecting = false
                self.blackoutEnabled = false
                UIApplication.shared.isIdleTimerDisabled = false
                self.statusText = "ICE 通道失败"
                if self.errorMessage.isEmpty {
                    self.errorMessage = self.activeIsWAN
                        ? "公网 UDP/ICE 通道建立失败，请检查 VPS TURN 或家庭路由端口转发"
                        : "UDP 媒体通道建立失败，请检查同 Wi-Fi 连接或关闭 VPN 后重连"
                }
                self.scheduleAutoReconnect()
            case .closed:
                self.isConnected = false
                self.isConnecting = false
                self.blackoutEnabled = false
                UIApplication.shared.isIdleTimerDisabled = false
                self.statusText = "已断开"
            default:
                break
            }
        }
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        if newState == .complete {
            Task { @MainActor in
                guard self.peerConnection === peerConnection else { return }
                if let pending = self.gatheringWaiter {
                    self.gatheringWaiter = nil
                    pending.resume()
                }
            }
        }
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        dataChannel.delegate = self
        Task { @MainActor in
            guard self.peerConnection === peerConnection else { return }
            if dataChannel.label == "control" {
                self.controlChannel = dataChannel
            } else if dataChannel.label == "pointer" {
                self.pointerChannel = dataChannel
            }
        }
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams mediaStreams: [RTCMediaStream]) {
        if let track = rtpReceiver.track as? RTCVideoTrack {
            Task { @MainActor in
                guard self.peerConnection === peerConnection else { return }
                self.remoteVideoTrack = track
            }
        }
    }
}

extension WebRTCManager: RTCDataChannelDelegate {
    nonisolated func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        if dataChannel.readyState == .open {
            Task { @MainActor in
                guard self.controlChannel === dataChannel else { return }
                self.sendControl(["type": "request_idr"])
                if !self.preferredQualitySpec.isEmpty {
                    let parts = self.preferredQualitySpec.split(separator: ":")
                    if parts.count == 2, let br = Int(parts[0]), let f = Int(parts[1]) {
                        self.sendControl(["type": "quality", "bitrate_kbps": br, "fps": f])
                    }
                } else if self.activeIsWAN {
                    self.sendControl(["type": "quality", "bitrate_kbps": 8000, "fps": 60])
                }
            }
        }
    }

    nonisolated func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard !buffer.isBinary,
              let json = try? JSONSerialization.jsonObject(with: buffer.data) as? [String: Any],
              let type = json["type"] as? String else { return }

        Task { @MainActor in
            guard self.controlChannel === dataChannel else { return }
            switch type {
            case "pong":
                if let ts = (json["ts"] as? NSNumber)?.int64Value {
                    let nowMs = Int64(ProcessInfo.processInfo.systemUptime * 1000)
                    self.rttMs = max(1, Int(nowMs - ts))
                }
            case "blackout_state":
                if let enabled = (json["enabled"] as? NSNumber)?.boolValue {
                    self.blackoutEnabled = enabled
                }
            case "quality_state":
                if let br = (json["bitrate_kbps"] as? NSNumber)?.intValue,
                   let f = (json["fps"] as? NSNumber)?.intValue,
                   br > 0, f > 0 {
                    self.activeQualitySpec = "\(br):\(f)"
                }
            case "clip_ack":
                let ok = (json["ok"] as? NSNumber)?.boolValue ?? false
                let pasted = (json["pasted"] as? NSNumber)?.boolValue ?? false
                if ok {
                    self.showToast(pasted ? "已粘贴到电脑" : "已同步到电脑剪贴板")
                } else {
                    self.showToast("剪贴板同步失败")
                }
            case "clip_data":
                let txt = json["text"] as? String ?? ""
                if txt.isEmpty {
                    self.showToast("电脑剪贴板为空")
                } else {
                    UIPasteboard.general.string = txt
                    let cleanPreview = txt.replacingOccurrences(of: "\n", with: " ")
                    let preview = cleanPreview.count > 14 ? String(cleanPreview.prefix(14)) + "…" : cleanPreview
                    self.showToast("已复制：\(preview)")
                }
            default:
                break
            }
        }
    }
}
