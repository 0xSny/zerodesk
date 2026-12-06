import SwiftUI
import UIKit
import Combine

@MainActor
final class KeyboardObserver: ObservableObject {
    @Published var keyboardHeight: CGFloat = 0

    private var cancellables = Set<AnyCancellable>()

    init() {
        NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] notif in
                guard let frame = notif.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                let screenHeight = UIScreen.main.bounds.height
                let visibleOverlap = max(0, screenHeight - frame.minY)
                self?.keyboardHeight = visibleOverlap
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.keyboardHeight = 0
            }
            .store(in: &cancellables)
    }
}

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

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> ZeroDeskTextField {
        let tf = ZeroDeskTextField(frame: .zero)
        tf.delegate = context.coordinator
        tf.font = UIFont.systemFont(ofSize: 15)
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
            }
        }
    }
}

struct NativeInputBar: View {
    @Binding var text: String
    @Binding var isFocused: Bool
    @Binding var realtimeTyping: Bool
    var onSendSmartText: (String, Bool) -> Void
    var onSendUnicodeText: (String) -> Void
    var onSendShortcut: (String) -> Void
    var onPasteClipboard: () -> Void
    var onSwitchToPCKeyboard: () -> Void
    var onClose: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                ZeroDeskTextFieldRepresentable(
                    text: $text,
                    isFocused: $isFocused,
                    realtimeTyping: realtimeTyping,
                    placeholder: realtimeTyping ? "直打模式：输入中文/英文自动上屏..." : "输入中文/英文，回车上屏（空框按退格即电脑退格）",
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
                    }
                )
                .frame(height: 34)
                .padding(.horizontal, 10)
                .background(Color(white: 0.14))
                .cornerRadius(9)

                if !realtimeTyping {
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

                Button("剪贴板粘贴") {
                    if !text.isEmpty {
                        onSendSmartText(text, true)
                        text = ""
                    } else {
                        onPasteClipboard()
                    }
                }
                .buttonStyle(InputActionButtonStyle(tint: Color(white: 0.22)))

                Button(realtimeTyping ? "直打" : "缓冲") {
                    realtimeTyping.toggle()
                }
                .buttonStyle(InputActionButtonStyle(tint: realtimeTyping ? .teal : Color(white: 0.22)))

                Button("PC键盘") {
                    isFocused = false
                    onSwitchToPCKeyboard()
                }
                .buttonStyle(InputActionButtonStyle(tint: Color(white: 0.22)))

                Button("收起") {
                    isFocused = false
                    onClose()
                }
                .buttonStyle(InputActionButtonStyle(tint: Color(white: 0.18)))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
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
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundColor(Color.white.opacity(0.12)),
            alignment: .top
        )
    }

    private func quickKey(_ label: String, _ key: String) -> some View {
        Button(label) {
            onSendShortcut(key)
        }
        .font(.caption2.weight(.medium))
        .foregroundColor(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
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
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(tint.opacity(configuration.isPressed ? 0.7 : 1.0))
            .cornerRadius(8)
    }
}
