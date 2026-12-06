import SwiftUI

struct ControlDrawerView: View {
    @ObservedObject var rtc: WebRTCManager
    @ObservedObject var settings: ZeroDeskSettings
    @ObservedObject var viewport: ViewportController

    let isLandscape: Bool
    var onToggleOrientation: () -> Void
    var onOpenPairing: () -> Void
    var onReconnect: () -> Void
    var onWake: () -> Void
    var onRequestSleep: () -> Void
    var onClose: () -> Void

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                headerSection
                telemetrySection
                qualitySection
                displaySection
                touchSection
                clipboardSection
                mouseSection
                systemSection
            }
            .padding(14)
        }
        .frame(width: 310)
        .frame(maxHeight: .infinity)
        .background(Color(red: 0.06, green: 0.08, blue: 0.11).opacity(0.95))
        .overlay(
            Rectangle()
                .frame(width: 1)
                .foregroundColor(Color.white.opacity(0.14)),
            alignment: .leading
        )
    }

    private var headerSection: some View {
        HStack {
            HStack(spacing: 6) {
                Circle()
                    .fill(rtc.isConnected ? Color.green : Color.red)
                    .frame(width: 8, height: 8)
                Text(rtc.isConnected ? rtc.activeRoute.rawValue : rtc.statusText)
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(.white)
            }
            Spacer()
            Button {
                onClose()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundColor(.gray)
            }
        }
    }

    private var telemetrySection: some View {
        let jb = rtc.jitterBufferMs > 0 ? " · 缓冲\(rtc.jitterBufferMs)ms" : ""
        let loss = rtc.packetLossDelta > 0 ? " · 丢包\(rtc.packetLossDelta)" : ""
        return Text("\(rtc.rttMs)ms · \(rtc.fps)fps · \(String(format: "%.1f", rtc.bitrateMbps))Mbps\(jb)\(loss)")
            .font(.caption2.monospacedDigit())
            .foregroundColor(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.06))
            .cornerRadius(8)
    }

    private var qualitySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("画质档位（免重连秒切）")
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                ForEach(QualityPreset.allCases) { preset in
                    let active = rtc.activeQualitySpec == preset.spec
                    drawerButton(preset.shortLabel, active: active) {
                        settings.preferredQuality = preset.spec
                        rtc.setQuality(bitrateKbps: preset.bitrateKbps, fps: preset.fps, announce: true)
                    }
                }
            }
        }
    }

    private var displaySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("画面与方向")
            HStack(spacing: 6) {
                drawerButton("适应", active: settings.fillMode == .contain) {
                    settings.fillMode = .contain
                    viewport.resetZoom()
                }
                drawerButton("铺满", active: settings.fillMode == .cover) {
                    settings.fillMode = .cover
                    viewport.resetZoom()
                }
                drawerButton(isLandscape ? "切竖屏" : "切横屏", active: false) {
                    onToggleOrientation()
                }
            }
            HStack(spacing: 6) {
                drawerButton("1.0x", active: viewport.zoomScale <= 1.05) {
                    viewport.resetZoom()
                }
                drawerButton("1.6x", active: abs(viewport.zoomScale - 1.6) < 0.15) {
                    viewport.setZoom(1.6)
                }
                drawerButton("2.2x", active: abs(viewport.zoomScale - 2.2) < 0.15) {
                    viewport.setZoom(2.2)
                }
            }
        }
    }

    private var touchSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("触控与滚轮")
            HStack(spacing: 6) {
                drawerButton("🖱️ 触控板", active: settings.touchMode == .touchpad) {
                    settings.touchMode = .touchpad
                }
                drawerButton("👆 直点", active: settings.touchMode == .direct) {
                    settings.touchMode = .direct
                }
            }

            HStack(spacing: 8) {
                Text("灵敏度")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Slider(value: $settings.sensitivity, in: 0.6...3.5, step: 0.1)
                    .tint(.blue)
                Text(String(format: "%.1fx", settings.sensitivity))
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(.white)
                    .frame(width: 34, alignment: .trailing)
            }

            drawerButton(settings.reverseScroll ? "⇅ 反向滚轮：已开" : "⇅ 反向滚轮：默认", active: settings.reverseScroll) {
                settings.reverseScroll.toggle()
            }
        }
    }

    private var clipboardSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("双向剪贴板")
            HStack(spacing: 6) {
                drawerButton("📋 手机→粘贴", active: false) {
                    rtc.pushClipboardToPC(paste: true)
                    onClose()
                }
                drawerButton("📋 仅写入", active: false) {
                    rtc.pushClipboardToPC(paste: false)
                    onClose()
                }
                drawerButton("📥 电脑→手机", active: false) {
                    rtc.pullClipboardFromPC()
                    onClose()
                }
            }
        }
    }

    private var mouseSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("鼠标按键")
            HStack(spacing: 6) {
                drawerButton("左键", active: false) { rtc.sendMouseButton("left", action: "click") }
                drawerButton("双击", active: false) { rtc.sendMouseButton("left", action: "dblclick") }
                drawerButton("中键", active: false) { rtc.sendMouseButton("middle", action: "click") }
                drawerButton("右键", active: false) { rtc.sendMouseButton("right", action: "click") }
            }
        }
    }

    private var systemSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("系统与媒体控制")
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                drawerButton(rtc.blackoutEnabled ? "🌙 黑幕开" : "🌙 黑幕", active: rtc.blackoutEnabled, activeColor: .indigo) {
                    rtc.toggleBlackout()
                }
                drawerButton("🔒 锁屏", active: false) {
                    rtc.sendSystemCommand("lock_screen")
                    onClose()
                }
                drawerButton("🔇 静音", active: false) { rtc.sendSystemCommand("vol_mute") }
                drawerButton("🔉 音量-", active: false) { rtc.sendSystemCommand("vol_down") }
                drawerButton("🔊 音量+", active: false) { rtc.sendSystemCommand("vol_up") }
                drawerButton("⏯ 播放", active: false) { rtc.sendSystemCommand("media_play") }
                drawerButton("⏮ 上曲", active: false) { rtc.sendSystemCommand("media_prev") }
                drawerButton("⏭ 下曲", active: false) { rtc.sendSystemCommand("media_next") }
                drawerButton("⚡ 唤醒", active: false, tint: .orange) { onWake() }
                drawerButton("🔄 重连", active: false) {
                    onClose()
                    onReconnect()
                }
                drawerButton("⚙️ 设置", active: false) {
                    onClose()
                    onOpenPairing()
                }
                drawerButton("💤 睡眠", active: false, tint: .red) {
                    onRequestSleep()
                }
            }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundColor(.gray)
    }

    private func drawerButton(
        _ title: String,
        active: Bool,
        activeColor: Color = .blue,
        tint: Color = .white,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundColor(active ? .white : tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .padding(.horizontal, 6)
                .background(active ? activeColor.opacity(0.85) : Color.white.opacity(0.08))
                .cornerRadius(8)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(active ? activeColor : Color.white.opacity(0.10), lineWidth: 1)
                )
        }
    }
}
