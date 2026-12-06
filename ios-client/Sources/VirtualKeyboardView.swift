import SwiftUI
import UIKit

private enum ModifierState {
    case off
    case latched
    case locked

    var isActive: Bool { self != .off }
}

private struct KeyDef: Identifiable {
    let id: String
    let label: String
    let shiftLabel: String?
    let charKey: String?
    let vkKey: String?
    let widthWeight: CGFloat

    init(ch: String, shift: String? = nil, w: CGFloat = 1.0) {
        self.id = "ch_\(ch)"
        self.label = ch
        self.shiftLabel = shift
        self.charKey = ch
        self.vkKey = nil
        self.widthWeight = w
    }

    init(vk: String, label: String, w: CGFloat = 1.0) {
        self.id = "vk_\(vk)"
        self.label = label
        self.shiftLabel = nil
        self.charKey = nil
        self.vkKey = vk
        self.widthWeight = w
    }
}

struct VirtualKeyboardView: View {
    var onSendUnicode: (String) -> Void
    var onSendShortcut: (String) -> Void
    var onSwitchToIME: () -> Void
    var onClose: () -> Void

    @State private var shiftState: ModifierState = .off
    @State private var ctrlState: ModifierState = .off
    @State private var altState: ModifierState = .off
    @State private var winState: ModifierState = .off
    @State private var lastTapTimes: [String: TimeInterval] = [:]

    private let impact = UIImpactFeedbackGenerator(style: .light)
    private let keyHeight: CGFloat = 29
    private let keySpacing: CGFloat = 4

    private let topExtras: [(label: String, key: String)] = [
        ("Esc", "esc"), ("Tab", "tab"),
        ("复制", "ctrl+c"), ("粘贴", "ctrl+v"), ("撤销", "ctrl+z"),
        ("全选", "ctrl+a"), ("保存", "ctrl+s"), ("关标签", "ctrl+w"),
        ("切窗", "alt+tab"), ("桌面", "win+d"), ("Alt+F4", "alt+f4"),
        ("F1", "f1"), ("F2", "f2"), ("F3", "f3"), ("F4", "f4"),
        ("F5", "f5"), ("F6", "f6"), ("F7", "f7"), ("F8", "f8"),
        ("F9", "f9"), ("F10", "f10"), ("F11", "f11"), ("F12", "f12"),
        ("Home", "home"), ("End", "end"), ("PgUp", "pgup"), ("PgDn", "pgdn"), ("Del", "delete")
    ]

    private let row1: [KeyDef] = [
        KeyDef(ch: "1", shift: "!"), KeyDef(ch: "2", shift: "@"), KeyDef(ch: "3", shift: "#"),
        KeyDef(ch: "4", shift: "$"), KeyDef(ch: "5", shift: "%"), KeyDef(ch: "6", shift: "^"),
        KeyDef(ch: "7", shift: "&"), KeyDef(ch: "8", shift: "*"), KeyDef(ch: "9", shift: "("),
        KeyDef(ch: "0", shift: ")"), KeyDef(ch: "-", shift: "_"), KeyDef(ch: "=", shift: "+"),
        KeyDef(vk: "backspace", label: "⌫", w: 1.6)
    ]

    private let row2: [KeyDef] = [
        KeyDef(ch: "q"), KeyDef(ch: "w"), KeyDef(ch: "e"), KeyDef(ch: "r"), KeyDef(ch: "t"),
        KeyDef(ch: "y"), KeyDef(ch: "u"), KeyDef(ch: "i"), KeyDef(ch: "o"), KeyDef(ch: "p"),
        KeyDef(ch: "[", shift: "{"), KeyDef(ch: "]", shift: "}"), KeyDef(ch: "\\", shift: "|", w: 1.25)
    ]

    private let row3: [KeyDef] = [
        KeyDef(ch: "a"), KeyDef(ch: "s"), KeyDef(ch: "d"), KeyDef(ch: "f"), KeyDef(ch: "g"),
        KeyDef(ch: "h"), KeyDef(ch: "j"), KeyDef(ch: "k"), KeyDef(ch: "l"),
        KeyDef(ch: ";", shift: ":"), KeyDef(ch: "'", shift: "\""),
        KeyDef(vk: "enter", label: "↵ Enter", w: 1.8)
    ]

    private let row4Letters: [KeyDef] = [
        KeyDef(ch: "z"), KeyDef(ch: "x"), KeyDef(ch: "c"), KeyDef(ch: "v"),
        KeyDef(ch: "b"), KeyDef(ch: "n"), KeyDef(ch: "m"),
        KeyDef(ch: ",", shift: "<"), KeyDef(ch: ".", shift: ">"), KeyDef(ch: "/", shift: "?"),
        KeyDef(vk: "up", label: "↑")
    ]

    var body: some View {
        VStack(spacing: 4) {
            headerBar
            extrasStrip
            keyRow(row1)
            keyRow(row2)
            keyRow(row3)
            fourthRow
            bottomRow
        }
        .padding(.horizontal, 8)
        .padding(.top, 5)
        .padding(.bottom, 6)
        .background(Color(red: 0.06, green: 0.07, blue: 0.10).opacity(0.95))
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundColor(Color.white.opacity(0.14)),
            alignment: .top
        )
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text("PC 全功能键盘（单击修饰键锁下一键 · 双击常驻）")
                .font(.caption2)
                .foregroundColor(.gray)
                .lineLimit(1)
            Spacer()
            Button("中文输入法") {
                onSwitchToIME()
            }
            .font(.caption2.weight(.semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(Color.blue.opacity(0.85))
            .cornerRadius(6)

            Button("收起") {
                onClose()
            }
            .font(.caption2.weight(.semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(Color(white: 0.22))
            .cornerRadius(6)
        }
    }

    private var extrasStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(topExtras, id: \.label) { item in
                    Button(item.label) {
                        impact.impactOccurred()
                        dispatchVirtualKey(item.key)
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(white: 0.17))
                    .cornerRadius(6)
                }
            }
        }
    }

    private func keyRow(_ keys: [KeyDef]) -> some View {
        GeometryReader { geo in
            let totalSpacing = keySpacing * CGFloat(max(0, keys.count - 1))
            let totalWeight = keys.reduce(CGFloat(0)) { $0 + $1.widthWeight }
            let unit = max(1, (geo.size.width - totalSpacing) / max(1, totalWeight))

            HStack(spacing: keySpacing) {
                ForEach(keys) { key in
                    keyButton(key, width: unit * key.widthWeight)
                }
            }
        }
        .frame(height: keyHeight)
    }

    private var fourthRow: some View {
        GeometryReader { geo in
            let shiftWeight: CGFloat = 1.6
            let count = row4Letters.count + 1
            let totalSpacing = keySpacing * CGFloat(max(0, count - 1))
            let totalWeight = shiftWeight + row4Letters.reduce(CGFloat(0)) { $0 + $1.widthWeight }
            let unit = max(1, (geo.size.width - totalSpacing) / max(1, totalWeight))

            HStack(spacing: keySpacing) {
                modifierButton(title: "Shift", id: "shift", state: $shiftState, width: unit * shiftWeight)
                ForEach(row4Letters) { key in
                    keyButton(key, width: unit * key.widthWeight)
                }
            }
        }
        .frame(height: keyHeight)
    }

    private var bottomRow: some View {
        GeometryReader { geo in
            let weights: [CGFloat] = [1.2, 1.2, 1.2, 4.2, 1.0, 1.0, 1.0]
            let totalSpacing = keySpacing * CGFloat(weights.count - 1)
            let totalWeight = weights.reduce(0, +)
            let unit = max(1, (geo.size.width - totalSpacing) / totalWeight)

            HStack(spacing: keySpacing) {
                modifierButton(title: "Ctrl", id: "ctrl", state: $ctrlState, width: unit * weights[0])
                modifierButton(title: "Alt", id: "alt", state: $altState, width: unit * weights[1])
                modifierButton(title: "Win", id: "win", state: $winState, width: unit * weights[2])

                Button {
                    impact.impactOccurred()
                    dispatchVirtualKey("space")
                } label: {
                    Text("Space")
                        .font(.caption.weight(.medium))
                        .foregroundColor(.white)
                        .frame(width: unit * weights[3], height: keyHeight)
                        .background(Color(white: 0.19))
                        .cornerRadius(6)
                }

                arrowKey("←", "left", width: unit * weights[4])
                arrowKey("↓", "down", width: unit * weights[5])
                arrowKey("→", "right", width: unit * weights[6])
            }
        }
        .frame(height: keyHeight)
    }

    private func arrowKey(_ label: String, _ vk: String, width: CGFloat) -> some View {
        Button {
            impact.impactOccurred()
            dispatchVirtualKey(vk)
        } label: {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundColor(.white)
                .frame(width: width, height: keyHeight)
                .background(Color(white: 0.16))
                .cornerRadius(6)
        }
    }

    private func keyButton(_ def: KeyDef, width: CGFloat) -> some View {
        let displayLabel: String = {
            if let ch = def.charKey {
                if shiftState.isActive {
                    return def.shiftLabel ?? ch.uppercased()
                }
                return ch.uppercased()
            }
            return def.label
        }()

        return Button {
            impact.impactOccurred()
            if let ch = def.charKey {
                dispatchCharKey(ch, shiftOverride: def.shiftLabel)
            } else if let vk = def.vkKey {
                dispatchVirtualKey(vk)
            }
        } label: {
            Text(displayLabel)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white)
                .frame(width: width, height: keyHeight)
                .background(def.vkKey != nil ? Color(white: 0.15) : Color(white: 0.21))
                .cornerRadius(6)
        }
    }

    private func modifierButton(title: String, id: String, state: Binding<ModifierState>, width: CGFloat) -> some View {
        let bg: Color = {
            switch state.wrappedValue {
            case .off: return Color(white: 0.15)
            case .latched: return Color.blue
            case .locked: return Color.orange
            }
        }()

        return Button {
            impact.impactOccurred()
            let now = CACurrentMediaTime()
            let prev = lastTapTimes[id] ?? 0
            lastTapTimes[id] = now

            if state.wrappedValue == .off {
                state.wrappedValue = .latched
            } else if state.wrappedValue == .latched && (now - prev) < 0.35 {
                state.wrappedValue = .locked
            } else {
                state.wrappedValue = .off
            }
        } label: {
            Text(state.wrappedValue == .locked ? "\(title)•" : title)
                .font(.caption.weight(.semibold))
                .foregroundColor(.white)
                .frame(width: width, height: keyHeight)
                .background(bg)
                .cornerRadius(6)
        }
    }

    private func buildComboPrefix() -> String {
        var prefix = ""
        if ctrlState.isActive { prefix += "ctrl+" }
        if altState.isActive { prefix += "alt+" }
        if winState.isActive { prefix += "win+" }
        if shiftState.isActive { prefix += "shift+" }
        return prefix
    }

    private func clearLatchedModifiers() {
        if ctrlState == .latched { ctrlState = .off }
        if altState == .latched { altState = .off }
        if winState == .latched { winState = .off }
        if shiftState == .latched { shiftState = .off }
    }

    private func dispatchCharKey(_ ch: String, shiftOverride: String?) {
        if ctrlState.isActive || altState.isActive || winState.isActive {
            let prefix = buildComboPrefix()
            onSendShortcut(prefix + ch.lowercased())
            clearLatchedModifiers()
        } else {
            let out: String
            if shiftState.isActive {
                out = shiftOverride ?? ch.uppercased()
            } else {
                out = ch
            }
            onSendUnicode(out)
            if shiftState == .latched {
                shiftState = .off
            }
        }
    }

    private func dispatchVirtualKey(_ vk: String) {
        let prefix = buildComboPrefix()
        if prefix.isEmpty {
            onSendShortcut(vk)
        } else {
            onSendShortcut(prefix + vk)
            clearLatchedModifiers()
        }
    }
}
