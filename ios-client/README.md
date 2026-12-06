# ZeroDesk iOS 原生客户端 (v2.0)

基于 SwiftUI + `stasel/WebRTC`（Apple VideoToolbox H.264 硬解 + `RTCMTLVideoView` Metal 渲染）与 XcodeGen 构建的原生 iOS 客户端（iOS 16.0+），全面对齐并超越网页端体验：默认横屏全屏锁定、内网/公网 N1 智能切换、STUN/TURN 穿透、远程一键开机自动进桌面、触控板/直点双模式、原生双向剪贴板与横屏 PC 全功能键盘。

## 目录结构

- `project.yml`：XcodeGen 工程定义（Swift 5.9，iOS 16.0+，严禁手写 `.pbxproj`）
- `Sources/Info.plist`：配置全屏横屏优先级、`NSLocalNetworkUsageDescription` 与 `NSAppTransportSecurity`
- `Sources/ModelsAndSettings.swift`：连接策略（自动/仅内网/仅公网）、画质档位（20M/8M/4M/2M）、触控/铺满模式、URL 规范化与持久化设置
- `Sources/DiscoveryAndWoL.swift`：UDP `9528` + HTTP `/24` 局域网自动发现、N1 `/api/gateway/status` 探测与本机/N1 双通道 Wake-on-LAN
- `Sources/WebRTCManager.swift`：内网 1ms 直连 + 公网 `/api/ice` (STUN/TURN) + `/api/connect` 握手、画质实时切档、双向剪贴板、RTT/FPS/缓冲/丢包遥测与 `NWPathMonitor` 自动重连
- `Sources/RemoteStageView.swift`：`RTCMTLVideoView` Metal 渲染、`CADisplayLink` Vsync 批处理、多点触控（单指滑光标/直点、双击拖拽、长按右键、双指缩放平移、三指滚轮/2x 缩放）及右侧滚轮滑条
- `Sources/NativeInputBar.swift`：支持 IME 组合态安全检测的直打/缓冲输入条（空框退格直通电脑、长文本自动剪贴板粘贴）
- `Sources/VirtualKeyboardView.swift`：横屏内置 PC 全功能键盘（支持 `Ctrl`/`Alt`/`Shift`/`Win` 单击锁下一键、双击常驻、F1-F12、常用组合键）
- `Sources/ControlDrawerView.swift`：右侧滑出控制面板（路由与遥测、画质秒切、画面缩放、灵敏度/反向滚轮、剪贴板、黑幕/锁屏/媒体/睡眠）
- `Sources/PairingSettingsView.swift`：内网/公网统一配对设置与连通性诊断页
- `Sources/BedsideControlView.swift` & `Sources/ZeroDeskApp.swift`：横屏全屏主舞台、竖屏床头模式切换、回前台新剪贴板一键提示
- `build_unsigned_ipa.sh` & `.github/workflows/build-ios-ipa.yml`：云端自动生成未签名 `ZeroDesk-unsigned.ipa`（适配 TrollStore / ESign / SideStore / AltStore）

## 打包未签名 `.ipa`

- **GitHub Actions 云端无 Mac 打包**：推送 `ios-client/**` 至 GitHub 仓库即可触发 `Build ZeroDesk Unsigned iOS IPA` 工作流，在 Actions Artifact 或最新 Release 下载 `ZeroDesk-unsigned.ipa`。
- **Mac 本地**：进入 `ios-client/` 执行 `./build_unsigned_ipa.sh`。
