//
//  CredentialTextField.swift
//  Bluefin
//

#if os(macOS)
import AppKit
import SwiftUI

/// A native username/password field for the Mac. SwiftUI's `TextField` doesn't reliably hand its
/// `.username` content type to AppKit, so AutoFill only appeared on the password field; with both
/// fields native and typed, picking a saved login from either one fills the pair.
struct CredentialTextField: NSViewRepresentable {
    enum Kind { case username, password }

    let placeholder: String
    @Binding var text: String
    let kind: Kind

    func makeNSView(context: Context) -> NSTextField {
        let field: NSTextField = kind == .password ? ObservingSecureTextField() : ObservingTextField()
        field.contentType = kind == .password ? .password : .username
        field.placeholderString = placeholder
        field.stringValue = text
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: NSFont.systemFontSize + 1)
        field.delegate = context.coordinator
        // AutoFill sets the *other* field's value directly rather than through typing, which
        // bypasses the delegate — the subclasses report those programmatic sets too.
        let onSet: (String) -> Void = { [coordinator = context.coordinator] value in
            coordinator.push(value)
        }
        (field as? ObservingTextField)?.onStringValueSet = onSet
        (field as? ObservingSecureTextField)?.onStringValueSet = onSet
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.text = $text
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>

        init(text: Binding<String>) { self.text = text }

        func push(_ value: String) {
            guard text.wrappedValue != value else { return }
            DispatchQueue.main.async { self.text.wrappedValue = value }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            push(field.stringValue)
        }
    }
}

private final class ObservingTextField: NSTextField {
    var onStringValueSet: ((String) -> Void)?
    override var stringValue: String {
        didSet { onStringValueSet?(stringValue) }
    }
}

private final class ObservingSecureTextField: NSSecureTextField {
    var onStringValueSet: ((String) -> Void)?
    override var stringValue: String {
        didSet { onStringValueSet?(stringValue) }
    }
}
#endif
