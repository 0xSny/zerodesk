import SwiftUI

struct PairingSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var settings: ZeroDeskSettings
    @ObservedObject var discovery: DiscoveryAndWoL
    @ObservedObject var rtc: WebRTCManager

    @State private var probeMessage: String = ""
    @State private var wanProbeMessage: String = ""
    @State private var showPassword: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                routeModeSection
                lanDiscoverySection
                lanParamsSection
                wanParamsSection
                preferencesSection
                actionsSection
            }
            .navigationTitle("ZeroDesk 连接设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("连接") { connectAndClose() }
                }
            }
        }
    }

    private var routeModeSection: some View {
        Section("连接模式") {
            Picker("网络策略", selection: $settings.routeMode) {
                ForEach(ConnectionRouteMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
        }
    }

    private var lanDiscoverySection: some View {
        Section("局域网主机自动发现 (UDP + Wi-Fi 扫描)") {
            Button {
                discovery.discoverHosts(cachedIP: settings.lanHost, httpPort: settings.lanPort)
            } label: {
                HStack {
                    Text(discovery.isScanning ? "正在扫描同 Wi-Fi 电脑..." : "扫描同 Wi-Fi 电脑")
                    Spacer()
                    if discovery.isScanning {
                        ProgressView()
                    }
                }
            }

            if !discovery.scanStatusText.isEmpty {
                Text(discovery.scanStatusText)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            ForEach(discovery.hosts) { h in
                Button {
                    settings.lanHost = h.primaryIP
                    settings.lanPort = h.httpPort
                    if !h.macAddress.isEmpty {
                        settings.hostMAC = h.macAddress
                    }
                    probeMessage = "已选中 \(h.hostname) (\(h.primaryIP):\(h.httpPort))"
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(h.hostname) (\(h.primaryIP):\(h.httpPort))")
                                .foregroundColor(.primary)
                            if !h.macAddress.isEmpty {
                                Text("MAC: \(h.macAddress)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                        if settings.lanHost == h.primaryIP {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                        }
                    }
                }
            }
        }
    }

    private var lanParamsSection: some View {
        Section("内网直连参数") {
            TextField("电脑局域网 IP (如 192.168.1.7)", text: $settings.lanHost)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            HStack {
                Text("HTTP 端口")
                Spacer()
                TextField("9527", value: $settings.lanPort, format: .number)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 90)
            }

            TextField("电脑网卡 MAC (自动学习，用于开机唤醒)", text: $settings.hostMAC)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            TextField("可选: 内网 N1 盒子 IP (留空则纯本机 WoL)", text: $settings.n1LANIP)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            Button("测试内网连通性 (/api/health)") {
                probeMessage = "正在测试内网..."
                Task {
                    let res = await discovery.probeHost(ip: settings.lanHost, port: settings.lanPort)
                    probeMessage = res.message
                    if let h = res.host, !h.macAddress.isEmpty {
                        settings.hostMAC = h.macAddress
                    }
                }
            }

            if !probeMessage.isEmpty {
                Text(probeMessage)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var wanParamsSection: some View {
        Section("公网 / N1 网关参数（外网 5G 直连）") {
            TextField("公网地址 (如 http://域名:9529 或 https://域名)", text: $settings.wanURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            TextField("6 位配对 PIN 码", text: $settings.pinCode)
                .keyboardType(.numberPad)

            HStack {
                if showPassword {
                    TextField("公网访问口令（如已设置）", text: $settings.wanPassword)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } else {
                    SecureField("公网访问口令（如已设置）", text: $settings.wanPassword)
                }
                Button {
                    showPassword.toggle()
                } label: {
                    Image(systemName: showPassword ? "eye.slash" : "eye")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }

            Button("测试公网网关 (/api/gateway/status)") {
                wanProbeMessage = "正在探测公网网关..."
                let target = settings.wanURL
                Task {
                    let res = await discovery.probeGatewayStatus(baseURL: target)
                    wanProbeMessage = res.message
                    if res.reachable, let resolved = res.resolvedBaseURL {
                        settings.wanURL = resolved
                    }
                    if let mac = res.macAddress, !mac.isEmpty {
                        settings.hostMAC = mac
                    }
                }
            }

            if !wanProbeMessage.isEmpty {
                Text(wanProbeMessage)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var preferencesSection: some View {
        Section("交互与体验偏好") {
            Toggle("启动默认横屏全屏", isOn: $settings.defaultLandscape)
            Toggle("输入法直打模式（免点上屏）", isOn: $settings.realtimeTyping)
            Toggle("回前台提示新复制的剪贴板", isOn: $settings.smartClipboardPrompt)
            Toggle("连接时保持屏幕常亮", isOn: $settings.keepScreenAwake)
        }
    }

    private var actionsSection: some View {
        Section {
            Button("保存并立即连接桌面") {
                connectAndClose()
            }
            .frame(maxWidth: .infinity)
            .foregroundColor(.blue)

            Button("⚡ 发送 Wake-on-LAN 唤醒电脑") {
                discovery.wakeComputer(
                    mac: settings.hostMAC,
                    pcIP: settings.lanHost,
                    n1IP: settings.n1LANIP,
                    wanURL: settings.wanURL,
                    pin: settings.pinCode,
                    password: settings.wanPassword
                )
            }
            .frame(maxWidth: .infinity)
            .foregroundColor(.orange)

            Button("清除本地 PIN 与口令缓存", role: .destructive) {
                settings.clearAuthCredentials()
                wanProbeMessage = "已清除本地 PIN 与口令缓存"
            }
            .frame(maxWidth: .infinity)

            if !discovery.wakeStatusMessage.isEmpty {
                Text(discovery.wakeStatusMessage)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if !rtc.errorMessage.isEmpty {
                Text(rtc.errorMessage)
                    .font(.caption)
                    .foregroundColor(.red)
            }
        }
    }

    private func connectAndClose() {
        settings.lanHost = settings.lanHost.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.wanURL = settings.wanURL.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.pinCode = settings.pinCode.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.hostMAC = settings.hostMAC.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.n1LANIP = settings.n1LANIP.trimmingCharacters(in: .whitespacesAndNewlines)
        dismiss()
        rtc.smartConnect(settings: settings, discovery: discovery)
    }
}
