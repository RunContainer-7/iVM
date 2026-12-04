import SwiftUI
import UIKit

/// A one-pixel text field used purely as a keyboard sink.
///
/// A touch keyboard only produces letters and backspace; routing them through
/// a `UITextField` gives us exactly the raw input a guest expects, with no
/// autocorrect, autocapitalisation or smart punctuation in the way.
struct KeyCapture: UIViewRepresentable {
    /// Bump to (re)focus the sink and raise the keyboard.
    var activation: Int
    var onText: (String) -> Void
    var onDelete: () -> Void
    var onReturn: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onText: onText, onDelete: onDelete, onReturn: onReturn)
    }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.textColor = .clear
        field.tintColor = .clear
        field.backgroundColor = .clear
        field.returnKeyType = .default
        field.isAccessibilityElement = false
        field.text = ""
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.onText = onText
        context.coordinator.onDelete = onDelete
        context.coordinator.onReturn = onReturn

        guard context.coordinator.lastActivation != activation else { return }
        context.coordinator.lastActivation = activation
        DispatchQueue.main.async {
            field.becomeFirstResponder()
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var onText: (String) -> Void
        var onDelete: () -> Void
        var onReturn: () -> Void
        var lastActivation = -1

        init(onText: @escaping (String) -> Void, onDelete: @escaping () -> Void, onReturn: @escaping () -> Void) {
            self.onText = onText
            self.onDelete = onDelete
            self.onReturn = onReturn
        }

        func textField(
            _ textField: UITextField,
            shouldChangeCharactersIn range: NSRange,
            replacementString string: String
        ) -> Bool {
            if string.isEmpty {
                onDelete()
            } else if string == "\n" {
                onReturn()
            } else {
                onText(string)
            }
            textField.text = ""
            return false
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            onReturn()
            return false
        }
    }
}
