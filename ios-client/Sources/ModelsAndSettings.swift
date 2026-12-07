import Foundation
import Combine

enum ConnectionRouteMode: String, CaseIterable, Identifiable {
    case auto = "auto"
    case lanOnly = "lan_only"
    case wanOnly = "wan_only"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto:
            return "自动：内网优先 → 公网兜底"
        case .lanOnly:
            return "仅内网直连"
        case .wanOnly:
            return "仅公网 / N1 网关"
        }
    }
}

enum TouchControlMode: String, CaseIterable, Identifiable {
    case touchpad = "touchpad"
    case direct = "direct"

    var id: String { rawValue }

    var hudTitle: String {
        switch self {
        case .touchpad: return "🖱️ 触控"
        case .direct: return "👆 直点"
        }
    }

    var displayName: String {
        switch self {
        case .touchpad: return "触控板"
        case .direct: return "直点"
        }
    }
}

enum VideoFillMode: String, CaseIterable, Identifiable {
    case contain = "contain"
    case cover = "cover"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .contain: return "适应"
        case .cover: return "铺满"
        }
    }
}

enum RemoteRouteKind: String {
    case lan = "内网"
    case p2p = "⚡P2P"
    case relay = "☁️中转"
    case wan = "公网"
}

enum QualityPreset: String, CaseIterable, Identifiable {
    case ultra = "20000:60"
    case high = "8000:60"
    case smooth = "4000:60"
    case lite = "2000:30"

    var id: String { rawValue }
    var spec: String { rawValue }

    var bitrateKbps: Int {
        switch self {
        case .ultra: return 20000
        case .high: return 8000
        case .smooth: return 4000
        case .lite: return 2000
        }
    }

    var fps: Int {
        switch self {
        case .ultra, .high, .smooth: return 60
        case .lite: return 30
        }
    }

    var shortLabel: String {
        switch self {
        case .ultra: return "20M 极清"
        case .high: return "8M 超清"
        case .smooth: return "4M 流畅"
        case .lite: return "2M 省流"
        }
    }

    init?(bitrateKbps: Int, fps: Int) {
        let candidate = "\(bitrateKbps):\(fps)"
        if let exact = QualityPreset(rawValue: candidate) {
            self = exact
            return
        }
        return nil
    }
}

struct EndpointTarget: Equatable {
    let baseURL: String
    let isWAN: Bool
    let label: String
}

enum URLNormalizer {
    static func normalizeBaseURL(_ raw: String, defaultPort: Int? = nil) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return nil }

        let hasScheme = trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://")
        var candidate = trimmed
        if !hasScheme {
            let hostPart = trimmed.split(separator: "/").first.map(String.init) ?? trimmed
            let hostParts = hostPart.split(separator: ":")
            let hostOnly = hostParts.first.map(String.init) ?? hostPart
            let explicitPort: Int? = (hostParts.count >= 2) ? Int(hostParts[1]) : nil

            let scheme: String
            if let port = explicitPort, port != 443 {
                scheme = "http://"
            } else if isIPv4(hostOnly) || hostOnly.lowercased() == "localhost" {
                scheme = "http://"
            } else {
                scheme = "https://"
            }
            candidate = scheme + trimmed
        }

        guard var comps = URLComponents(string: candidate),
              let scheme = comps.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = comps.host, !host.isEmpty else {
            return nil
        }

        if comps.port == nil, let defaultPort, defaultPort > 0 {
            comps.port = defaultPort
        }
        comps.path = ""
        comps.query = nil
        comps.fragment = nil

        guard let result = comps.string else { return nil }
        return result.hasSuffix("/") ? String(result.dropLast()) : result
    }

    static func alternateSchemeURL(_ normalizedBase: String) -> String? {
        let lower = normalizedBase.lowercased()
        if lower.hasPrefix("https://") {
            return "http://" + normalizedBase.dropFirst(8)
        }
        if lower.hasPrefix("http://") {
            return "https://" + normalizedBase.dropFirst(7)
        }
        return nil
    }

    static func isPrivateHost(_ host: String) -> Bool {
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if h.isEmpty || h == "localhost" || h == "127.0.0.1" || h == "::1" {
            return true
        }
        let parts = h.split(separator: ".")
        guard parts.count == 4,
              let a = Int(parts[0]),
              let b = Int(parts[1]),
              let c = Int(parts[2]),
              let d = Int(parts[3]),
              (0...255).contains(a), (0...255).contains(b),
              (0...255).contains(c), (0...255).contains(d) else {
            return false
        }
        if a == 127 || a == 10 { return true }
        if a == 192 && b == 168 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        return false
    }

    private static func isIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            if let v = Int(part), (0...255).contains(v) {
                return true
            }
            return false
        }
    }
}

@MainActor
final class ZeroDeskSettings: ObservableObject {
    private let defaults = UserDefaults.standard

    private enum Keys {
        static let lanHost = "zd_host_ip"
        static let lanPort = "zd_host_port"
        static let hostMAC = "zd_host_mac"
        static let pinCode = "zd_pin_code"
        static let n1LANIP = "zd_n1_ip"
        static let wanURL = "zd_wan_url"
        static let wanPassword = "zd_wan_password"
        static let routeMode = "zd_route_mode"
        static let touchMode = "zd_touch_mode"
        static let fillMode = "zd_fill_mode"
        static let sensitivity = "zd_sensitivity"
        static let reverseScroll = "zd_reverse_scroll"
        static let preferredQuality = "zd_quality_spec"
        static let defaultLandscape = "zd_default_landscape"
        static let realtimeTyping = "zd_realtime_typing"
        static let smartClipboardPrompt = "zd_smart_clip_prompt"
        static let keepScreenAwake = "zd_keep_awake"
    }

    @Published var lanHost: String {
        didSet { defaults.set(lanHost, forKey: Keys.lanHost) }
    }
    @Published var lanPort: Int {
        didSet { defaults.set(lanPort, forKey: Keys.lanPort) }
    }
    @Published var hostMAC: String {
        didSet { defaults.set(hostMAC, forKey: Keys.hostMAC) }
    }
    @Published var pinCode: String {
        didSet { defaults.set(pinCode, forKey: Keys.pinCode) }
    }
    @Published var n1LANIP: String {
        didSet { defaults.set(n1LANIP, forKey: Keys.n1LANIP) }
    }
    @Published var wanURL: String {
        didSet { defaults.set(wanURL, forKey: Keys.wanURL) }
    }
    @Published var wanPassword: String {
        didSet { defaults.set(wanPassword, forKey: Keys.wanPassword) }
    }
    @Published var routeMode: ConnectionRouteMode {
        didSet { defaults.set(routeMode.rawValue, forKey: Keys.routeMode) }
    }
    @Published var touchMode: TouchControlMode {
        didSet { defaults.set(touchMode.rawValue, forKey: Keys.touchMode) }
    }
    @Published var fillMode: VideoFillMode {
        didSet { defaults.set(fillMode.rawValue, forKey: Keys.fillMode) }
    }
    @Published var sensitivity: Double {
        didSet {
            let clamped = min(3.5, max(0.6, sensitivity))
            if clamped != sensitivity {
                sensitivity = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.sensitivity)
        }
    }
    @Published var reverseScroll: Bool {
        didSet { defaults.set(reverseScroll, forKey: Keys.reverseScroll) }
    }
    @Published var preferredQuality: String {
        didSet { defaults.set(preferredQuality, forKey: Keys.preferredQuality) }
    }
    @Published var defaultLandscape: Bool {
        didSet { defaults.set(defaultLandscape, forKey: Keys.defaultLandscape) }
    }
    @Published var realtimeTyping: Bool {
        didSet { defaults.set(realtimeTyping, forKey: Keys.realtimeTyping) }
    }
    @Published var smartClipboardPrompt: Bool {
        didSet { defaults.set(smartClipboardPrompt, forKey: Keys.smartClipboardPrompt) }
    }
    @Published var keepScreenAwake: Bool {
        didSet { defaults.set(keepScreenAwake, forKey: Keys.keepScreenAwake) }
    }

    init() {
        let savedPort = defaults.integer(forKey: Keys.lanPort)
        let savedSens = defaults.object(forKey: Keys.sensitivity) as? Double ?? 1.6

        self.lanHost = defaults.string(forKey: Keys.lanHost) ?? ""
        self.lanPort = savedPort > 0 ? savedPort : 9527
        self.hostMAC = defaults.string(forKey: Keys.hostMAC) ?? ""
        self.pinCode = defaults.string(forKey: Keys.pinCode) ?? ""
        self.n1LANIP = defaults.string(forKey: Keys.n1LANIP) ?? ""
        self.wanURL = defaults.string(forKey: Keys.wanURL) ?? ""
        self.wanPassword = defaults.string(forKey: Keys.wanPassword) ?? ""
        self.routeMode = ConnectionRouteMode(rawValue: defaults.string(forKey: Keys.routeMode) ?? "") ?? .auto
        self.touchMode = TouchControlMode(rawValue: defaults.string(forKey: Keys.touchMode) ?? "") ?? .touchpad
        self.fillMode = VideoFillMode(rawValue: defaults.string(forKey: Keys.fillMode) ?? "") ?? .contain
        self.sensitivity = min(3.5, max(0.6, savedSens))
        self.reverseScroll = defaults.bool(forKey: Keys.reverseScroll)
        self.preferredQuality = defaults.string(forKey: Keys.preferredQuality) ?? ""
        self.defaultLandscape = defaults.object(forKey: Keys.defaultLandscape) as? Bool ?? true
        self.realtimeTyping = defaults.bool(forKey: Keys.realtimeTyping)
        self.smartClipboardPrompt = defaults.object(forKey: Keys.smartClipboardPrompt) as? Bool ?? true
        self.keepScreenAwake = defaults.object(forKey: Keys.keepScreenAwake) as? Bool ?? true
    }

    var lanBaseURL: String? {
        let clean = lanHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        return URLNormalizer.normalizeBaseURL(clean, defaultPort: lanPort > 0 ? lanPort : 9527)
    }

    var wanBaseURL: String? {
        let clean = wanURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        return URLNormalizer.normalizeBaseURL(clean, defaultPort: nil)
    }

    var hasAnyConfiguredEndpoint: Bool {
        lanBaseURL != nil || wanBaseURL != nil
    }

    func clearAuthCredentials() {
        pinCode = ""
        wanPassword = ""
    }
}
