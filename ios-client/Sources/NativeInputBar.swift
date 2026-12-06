import SwiftUI
import UIKit

final class ZeroDeskTextField: UITextField {
    var onEmptyBackspace: (() -> Void)?

    override func deleteBackward() {
        let isEmpty = (text ?? "").isEmpty
        super.deleteBackward()
        if isEmpty {
            onEmptyBackspace?()
        }
    }
}

struct ZeroDeskTextFieldRepresentable: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    var realtimeTyping: Bool
    var placeholder: String
    var onCommitText: (String) -> Void
    var onRealtimeText: (String) -> Void
    var onEmptyBackspace: () -> Void
    var onRealtimeEnter: () -> Void
    var onDismissed: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> ZeroDeskTextField {
        let tf = ZeroDeskTextField(frame: .zero)
        tf.delegate = context.coordinator
        tf.font = UIFont.systemFont(ofSize: 14)
        tf.textColor = .white
        tf.tintColor = .systemBlue
        tf.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: UIColor(white: 0.55, alpha: 1.0)]
        )
        tf.returnKeyType = .send
        tf.autocorrectionType = .default
        tf.autocapitalizationType = .none
        tf.spellCheckingType = .no
        tf.backgroundColor = .clear
        tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tf.addTarget(context.coordinator, action: #selector(Coordinator.editingChanged(_:)), for: .editingChanged)
        tf.onEmptyBackspace = {
            onEmptyBackspace()
        }
        return tf
    }

    func updateUIView(_ uiView: ZeroDeskTextField, context: Context) {
        context.coordinator.parent = self
        if uiView.markedTextRange == nil && uiView.text != text {
            uiView.text = text
        }
        uiView.onEmptyBackspace = {
            onEmptyBackspace()
        }
        if isFocused && !uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.becomeFirstResponder()
            }
        } else if !isFocused && uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.resignFirstResponder()
            }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: ZeroDeskTextFieldRepresentable

        init(parent: ZeroDeskTextFieldRepresentable) {
            self.parent = parent
        }

        @objc func editingChanged(_ sender: UITextField) {
            let current = sender.text ?? ""
            if parent.realtimeTyping {
                if sender.markedTextRange == nil && !current.isEmpty {
                    parent.onRealtimeText(current)
                    sender.text = ""
                    parent.text = ""
                } else {
                    parent.text = current
                }
            } else {
                parent.text = current
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            if parent.realtimeTyping {
                parent.onRealtimeEnter()
            } else {
                let current = textField.text ?? ""
                if !current.isEmpty {
                    parent.onCommitText(current)
                    textField.text = ""
                    parent.text = ""
                } else {
                    parent.onRealtimeEnter()
                }
            }
            return false
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            DispatchQueue.main.async {
                self.parent.isFocused = true
            }
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            DispatchQueue.main.async {
                self.parent.isFocused = false
                self.parent.onDismissed()
            }
        }
    }
}

struct NativeInputBar: View {
    @Binding var text: String
    @Binding var isFocused: Bool
    @Binding var realtimeTyping: Bool
    var isLandscape: Bool
    var onSendSmartText: (String, Bool) -> Void
    var onSendUnicodeText: (String) -> Void
    var onSendShortcut: (String) -> Void
    var onPasteClipboard: () -> Void
    var onSwitchToPCKeyboard: () -> Void
    var onClose: () -> Void
    var onDismissed: () -> Void

    var body: some View {
        Group {
            if isLandscape {
                landscapeBar
            } else {
                portraitBar
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial)
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundColor(Color.white.opacity(0.14)),
            alignment: .top
        )
    }

    private var landscapeBar: some View {
        HStack(spacing: 6) {
            inputField
                .frame(minWidth: 160, maxWidth: 280)

            if !realtimeTyping {
                sendButton
            }

            pasteButton
            modeToggleButton

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    quickKey("Esc", "esc")
                    quickKey("Tab", "tab")
                    quickKey("⌫", "backspace")
                    quickKey("↵", "enter")
                    quickKey("复制", "ctrl+c")
                    quickKey("粘贴", "ctrl+v")
                    quickKey("撤销", "ctrl+z")
                    quickKey("全选", "ctrl+a")
                    quickKey("切窗", "alt+tab")
                }
            }

            pcSwitchButton
            closeIconButton
        }
    }

    private var portraitBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                inputField
                if !realtimeTyping {
                    sendButton
                }
                pasteButton
                modeToggleButton
                pcSwitchButton
                closeIconButton
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    quickKey("Esc", "esc")
                    quickKey("Tab", "tab")
                    quickKey("⌫", "backspace")
                    quickKey("↵", "enter")
                    quickKey("复制", "ctrl+c")
                    quickKey("粘贴", "ctrl+v")
                    quickKey("撤销", "ctrl+z")
                    quickKey("全选", "ctrl+a")
                    quickKey("切窗", "alt+tab")
                }
            }
        }
    }

    private var inputField: some View {
        ZeroDeskTextFieldRepresentable(
            text: $text,
            isFocused: $isFocused,
            realtimeTyping: realtimeTyping,
            placeholder: realtimeTyping ? "直打：输入自动上屏..." : "输入中文/英文，回车上屏...",
            onCommitText: { val in
                onSendSmartText(val, false)
            },
            onRealtimeText: { val in
                onSendUnicodeText(val)
            },
            onEmptyBackspace: {
                onSendShortcut("backspace")
            },
            onRealtimeEnter: {
                onSendShortcut("enter")
            },
            onDismissed: onDismissed
        )
        .frame(height: 32)
        .padding(.horizontal, 10)
        .background(Color(white: 0.14))
        .cornerRadius(8)
    }

    private var sendButton: some View {
        Button("上屏") {
            let clean = text
            guard !clean.isEmpty else {
                onSendShortcut("enter")
                return
            }
            onSendSmartText(clean, false)
            text = ""
        }
        .buttonStyle(InputActionButtonStyle(tint: .blue))
    }

    private var pasteButton: some View {
        Button("📋") {
            if !text.isEmpty {
                onSendSmartText(text, true)
                text = ""
            } else {
                onPasteClipboard()
            }
        }
        .buttonStyle(InputActionButtonStyle(tint: Color(white: 0.22)))
    }

    private var modeToggleButton: some View {
        Button(realtimeTyping ? "直打" : "缓冲") {
            realtimeTyping.toggle()
        }
        .buttonStyle(InputActionButtonStyle(tint: realtimeTyping ? .teal : Color(white: 0.22)))
    }

    private var pcSwitchButton: some View {
        Button("PC") {
            onSwitchToPCKeyboard()
        }
        .buttonStyle(InputActionButtonStyle(tint: Color(white: 0.22)))
    }

    private var closeIconButton: some View {
        Button {
            isFocused = false
            onClose()
        } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 18))
                .foregroundColor(.white.opacity(0.75))
        }
    }

    private func quickKey(_ label: String, _ key: String) -> some View {
        Button(label) {
            onSendShortcut(key)
        }
        .font(.caption2.weight(.medium))
        .foregroundColor(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color(white: 0.18))
        .cornerRadius(7)
    }
}

private struct InputActionButtonStyle: ButtonStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption.weight(.semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(tint.opacity(configuration.isPressed ? 0.7 : 1.0))
            .cornerRadius(8)
    }
}
